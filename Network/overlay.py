r"""
HogwartsP2PCoop - F8 In-Game Host, Join & Scan Sessions Overlay
===============================================================
Zero external dependencies (Python 3.10+ standard library: tkinter + ctypes + p2p_daemon).

Auto-launched in the background by UE4SS (Mod\HogwartsP2PCoop\Scripts\main.lua) when
Hogwarts Legacy starts. Press F8 in-game at any time to pop up or hide the overlay.
"""

from __future__ import annotations

import argparse
import ctypes
import ipaddress
import json
import math
import os
import socket
import subprocess
import sys
import threading
import time
import tkinter as tk
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from p2p_daemon import (  # noqa: E402
    DEFAULT_PORT,
    DISCOVERY_PORT,
    MAX_PLAYERS,
    P2PDaemon,
    atomic_write,
    default_ipc_dir,
    discover_lan_hosts,
    get_lan_ip,
    get_local_ipv4_addresses,
    read_kv_file,
)

VK_F8 = 0x77
SWP_NOMOVE = 0x0002
SWP_NOSIZE = 0x0001
SWP_SHOWWINDOW = 0x0040
SWP_NOACTIVATE = 0x0010
HWND_TOPMOST = -1
GWL_EXSTYLE = -20
WS_EX_LAYERED = 0x00080000
WS_EX_TRANSPARENT = 0x00000020
WS_EX_TOOLWINDOW = 0x00000080
WS_EX_NOACTIVATE = 0x08000000
ERROR_ALREADY_EXISTS = 183
MUTEX_NAME = "Global\\HogwartsP2PCoopOverlayMutex"
HUD_TRANSPARENT_KEY = "#010101"

COLORS = {
    "bg": "#11131a",
    "panel": "#181c26",
    "panel_alt": "#1f2433",
    "border": "#2d3448",
    "gold": "#d4af37",
    "gold_hover": "#e5c158",
    "text": "#ede8dc",
    "muted": "#9aa3b5",
    "green": "#3ecf8e",
    "green_bg": "#153229",
    "amber": "#f0b429",
    "amber_bg": "#332814",
    "red": "#e05263",
    "red_bg": "#33171d",
    "blue": "#4da3ff",
    "input_bg": "#0d0f15",
}


def get_tailscale_ip() -> Optional[str]:
    """Return a Tailscale IPv4 address (100.64.0.0/10) if present on this machine."""
    try:
        cgnat = ipaddress.ip_network("100.64.0.0/10")
        for ip_str in get_local_ipv4_addresses():
            try:
                if ipaddress.ip_address(ip_str) in cgnat:
                    return ip_str
            except ValueError:
                continue
    except Exception:
        pass
    return None


def parse_host_target(raw: str, default_port: int = DEFAULT_PORT) -> Tuple[str, int]:
    """Parse 'IP' or 'IP:PORT' into (ip, port). Raises ValueError if invalid."""
    text = raw.strip()
    if not text:
        raise ValueError("Please enter a Host IP address.")
    if ":" in text:
        host, port_s = text.rsplit(":", 1)
        host = host.strip()
        if not host:
            raise ValueError("Host IP cannot be empty.")
        try:
            port = int(port_s.strip())
        except ValueError as exc:
            raise ValueError("Port must be a number (e.g. 27777).") from exc
        if not (1 <= port <= 65535):
            raise ValueError("Port must be between 1 and 65535.")
        return host, port
    return text, default_port


def add_windows_firewall_rules(port: int = DEFAULT_PORT) -> Tuple[bool, str]:
    """Request UAC elevation to allow inbound UDP game & discovery ports in Windows Firewall."""
    if sys.platform != "win32":
        return False, "Windows Firewall rules only apply on Windows."
    cmd = (
        f'netsh advfirewall firewall delete rule name="HogwartsP2PCoop UDP {port}" >nul 2>&1 & '
        f'netsh advfirewall firewall add rule name="HogwartsP2PCoop UDP {port}" '
        f'dir=in action=allow protocol=UDP localport={port} profile=any & '
        f'netsh advfirewall firewall delete rule name="HogwartsP2PCoop Discovery {DISCOVERY_PORT}" >nul 2>&1 & '
        f'netsh advfirewall firewall add rule name="HogwartsP2PCoop Discovery {DISCOVERY_PORT}" '
        f'dir=in action=allow protocol=UDP localport={DISCOVERY_PORT} profile=any'
    )
    try:
        rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", "cmd.exe", f"/c {cmd}", None, 0)
        if rc > 32:
            return True, f"Requested firewall rules for UDP {port} & {DISCOVERY_PORT}."
        return False, "Firewall prompt was cancelled or blocked."
    except Exception as exc:
        return False, f"Firewall setup failed: {exc}"


def is_hogwarts_running() -> bool:
    """Return True if HogwartsLegacy.exe is currently running on Windows."""
    if sys.platform != "win32":
        return True
    try:
        res = subprocess.run(
            ["tasklist", "/FI", "IMAGENAME eq HogwartsLegacy.exe", "/NH"],
            capture_output=True,
            text=True,
            timeout=3,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        return "HogwartsLegacy.exe" in (res.stdout or "")
    except Exception:
        return True


def focus_hogwarts_window() -> None:
    """Best-effort return keyboard focus to Hogwarts Legacy after hiding the overlay."""
    if sys.platform != "win32":
        return
    try:
        user32 = ctypes.windll.user32
        hwnd = user32.FindWindowW(None, "Hogwarts Legacy  ") or user32.FindWindowW("UnrealWindow", None)
        if hwnd:
            user32.SetForegroundWindow(hwnd)
    except Exception:
        pass


class SessionManager:
    """Thread-safe controller that owns the P2PDaemon lifecycle for the overlay."""

    def __init__(self, ipc_dir: Optional[Path] = None) -> None:
        self.ipc_dir = ipc_dir or default_ipc_dir()
        self.ipc_dir.mkdir(parents=True, exist_ok=True)
        (self.ipc_dir / "peer_looks").mkdir(parents=True, exist_ok=True)

        self._lock = threading.Lock()
        self._daemon: Optional[P2PDaemon] = None
        self._thread: Optional[threading.Thread] = None
        self._error: str = ""
        self._host_target: str = ""
        self._overlay_cmd_seq: int = 0
        self.lan_ip: str = get_lan_ip()
        self.tailscale_ip: Optional[str] = get_tailscale_ip()

    def refresh_ips(self) -> None:
        self.lan_ip = get_lan_ip()
        self.tailscale_ip = get_tailscale_ip()

    def _write_offline_ipc(self) -> None:
        now_ts = int(time.time())
        atomic_write(
            self.ipc_dir / "peers.state",
            f"#daemon role=offline pid=-1 port={DEFAULT_PORT} ghost=0 ghost_mode=off combat=0 time={now_ts}\n",
        )
        status = {
            "version": "0.6",
            "role": "offline",
            "port": DEFAULT_PORT,
            "local_peer_id": None,
            "player_name": "",
            "players_online": 0,
            "max_players": MAX_PLAYERS,
            "peers": [],
            "timestamp": now_ts,
        }
        atomic_write(self.ipc_dir / "daemon_status.json", json.dumps(status, indent=2) + "\n")

    def stop(self) -> None:
        with self._lock:
            daemon = self._daemon
            thread = self._thread
            self._daemon = None
            self._thread = None
            self._host_target = ""
            self._error = ""
        if daemon is not None:
            daemon.running = False
        if thread is not None and thread.is_alive():
            thread.join(timeout=2.0)
        if daemon is not None:
            try:
                daemon.close()
            except Exception:
                pass
        self._write_offline_ipc()

    def _start_daemon(self, daemon: P2PDaemon, host_target: str = "") -> None:
        def _runner() -> None:
            try:
                daemon.run()
            except Exception as exc:
                with self._lock:
                    self._error = str(exc)

        thread = threading.Thread(target=_runner, name="HogwartsP2PDaemon", daemon=True)
        with self._lock:
            self._daemon = daemon
            self._thread = thread
            self._host_target = host_target
            self._error = ""
        thread.start()

    def start_host(self, player_name: str, port: int = DEFAULT_PORT, enable_ghost: bool = False) -> Tuple[bool, str]:
        self.stop()
        self.refresh_ips()
        clean_name = (player_name.strip() or "Player1")[:24]
        try:
            daemon = P2PDaemon(
                role="host",
                port=port,
                player_name=clean_name,
                ipc_dir=self.ipc_dir,
                host_addr=None,
                enable_ghost=enable_ghost,
            )
        except OSError as exc:
            msg = f"Could not bind UDP port {port}: {exc}"
            with self._lock:
                self._error = msg
            return False, msg

        self._start_daemon(daemon, host_target=f"{self.lan_ip}:{port}")
        return True, f"Hosting on {self.lan_ip}:{port}"

    def start_join(self, raw_host: str, player_name: str, default_port: int = DEFAULT_PORT) -> Tuple[bool, str]:
        try:
            ip, port = parse_host_target(raw_host, default_port)
        except ValueError as exc:
            with self._lock:
                self._error = str(exc)
            return False, str(exc)

        self.stop()
        clean_name = (player_name.strip() or "Player2")[:24]
        try:
            daemon = P2PDaemon(
                role="join",
                port=port,
                player_name=clean_name,
                ipc_dir=self.ipc_dir,
                host_addr=(ip, port),
                enable_ghost=False,
            )
        except OSError as exc:
            msg = f"Network error: {exc}"
            with self._lock:
                self._error = msg
            return False, msg

        self._start_daemon(daemon, host_target=f"{ip}:{port}")
        return True, f"Connecting to {ip}:{port}..."

    def send_overlay_action(self, action: str) -> None:
        self._overlay_cmd_seq += 1
        atomic_write(
            self.ipc_dir / "overlay_cmd.txt",
            f"seq={self._overlay_cmd_seq}\naction={action}\n",
        )

    def read_game_status(self) -> Dict[str, Any]:
        path = self.ipc_dir / "mod_status.json"
        if not path.exists():
            return {"detected": False, "in_world": False, "level": ""}
        try:
            data = json.loads(path.read_text(encoding="utf-8", errors="replace"))
        except Exception:
            return {"detected": False, "in_world": False, "level": ""}
        ts = int(data.get("timestamp", 0) or 0)
        fresh = (time.time() - ts) <= 12.0
        return {
            "detected": fresh,
            "in_world": bool(data.get("in_world", False)) and fresh,
            "level": str(data.get("level", "")),
        }

    def get_snapshot(self) -> Dict[str, Any]:
        with self._lock:
            daemon = self._daemon
            thread = self._thread
            error = self._error
            host_target = self._host_target

        if daemon is None or (thread is not None and not thread.is_alive() and not daemon.running):
            return {
                "active": False,
                "state": "error" if error else "offline",
                "role": "offline",
                "port": DEFAULT_PORT,
                "host_target": "",
                "local_peer_id": None,
                "player_name": "",
                "lan_ip": self.lan_ip,
                "tailscale_ip": self.tailscale_ip,
                "players_online": 0,
                "max_players": MAX_PLAYERS,
                "peers": [],
                "packets_tx": 0,
                "packets_rx": 0,
                "error": error,
            }

        peers_list = []
        for pid, p in sorted(list(daemon.peers.items())):
            s = p.state
            peers_list.append(
                {
                    "pid": pid,
                    "name": p.name,
                    "rtt_ms": round(p.rtt_ms, 0),
                    "in_world": bool(s.get("in_world", 0)),
                    "is_ghost": bool(p.is_ghost),
                    "x": float(s.get("x", 0.0)),
                    "y": float(s.get("y", 0.0)),
                    "z": float(s.get("z", 0.0)),
                    "yaw": float(s.get("yaw", 0.0)),
                    "hp": float(s.get("hp", 100.0)),
                    "alive": int(s.get("alive", 1)),
                    "lumos": int(s.get("lumos", 0)),
                    "cast_seq": int(p.last_cast_seq),
                    "cast_kind": str(p.last_cast_kind),
                    "cast_spell": str(p.last_cast_spell),
                    "cast_tx": float(p.last_cast_tx),
                    "cast_ty": float(p.last_cast_ty),
                    "cast_tz": float(p.last_cast_tz),
                }
            )

        if daemon.role == "host":
            state = "hosting"
        elif daemon.local_peer_id is not None:
            state = "connected"
        else:
            state = "connecting"

        return {
            "active": True,
            "state": state,
            "role": daemon.role,
            "port": daemon.port,
            "host_target": host_target,
            "local_peer_id": daemon.local_peer_id,
            "player_name": daemon.player_name,
            "lan_ip": self.lan_ip,
            "tailscale_ip": self.tailscale_ip,
            "players_online": (len(peers_list) + 1) if state in ("hosting", "connected") else 0,
            "max_players": MAX_PLAYERS,
            "peers": peers_list,
            "packets_tx": daemon.packets_tx,
            "packets_rx": daemon.packets_rx,
            "error": error,
        }


def project_world_to_screen(
    world_pos: Tuple[float, float, float],
    cam_pos: Tuple[float, float, float],
    cam_rot: Tuple[float, float, float],
    fov_deg: float,
    screen_w: int,
    screen_h: int,
) -> Optional[Tuple[float, float, float]]:
    """
    Project a UE4 world position (X forward, Y right, Z up) to 2D screen coordinates.
    Returns (sx, sy, dist_meters) or None if behind camera or off-screen.
    """
    dx = world_pos[0] - cam_pos[0]
    dy = world_pos[1] - cam_pos[1]
    dz = world_pos[2] - cam_pos[2]

    pitch = math.radians(cam_rot[0])
    yaw = math.radians(cam_rot[1])
    roll = math.radians(cam_rot[2])

    sp, cp = math.sin(pitch), math.cos(pitch)
    sy, cy = math.sin(yaw), math.cos(yaw)
    sr, cr = math.sin(roll), math.cos(roll)

    fx, fy, fz = cp * cy, cp * sy, sp
    rx, ry, rz = sr * sp * cy - cr * sy, sr * sp * sy + cr * cy, -sr * cp
    ux, uy, uz = -(cr * sp * cy + sr * sy), cy * sr - cr * sp * sy, cr * cp

    depth = dx * fx + dy * fy + dz * fz
    if depth <= 25.0 or depth > 12000.0:
        return None

    right = dx * rx + dy * ry + dz * rz
    up = dx * ux + dy * uy + dz * uz

    tan_half = math.tan(math.radians(max(40.0, min(140.0, fov_deg)) * 0.5))
    if tan_half <= 1e-4 or screen_w <= 0 or screen_h <= 0:
        return None

    ndc_x = right / (depth * tan_half)
    ndc_y = up / (depth * tan_half * (screen_h / screen_w))
    if abs(ndc_x) > 1.15 or abs(ndc_y) > 1.15:
        return None

    sx = (screen_w * 0.5) * (1.0 + ndc_x)
    sy = (screen_h * 0.5) * (1.0 - ndc_y)
    dist_m = math.sqrt(dx * dx + dy * dy + dz * dz) / 100.0
    return sx, sy, dist_m


def hud_spell_style(kind: str, spell: str) -> Tuple[str, str, str]:
    """Return (outer_hex, core_hex, display_label) for a spell."""
    low = (spell or "").lower()
    if "avada" in low:
        return "#14ff44", "#d6ffdf", "AVADA KEDAVRA"
    if "crucio" in low:
        return "#28f04c", "#dbffe0", "CRUCIO"
    if "imperio" in low:
        return "#28f04c", "#dbffe0", "IMPERIO"
    if "incendio" in low:
        return "#ff4814", "#fff0b8", "INCENDIO"
    if "confringo" in low:
        return "#ff5518", "#fff0b8", "CONFRINGO"
    if "bombarda" in low:
        return "#ff5c1a", "#fff2c2", "BOMBARDA"
    if "diffindo" in low:
        return "#ff2238", "#ffd6dc", "DIFFINDO"
    if "expelliarmus" in low:
        return "#ff2430", "#ffd9dc", "EXPELLIARMUS"
    if "glacius" in low:
        return "#32e2ff", "#e8fbff", "GLACIUS"
    if "arresto" in low:
        return "#40d8ff", "#e8fbff", "ARRESTO MOMENTUM"
    if "levioso" in low:
        return "#ffd926", "#fffbe0", "LEVIOSO"
    if "transform" in low:
        return "#ffd426", "#fffbe0", "TRANSFORMATION"
    if "accio" in low:
        return "#bf42ff", "#f3dbff", "ACCIO"
    if "depulso" in low:
        return "#b83dff", "#f3dbff", "DEPULSO"
    if "descendo" in low:
        return "#b83dff", "#f3dbff", "DESCENDO"
    if "flipendo" in low:
        return "#c64dff", "#f5e0ff", "FLIPENDO"
    if kind == "protego" or "protego" in low:
        return "#33a8ff", "#dff2ff", "PROTEGO"
    if kind == "utility" or "revelio" in low:
        label = spell.upper().replace("_", " ") if spell else "REVELIO"
        return "#7ad8ff", "#ebfaff", label
    if "heavy" in low or kind == "heavy":
        return "#ff4c1a", "#ffe9c2", (spell.upper().replace("_", " ") if spell else "HEAVY CAST")
    return "#ff9430", "#fff4d1", ""


class NameplateHUD:
    """
    100% crash-proof, click-through transparent Win32 overlay that draws:
      - Overhead Player Name + Health Bar + Distance
      - 3D-projected glowing spell bolts, comet trails, Protego shields, Lumos orbs,
        Revelio rings, and spell callouts (visible even in bright daylight!)
    Runs in Python outside Hogwarts Legacy (zero FText / UE4SS crash risk!).
    """

    def __init__(self, root: tk.Tk, manager: SessionManager) -> None:
        self.root = root
        self.manager = manager
        self.max_hp_by_pid: Dict[int, float] = {}
        self.last_cast_seq_by_pid: Dict[int, int] = {}
        self.hud_bolts: List[Dict[str, Any]] = []
        self.hud_rings: List[Dict[str, Any]] = []
        self.hud_callouts: Dict[int, Tuple[str, str, float]] = {}
        self.visible = False
        self.sw = root.winfo_screenwidth()
        self.sh = root.winfo_screenheight()

        self.win = tk.Toplevel(root)
        self.win.overrideredirect(True)
        self.win.attributes("-topmost", True)
        self.win.configure(bg=HUD_TRANSPARENT_KEY)
        if sys.platform == "win32":
            try:
                self.win.attributes("-transparentcolor", HUD_TRANSPARENT_KEY)
            except Exception:
                pass
        self.win.geometry(f"{self.sw}x{self.sh}+0+0")

        self.canvas = tk.Canvas(
            self.win,
            width=self.sw,
            height=self.sh,
            bg=HUD_TRANSPARENT_KEY,
            highlightthickness=0,
            bd=0,
        )
        self.canvas.pack(fill="both", expand=True)
        self.win.update_idletasks()
        self._apply_click_through()
        self.win.withdraw()

    def _apply_click_through(self) -> None:
        if sys.platform != "win32":
            return
        try:
            user32 = ctypes.windll.user32
            hwnd = self.win.winfo_id()
            parent = user32.GetParent(hwnd) or hwnd
            style = user32.GetWindowLongW(parent, GWL_EXSTYLE)
            style |= WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE
            user32.SetWindowLongW(parent, GWL_EXSTYLE, style)
        except Exception:
            pass

    def _read_local_camera(self) -> Optional[Tuple[Tuple[float, float, float], Tuple[float, float, float], float]]:
        kv = read_kv_file(self.manager.ipc_dir / "local.state")
        if not kv or kv.get("in_world") != "1" or kv.get("cam_ok") != "1":
            return None
        try:
            pos = (float(kv["cam_x"]), float(kv["cam_y"]), float(kv["cam_z"]))
            rot = (float(kv["cam_pitch"]), float(kv["cam_yaw"]), float(kv["cam_roll"]))
            fov = float(kv.get("cam_fov", "90.0") or "90.0")
            return pos, rot, fov
        except (KeyError, ValueError):
            return None

    def _spawn_hud_cast(self, p: Dict[str, Any], now: float) -> None:
        kind = str(p.get("cast_kind", "light"))
        spell = str(p.get("cast_spell", ""))
        if kind == "lumos":
            return
        outer_col, core_col, label = hud_spell_style(kind, spell)
        pid = int(p["pid"])
        if label:
            self.hud_callouts[pid] = (label, outer_col, now + 1.4)

        px, py, pz = float(p["x"]), float(p["y"]), float(p["z"])
        fwd = math.radians(float(p.get("yaw", 0.0)) + 90.0)
        ox = px + math.cos(fwd) * 55.0
        oy = py + math.sin(fwd) * 55.0
        oz = pz + 130.0

        if kind in ("protego", "utility") or "incendio" in spell.lower():
            self.hud_rings.append(
                {
                    "x": px,
                    "y": py,
                    "z": pz + 115.0,
                    "col": outer_col,
                    "core": core_col,
                    "t0": now,
                    "dur": 0.75 if kind == "protego" else 0.55,
                    "max_r": 90 if kind == "protego" else 115,
                }
            )
            return

        tx, ty, tz = float(p.get("cast_tx", 0.0)), float(p.get("cast_ty", 0.0)), float(p.get("cast_tz", 0.0))
        if abs(tx) + abs(ty) > 10.0:
            dx, dy, dz = tx - ox, ty - oy, tz - oz
        else:
            dx, dy, dz = math.cos(fwd) * 1400.0, math.sin(fwd) * 1400.0, 0.0
        dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        if dist < 1.0:
            dx, dy, dz, dist = math.cos(fwd), math.sin(fwd), 0.0, 1.0
        speed = 2800.0 if kind == "light" else 2450.0
        self.hud_bolts.append(
            {
                "x": ox,
                "y": oy,
                "z": oz,
                "px": ox,
                "py": oy,
                "pz": oz,
                "vx": (dx / dist) * speed,
                "vy": (dy / dist) * speed,
                "vz": (dz / dist) * speed,
                "col": outer_col,
                "core": core_col,
                "size": 10 if kind == "heavy" else 7,
                "t0": now,
                "dur": 0.65,
            }
        )
        if len(self.hud_bolts) > 16:
            self.hud_bolts = self.hud_bolts[-16:]

    def update(self) -> None:
        snap = self.manager.get_snapshot()
        peers = [p for p in snap.get("peers", []) if p.get("in_world")]
        cam = self._read_local_camera() if (snap.get("active") and peers) else None

        if not cam:
            if self.visible:
                self.canvas.delete("all")
                self.win.withdraw()
                self.visible = False
            self.hud_bolts.clear()
            self.hud_rings.clear()
            return

        now = time.monotonic()
        cam_pos, cam_rot, fov = cam
        if not self.visible:
            self.win.deiconify()
            self._apply_click_through()
            if sys.platform == "win32":
                try:
                    user32 = ctypes.windll.user32
                    hwnd = self.win.winfo_id()
                    parent = user32.GetParent(hwnd) or hwnd
                    user32.SetWindowPos(parent, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
                except Exception:
                    pass
            self.visible = True

        self.canvas.delete("all")

        # 1. Detect new casts & draw nameplates + Lumos orbs
        for p in peers:
            pid = int(p["pid"])
            cseq = int(p.get("cast_seq", 0))
            if cseq > 0 and cseq != self.last_cast_seq_by_pid.get(pid, 0):
                self.last_cast_seq_by_pid[pid] = cseq
                self._spawn_hud_cast(p, now)

            hp = max(0.0, float(p.get("hp", 100.0)))
            prev_max = self.max_hp_by_pid.get(pid, 100.0)
            max_hp = max(prev_max, hp, 100.0)
            self.max_hp_by_pid[pid] = max_hp

            # Lumos wand-tip glow orb
            if int(p.get("lumos", 0)) == 1:
                fwd = math.radians(float(p.get("yaw", 0.0)) + 90.0)
                lproj = project_world_to_screen(
                    (float(p["x"]) + math.cos(fwd) * 55.0, float(p["y"]) + math.sin(fwd) * 55.0, float(p["z"]) + 135.0),
                    cam_pos,
                    cam_rot,
                    fov,
                    self.sw,
                    self.sh,
                )
                if lproj is not None:
                    lx, ly, _ = lproj
                    self.canvas.create_oval(lx - 13, ly - 13, lx + 13, ly + 13, fill="#bfe8ff", outline="#ffffff", width=1)
                    self.canvas.create_oval(lx - 6, ly - 6, lx + 6, ly + 6, fill="#ffffff", outline="")

            proj = project_world_to_screen(
                (float(p["x"]), float(p["y"]), float(p["z"]) + 215.0),
                cam_pos,
                cam_rot,
                fov,
                self.sw,
                self.sh,
            )
            if proj is None:
                continue
            sx, sy, dist_m = proj
            name = str(p.get("name", f"Wizard{pid}"))
            ratio = max(0.0, min(1.0, hp / max_hp))
            bar_col = COLORS["green"] if ratio > 0.6 else (COLORS["amber"] if ratio > 0.3 else COLORS["red"])

            # Brief spell callout above name
            callout = self.hud_callouts.get(pid)
            if callout and now < callout[2]:
                clabel, ccol, _ = callout
                self.canvas.create_text(sx + 1, sy - 33, text=clabel, fill="#000000", font=("Segoe UI", 9, "bold"))
                self.canvas.create_text(sx, sy - 34, text=clabel, fill=ccol, font=("Segoe UI", 9, "bold"))

            label_text = f"{name}  ({int(dist_m)}m)"
            self.canvas.create_text(sx + 1, sy - 15, text=label_text, fill="#000000", font=("Segoe UI", 11, "bold"))
            self.canvas.create_text(sx, sy - 16, text=label_text, fill=COLORS["gold"], font=("Segoe UI", 11, "bold"))

            bar_w = 116
            bar_h = 10
            x0 = sx - bar_w / 2
            y0 = sy - 2
            self.canvas.create_rectangle(x0 - 1, y0 - 1, x0 + bar_w + 1, y0 + bar_h + 1, fill="#000000", outline="#2d3448")
            self.canvas.create_rectangle(x0, y0, x0 + bar_w, y0 + bar_h, fill="#1c202c", outline="")
            if ratio > 0:
                self.canvas.create_rectangle(x0, y0, x0 + bar_w * ratio, y0 + bar_h, fill=bar_col, outline="")
            hp_str = f"{int(round(hp))} / {int(round(max_hp))} HP"
            self.canvas.create_text(sx + 1, y0 + bar_h + 9, text=hp_str, fill="#000000", font=("Segoe UI", 8, "bold"))
            self.canvas.create_text(sx, y0 + bar_h + 8, text=hp_str, fill=COLORS["text"], font=("Segoe UI", 8, "bold"))

        # 2. Step & render 3D-projected glowing spell bolts + comet trails
        dt = 0.033
        alive_bolts: List[Dict[str, Any]] = []
        for b in self.hud_bolts:
            age = now - b["t0"]
            if age >= b["dur"]:
                continue
            b["px"], b["py"], b["pz"] = b["x"], b["y"], b["z"]
            b["x"] += b["vx"] * dt
            b["y"] += b["vy"] * dt
            b["z"] += b["vz"] * dt
            alive_bolts.append(b)
            head_p = project_world_to_screen((b["x"], b["y"], b["z"]), cam_pos, cam_rot, fov, self.sw, self.sh)
            if head_p is None:
                continue
            hx, hy, dist_m = head_p
            scale = max(0.45, min(1.8, 8.0 / max(dist_m, 1.5)))
            r_out = b["size"] * scale
            r_in = r_out * 0.52
            tail_p = project_world_to_screen((b["px"], b["py"], b["pz"]), cam_pos, cam_rot, fov, self.sw, self.sh)
            if tail_p is not None:
                tx2, ty2, _ = tail_p
                self.canvas.create_line(tx2, ty2, hx, hy, fill=b["col"], width=max(3, int(r_out * 1.1)), capstyle="round")
                self.canvas.create_line(tx2, ty2, hx, hy, fill=b["core"], width=max(2, int(r_in * 0.9)), capstyle="round")
            self.canvas.create_oval(hx - r_out, hy - r_out, hx + r_out, hy + r_out, fill=b["col"], outline="")
            self.canvas.create_oval(hx - r_in, hy - r_in, hx + r_in, hy + r_in, fill=b["core"], outline="")
        self.hud_bolts = alive_bolts

        # 3. Step & render Protego shields / Incendio bursts / Revelio rings
        alive_rings: List[Dict[str, Any]] = []
        for r in self.hud_rings:
            age = now - r["t0"]
            if age >= r["dur"]:
                continue
            alive_rings.append(r)
            rp = project_world_to_screen((r["x"], r["y"], r["z"]), cam_pos, cam_rot, fov, self.sw, self.sh)
            if rp is None:
                continue
            rx, ry, dist_m = rp
            frac = age / r["dur"]
            scale = max(0.4, min(1.8, 7.0 / max(dist_m, 1.5)))
            rad = (18.0 + r["max_r"] * frac) * scale
            self.canvas.create_oval(rx - rad, ry - rad, rx + rad, ry + rad, outline=r["col"], width=4)
            self.canvas.create_oval(rx - rad * 0.72, ry - rad * 0.72, rx + rad * 0.72, ry + rad * 0.72, outline=r["core"], width=2)
        self.hud_rings = alive_rings

    def destroy(self) -> None:
        try:
            self.win.destroy()
        except Exception:
            pass


class GlobalF8Watcher:
    """Rising-edge global F8 hotkey detector using Win32 GetAsyncKeyState."""

    def __init__(self) -> None:
        self._was_down = False
        self._user32 = ctypes.windll.user32 if sys.platform == "win32" else None

    def poll_pressed(self) -> bool:
        if self._user32 is None:
            return False
        try:
            down = bool(self._user32.GetAsyncKeyState(VK_F8) & 0x8000)
        except Exception:
            return False
        triggered = down and not self._was_down
        self._was_down = down
        return triggered


class OverlayApp:
    """Frameless, always-on-top F8 Host / Join / Scan Sessions overlay for Hogwarts Legacy."""

    WIDTH = 440
    HEIGHT = 560

    def __init__(
        self,
        start_hidden: bool = False,
        watch_game: bool = False,
        ipc_dir: Optional[Path] = None,
    ) -> None:
        self.manager = SessionManager(ipc_dir=ipc_dir)
        self.config_path = self.manager.ipc_dir / "overlay_config.json"
        self.toggle_path = self.manager.ipc_dir / "overlay_toggle.txt"
        self.heartbeat_path = self.manager.ipc_dir / "overlay_heartbeat.txt"
        self.config = self._load_config()
        self.f8_watcher = GlobalF8Watcher()
        self.watch_game = watch_game
        self._saw_game_running = False
        self._last_toggle_ts = 0.0
        self._last_toggle_seq = self._read_toggle_seq()
        self._last_heartbeat = 0.0
        self._last_game_check = 0.0

        self.root = tk.Tk()
        self.root.title("HogwartsP2PCoop Overlay (F8)")
        self.root.overrideredirect(True)
        self.root.attributes("-topmost", True)
        self.root.attributes("-alpha", 0.95)
        self.root.configure(bg=COLORS["border"])

        self.visible = not start_hidden
        self.active_tab = "host"
        self.scanning = False
        self.discovered_hosts: List[Dict[str, Any]] = []
        self._drag_x = 0
        self._drag_y = 0
        self._toast_after_id: Optional[str] = None

        self.var_name = tk.StringVar(value=str(self.config.get("player_name", "Player1")))
        self.var_port = tk.StringVar(value=str(self.config.get("port", DEFAULT_PORT)))
        self.var_host_ip = tk.StringVar(value=str(self.config.get("last_host_ip", "")))
        self.var_ghost = tk.BooleanVar(value=False)

        self._position_window()
        self._build_ui()
        self._bind_events()
        self.hud = NameplateHUD(self.root, self.manager)

        if start_hidden:
            self.root.withdraw()
        else:
            self._enforce_topmost()

        self._write_heartbeat()
        self._poll_hotkey()
        self._refresh_ui()
        self._tick_hud()

    def _load_config(self) -> Dict[str, Any]:
        if not self.config_path.exists():
            return {}
        try:
            return json.loads(self.config_path.read_text(encoding="utf-8", errors="replace"))
        except Exception:
            return {}

    def _save_config(self) -> None:
        data = {
            "player_name": self.var_name.get().strip()[:24] or "Player1",
            "port": self._parsed_port(),
            "last_host_ip": self.var_host_ip.get().strip(),
            "window_x": self.root.winfo_x(),
            "window_y": self.root.winfo_y(),
        }
        try:
            atomic_write(self.config_path, json.dumps(data, indent=2) + "\n")
        except Exception:
            pass

    def _read_toggle_seq(self) -> int:
        if not self.toggle_path.exists():
            return 0
        try:
            text = self.toggle_path.read_text(encoding="utf-8", errors="replace")
            for line in text.splitlines():
                if line.startswith("seq="):
                    return int(line.split("=", 1)[1].strip())
        except Exception:
            pass
        return 0

    def _read_toggle_request(self) -> Tuple[int, str]:
        if not self.toggle_path.exists():
            return 0, ""
        try:
            text = self.toggle_path.read_text(encoding="utf-8", errors="replace")
            seq = 0
            action = "toggle"
            for line in text.splitlines():
                if line.startswith("seq="):
                    seq = int(line.split("=", 1)[1].strip())
                elif line.startswith("action="):
                    action = line.split("=", 1)[1].strip()
            return seq, action
        except Exception:
            return 0, ""

    def _write_heartbeat(self) -> None:
        try:
            atomic_write(self.heartbeat_path, f"ts={int(time.time())}\npid={os.getpid()}\n")
        except Exception:
            pass

    def _parsed_port(self) -> int:
        try:
            p = int(self.var_port.get().strip())
            if 1 <= p <= 65535:
                return p
        except ValueError:
            pass
        return DEFAULT_PORT

    def _position_window(self) -> None:
        sw = self.root.winfo_screenwidth()
        sh = self.root.winfo_screenheight()
        x = self.config.get("window_x")
        y = self.config.get("window_y")
        if not isinstance(x, int) or not isinstance(y, int) or x < -50 or y < -50 or x > sw - 80 or y > sh - 80:
            x = max(20, (sw - self.WIDTH) // 2)
            y = max(20, (sh - self.HEIGHT) // 2)
        self.root.geometry(f"{self.WIDTH}x{self.HEIGHT}+{x}+{y}")

    def _enforce_topmost(self) -> None:
        self.root.attributes("-topmost", True)
        self.root.lift()
        if sys.platform == "win32":
            try:
                user32 = ctypes.windll.user32
                hwnd = self.root.winfo_id()
                parent = user32.GetParent(hwnd) or hwnd
                user32.SetWindowPos(parent, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW)
                user32.SetForegroundWindow(parent)
            except Exception:
                pass

    def _build_ui(self) -> None:
        outer = tk.Frame(self.root, bg=COLORS["bg"], padx=14, pady=12)
        outer.pack(fill="both", expand=True, padx=1, pady=1)

        # --- Title Bar (Draggable) ---
        header = tk.Frame(outer, bg=COLORS["bg"], cursor="fleur")
        header.pack(fill="x", pady=(0, 8))
        header.bind("<ButtonPress-1>", self._start_drag)
        header.bind("<B1-Motion>", self._on_drag)

        title_lbl = tk.Label(
            header,
            text="HOGWARTS P2P CO-OP",
            fg=COLORS["gold"],
            bg=COLORS["bg"],
            font=("Segoe UI", 12, "bold"),
            cursor="fleur",
        )
        title_lbl.pack(side="left")
        title_lbl.bind("<ButtonPress-1>", self._start_drag)
        title_lbl.bind("<B1-Motion>", self._on_drag)

        tk.Label(
            header,
            text=" F8 ",
            fg=COLORS["bg"],
            bg=COLORS["gold"],
            font=("Segoe UI", 8, "bold"),
        ).pack(side="left", padx=(8, 0))

        tk.Button(
            header,
            text="✕",
            command=self.quit_app,
            bg=COLORS["bg"],
            fg=COLORS["muted"],
            activebackground=COLORS["red_bg"],
            activeforeground=COLORS["red"],
            bd=0,
            font=("Segoe UI", 10, "bold"),
            cursor="hand2",
            padx=6,
        ).pack(side="right")

        tk.Button(
            header,
            text="Hide",
            command=self.hide_overlay,
            bg=COLORS["panel_alt"],
            fg=COLORS["text"],
            activebackground=COLORS["border"],
            activeforeground=COLORS["text"],
            bd=0,
            font=("Segoe UI", 8, "bold"),
            cursor="hand2",
            padx=8,
            pady=2,
        ).pack(side="right", padx=(0, 6))

        # --- Status Strip ---
        status_bar = tk.Frame(
            outer,
            bg=COLORS["panel"],
            padx=10,
            pady=7,
            highlightbackground=COLORS["border"],
            highlightthickness=1,
        )
        status_bar.pack(fill="x", pady=(0, 10))

        self.lbl_net_status = tk.Label(
            status_bar,
            text="● OFFLINE",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Segoe UI", 9, "bold"),
            anchor="w",
        )
        self.lbl_net_status.pack(side="left")

        self.lbl_game_status = tk.Label(
            status_bar,
            text="Game: Waiting",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Segoe UI", 8),
            anchor="e",
        )
        self.lbl_game_status.pack(side="right")

        # --- Wizard Profile Row (Grid layout so UDP PORT never clips!) ---
        profile_row = tk.Frame(outer, bg=COLORS["bg"])
        profile_row.pack(fill="x", pady=(0, 10))
        profile_row.columnconfigure(0, weight=1)
        profile_row.columnconfigure(1, weight=0, minsize=92)

        tk.Label(
            profile_row,
            text="WIZARD NAME",
            fg=COLORS["muted"],
            bg=COLORS["bg"],
            font=("Segoe UI", 7, "bold"),
            anchor="w",
        ).grid(row=0, column=0, sticky="w", padx=(0, 8))

        tk.Label(
            profile_row,
            text="UDP PORT",
            fg=COLORS["muted"],
            bg=COLORS["bg"],
            font=("Segoe UI", 7, "bold"),
            anchor="w",
        ).grid(row=0, column=1, sticky="w")

        self.entry_name = tk.Entry(
            profile_row,
            textvariable=self.var_name,
            bg=COLORS["input_bg"],
            fg=COLORS["text"],
            insertbackground=COLORS["gold"],
            relief="flat",
            highlightbackground=COLORS["border"],
            highlightcolor=COLORS["gold"],
            highlightthickness=1,
            font=("Segoe UI", 10),
        )
        self.entry_name.grid(row=1, column=0, sticky="ew", ipady=4, pady=(2, 0), padx=(0, 8))

        self.entry_port = tk.Entry(
            profile_row,
            textvariable=self.var_port,
            width=9,
            bg=COLORS["input_bg"],
            fg=COLORS["text"],
            insertbackground=COLORS["gold"],
            relief="flat",
            highlightbackground=COLORS["border"],
            highlightcolor=COLORS["gold"],
            highlightthickness=1,
            font=("Consolas", 10),
            justify="center",
        )
        self.entry_port.grid(row=1, column=1, sticky="ew", ipady=4, pady=(2, 0))

        # --- 3-Tab Mode Switcher: HOST | JOIN | SCAN SESSIONS ---
        tab_bar = tk.Frame(outer, bg=COLORS["panel"], padx=3, pady=3)
        tab_bar.pack(fill="x", pady=(0, 10))
        tab_bar.columnconfigure(0, weight=1)
        tab_bar.columnconfigure(1, weight=1)
        tab_bar.columnconfigure(2, weight=1)

        self.btn_tab_host = tk.Button(
            tab_bar,
            text="HOST",
            command=lambda: self._switch_tab("host"),
            bd=0,
            font=("Segoe UI", 9, "bold"),
            cursor="hand2",
            pady=6,
        )
        self.btn_tab_host.grid(row=0, column=0, sticky="ew", padx=(0, 2))

        self.btn_tab_join = tk.Button(
            tab_bar,
            text="JOIN",
            command=lambda: self._switch_tab("join"),
            bd=0,
            font=("Segoe UI", 9, "bold"),
            cursor="hand2",
            pady=6,
        )
        self.btn_tab_join.grid(row=0, column=1, sticky="ew", padx=2)

        self.btn_tab_scan = tk.Button(
            tab_bar,
            text="SCAN SESSIONS",
            command=lambda: self._switch_tab("scan"),
            bd=0,
            font=("Segoe UI", 9, "bold"),
            cursor="hand2",
            pady=6,
        )
        self.btn_tab_scan.grid(row=0, column=2, sticky="ew", padx=(2, 0))

        # --- Tab Container ---
        self.tab_container = tk.Frame(
            outer,
            bg=COLORS["panel"],
            padx=12,
            pady=10,
            highlightbackground=COLORS["border"],
            highlightthickness=1,
        )
        self.tab_container.pack(fill="x", pady=(0, 10))

        # 1) HOST Panel
        self.frame_host = tk.Frame(self.tab_container, bg=COLORS["panel"])

        tk.Label(
            self.frame_host,
            text="Share one of these addresses with up to 3 friends:",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Segoe UI", 8),
        ).pack(anchor="w", pady=(0, 6))

        lan_row = tk.Frame(self.frame_host, bg=COLORS["panel_alt"], padx=8, pady=5)
        lan_row.pack(fill="x", pady=(0, 5))
        self.lbl_lan_ip = tk.Label(
            lan_row,
            text=f"LAN: {self.manager.lan_ip}:{DEFAULT_PORT}",
            fg=COLORS["text"],
            bg=COLORS["panel_alt"],
            font=("Consolas", 9, "bold"),
        )
        self.lbl_lan_ip.pack(side="left")
        tk.Button(
            lan_row,
            text="Copy",
            command=self._copy_lan_ip,
            bg=COLORS["border"],
            fg=COLORS["text"],
            activebackground=COLORS["gold"],
            activeforeground=COLORS["bg"],
            bd=0,
            font=("Segoe UI", 8, "bold"),
            cursor="hand2",
            padx=8,
            pady=1,
        ).pack(side="right")

        self.ts_row = tk.Frame(self.frame_host, bg=COLORS["panel_alt"], padx=8, pady=5)
        self.lbl_ts_ip = tk.Label(
            self.ts_row,
            text="",
            fg=COLORS["blue"],
            bg=COLORS["panel_alt"],
            font=("Consolas", 9, "bold"),
        )
        self.lbl_ts_ip.pack(side="left")
        tk.Button(
            self.ts_row,
            text="Copy",
            command=self._copy_ts_ip,
            bg=COLORS["border"],
            fg=COLORS["text"],
            activebackground=COLORS["gold"],
            activeforeground=COLORS["bg"],
            bd=0,
            font=("Segoe UI", 8, "bold"),
            cursor="hand2",
            padx=8,
            pady=1,
        ).pack(side="right")
        if self.manager.tailscale_ip:
            self.lbl_ts_ip.config(text=f"Tailscale: {self.manager.tailscale_ip}:{DEFAULT_PORT}")
            self.ts_row.pack(fill="x", pady=(0, 5))

        tk.Checkbutton(
            self.frame_host,
            text="Enable Solo Ghost Test Peer (1-PC testing only)",
            variable=self.var_ghost,
            bg=COLORS["panel"],
            fg=COLORS["muted"],
            activebackground=COLORS["panel"],
            activeforeground=COLORS["text"],
            selectcolor=COLORS["input_bg"],
            font=("Segoe UI", 8),
        ).pack(anchor="w", pady=(2, 8))

        self.btn_host_action = tk.Button(
            self.frame_host,
            text="Start Hosting (1–4 Players)",
            command=self._on_host_click,
            bg=COLORS["gold"],
            fg=COLORS["bg"],
            activebackground=COLORS["gold_hover"],
            activeforeground=COLORS["bg"],
            bd=0,
            font=("Segoe UI", 10, "bold"),
            cursor="hand2",
            pady=8,
        )
        self.btn_host_action.pack(fill="x")

        # 2) JOIN Panel
        self.frame_join = tk.Frame(self.tab_container, bg=COLORS["panel"])

        tk.Label(
            self.frame_join,
            text="HOST IP (LAN / TAILSCALE / ZEROTIER)",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Segoe UI", 7, "bold"),
        ).pack(anchor="w")

        self.entry_host_ip = tk.Entry(
            self.frame_join,
            textvariable=self.var_host_ip,
            bg=COLORS["input_bg"],
            fg=COLORS["text"],
            insertbackground=COLORS["gold"],
            relief="flat",
            highlightbackground=COLORS["border"],
            highlightcolor=COLORS["gold"],
            highlightthickness=1,
            font=("Consolas", 10),
        )
        self.entry_host_ip.pack(fill="x", ipady=5, pady=(3, 8))

        self.lbl_join_diag = tk.Label(
            self.frame_join,
            text="Tip: Use the SCAN SESSIONS tab to find hosts on your LAN automatically.",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Segoe UI", 8),
            wraplength=390,
            justify="left",
        )
        self.lbl_join_diag.pack(anchor="w", pady=(0, 8))

        self.btn_join_action = tk.Button(
            self.frame_join,
            text="Join Room",
            command=self._on_join_click,
            bg=COLORS["gold"],
            fg=COLORS["bg"],
            activebackground=COLORS["gold_hover"],
            activeforeground=COLORS["bg"],
            bd=0,
            font=("Segoe UI", 10, "bold"),
            cursor="hand2",
            pady=8,
        )
        self.btn_join_action.pack(fill="x")

        # 3) SCAN SESSIONS Panel (Dedicated tab!)
        self.frame_scan = tk.Frame(self.tab_container, bg=COLORS["panel"])

        scan_hdr = tk.Frame(self.frame_scan, bg=COLORS["panel"])
        scan_hdr.pack(fill="x", pady=(0, 8))

        self.lbl_scan_status = tk.Label(
            scan_hdr,
            text="Scans LAN broadcast + local subnet for open rooms.",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Segoe UI", 8),
            anchor="w",
        )
        self.lbl_scan_status.pack(side="left", fill="x", expand=True)

        self.btn_scan = tk.Button(
            scan_hdr,
            text="Scan Now",
            command=self._on_scan_sessions,
            bg=COLORS["gold"],
            fg=COLORS["bg"],
            activebackground=COLORS["gold_hover"],
            activeforeground=COLORS["bg"],
            bd=0,
            font=("Segoe UI", 8, "bold"),
            cursor="hand2",
            padx=12,
            pady=4,
        )
        self.btn_scan.pack(side="right")

        self.frame_scan_results = tk.Frame(self.frame_scan, bg=COLORS["panel"])
        self.frame_scan_results.pack(fill="x")
        self._render_scan_results(scanning=False)

        # --- Party / Peers Panel ---
        party_box = tk.Frame(
            outer,
            bg=COLORS["panel"],
            padx=10,
            pady=8,
            highlightbackground=COLORS["border"],
            highlightthickness=1,
        )
        party_box.pack(fill="both", expand=True, pady=(0, 8))

        party_hdr = tk.Frame(party_box, bg=COLORS["panel"])
        party_hdr.pack(fill="x", pady=(0, 4))
        self.lbl_party_title = tk.Label(
            party_hdr,
            text="PARTY (0/4)",
            fg=COLORS["gold"],
            bg=COLORS["panel"],
            font=("Segoe UI", 8, "bold"),
        )
        self.lbl_party_title.pack(side="left")

        self.lbl_packets = tk.Label(
            party_hdr,
            text="",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Consolas", 8),
        )
        self.lbl_packets.pack(side="right")

        self.party_list_frame = tk.Frame(party_box, bg=COLORS["panel"])
        self.party_list_frame.pack(fill="both", expand=True)

        # --- Quick Action Buttons ---
        action_row = tk.Frame(outer, bg=COLORS["bg"])
        action_row.pack(fill="x", pady=(0, 6))

        tk.Button(
            action_row,
            text="Teleport to Peer (F5)",
            command=self._on_teleport,
            bg=COLORS["panel_alt"],
            fg=COLORS["text"],
            activebackground=COLORS["border"],
            activeforeground=COLORS["text"],
            bd=0,
            font=("Segoe UI", 8, "bold"),
            cursor="hand2",
            pady=6,
        ).pack(side="left", fill="x", expand=True, padx=(0, 4))

        tk.Button(
            action_row,
            text="Allow Firewall (UDP)",
            command=self._on_fix_firewall,
            bg=COLORS["panel_alt"],
            fg=COLORS["amber"],
            activebackground=COLORS["border"],
            activeforeground=COLORS["amber"],
            bd=0,
            font=("Segoe UI", 8, "bold"),
            cursor="hand2",
            pady=6,
        ).pack(side="right", fill="x", expand=True, padx=(4, 0))

        # --- Toast / Feedback & Footer ---
        self.lbl_toast = tk.Label(
            outer,
            text="",
            fg=COLORS["gold"],
            bg=COLORS["bg"],
            font=("Segoe UI", 8),
            anchor="w",
        )
        self.lbl_toast.pack(fill="x")

        tk.Label(
            outer,
            text="F8: Toggle Overlay  •  F5: Teleport to Peer  •  F11: Revive Party",
            fg=COLORS["muted"],
            bg=COLORS["bg"],
            font=("Segoe UI", 7),
        ).pack(anchor="center", pady=(2, 0))

        self._switch_tab("host")

    def _bind_events(self) -> None:
        self.root.bind("<Escape>", lambda _e: self.hide_overlay())
        self.entry_host_ip.bind("<Return>", lambda _e: self._on_join_click())

    def _start_drag(self, event: tk.Event) -> None:
        self._drag_x = event.x
        self._drag_y = event.y

    def _on_drag(self, event: tk.Event) -> None:
        x = self.root.winfo_x() + (event.x - self._drag_x)
        y = self.root.winfo_y() + (event.y - self._drag_y)
        self.root.geometry(f"+{x}+{y}")

    def _switch_tab(self, tab: str) -> None:
        self.active_tab = tab
        for frame in (self.frame_host, self.frame_join, self.frame_scan):
            frame.pack_forget()
        for btn in (self.btn_tab_host, self.btn_tab_join, self.btn_tab_scan):
            btn.config(bg=COLORS["panel"], fg=COLORS["muted"])

        if tab == "host":
            self.frame_host.pack(fill="x")
            self.btn_tab_host.config(bg=COLORS["gold"], fg=COLORS["bg"])
        elif tab == "join":
            self.frame_join.pack(fill="x")
            self.btn_tab_join.config(bg=COLORS["gold"], fg=COLORS["bg"])
        else:
            self.frame_scan.pack(fill="x")
            self.btn_tab_scan.config(bg=COLORS["gold"], fg=COLORS["bg"])
            if not self.scanning:
                self._on_scan_sessions()

    def _show_toast(self, message: str, color: str = COLORS["gold"], duration_ms: int = 4000) -> None:
        self.lbl_toast.config(text=message, fg=color)
        if self._toast_after_id:
            try:
                self.root.after_cancel(self._toast_after_id)
            except Exception:
                pass
        self._toast_after_id = self.root.after(duration_ms, lambda: self.lbl_toast.config(text=""))

    def _copy_text(self, text: str, label: str) -> None:
        try:
            self.root.clipboard_clear()
            self.root.clipboard_append(text)
            self.root.update_idletasks()
            self._show_toast(f"Copied {label}: {text}", COLORS["green"])
        except Exception:
            self._show_toast(f"Could not copy {label}", COLORS["red"])

    def _copy_lan_ip(self) -> None:
        self._copy_text(f"{self.manager.lan_ip}:{self._parsed_port()}", "LAN address")

    def _copy_ts_ip(self) -> None:
        if self.manager.tailscale_ip:
            self._copy_text(f"{self.manager.tailscale_ip}:{self._parsed_port()}", "Tailscale address")

    def _on_host_click(self) -> None:
        snap = self.manager.get_snapshot()
        if snap["active"] and snap["role"] == "host":
            self.manager.stop()
            self._show_toast("Stopped hosting.", COLORS["amber"])
            self._refresh_ui_once()
            return

        self._save_config()
        ok, msg = self.manager.start_host(
            player_name=self.var_name.get(),
            port=self._parsed_port(),
            enable_ghost=self.var_ghost.get(),
        )
        self._show_toast(msg, COLORS["green"] if ok else COLORS["red"])
        self._refresh_ui_once()

    def _on_join_click(self) -> None:
        snap = self.manager.get_snapshot()
        if snap["active"] and snap["role"] == "join":
            self.manager.stop()
            self._show_toast("Disconnected from room.", COLORS["amber"])
            self._refresh_ui_once()
            return

        self._save_config()
        ok, msg = self.manager.start_join(
            raw_host=self.var_host_ip.get(),
            player_name=self.var_name.get(),
            default_port=self._parsed_port(),
        )
        self._show_toast(msg, COLORS["green"] if ok else COLORS["red"])
        self._refresh_ui_once()

    def _on_scan_sessions(self) -> None:
        if self.scanning:
            return
        self.scanning = True
        self.btn_scan.config(text="Scanning...", state="disabled")
        self.lbl_scan_status.config(text="Scanning LAN & subnet for active sessions...", fg=COLORS["amber"])
        self._render_scan_results(scanning=True)
        port = self._parsed_port()
        extra = [self.var_host_ip.get().strip()] if self.var_host_ip.get().strip() else []

        def _worker() -> None:
            hosts = discover_lan_hosts(timeout=1.6, port=port, extra_hosts=extra, subnet_scan=True)
            self.root.after(0, lambda: self._on_scan_done(hosts))

        threading.Thread(target=_worker, name="SessionScan", daemon=True).start()

    def _on_scan_done(self, hosts: List[Dict[str, Any]]) -> None:
        self.scanning = False
        self.discovered_hosts = hosts
        self.btn_scan.config(text="Scan Now", state="normal")
        if hosts:
            self.lbl_scan_status.config(
                text=f"Found {len(hosts)} active session{'s' if len(hosts) != 1 else ''}:",
                fg=COLORS["green"],
            )
        else:
            self.lbl_scan_status.config(
                text="No open sessions found. Ensure Host clicked Start Hosting & Allowed Firewall.",
                fg=COLORS["muted"],
            )
        self._render_scan_results(scanning=False)

    def _render_scan_results(self, scanning: bool = False) -> None:
        for child in self.frame_scan_results.winfo_children():
            child.destroy()

        if scanning:
            tk.Label(
                self.frame_scan_results,
                text="Probing broadcast + local /24 subnet...",
                fg=COLORS["amber"],
                bg=COLORS["panel"],
                font=("Segoe UI", 8),
            ).pack(anchor="w", pady=6)
            return

        if not self.discovered_hosts:
            tk.Label(
                self.frame_scan_results,
                text="No sessions detected yet. Click 'Scan Now' once the host starts their room.",
                fg=COLORS["muted"],
                bg=COLORS["panel"],
                font=("Segoe UI", 8),
                wraplength=390,
                justify="left",
            ).pack(anchor="w", pady=6)
            return

        for host in self.discovered_hosts[:5]:
            ip = host.get("ip", "")
            port = int(host.get("port", DEFAULT_PORT))
            name = host.get("name", "Host")
            players = host.get("players", 1)
            mx = host.get("max", MAX_PLAYERS)
            rtt = int(host.get("rtt_ms", 0))
            target = f"{ip}:{port}"

            row = tk.Frame(self.frame_scan_results, bg=COLORS["panel_alt"], padx=8, pady=6)
            row.pack(fill="x", pady=2)

            left = tk.Frame(row, bg=COLORS["panel_alt"])
            left.pack(side="left", fill="x", expand=True)
            tk.Label(
                left,
                text=f"{name}  ({players}/{mx})",
                fg=COLORS["text"],
                bg=COLORS["panel_alt"],
                font=("Segoe UI", 9, "bold"),
                anchor="w",
            ).pack(anchor="w")
            tk.Label(
                left,
                text=f"{target}  •  {rtt} ms",
                fg=COLORS["muted"],
                bg=COLORS["panel_alt"],
                font=("Consolas", 8),
                anchor="w",
            ).pack(anchor="w")

            tk.Button(
                row,
                text="Join",
                command=lambda t=target: self._quick_join(t),
                bg=COLORS["gold"],
                fg=COLORS["bg"],
                activebackground=COLORS["gold_hover"],
                activeforeground=COLORS["bg"],
                bd=0,
                font=("Segoe UI", 9, "bold"),
                cursor="hand2",
                padx=14,
                pady=4,
            ).pack(side="right")

    def _quick_join(self, target: str) -> None:
        self.var_host_ip.set(target)
        snap = self.manager.get_snapshot()
        if snap["active"]:
            self.manager.stop()
        self._switch_tab("join")
        self._on_join_click()

    def _on_teleport(self) -> None:
        self.manager.send_overlay_action("teleport_peer")
        self._show_toast("Sent Teleport to Peer 1 command to game.", COLORS["blue"])

    def _on_fix_firewall(self) -> None:
        ok, msg = add_windows_firewall_rules(self._parsed_port())
        self._show_toast(msg, COLORS["green"] if ok else COLORS["amber"])

    def show_overlay(self) -> None:
        self.visible = True
        self.root.deiconify()
        self._enforce_topmost()
        try:
            self.root.focus_force()
        except Exception:
            pass

    def hide_overlay(self) -> None:
        self._save_config()
        self.visible = False
        self.root.withdraw()
        focus_hogwarts_window()

    def toggle_overlay(self, force_show: bool = False) -> None:
        now = time.monotonic()
        if not force_show and (now - self._last_toggle_ts) < 0.35:
            return
        self._last_toggle_ts = now
        if force_show or not self.visible:
            self.show_overlay()
        else:
            self.hide_overlay()

    def _poll_hotkey(self) -> None:
        now = time.monotonic()
        if self.f8_watcher.poll_pressed():
            self.toggle_overlay()

        # Also check IPC toggle signal from UE4SS main.lua
        seq, action = self._read_toggle_request()
        if seq > self._last_toggle_seq:
            self._last_toggle_seq = seq
            if action == "show":
                self.toggle_overlay(force_show=True)
            else:
                self.toggle_overlay()

        if now - self._last_heartbeat >= 1.0:
            self._last_heartbeat = now
            self._write_heartbeat()

        if self.watch_game and (now - self._last_game_check >= 3.0):
            self._last_game_check = now
            running = is_hogwarts_running()
            if running:
                self._saw_game_running = True
            elif self._saw_game_running:
                self.quit_app()
                return

        self.root.after(40, self._poll_hotkey)

    def _refresh_ui_once(self) -> None:
        snap = self.manager.get_snapshot()
        game = self.manager.read_game_status()

        port_display = snap["port"] if snap["active"] else self._parsed_port()
        self.lbl_lan_ip.config(text=f"LAN: {snap['lan_ip']}:{port_display}")
        if snap["tailscale_ip"]:
            self.lbl_ts_ip.config(text=f"Tailscale: {snap['tailscale_ip']}:{port_display}")

        state = snap["state"]
        if state == "hosting":
            self.lbl_net_status.config(text=f"● HOSTING  ({snap['lan_ip']}:{snap['port']})", fg=COLORS["green"])
        elif state == "connected":
            self.lbl_net_status.config(
                text=f"● CONNECTED as Peer {snap['local_peer_id']} ({snap['host_target']})",
                fg=COLORS["green"],
            )
        elif state == "connecting":
            self.lbl_net_status.config(text=f"● CONNECTING to {snap['host_target']}...", fg=COLORS["amber"])
        elif state == "error":
            self.lbl_net_status.config(text="● ERROR", fg=COLORS["red"])
        else:
            self.lbl_net_status.config(text="● OFFLINE", fg=COLORS["muted"])

        if game["in_world"]:
            self.lbl_game_status.config(text="Game: In-World ✓", fg=COLORS["green"])
        elif game["detected"]:
            self.lbl_game_status.config(text="Game: Menu / Loading", fg=COLORS["amber"])
        else:
            self.lbl_game_status.config(text="Game: Mod Not Loaded", fg=COLORS["red"])

        # Diagnostic hint when TX > 6 and RX == 0
        if state == "connecting" and snap["packets_tx"] >= 6 and snap["packets_rx"] == 0:
            self.lbl_join_diag.config(
                text="No reply from host (RX 0). On the Host PC, click 'Allow Firewall (UDP)' and verify both PCs are on the same LAN or Tailscale.",
                fg=COLORS["amber"],
            )
        elif state == "connected":
            self.lbl_join_diag.config(
                text=f"Connected to {snap['host_target']}!",
                fg=COLORS["green"],
            )
        else:
            self.lbl_join_diag.config(
                text="Tip: Use the SCAN SESSIONS tab to find hosts on your LAN automatically.",
                fg=COLORS["muted"],
            )

        # Update Host / Join buttons
        if snap["active"] and snap["role"] == "host":
            self.btn_host_action.config(text="Stop Hosting", bg=COLORS["red"], fg=COLORS["text"])
        else:
            self.btn_host_action.config(text="Start Hosting (1–4 Players)", bg=COLORS["gold"], fg=COLORS["bg"])

        if snap["active"] and snap["role"] == "join":
            self.btn_join_action.config(text="Disconnect", bg=COLORS["red"], fg=COLORS["text"])
        else:
            self.btn_join_action.config(text="Join Room", bg=COLORS["gold"], fg=COLORS["bg"])

        # Update Party List
        self.lbl_party_title.config(text=f"PARTY ({snap['players_online']}/{snap['max_players']})")
        if snap["active"]:
            self.lbl_packets.config(text=f"TX {snap['packets_tx']}  RX {snap['packets_rx']}")
        else:
            self.lbl_packets.config(text="")

        for child in self.party_list_frame.winfo_children():
            child.destroy()

        if not snap["active"]:
            tk.Label(
                self.party_list_frame,
                text="Not in a session. Host, Join, or Scan Sessions above.",
                fg=COLORS["muted"],
                bg=COLORS["panel"],
                font=("Segoe UI", 8),
            ).pack(anchor="w", pady=4)
        else:
            role_tag = (
                "HOST"
                if snap["role"] == "host"
                else f"PEER {snap['local_peer_id'] if snap['local_peer_id'] is not None else '?'}"
            )
            self._add_party_row(
                f"{snap['player_name']} (You)",
                role_tag,
                "In-World" if game["in_world"] else ("Menu" if game["detected"] else "No Mod"),
                COLORS["green"] if game["in_world"] else (COLORS["amber"] if game["detected"] else COLORS["red"]),
            )
            for p in snap["peers"]:
                tag = "GHOST" if p["is_ghost"] else (f"{int(p['rtt_ms'])} ms" if p["rtt_ms"] > 0 else "LAN")
                status_txt = "In-World" if p["in_world"] else "Menu"
                status_col = COLORS["green"] if p["in_world"] else COLORS["amber"]
                self._add_party_row(p["name"], tag, status_txt, status_col)

    def _add_party_row(self, name: str, badge: str, status_text: str, status_color: str) -> None:
        row = tk.Frame(self.party_list_frame, bg=COLORS["panel_alt"], padx=8, pady=4)
        row.pack(fill="x", pady=2)
        tk.Label(row, text=name, fg=COLORS["text"], bg=COLORS["panel_alt"], font=("Segoe UI", 9, "bold")).pack(side="left")
        tk.Label(row, text=status_text, fg=status_color, bg=COLORS["panel_alt"], font=("Segoe UI", 8, "bold")).pack(side="right")
        tk.Label(row, text=f"[{badge}]", fg=COLORS["muted"], bg=COLORS["panel_alt"], font=("Consolas", 8)).pack(side="right", padx=(0, 8))

    def _refresh_ui(self) -> None:
        self._refresh_ui_once()
        self.root.after(500, self._refresh_ui)

    def _tick_hud(self) -> None:
        try:
            self.hud.update()
        except Exception:
            pass
        self.root.after(33, self._tick_hud)

    def quit_app(self) -> None:
        self._save_config()
        self.manager.stop()
        try:
            self.hud.destroy()
        except Exception:
            pass
        try:
            self.heartbeat_path.unlink(missing_ok=True)
        except OSError:
            pass
        try:
            self.root.destroy()
        except Exception:
            pass

    def run(self) -> None:
        try:
            self.root.mainloop()
        finally:
            self.manager.stop()


def _acquire_single_instance_mutex() -> Tuple[bool, Any]:
    """Return (is_first_instance, mutex_handle)."""
    if sys.platform != "win32":
        return True, None
    try:
        kernel32 = ctypes.windll.kernel32
        handle = kernel32.CreateMutexW(None, False, MUTEX_NAME)
        last_err = kernel32.GetLastError()
        if last_err == ERROR_ALREADY_EXISTS:
            return False, handle
        return True, handle
    except Exception:
        return True, None


def _signal_existing_instance(ipc_dir: Path, action: str = "show") -> None:
    toggle_path = ipc_dir / "overlay_toggle.txt"
    seq = 1
    if toggle_path.exists():
        try:
            for line in toggle_path.read_text(encoding="utf-8", errors="replace").splitlines():
                if line.startswith("seq="):
                    seq = int(line.split("=", 1)[1].strip()) + 1
        except Exception:
            pass
    atomic_write(toggle_path, f"seq={seq}\naction={action}\n")


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="HogwartsP2PCoop F8 Host/Join/Scan Overlay")
    parser.add_argument("--hidden", action="store_true", help="Start hidden until F8 is pressed")
    parser.add_argument("--watch-game", action="store_true", help="Auto-close when HogwartsLegacy.exe exits")
    parser.add_argument("--ipc-dir", type=Path, default=None, help="Override IPC directory")
    args = parser.parse_args(argv)

    ipc_dir = args.ipc_dir or default_ipc_dir()
    is_first, _mutex = _acquire_single_instance_mutex()
    if not is_first:
        if not args.hidden:
            _signal_existing_instance(ipc_dir, action="show")
        return 0

    app = OverlayApp(start_hidden=args.hidden, watch_game=args.watch_game, ipc_dir=ipc_dir)
    app.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
