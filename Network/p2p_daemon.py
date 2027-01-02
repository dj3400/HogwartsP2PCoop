r"""
HogwartsP2PCoop v0.2 - 1-4 Player Peer-to-Peer UDP Networking Daemon + Ghost Test Peer
======================================================================================
Zero external dependencies (Python 3.12 standard library only).

Channels over UDP (default port 27777):
  - HELLO / WELCOME / BYE (up to 4 players: Host 0 + Peers 1..3)
  - STATE (20 Hz: transform, velocity, mode, flying, lumos, hp, alive, level, quest, enemy target)
  - LOOK (chunked character appearance + dynamic materials + animation paths)
  - CAST (light / heavy / protego / lumos + aim target)
  - DMG  (co-op shared enemy damage events at target world position)
  - PING / PONG (RTT latency + timeout cleanup)
  - LAN Discovery broadcast on UDP port 27778
"""

from __future__ import annotations

import argparse
import base64
import json
import math
import os
import signal
import socket
import subprocess
import sys
import threading
import time
import zlib
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

MAX_PLAYERS = 4
DEFAULT_PORT = 27777
DISCOVERY_PORT = 27778
CHUNK_SIZE = 900
PEER_TIMEOUT_SEC = 10.0
STATE_HZ = 60.0
PROTOCOL_VERSION = 3


def get_lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except OSError:
        return "127.0.0.1"


def default_ipc_dir() -> Path:
    base = os.environ.get("LOCALAPPDATA") or os.path.expanduser("~")
    path = Path(base) / "HogwartsP2PCoop"
    path.mkdir(parents=True, exist_ok=True)
    (path / "peer_looks").mkdir(parents=True, exist_ok=True)
    return path


def atomic_write(path: Path, text: str) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    for _ in range(3):
        try:
            tmp.write_text(text, encoding="utf-8")
            os.replace(tmp, path)
            return
        except OSError:
            time.sleep(0.002)


def read_kv_file(path: Path) -> Dict[str, str]:
    if not path.exists():
        return {}
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return {}
    out: Dict[str, str] = {}
    for line in text.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip()
    return out


class LookReassembler:
    def __init__(self) -> None:
        self.version: int = 0
        self.total: int = 0
        self.compressed: bool = False
        self.chunks: Dict[int, str] = {}
        self.completed_version: int = 0
        self.completed_text: str = ""

    def add_chunk(self, version: int, idx: int, total: int, data: str, compressed: bool = False) -> Optional[str]:
        if version <= 0 or total <= 0 or idx < 0 or idx >= total:
            return None
        if version > self.version:
            self.version = version
            self.total = total
            self.compressed = compressed
            self.chunks = {}
        if version != self.version:
            return None
        self.chunks[idx] = data
        if len(self.chunks) == self.total and self.completed_version != version:
            assembled = "".join(self.chunks[i] for i in range(self.total))
            if self.compressed:
                try:
                    assembled = zlib.decompress(base64.b64decode(assembled.encode("ascii"))).decode("utf-8", errors="replace")
                except Exception:
                    return None
            self.completed_version = version
            self.completed_text = assembled
            return assembled
        return None


def encode_look_chunks(text: str) -> Tuple[List[str], bool]:
    if not text:
        return [], False
    try:
        comp = base64.b64encode(zlib.compress(text.encode("utf-8"), level=6)).decode("ascii")
        if len(comp) < len(text):
            return [comp[i : i + CHUNK_SIZE] for i in range(0, len(comp), CHUNK_SIZE)], True
    except Exception:
        pass
    return [text[i : i + CHUNK_SIZE] for i in range(0, len(text), CHUNK_SIZE)], False


def chunk_look(text: str) -> List[str]:
    if not text:
        return []
    return [text[i : i + CHUNK_SIZE] for i in range(0, len(text), CHUNK_SIZE)]


class PeerRecord:
    def __init__(self, peer_id: int, name: str, addr: Optional[Tuple[str, int]] = None) -> None:
        self.peer_id = peer_id
        self.name = name
        self.addr = addr
        self.last_seen = time.monotonic()
        self.rtt_ms: float = 0.0
        self.state: Dict[str, Any] = {
            "x": 0.0,
            "y": 0.0,
            "z": 0.0,
            "pitch": 0.0,
            "yaw": 0.0,
            "roll": 0.0,
            "speed": 0.0,
            "vx": 0.0,
            "vy": 0.0,
            "vz": 0.0,
            "mode": 1,
            "flying": 0,
            "crouching": 0,
            "lumos": 0,
            "hp": 100.0,
            "max_hp": 100.0,
            "alive": 1,
            "injured": 0,
            "ragdoll": 0,
            "hit_seq": 0,
            "world_hour": -1.0,
            "level": "",
            "quest": "",
            "in_world": 0,
            "enemy_ok": 0,
            "enemy_x": 0.0,
            "enemy_y": 0.0,
            "enemy_z": 0.0,
            "ghost_mode": "",
            "play_as": "",
            "anim_montage": "",
            "anim_pos": 0.0,
            "anim_rate": 1.0,
        }
        self.look_reassembler = LookReassembler()
        self.look_version: int = 0
        self.look_text: str = ""
        self.last_cast_seq: int = 0
        self.last_cast_kind: str = ""
        self.last_cast_spell: str = ""
        self.last_cast_ox: float = 0.0
        self.last_cast_oy: float = 0.0
        self.last_cast_oz: float = 0.0
        self.last_cast_tx: float = 0.0
        self.last_cast_ty: float = 0.0
        self.last_cast_tz: float = 0.0
        self.last_cast_mfx: str = ""
        self.last_cast_pfx: str = ""
        self.last_cast_ifx: str = ""
        self.last_cast_anim: str = ""
        self.last_dmg_seq: int = 0
        self.last_dmg: Optional[Dict[str, Any]] = None
        self.last_antigrav_seq: int = 0
        self.last_antigrav: Optional[Dict[str, Any]] = None
        self.last_enemies: List[Dict[str, Any]] = []
        self.last_revive_seq: int = 0
        self.is_ghost: bool = False


class GhostPeer:
    """
    REAL Peer-to-Peer UDP test client on localhost (127.0.0.1:<port>).
    Modes (F7): follow / orbit / mirror.
    Combat assist (F10): aims at nearby enemy, fires spell bolt, sends co-op dmg packet!
    """

    MODES = ("follow", "orbit", "mirror")

    def __init__(self, host_ip: str, host_port: int, name: str = "GhostWizard") -> None:
        self.host_addr = (host_ip, host_port)
        self.name = name
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.setblocking(False)
        self.peer_id: Optional[int] = None
        self.mode: str = "follow"
        self.combat_assist: bool = True
        self.running = False
        self.thread: Optional[threading.Thread] = None

        self.host_state: Optional[Dict[str, Any]] = None
        self.host_look_reassembler = LookReassembler()
        self.my_look_version: int = 0
        self.my_look_text: str = ""
        self.last_host_cast_seq: int = 0

        self.x: float = 0.0
        self.y: float = 0.0
        self.z: float = 0.0
        self.yaw: float = 0.0
        self.speed: float = 0.0
        self.vx: float = 0.0
        self.vy: float = 0.0
        self.vz: float = 0.0
        self.lumos: int = 0
        self.initialized: bool = False
        self.orbit_angle: float = 0.0
        self.cast_seq: int = 0
        self.dmg_seq: int = 0
        self.next_auto_cast: float = time.monotonic() + 5.0
        self.next_combat_cast: float = time.monotonic() + 2.0
        self.last_host_cast_at: float = 0.0
        self.last_hello: float = 0.0
        self.last_look_push: float = 0.0
        self.pending_teleport: Optional[Tuple[float, float, float, float]] = None

    def cycle_mode(self) -> str:
        idx = (self.MODES.index(self.mode) + 1) % len(self.MODES)
        self.mode = self.MODES[idx]
        return self.mode

    def toggle_combat(self) -> bool:
        self.combat_assist = not self.combat_assist
        return self.combat_assist

    def summon_near_host(self) -> None:
        if self.host_state and int(self.host_state.get("in_world", 0)):
            hx = float(self.host_state["x"])
            hy = float(self.host_state["y"])
            hz = float(self.host_state["z"])
            hyaw = float(self.host_state["yaw"])
            forward_rad = math.radians(hyaw + 90.0)
            self.pending_teleport = (
                hx + math.cos(forward_rad) * 240.0,
                hy + math.sin(forward_rad) * 240.0,
                hz,
                (hyaw + 180.0) % 360.0,
            )

    def _send(self, msg: Dict[str, Any]) -> None:
        try:
            payload = json.dumps(msg, separators=(",", ":")).encode("utf-8")
            self.sock.sendto(payload, self.host_addr)
        except OSError:
            pass

    def _send_look_chunks(self) -> None:
        if not self.my_look_text or self.peer_id is None:
            return
        chunks, is_z = encode_look_chunks(self.my_look_text)
        total = len(chunks)
        for i, data in enumerate(chunks):
            self._send(
                {
                    "t": "look",
                    "pid": self.peer_id,
                    "ver": self.my_look_version,
                    "i": i,
                    "n": total,
                    "z": 1 if is_z else 0,
                    "d": data,
                }
            )

    def _emit_cast(
        self,
        kind: str,
        spell: str,
        target: Optional[Tuple[float, float, float]] = None,
        deal_dmg: float = 0.0,
        anim_montage: str = "",
        mfx: str = "",
        pfx: str = "",
        ifx: str = "",
    ) -> None:
        if self.peer_id is None:
            return
        self.cast_seq = (self.cast_seq % 60000) + 1
        pkt: Dict[str, Any] = {
            "t": "cast",
            "pid": self.peer_id,
            "seq": self.cast_seq,
            "kind": kind,
            "spell": spell,
            "am": anim_montage,
            "mfx": mfx,
            "pfx": pfx,
            "ifx": ifx,
        }
        if target is not None:
            pkt["tx"], pkt["ty"], pkt["tz"] = round(target[0], 1), round(target[1], 1), round(target[2], 1)
        self._send(pkt)
        if deal_dmg > 0 and target is not None and self.combat_assist:
            self.dmg_seq = (self.dmg_seq % 60000) + 1
            self._send(
                {
                    "t": "dmg",
                    "pid": self.peer_id,
                    "seq": self.dmg_seq,
                    "x": round(target[0], 1),
                    "y": round(target[1], 1),
                    "z": round(target[2], 1),
                    "amt": round(deal_dmg, 1),
                    "spell": spell,
                }
            )

    def _enemy_target(self) -> Optional[Tuple[float, float, float]]:
        if not self.host_state or not int(self.host_state.get("enemy_ok", 0)):
            return None
        ex = float(self.host_state.get("enemy_x", 0.0))
        ey = float(self.host_state.get("enemy_y", 0.0))
        ez = float(self.host_state.get("enemy_z", 0.0))
        if math.hypot(ex - self.x, ey - self.y) <= 1600.0:
            return (ex, ey, ez)
        return None

    def _poll_udp(self) -> None:
        while True:
            try:
                raw, _ = self.sock.recvfrom(65535)
            except BlockingIOError:
                break
            except OSError:
                break
            try:
                msg = json.loads(raw.decode("utf-8"))
            except Exception:
                continue
            mtype = msg.get("t")
            if mtype == "welcome":
                self.peer_id = int(msg["pid"])
            elif mtype == "state" and int(msg.get("pid", -1)) == 0:
                self.host_state = msg
                self.lumos = int(msg.get("lumos", 0))
            elif mtype == "look" and int(msg.get("pid", -1)) == 0:
                assembled = self.host_look_reassembler.add_chunk(
                    int(msg.get("ver", 0)),
                    int(msg.get("i", 0)),
                    int(msg.get("n", 0)),
                    str(msg.get("d", "")),
                    bool(msg.get("z", 0)),
                )
                if assembled:
                    self.my_look_version += 1
                    self.my_look_text = assembled
                    self._send_look_chunks()
            elif mtype == "cast" and int(msg.get("pid", -1)) == 0:
                seq = int(msg.get("seq", 0))
                if seq != self.last_host_cast_seq:
                    self.last_host_cast_seq = seq
                    self.last_host_cast_at = time.monotonic()
                    if self.mode in ("follow", "mirror"):
                        kind = str(msg.get("kind", "light"))
                        spell = str(msg.get("spell", "GhostCast"))
                        am = str(msg.get("am", ""))
                        mfx = str(msg.get("mfx", ""))
                        pfx = str(msg.get("pfx", ""))
                        ifx = str(msg.get("ifx", ""))
                        if kind in ("utility", "lumos", "protego"):
                            self._emit_cast(kind, spell, target=None, deal_dmg=0.0, anim_montage=am, mfx=mfx, pfx=pfx, ifx=ifx)
                        else:
                            # Mirror the host's exact aim target (or enemy target if host locked onto one)!
                            htx = float(msg.get("tx", 0.0))
                            hty = float(msg.get("ty", 0.0))
                            htz = float(msg.get("tz", 0.0))
                            enemy = self._enemy_target()
                            if abs(htx) + abs(hty) > 10.0:
                                target = (htx, hty, htz)
                            else:
                                target = enemy
                            if target is not None:
                                self.yaw = (math.degrees(math.atan2(target[1] - self.y, target[0] - self.x)) - 90.0) % 360.0
                            dmg = 18.0 if (enemy is not None and kind == "light") else (35.0 if (enemy is not None and kind == "heavy") else 0.0)
                            self._emit_cast(kind, spell, target=target, deal_dmg=dmg, anim_montage=am, mfx=mfx, pfx=pfx, ifx=ifx)
            elif mtype == "ping":
                self._send({"t": "pong", "pid": self.peer_id, "ts": msg.get("ts", 0)})

    def _step_kinematics(self, dt: float, now: float) -> None:
        if not self.host_state or not int(self.host_state.get("in_world", 0)):
            return

        hx = float(self.host_state["x"])
        hy = float(self.host_state["y"])
        hz = float(self.host_state["z"])
        hyaw = float(self.host_state["yaw"])

        if self.pending_teleport is not None:
            self.x, self.y, self.z, self.yaw = self.pending_teleport
            self.pending_teleport = None
            self.initialized = True
            self.speed = 0.0
            self.vz = 0.0
            return

        if not self.initialized:
            ang = math.radians(hyaw + 75.0)
            self.x = hx + math.cos(ang) * 260.0
            self.y = hy + math.sin(ang) * 260.0
            self.z = hz
            self.yaw = (hyaw + 180.0) % 360.0
            self.initialized = True
            self.speed = 0.0
            self.vz = 0.0
            return

        prev_x, prev_y, prev_z = self.x, self.y, self.z
        enemy = self._enemy_target()

        if self.mode == "follow":
            back_rad = math.radians(hyaw - 90.0 + 30.0)
            tx = hx + math.cos(back_rad) * 250.0
            ty = hy + math.sin(back_rad) * 250.0
            tz = hz
            dx, dy, dz = tx - self.x, ty - self.y, tz - self.z
            dist = math.hypot(dx, dy)
            if dist > 2000.0:
                self.x, self.y, self.z = tx, ty, tz
            elif dist > 20.0:
                # Smooth continuous speed curve (no choppy 210->640 speed cliff!)
                max_spd = min(720.0, max(160.0, dist * 2.2))
                step = min(dist, max_spd * dt)
                self.x += (dx / dist) * step
                self.y += (dy / dist) * step
                self.z += dz * min(1.0, dt * 10.0)
                desired_yaw = (math.degrees(math.atan2(dy, dx)) - 90.0) % 360.0
                diff = ((desired_yaw - self.yaw + 180.0) % 360.0) - 180.0
                self.yaw = (self.yaw + diff * min(1.0, dt * 12.0)) % 360.0
            else:
                # Face nearest hostile enemy if in combat, else face Player 1
                look_x, look_y = (enemy[0], enemy[1]) if enemy is not None else (hx, hy)
                if math.hypot(look_x - self.x, look_y - self.y) > 10.0:
                    desired_yaw = (math.degrees(math.atan2(look_y - self.y, look_x - self.x)) - 90.0) % 360.0
                    diff = ((desired_yaw - self.yaw + 180.0) % 360.0) - 180.0
                    self.yaw = (self.yaw + diff * min(1.0, dt * 10.0)) % 360.0
                self.z += (tz - self.z) * min(1.0, dt * 10.0)

            # No unprompted GhostBasicCast/GhostConfringo spam: Ghost mirrors your exact real spells & co-op damage cleanly!

        elif self.mode == "orbit":
            sprint_phase = int(now / 6.0) % 2 == 1
            radius = 320.0
            linear_spd = 520.0 if sprint_phase else 185.0
            self.orbit_angle = (self.orbit_angle + (linear_spd / radius) * dt) % (2.0 * math.pi)
            tx = hx + math.cos(self.orbit_angle) * radius
            ty = hy + math.sin(self.orbit_angle) * radius
            tz = hz
            if math.hypot(tx - self.x, ty - self.y) > 1800.0:
                self.x, self.y, self.z = tx, ty, tz
            else:
                self.x, self.y = tx, ty
                self.z += (tz - self.z) * min(1.0, dt * 8.0)
                self.yaw = (math.degrees(self.orbit_angle + math.pi / 2.0) - 90.0) % 360.0
            if now >= self.next_auto_cast:
                self.next_auto_cast = now + 4.5
                kinds = ("light", "heavy", "protego")
                kind = kinds[self.cast_seq % len(kinds)]
                self._emit_cast(kind, f"GhostOrbit_{kind}", target=enemy)

        elif self.mode == "mirror":
            fwd_rad = math.radians(hyaw + 90.0)
            tx = hx + math.cos(fwd_rad) * 280.0
            ty = hy + math.sin(fwd_rad) * 280.0
            tz = hz
            dx, dy = tx - self.x, ty - self.y
            dist = math.hypot(dx, dy)
            if dist > 1800.0:
                self.x, self.y, self.z = tx, ty, tz
            elif dist > 15.0:
                step = min(dist, 420.0 * dt)
                self.x += (dx / dist) * step
                self.y += (dy / dist) * step
                self.z += (tz - self.z) * min(1.0, dt * 8.0)
            self.yaw = (hyaw + 180.0) % 360.0

        inv_dt = 1.0 / max(dt, 1e-3)
        self.vx = (self.x - prev_x) * inv_dt
        self.vy = (self.y - prev_y) * inv_dt
        self.speed = math.hypot(self.vx, self.vy)
        self.vz = (self.z - prev_z) * inv_dt

    def _run(self) -> None:
        dt = 1.0 / STATE_HZ
        while self.running:
            t0 = time.monotonic()
            self._poll_udp()
            if self.peer_id is None:
                if t0 - self.last_hello >= 0.5:
                    self.last_hello = t0
                    self._send({"t": "hello", "v": PROTOCOL_VERSION, "name": self.name, "ghost": True})
            else:
                self._step_kinematics(dt, t0)
                if self.initialized and self.host_state:
                    host_mode = int(self.host_state.get("mode", 1))
                    host_flying = int(self.host_state.get("flying", 0))
                    host_crouch = int(self.host_state.get("crouching", 0))
                    mirror_anim = self.mode in ("follow", "mirror")
                    self._send(
                        {
                            "t": "state",
                            "pid": self.peer_id,
                            "x": round(self.x, 1),
                            "y": round(self.y, 1),
                            "z": round(self.z, 1),
                            "pitch": 0.0,
                            "yaw": round(self.yaw, 1),
                            "roll": 0.0,
                            "speed": round(self.speed, 1),
                            "vx": round(self.vx, 1),
                            "vy": round(self.vy, 1),
                            "vz": round(self.vz, 1),
                            "mode": host_mode,
                            "flying": host_flying,
                            "crouching": host_crouch,
                            "lumos": self.lumos,
                            "hp": float(self.host_state.get("hp", 100.0)),
                            "max_hp": float(self.host_state.get("max_hp", 100.0)),
                            "alive": int(self.host_state.get("alive", 1)),
                            "injured": int(self.host_state.get("injured", 0)),
                            "ragdoll": int(self.host_state.get("ragdoll", 0)),
                            "hit_seq": int(self.host_state.get("hit_seq", 0)),
                            "world_hour": float(self.host_state.get("world_hour", -1.0)),
                            "level": self.host_state.get("level", ""),
                            "quest": self.host_state.get("quest", ""),
                            "in_world": int(self.host_state.get("in_world", 0)),
                            "ghost_mode": self.mode,
                            "play_as": self.host_state.get("play_as", ""),
                            "anim_montage": str(self.host_state.get("anim_montage", "")) if mirror_anim else "",
                            "anim_pos": float(self.host_state.get("anim_pos", 0.0)) if mirror_anim else 0.0,
                            "anim_rate": float(self.host_state.get("anim_rate", 1.0)) if mirror_anim else 1.0,
                        }
                    )
                if self.my_look_text and (t0 - self.last_look_push >= 6.0):
                    self.last_look_push = t0
                    self._send_look_chunks()

            elapsed = time.monotonic() - t0
            if dt - elapsed > 0:
                time.sleep(dt - elapsed)

    def start(self) -> None:
        if self.running:
            return
        self.running = True
        self.thread = threading.Thread(target=self._run, name="GhostPeerUDP", daemon=True)
        self.thread.start()

    def stop(self) -> None:
        self.running = False
        if self.peer_id is not None:
            self._send({"t": "bye", "pid": self.peer_id})
        if self.thread:
            self.thread.join(timeout=1.5)
        try:
            self.sock.close()
        except OSError:
            pass


class P2PDaemon:
    def __init__(
        self,
        role: str,
        port: int,
        player_name: str,
        ipc_dir: Path,
        host_addr: Optional[Tuple[str, int]] = None,
        enable_ghost: bool = False,
        enable_discovery: bool = True,
    ) -> None:
        self.role = role
        self.port = port
        self.player_name = player_name
        self.ipc_dir = ipc_dir
        self.ipc_dir.mkdir(parents=True, exist_ok=True)
        (self.ipc_dir / "peer_looks").mkdir(parents=True, exist_ok=True)
        self.host_addr = host_addr

        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        if role == "host":
            self.sock.bind(("0.0.0.0", port))
            self.local_peer_id: Optional[int] = 0
        else:
            self.sock.bind(("0.0.0.0", 0))
            self.local_peer_id = None
        self.sock.setblocking(False)

        self.disc_sock: Optional[socket.socket] = None
        if role == "host" and enable_discovery:
            try:
                ds = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                ds.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                ds.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                ds.bind(("0.0.0.0", DISCOVERY_PORT))
                ds.setblocking(False)
                self.disc_sock = ds
            except OSError:
                self.disc_sock = None

        self.peers: Dict[int, PeerRecord] = {}
        self.addr_to_pid: Dict[Tuple[str, int], int] = {}

        self.local_state: Dict[str, Any] = {
            "x": 0.0,
            "y": 0.0,
            "z": 0.0,
            "pitch": 0.0,
            "yaw": 0.0,
            "roll": 0.0,
            "speed": 0.0,
            "vx": 0.0,
            "vy": 0.0,
            "vz": 0.0,
            "mode": 1,
            "flying": 0,
            "crouching": 0,
            "lumos": 0,
            "hp": 100.0,
            "max_hp": 100.0,
            "alive": 1,
            "injured": 0,
            "ragdoll": 0,
            "hit_seq": 0,
            "world_hour": -1.0,
            "level": "",
            "quest": "",
            "play_as": "",
            "anim_montage": "",
            "anim_pos": 0.0,
            "anim_rate": 1.0,
            "in_world": 0,
            "enemy_ok": 0,
            "enemy_x": 0.0,
            "enemy_y": 0.0,
            "enemy_z": 0.0,
        }
        self.local_look_text: str = ""
        self.local_look_version: int = 0
        self.local_cast_seq: int = 0
        self.local_dmg_seq: int = 0
        self.local_antigrav_seq: int = 0
        self.local_enemies_raw: str = ""
        self.last_enemies_push: float = 0.0
        self.local_revive_seq: int = 0
        self.local_cmd_seq: int = 0
        self.last_look_broadcast: float = 0.0
        self.last_hello: float = 0.0
        self.last_ping: float = 0.0
        self.last_status_write: float = 0.0
        self.packets_tx: int = 0
        self.packets_rx: int = 0
        self.running: bool = False

        self.ghost: Optional[GhostPeer] = None
        self.ghost_enabled_initial = enable_ghost

    def _send_to(self, msg: Dict[str, Any], addr: Tuple[str, int]) -> None:
        try:
            payload = json.dumps(msg, separators=(",", ":")).encode("utf-8")
            self.sock.sendto(payload, addr)
            self.packets_tx += 1
        except OSError:
            pass

    def _broadcast(self, msg: Dict[str, Any], exclude_pid: Optional[int] = None) -> None:
        if self.role == "host":
            for pid, peer in list(self.peers.items()):
                if pid != exclude_pid and peer.addr is not None:
                    self._send_to(msg, peer.addr)
        elif self.host_addr is not None:
            self._send_to(msg, self.host_addr)

    def _allocate_peer_id(self) -> Optional[int]:
        for pid in range(1, MAX_PLAYERS):
            if pid not in self.peers:
                return pid
        return None

    def _send_look_to(self, pid: int, ver: int, text: str, addr: Tuple[str, int]) -> None:
        chunks, is_z = encode_look_chunks(text)
        total = len(chunks)
        for i, data in enumerate(chunks):
            self._send_to(
                {"t": "look", "pid": pid, "ver": ver, "i": i, "n": total, "z": 1 if is_z else 0, "d": data},
                addr,
            )

    def _write_peer_look_file(self, pid: int, ver: int, text: str) -> None:
        look_path = self.ipc_dir / "peer_looks" / f"peer_{pid}.look"
        atomic_write(look_path, f"peer_ver={ver}\n" + text)

    def _update_peer_state(self, peer: PeerRecord, msg: Dict[str, Any]) -> None:
        for k in ("x", "y", "z", "pitch", "yaw", "roll", "speed", "vx", "vy", "vz", "hp", "max_hp", "world_hour", "enemy_x", "enemy_y", "enemy_z", "anim_pos", "anim_rate"):
            if k in msg:
                peer.state[k] = float(msg[k])
        for k in ("mode", "flying", "crouching", "lumos", "alive", "injured", "ragdoll", "hit_seq", "in_world", "enemy_ok"):
            if k in msg:
                peer.state[k] = int(msg[k])
        for k in ("level", "quest", "ghost_mode", "play_as", "anim_montage"):
            if k in msg:
                peer.state[k] = str(msg[k])

    def _handle_packet(self, msg: Dict[str, Any], addr: Tuple[str, int]) -> None:
        self.packets_rx += 1
        mtype = msg.get("t")
        now = time.monotonic()

        if self.role == "host":
            if mtype == "hello":
                existing_pid = self.addr_to_pid.get(addr)
                if existing_pid is None:
                    pid = self._allocate_peer_id()
                    if pid is None:
                        self._send_to({"t": "full", "max": MAX_PLAYERS}, addr)
                        return
                    rec = PeerRecord(pid, str(msg.get("name", f"Wizard{pid}"))[:24], addr)
                    rec.is_ghost = bool(msg.get("ghost", False))
                    self.peers[pid] = rec
                    self.addr_to_pid[addr] = pid
                    print(f"[P2P Host] Peer {pid} ({rec.name}) joined from {addr[0]}:{addr[1]} ({len(self.peers)+1}/{MAX_PLAYERS})", flush=True)
                else:
                    pid = existing_pid
                    self.peers[pid].last_seen = now
                self._send_to({"t": "welcome", "pid": pid, "host_name": self.player_name, "max": MAX_PLAYERS}, addr)
                if self.local_look_text:
                    self._send_look_to(0, self.local_look_version, self.local_look_text, addr)
                for other_pid, other in self.peers.items():
                    if other_pid != pid and other.look_text:
                        self._send_look_to(other_pid, other.look_version, other.look_text, addr)
                return

            pid = self.addr_to_pid.get(addr)
            if pid is None or pid not in self.peers:
                return
            peer = self.peers[pid]
            peer.last_seen = now

            if mtype == "bye":
                print(f"[P2P Host] Peer {pid} ({peer.name}) left", flush=True)
                self.addr_to_pid.pop(addr, None)
                self.peers.pop(pid, None)
                self._broadcast({"t": "peer_left", "pid": pid})
                return

            if mtype == "state":
                self._update_peer_state(peer, msg)
                relay = dict(msg)
                relay["pid"] = pid
                relay["name"] = peer.name
                self._broadcast(relay, exclude_pid=pid)

            elif mtype == "look":
                ver = int(msg.get("ver", 0))
                assembled = peer.look_reassembler.add_chunk(
                    ver, int(msg.get("i", 0)), int(msg.get("n", 0)), str(msg.get("d", "")), bool(msg.get("z", 0))
                )
                if assembled:
                    peer.look_version = ver
                    peer.look_text = assembled
                    self._write_peer_look_file(pid, ver, assembled)
                    for other_pid, other in self.peers.items():
                        if other_pid != pid and other.addr is not None:
                            self._send_look_to(pid, ver, assembled, other.addr)

            elif mtype == "cast":
                peer.last_cast_seq = int(msg.get("seq", 0))
                peer.last_cast_kind = str(msg.get("kind", "light"))
                peer.last_cast_spell = str(msg.get("spell", ""))
                peer.last_cast_ox = float(msg.get("ox", 0.0))
                peer.last_cast_oy = float(msg.get("oy", 0.0))
                peer.last_cast_oz = float(msg.get("oz", 0.0))
                peer.last_cast_tx = float(msg.get("tx", 0.0))
                peer.last_cast_ty = float(msg.get("ty", 0.0))
                peer.last_cast_tz = float(msg.get("tz", 0.0))
                peer.last_cast_mfx = str(msg.get("mfx", ""))
                peer.last_cast_pfx = str(msg.get("pfx", ""))
                peer.last_cast_ifx = str(msg.get("ifx", ""))
                peer.last_cast_anim = str(msg.get("am", ""))
                relay = dict(msg)
                relay["pid"] = pid
                self._broadcast(relay, exclude_pid=pid)

            elif mtype == "dmg":
                peer.last_dmg_seq = int(msg.get("seq", 0))
                peer.last_dmg = {
                    "seq": peer.last_dmg_seq,
                    "x": float(msg.get("x", 0.0)),
                    "y": float(msg.get("y", 0.0)),
                    "z": float(msg.get("z", 0.0)),
                    "amt": float(msg.get("amt", 15.0)),
                    "spell": str(msg.get("spell", "")),
                }
                relay = dict(msg)
                relay["pid"] = pid
                self._broadcast(relay, exclude_pid=pid)

            elif mtype == "antigrav":
                peer.last_antigrav_seq = int(msg.get("seq", 0))
                peer.last_antigrav = {
                    "seq": peer.last_antigrav_seq,
                    "actor_id": str(msg.get("actor_id", "")),
                    "actor_class": str(msg.get("actor_class", "")),
                    "x": float(msg.get("x", 0.0)),
                    "y": float(msg.get("y", 0.0)),
                    "z": float(msg.get("z", 0.0)),
                    "active": bool(msg.get("active", False)),
                    "duration": float(msg.get("duration", 5.0)),
                }
                relay = dict(msg)
                relay["pid"] = pid
                self._broadcast(relay, exclude_pid=pid)

            elif mtype == "enemies":
                raw_list = msg.get("list")
                if isinstance(raw_list, list):
                    peer.last_enemies = raw_list[:8]
                    relay = dict(msg)
                    relay["pid"] = pid
                    self._broadcast(relay, exclude_pid=pid)

            elif mtype == "revive":
                peer.last_revive_seq = int(msg.get("seq", 0))
                relay = dict(msg)
                relay["pid"] = pid
                self._broadcast(relay, exclude_pid=pid)

            elif mtype == "pong":
                ts = float(msg.get("ts", 0.0))
                if ts > 0:
                    peer.rtt_ms = max(0.0, (now - ts) * 1000.0)

        else:
            if mtype == "welcome":
                self.local_peer_id = int(msg["pid"])
                host_name = str(msg.get("host_name", "Host"))
                if 0 not in self.peers:
                    self.peers[0] = PeerRecord(0, host_name, self.host_addr)
                if self.local_look_text:
                    self._broadcast_local_look()
                    self.last_look_broadcast = now
                print(f"[P2P Join] Connected as Peer {self.local_peer_id} to {host_name}", flush=True)
            elif mtype == "full":
                print(f"[P2P Join] Room is full (max {msg.get('max', MAX_PLAYERS)} players).", flush=True)
            elif mtype == "peer_left":
                self.peers.pop(int(msg.get("pid", -1)), None)
            elif mtype == "state":
                pid = int(msg.get("pid", -1))
                if pid < 0 or pid == self.local_peer_id:
                    return
                if pid not in self.peers:
                    self.peers[pid] = PeerRecord(pid, str(msg.get("name", f"Wizard{pid}")))
                peer = self.peers[pid]
                peer.last_seen = now
                if "name" in msg:
                    peer.name = str(msg["name"])
                self._update_peer_state(peer, msg)
            elif mtype == "look":
                pid = int(msg.get("pid", -1))
                if pid < 0 or pid == self.local_peer_id:
                    return
                if pid not in self.peers:
                    self.peers[pid] = PeerRecord(pid, f"Wizard{pid}")
                peer = self.peers[pid]
                ver = int(msg.get("ver", 0))
                assembled = peer.look_reassembler.add_chunk(
                    ver, int(msg.get("i", 0)), int(msg.get("n", 0)), str(msg.get("d", "")), bool(msg.get("z", 0))
                )
                if assembled:
                    peer.look_version = ver
                    peer.look_text = assembled
                    self._write_peer_look_file(pid, ver, assembled)
            elif mtype == "cast":
                pid = int(msg.get("pid", -1))
                if pid in self.peers:
                    peer = self.peers[pid]
                    peer.last_cast_seq = int(msg.get("seq", 0))
                    peer.last_cast_kind = str(msg.get("kind", "light"))
                    peer.last_cast_spell = str(msg.get("spell", ""))
                    peer.last_cast_ox = float(msg.get("ox", 0.0))
                    peer.last_cast_oy = float(msg.get("oy", 0.0))
                    peer.last_cast_oz = float(msg.get("oz", 0.0))
                    peer.last_cast_tx = float(msg.get("tx", 0.0))
                    peer.last_cast_ty = float(msg.get("ty", 0.0))
                    peer.last_cast_tz = float(msg.get("tz", 0.0))
                    peer.last_cast_mfx = str(msg.get("mfx", ""))
                    peer.last_cast_pfx = str(msg.get("pfx", ""))
                    peer.last_cast_ifx = str(msg.get("ifx", ""))
                    peer.last_cast_anim = str(msg.get("am", ""))
            elif mtype == "dmg":
                pid = int(msg.get("pid", -1))
                if pid in self.peers:
                    peer = self.peers[pid]
                    peer.last_dmg_seq = int(msg.get("seq", 0))
                    peer.last_dmg = {
                        "seq": peer.last_dmg_seq,
                        "x": float(msg.get("x", 0.0)),
                        "y": float(msg.get("y", 0.0)),
                        "z": float(msg.get("z", 0.0)),
                        "amt": float(msg.get("amt", 15.0)),
                        "spell": str(msg.get("spell", "")),
                    }
            elif mtype == "antigrav":
                pid = int(msg.get("pid", -1))
                if pid in self.peers:
                    peer = self.peers[pid]
                    peer.last_antigrav_seq = int(msg.get("seq", 0))
                    peer.last_antigrav = {
                        "seq": peer.last_antigrav_seq,
                        "actor_id": str(msg.get("actor_id", "")),
                        "actor_class": str(msg.get("actor_class", "")),
                        "x": float(msg.get("x", 0.0)),
                        "y": float(msg.get("y", 0.0)),
                        "z": float(msg.get("z", 0.0)),
                        "active": bool(msg.get("active", False)),
                        "duration": float(msg.get("duration", 5.0)),
                    }
            elif mtype == "enemies":
                pid = int(msg.get("pid", -1))
                if pid in self.peers and isinstance(msg.get("list"), list):
                    self.peers[pid].last_enemies = msg["list"][:8]
            elif mtype == "revive":
                pid = int(msg.get("pid", -1))
                if pid in self.peers:
                    self.peers[pid].last_revive_seq = int(msg.get("seq", 0))
            elif mtype == "ping" and self.host_addr is not None:
                self._send_to({"t": "pong", "pid": self.local_peer_id, "ts": msg.get("ts", 0)}, self.host_addr)

    def _poll_discovery(self) -> None:
        if not self.disc_sock:
            return
        while True:
            try:
                raw, addr = self.disc_sock.recvfrom(1024)
            except BlockingIOError:
                break
            except OSError:
                break
            if raw.startswith(b"HLP2P_DISCOVER"):
                reply = json.dumps(
                    {"name": self.player_name, "port": self.port, "players": len(self.peers) + 1, "max": MAX_PLAYERS}
                ).encode("utf-8")
                try:
                    self.disc_sock.sendto(reply, addr)
                except OSError:
                    pass

    def _read_game_ipc(self, now: float) -> None:
        kv = read_kv_file(self.ipc_dir / "local.state")
        if kv:
            for k in ("x", "y", "z", "pitch", "yaw", "roll", "speed", "vx", "vy", "vz", "hp", "max_hp", "world_hour", "enemy_x", "enemy_y", "enemy_z", "anim_pos", "anim_rate"):
                if k in kv:
                    try:
                        self.local_state[k] = float(kv[k])
                    except ValueError:
                        pass
            for k in ("mode", "flying", "crouching", "lumos", "alive", "injured", "ragdoll", "hit_seq", "in_world", "enemy_ok"):
                if k in kv:
                    try:
                        self.local_state[k] = int(float(kv[k]))
                    except ValueError:
                        pass
            for k in ("level", "quest", "anim_montage"):
                if k in kv:
                    self.local_state[k] = kv[k]

        look_path = self.ipc_dir / "local.look"
        if look_path.exists():
            try:
                text = look_path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                text = ""
            if text and text != self.local_look_text:
                self.local_look_text = text
                self.local_look_version += 1
                self._broadcast_local_look()
                self.last_look_broadcast = now

        if self.local_look_text and (now - self.last_look_broadcast >= 5.0):
            self._broadcast_local_look()
            self.last_look_broadcast = now

        pa_kv = read_kv_file(self.ipc_dir / "local.playas")
        if pa_kv and "face" in pa_kv:
            self.local_state["play_as"] = pa_kv.get("face", "")

        cast_kv = read_kv_file(self.ipc_dir / "local.cast")
        if cast_kv and "seq" in cast_kv:
            try:
                seq = int(cast_kv["seq"])
            except ValueError:
                seq = 0
            if seq != self.local_cast_seq and seq > 0:
                self.local_cast_seq = seq
                if self.local_peer_id is not None:
                    self._broadcast(
                        {
                            "t": "cast",
                            "pid": self.local_peer_id,
                            "seq": seq,
                            "kind": cast_kv.get("kind", "light"),
                            "spell": cast_kv.get("spell", ""),
                            "ox": float(cast_kv.get("ox", 0.0) or 0.0),
                            "oy": float(cast_kv.get("oy", 0.0) or 0.0),
                            "oz": float(cast_kv.get("oz", 0.0) or 0.0),
                            "tx": float(cast_kv.get("tx", 0.0) or 0.0),
                            "ty": float(cast_kv.get("ty", 0.0) or 0.0),
                            "tz": float(cast_kv.get("tz", 0.0) or 0.0),
                            "mfx": cast_kv.get("muzzle_fx", ""),
                            "pfx": cast_kv.get("proj_fx", ""),
                            "ifx": cast_kv.get("impact_fx", ""),
                            "am": cast_kv.get("anim_montage", ""),
                        }
                    )

        dmg_kv = read_kv_file(self.ipc_dir / "local.dmg")
        if dmg_kv and "seq" in dmg_kv:
            try:
                seq = int(dmg_kv["seq"])
            except ValueError:
                seq = 0
            if seq != self.local_dmg_seq and seq > 0:
                self.local_dmg_seq = seq
                if self.local_peer_id is not None:
                    self._broadcast(
                        {
                            "t": "dmg",
                            "pid": self.local_peer_id,
                            "seq": seq,
                            "x": float(dmg_kv.get("x", 0.0) or 0.0),
                            "y": float(dmg_kv.get("y", 0.0) or 0.0),
                            "z": float(dmg_kv.get("z", 0.0) or 0.0),
                            "amt": float(dmg_kv.get("amt", 15.0) or 15.0),
                            "spell": dmg_kv.get("spell", ""),
                        }
                    )

        ag_kv = read_kv_file(self.ipc_dir / "local.antigravity")
        if ag_kv and "seq" in ag_kv:
            try:
                seq = int(ag_kv["seq"])
            except ValueError:
                seq = 0
            if seq != self.local_antigrav_seq and seq > 0:
                self.local_antigrav_seq = seq
                if self.local_peer_id is not None:
                    active_str = str(ag_kv.get("Antigravity_Active", "False")).strip().lower()
                    self._broadcast(
                        {
                            "t": "antigrav",
                            "pid": self.local_peer_id,
                            "seq": seq,
                            "actor_id": ag_kv.get("actor_id", ""),
                            "actor_class": ag_kv.get("actor_class", ""),
                            "x": float(ag_kv.get("x", 0.0) or 0.0),
                            "y": float(ag_kv.get("y", 0.0) or 0.0),
                            "z": float(ag_kv.get("z", 0.0) or 0.0),
                            "active": active_str in ("true", "1"),
                            "duration": float(ag_kv.get("duration", 5.0) or 5.0),
                        }
                    )

        # Host broadcasts synced enemy world snapshots (~5 Hz max)
        en_path = self.ipc_dir / "local.enemies"
        if en_path.exists() and (now - self.last_enemies_push >= 0.20):
            try:
                en_text = en_path.read_text(encoding="utf-8", errors="replace").strip()
            except OSError:
                en_text = ""
            if en_text and (en_text != self.local_enemies_raw or (now - self.last_enemies_push >= 1.0)):
                self.local_enemies_raw = en_text
                self.last_enemies_push = now
                en_list: List[Dict[str, Any]] = []
                for line in en_text.splitlines()[:8]:
                    parts = line.split("|")
                    if len(parts) >= 8:
                        try:
                            en_list.append(
                                {
                                    "eid": parts[0][:48],
                                    "x": round(float(parts[1]), 1),
                                    "y": round(float(parts[2]), 1),
                                    "z": round(float(parts[3]), 1),
                                    "yaw": round(float(parts[4]), 1),
                                    "hp": round(float(parts[5]), 1),
                                    "alive": int(parts[6]),
                                    "ragdoll": int(parts[7]),
                                }
                            )
                        except ValueError:
                            continue
                if self.local_peer_id is not None and en_list:
                    self._broadcast({"t": "enemies", "pid": self.local_peer_id, "list": en_list})

        cmd_kv = read_kv_file(self.ipc_dir / "cmd.txt")
        if cmd_kv and "seq" in cmd_kv:
            try:
                seq = int(cmd_kv["seq"])
            except ValueError:
                seq = 0
            if seq != self.local_cmd_seq and seq > 0:
                self.local_cmd_seq = seq
                self._handle_command(cmd_kv.get("action", ""))

    def _handle_command(self, action: str) -> None:
        if action == "revive_party":
            self.local_revive_seq += 1
            if self.local_peer_id is not None:
                self._broadcast({"t": "revive", "pid": self.local_peer_id, "seq": self.local_revive_seq})
                print(f"[P2P] Broadcast Rennervate party revive #{self.local_revive_seq} (F11)", flush=True)
            return
        if self.role != "host":
            return
        if action == "toggle_ghost":
            if self.ghost is not None and self.ghost.running:
                self.ghost.stop()
                self.ghost = None
                print("[P2P Host] Ghost test peer STOPPED (F6)", flush=True)
            else:
                self.start_ghost()
                print("[P2P Host] Ghost test peer STARTED (F6)", flush=True)
        elif action == "cycle_ghost_mode":
            if self.ghost and self.ghost.running:
                mode = self.ghost.cycle_mode()
                print(f"[P2P Host] Ghost mode -> {mode} (F7)", flush=True)
        elif action == "summon_ghost":
            if self.ghost and self.ghost.running:
                self.ghost.summon_near_host()
                print("[P2P Host] Summoned Ghost in front of player (F8)", flush=True)
        elif action == "toggle_combat":
            if self.ghost and self.ghost.running:
                on = self.ghost.toggle_combat()
                print(f"[P2P Host] Ghost combat assist -> {'ON' if on else 'OFF'} (F10)", flush=True)

    def start_ghost(self) -> None:
        if self.role != "host":
            return
        if self.ghost and self.ghost.running:
            return
        self.ghost = GhostPeer("127.0.0.1", self.port, name="GhostWizard")
        self.ghost.start()

    def _broadcast_local_look(self) -> None:
        if self.local_peer_id is None or not self.local_look_text:
            return
        if self.role == "host":
            for peer in list(self.peers.values()):
                if peer.addr is not None:
                    self._send_look_to(0, self.local_look_version, self.local_look_text, peer.addr)
        elif self.host_addr is not None:
            self._send_look_to(self.local_peer_id, self.local_look_version, self.local_look_text, self.host_addr)

    def _write_game_ipc(self, now: float) -> None:
        combat_on = 1 if (self.ghost and self.ghost.combat_assist) else 0
        lines: List[str] = [
            f"#daemon role={self.role} pid={self.local_peer_id if self.local_peer_id is not None else -1} "
            f"port={self.port} ghost={1 if (self.ghost and self.ghost.running) else 0} "
            f"ghost_mode={self.ghost.mode if self.ghost else 'off'} combat={combat_on} time={int(time.time())}"
        ]
        cast_lines: List[str] = []
        dmg_lines: List[str] = []
        antigrav_lines: List[str] = []
        enemy_lines: List[str] = []
        revive_lines: List[str] = []
        for pid in sorted(self.peers.keys()):
            p = self.peers[pid]
            s = p.state
            safe_name = p.name.replace("|", "_").replace("\n", "")
            safe_lvl = str(s.get("level", "")).replace("|", "_")
            safe_q = str(s.get("quest", "")).replace("|", "_")
            safe_pa = str(s.get("play_as", "")).replace("|", "_")
            safe_am = str(s.get("anim_montage", "")).replace("|", "_")
            lines.append(
                f"peer={pid}|{safe_name}|{s['x']:.1f}|{s['y']:.1f}|{s['z']:.1f}|"
                f"{s['pitch']:.1f}|{s['yaw']:.1f}|{s['roll']:.1f}|{s['speed']:.1f}|{s['vz']:.1f}|"
                f"{int(s['mode'])}|{int(s['flying'])}|{int(s.get('lumos', 0))}|{s['hp']:.1f}|{int(s['alive'])}|"
                f"{int(s['in_world'])}|{p.look_version}|{p.rtt_ms:.0f}|{1 if p.is_ghost else 0}|"
                f"{safe_lvl}|{safe_q}|{s.get('ghost_mode', '')}|{safe_pa}|"
                f"{float(s.get('vx', 0.0)):.1f}|{float(s.get('vy', 0.0)):.1f}|{int(s.get('crouching', 0))}|"
                f"{safe_am}|{float(s.get('anim_pos', 0.0)):.2f}|{float(s.get('anim_rate', 1.0)):.2f}|"
                f"{int(s.get('injured', 0))}|{int(s.get('ragdoll', 0))}|{int(s.get('hit_seq', 0))}|"
                f"{float(s.get('world_hour', -1.0)):.2f}|{float(s.get('max_hp', 100.0)):.1f}"
            )
            if p.last_cast_seq > 0:
                cast_lines.append(
                    f"{pid}|{p.last_cast_seq}|{p.last_cast_kind}|"
                    f"{p.last_cast_ox:.1f}|{p.last_cast_oy:.1f}|{p.last_cast_oz:.1f}|"
                    f"{p.last_cast_tx:.1f}|{p.last_cast_ty:.1f}|{p.last_cast_tz:.1f}|"
                    f"{p.last_cast_spell.replace('|', '_')}|"
                    f"{p.last_cast_mfx.replace('|', '_')}|"
                    f"{p.last_cast_pfx.replace('|', '_')}|"
                    f"{p.last_cast_ifx.replace('|', '_')}|"
                    f"{p.last_cast_anim.replace('|', '_')}"
                )
            if p.last_dmg is not None and p.last_dmg_seq > 0:
                d = p.last_dmg
                dmg_lines.append(f"{pid} {d['seq']} {d['x']:.1f} {d['y']:.1f} {d['z']:.1f} {d['amt']:.1f} {d['spell']}")
            if p.last_antigrav is not None and p.last_antigrav_seq > 0:
                ag = p.last_antigrav
                safe_aid = str(ag["actor_id"]).replace("|", "_")
                safe_acls = str(ag["actor_class"]).replace("|", "_")
                active_tok = "True" if ag["active"] else "False"
                antigrav_lines.append(
                    f"{pid}|{ag['seq']}|{safe_aid}|{safe_acls}|"
                    f"{ag['x']:.1f}|{ag['y']:.1f}|{ag['z']:.1f}|{active_tok}|{ag['duration']:.2f}"
                )
            if p.last_enemies:
                for en in p.last_enemies[:8]:
                    safe_eid = str(en.get("eid", "")).replace("|", "_")
                    enemy_lines.append(
                        f"{pid}|{safe_eid}|{float(en.get('x', 0.0)):.1f}|{float(en.get('y', 0.0)):.1f}|"
                        f"{float(en.get('z', 0.0)):.1f}|{float(en.get('yaw', 0.0)):.1f}|"
                        f"{float(en.get('hp', 0.0)):.1f}|{int(en.get('alive', 1))}|{int(en.get('ragdoll', 0))}"
                    )
            if p.last_revive_seq > 0:
                revive_lines.append(f"{pid} {p.last_revive_seq}")

        atomic_write(self.ipc_dir / "peers.state", "\n".join(lines) + "\n")
        if cast_lines:
            atomic_write(self.ipc_dir / "peers.casts", "\n".join(cast_lines) + "\n")
        if dmg_lines:
            atomic_write(self.ipc_dir / "peers.dmg", "\n".join(dmg_lines) + "\n")
        if antigrav_lines:
            atomic_write(self.ipc_dir / "peers.antigravity", "\n".join(antigrav_lines) + "\n")
        if enemy_lines:
            atomic_write(self.ipc_dir / "peers.enemies", "\n".join(enemy_lines) + "\n")
        if revive_lines:
            atomic_write(self.ipc_dir / "peers.revive", "\n".join(revive_lines) + "\n")

        if now - self.last_status_write >= 1.0:
            self.last_status_write = now
            status = {
                "version": "0.5",
                "role": self.role,
                "port": self.port,
                "local_peer_id": self.local_peer_id,
                "player_name": self.player_name,
                "players_online": len(self.peers) + 1,
                "max_players": MAX_PLAYERS,
                "ghost_active": bool(self.ghost and self.ghost.running),
                "ghost_mode": self.ghost.mode if self.ghost else "off",
                "ghost_combat_assist": bool(self.ghost and self.ghost.combat_assist),
                "packets_tx": self.packets_tx,
                "packets_rx": self.packets_rx,
                "local_in_world": int(self.local_state.get("in_world", 0)),
                "local_lumos": int(self.local_state.get("lumos", 0)),
                "local_enemy_ok": int(self.local_state.get("enemy_ok", 0)),
                "local_level": self.local_state.get("level", ""),
                "local_look_version": self.local_look_version,
                "peers": [
                    {
                        "pid": pid,
                        "name": p.name,
                        "is_ghost": p.is_ghost,
                        "rtt_ms": round(p.rtt_ms, 1),
                        "in_world": int(p.state.get("in_world", 0)),
                        "lumos": int(p.state.get("lumos", 0)),
                        "pos": [p.state["x"], p.state["y"], p.state["z"]],
                        "speed": p.state["speed"],
                        "look_version": p.look_version,
                        "last_cast_seq": p.last_cast_seq,
                        "last_dmg_seq": p.last_dmg_seq,
                    }
                    for pid, p in sorted(self.peers.items())
                ],
                "timestamp": int(time.time()),
            }
            atomic_write(self.ipc_dir / "daemon_status.json", json.dumps(status, indent=2) + "\n")

    def step_once(self) -> None:
        now = time.monotonic()
        while True:
            try:
                raw, addr = self.sock.recvfrom(65535)
            except BlockingIOError:
                break
            except OSError:
                break
            if raw.startswith(b"HLP2P_DISCOVER"):
                if self.role == "host":
                    reply = json.dumps(
                        {"t": "discover_reply", "name": self.player_name, "port": self.port, "players": len(self.peers) + 1, "max": MAX_PLAYERS}
                    ).encode("utf-8")
                    try:
                        self.sock.sendto(reply, addr)
                    except OSError:
                        pass
                continue
            try:
                msg = json.loads(raw.decode("utf-8"))
            except Exception:
                continue
            if msg.get("t") == "discover":
                if self.role == "host":
                    self._send_to(
                        {"t": "discover_reply", "name": self.player_name, "port": self.port, "players": len(self.peers) + 1, "max": MAX_PLAYERS},
                        addr,
                    )
                continue
            self._handle_packet(msg, addr)

        self._poll_discovery()
        self._read_game_ipc(now)

        if self.role == "join" and self.local_peer_id is None and self.host_addr is not None:
            if now - self.last_hello >= 0.5:
                self.last_hello = now
                self._send_to(
                    {"t": "hello", "v": PROTOCOL_VERSION, "name": self.player_name, "ghost": False},
                    self.host_addr,
                )

        if self.local_peer_id is not None:
            pkt = dict(self.local_state)
            pkt["t"] = "state"
            pkt["pid"] = self.local_peer_id
            pkt["name"] = self.player_name
            self._broadcast(pkt)

        if self.role == "host" and now - self.last_ping >= 2.0:
            self.last_ping = now
            for pid, peer in list(self.peers.items()):
                if now - peer.last_seen > PEER_TIMEOUT_SEC:
                    print(f"[P2P Host] Peer {pid} ({peer.name}) timed out", flush=True)
                    if peer.addr:
                        self.addr_to_pid.pop(peer.addr, None)
                    self.peers.pop(pid, None)
                    self._broadcast({"t": "peer_left", "pid": pid})
                elif peer.addr:
                    self._send_to({"t": "ping", "ts": now}, peer.addr)

        self._write_game_ipc(now)

    def run(self) -> None:
        self.running = True
        for stale in ("peers.casts", "peers.dmg", "peers.antigravity", "peers.enemies", "peers.revive", "local.cast", "local.dmg", "local.antigravity", "local.enemies", "cmd.txt"):
            try:
                (self.ipc_dir / stale).unlink(missing_ok=True)
            except OSError:
                pass
        if self.ghost_enabled_initial and self.role == "host":
            self.start_ghost()
        lan_ip = get_lan_ip()
        print(
            f"[HogwartsP2PCoop v0.5] Running as {self.role.upper()} on UDP port {self.port} "
            f"(LAN IP: {lan_ip}:{self.port} | IPC: {self.ipc_dir} | solo-ghost={'ON' if self.ghost_enabled_initial else 'OFF'})",
            flush=True,
        )
        dt = 1.0 / STATE_HZ
        try:
            while self.running:
                t0 = time.monotonic()
                self.step_once()
                elapsed = time.monotonic() - t0
                if dt - elapsed > 0:
                    time.sleep(dt - elapsed)
        finally:
            self.close()

    def close(self) -> None:
        self.running = False
        if self.ghost:
            self.ghost.stop()
            self.ghost = None
        if self.role == "join" and self.host_addr and self.local_peer_id is not None:
            self._send_to({"t": "bye", "pid": self.local_peer_id}, self.host_addr)
        try:
            self.sock.close()
        except OSError:
            pass
        if self.disc_sock:
            try:
                self.disc_sock.close()
            except OSError:
                pass


def get_tailscale_status() -> Dict[str, Any]:
    """
    Query local Tailscale CLI (`tailscale status --json`) for this PC's Tailscale IPv4
    and all online Tailnet peers so P2P discovery works seamlessly over Tailscale!
    """
    result: Dict[str, Any] = {"self_ip": None, "self_dns": "", "peers": []}
    creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0) if sys.platform == "win32" else 0
    try:
        proc = subprocess.run(
            ["tailscale", "status", "--json"],
            capture_output=True,
            text=True,
            timeout=2.0,
            creationflags=creationflags,
        )
        if proc.returncode != 0 or not proc.stdout:
            return result
        data = json.loads(proc.stdout)
        self_info = data.get("Self") or {}
        for ip in self_info.get("TailscaleIPs") or []:
            if ":" not in str(ip):
                result["self_ip"] = str(ip)
                break
        result["self_dns"] = str(self_info.get("DNSName") or "").rstrip(".")
        peer_map = data.get("Peer") or {}
        for _, pinfo in peer_map.items():
            if not isinstance(pinfo, dict):
                continue
            ipv4 = None
            for ip in pinfo.get("TailscaleIPs") or []:
                if ":" not in str(ip):
                    ipv4 = str(ip)
                    break
            if ipv4:
                result["peers"].append(
                    {
                        "name": str(pinfo.get("HostName") or ipv4),
                        "dns": str(pinfo.get("DNSName") or "").rstrip("."),
                        "ip": ipv4,
                        "online": bool(pinfo.get("Online", False)),
                    }
                )
    except Exception:
        pass
    return result


def get_local_ipv4_addresses() -> List[str]:
    """Return all non-loopback, non-link-local IPv4 addresses on this machine."""
    found: List[str] = []
    primary = get_lan_ip()
    if primary and not primary.startswith("127.") and not primary.startswith("169.254."):
        found.append(primary)
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith("127.") and not ip.startswith("169.254.") and ip not in found:
                found.append(ip)
    except OSError:
        pass
    return found


def discover_lan_hosts(
    timeout: float = 1.8,
    port: int = DEFAULT_PORT,
    extra_hosts: Optional[List[str]] = None,
    subnet_scan: bool = True,
) -> List[Dict[str, Any]]:
    """
    Discover open HogwartsP2PCoop hosts using:
      1. Multi-interface UDP broadcast (255.255.255.255 + each local /24 broadcast) on DISCOVERY_PORT and game port
      2. Fast unicast /24 subnet sweep on game port (works even when routers/Windows block broadcast)
      3. Direct unicast probes to localhost and any extra_hosts (e.g. last-used or Tailscale IP)
    """
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    sock.settimeout(0.15)
    found: List[Dict[str, Any]] = []
    seen = set()
    probe = b"HLP2P_DISCOVER"
    t_start = time.monotonic()

    def _safe_send(target_ip: str, target_port: int) -> None:
        try:
            sock.sendto(probe, (target_ip, target_port))
        except OSError:
            pass

    try:
        # 1. Global broadcast on both discovery port and main game port
        _safe_send("255.255.255.255", DISCOVERY_PORT)
        _safe_send("255.255.255.255", port)

        # 2. Localhost + extra known hosts (e.g. saved Tailscale/LAN IP)
        _safe_send("127.0.0.1", DISCOVERY_PORT)
        _safe_send("127.0.0.1", port)
        for raw_h in extra_hosts or []:
            h = raw_h.strip()
            if not h:
                continue
            if ":" in h:
                hip, hport_s = h.rsplit(":", 1)
                try:
                    hport = int(hport_s)
                except ValueError:
                    hport = port
            else:
                hip, hport = h, port
            _safe_send(hip, hport)
            _safe_send(hip, DISCOVERY_PORT)

        # 2b. Probe all online Tailscale peers directly over UDP (broadcast doesn't cross Tailscale!)
        ts_info = get_tailscale_status()
        for tpeer in ts_info.get("peers") or []:
            if tpeer.get("online") and tpeer.get("ip"):
                _safe_send(tpeer["ip"], port)
                _safe_send(tpeer["ip"], DISCOVERY_PORT)

        # 3. Per-interface /24 broadcast + fast unicast sweep for private LANs
        local_ips = get_local_ipv4_addresses()
        swept_prefixes = set()
        for ip in local_ips:
            parts = ip.split(".")
            if len(parts) != 4:
                continue
            prefix = ".".join(parts[:3])
            if prefix in swept_prefixes:
                continue
            swept_prefixes.add(prefix)
            _safe_send(f"{prefix}.255", DISCOVERY_PORT)
            _safe_send(f"{prefix}.255", port)
            # Unicast /24 sweep on private LANs (192.168.x.x / 10.x.x.x / 172.16-31.x.x)
            if subnet_scan and (
                ip.startswith("192.168.") or ip.startswith("10.") or (ip.startswith("172.") and 16 <= int(parts[1]) <= 31)
            ):
                for host_octet in range(1, 255):
                    _safe_send(f"{prefix}.{host_octet}", port)

        # 4. Collect replies
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                raw, addr = sock.recvfrom(2048)
                info = json.loads(raw.decode("utf-8"))
                if "name" not in info or "port" not in info:
                    continue
                key = (addr[0], int(info.get("port", port)))
                if key not in seen:
                    seen.add(key)
                    info["ip"] = addr[0]
                    info["rtt_ms"] = round((time.monotonic() - t_start) * 1000.0, 0)
                    found.append(info)
            except socket.timeout:
                continue
            except Exception:
                continue
    finally:
        sock.close()
    return found


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description="HogwartsP2PCoop v0.2 1-4 Player P2P UDP Daemon")
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--host", action="store_true", help="Host a 1-4 player P2P room")
    mode.add_argument("--join", metavar="HOST[:PORT]", help="Join a host's P2P room")
    mode.add_argument("--discover", action="store_true", help="Scan LAN for open P2P rooms")
    p.add_argument("--port", type=int, default=DEFAULT_PORT, help=f"UDP port (default {DEFAULT_PORT})")
    p.add_argument("--name", default="Player1", help="Display name (max 24 chars)")
    p.add_argument("--ghost", action="store_true", help="Enable localhost UDP Ghost Test Peer (host only)")
    p.add_argument("--ipc-dir", type=Path, default=None, help="Override IPC directory")
    return p.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    if args.discover:
        hosts = discover_lan_hosts()
        if not hosts:
            print("No LAN HogwartsP2PCoop rooms found.")
        else:
            for h in hosts:
                print(f"Found: {h['name']} @ {h['ip']}:{h['port']} ({h['players']}/{h['max']})")
        return 0

    ipc_dir = args.ipc_dir or default_ipc_dir()
    host_addr = None
    role = "host" if args.host else "join"
    if args.join:
        if ":" in args.join:
            ip, port_s = args.join.rsplit(":", 1)
            host_addr = (ip, int(port_s))
        else:
            host_addr = (args.join, args.port)

    daemon = P2PDaemon(
        role=role,
        port=args.port,
        player_name=args.name,
        ipc_dir=ipc_dir,
        host_addr=host_addr,
        enable_ghost=args.ghost,
    )

    def _sig(_signum: int, _frame: Any) -> None:
        daemon.running = False

    signal.signal(signal.SIGINT, _sig)
    signal.signal(signal.SIGTERM, _sig)
    daemon.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
