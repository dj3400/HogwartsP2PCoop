#!/usr/bin/env python3
"""Automated integration tests for HogwartsP2PCoop v0.4 P2P UDP + Ghost Combat + Utility + Revive."""

import json
import tempfile
import threading
import time
from pathlib import Path

from p2p_daemon import P2PDaemon, atomic_write


def test_v04_full_p2p_suite() -> None:
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        host_ipc = root / "host"
        p2_ipc = root / "p2"
        p3_ipc = root / "p3"

        port = 28779
        host = P2PDaemon("host", port, "Harry", host_ipc, enable_ghost=True, enable_discovery=False)
        p2 = P2PDaemon("join", port, "Ron", p2_ipc, host_addr=("127.0.0.1", port), enable_discovery=False)
        p3 = P2PDaemon("join", port, "Hermione", p3_ipc, host_addr=("127.0.0.1", port), enable_discovery=False)

        atomic_write(
            host_ipc / "local.state",
            "x=10000.0\ny=20000.0\nz=500.0\npitch=0.0\nyaw=45.0\nroll=0.0\n"
            "speed=180.0\nvz=0.0\nmode=1\nflying=0\nlumos=1\nhp=100.0\nalive=1\n"
            "in_world=1\nlevel=RootLevel\nquest=Main_01\nenemy_ok=0\nenemy_x=0.0\nenemy_y=0.0\nenemy_z=0.0\n",
        )
        big_look = "v=1\nhead.mesh=/Game/Test/Head.Head\n" + "\n".join(
            f"piece.{i}.mesh=/Game/Test/Piece{i}.Piece{i}" for i in range(1, 55)
        ) + "\n"
        atomic_write(host_ipc / "local.look", big_look)

        atomic_write(
            p2_ipc / "local.state",
            "x=10200.0\ny=20100.0\nz=500.0\npitch=0.0\nyaw=90.0\nroll=0.0\n"
            "speed=0.0\nvz=0.0\nmode=1\nflying=0\nlumos=0\nhp=95.0\nalive=1\n"
            "in_world=1\nlevel=RootLevel\nquest=Main_01\nenemy_ok=0\nenemy_x=0\nenemy_y=0\nenemy_z=0\n",
        )
        atomic_write(
            p3_ipc / "local.state",
            "x=9800.0\ny=19900.0\nz=500.0\npitch=0.0\nyaw=180.0\nroll=0.0\n"
            "speed=450.0\nvz=0.0\nmode=1\nflying=0\nlumos=0\nhp=100.0\nalive=1\n"
            "in_world=1\nlevel=RootLevel\nquest=Main_01\nenemy_ok=0\nenemy_x=0\nenemy_y=0\nenemy_z=0\n",
        )

        threads = [
            threading.Thread(target=host.run, daemon=True),
            threading.Thread(target=p2.run, daemon=True),
            threading.Thread(target=p3.run, daemon=True),
        ]
        for t in threads:
            t.start()

        try:
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline:
                if len(host.peers) == 3 and len(p2.peers) == 3 and len(p3.peers) == 3:
                    break
                time.sleep(0.05)
            assert len(host.peers) == 3
            ghost_pid = next(pid for pid, rec in host.peers.items() if rec.is_ghost)

            # 1. Utility spell (Revelio) must echo as utility and deal ZERO damage!
            atomic_write(host_ipc / "local.cast", "seq=1\nkind=utility\nspell=BP_RevelioSpell_C\ntx=0\nty=0\ntz=0\n")
            time.sleep(0.4)
            assert host.peers[ghost_pid].last_cast_kind == "utility", f"Expected utility, got {host.peers[ghost_pid].last_cast_kind}"
            assert host.peers[ghost_pid].last_dmg_seq == 0, "Utility spell (Revelio) must NEVER deal damage!"

            # 2. Now spawn a hostile enemy and cast Confringo -> Ghost MUST deal combat damage!
            atomic_write(
                host_ipc / "local.state",
                "x=10000.0\ny=20000.0\nz=500.0\npitch=0.0\nyaw=45.0\nroll=0.0\n"
                "speed=180.0\nvz=0.0\nmode=1\nflying=0\nlumos=1\nhp=100.0\nalive=1\n"
                "in_world=1\nlevel=RootLevel\nquest=Main_01\nenemy_ok=1\nenemy_x=10400.0\nenemy_y=20300.0\nenemy_z=500.0\n",
            )
            time.sleep(0.2)
            atomic_write(host_ipc / "local.cast", "seq=2\nkind=heavy\nspell=Confringo\ntx=10400.0\nty=20300.0\ntz=500.0\n")
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                if (
                    (host_ipc / "peer_looks" / f"peer_{ghost_pid}.look").exists()
                    and host.peers[ghost_pid].last_dmg_seq >= 1
                    and p2.peers[ghost_pid].last_dmg_seq >= 1
                    and host.peers[ghost_pid].state.get("lumos") == 1
                ):
                    break
                time.sleep(0.05)

            assert (host_ipc / "peer_looks" / f"peer_{ghost_pid}.look").exists()
            assert host.peers[ghost_pid].state.get("lumos") == 1
            assert host.peers[ghost_pid].last_dmg_seq >= 1
            assert p2.peers[ghost_pid].last_dmg_seq >= 1

            # 3. Test F11 Rennervate party revive from Joiner (Ron -> Host & Hermione)!
            atomic_write(p2_ipc / "cmd.txt", "seq=1\naction=revive_party\n")
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline:
                if (host_ipc / "peers.revive").exists() and (p3_ipc / "peers.revive").exists():
                    break
                time.sleep(0.05)
            assert (host_ipc / "peers.revive").exists(), "Host did not receive F11 revive from Joiner"
            assert (p3_ipc / "peers.revive").exists(), "Hermione did not receive relayed F11 revive from Ron"

            # 4. Test 5th player rejection
            p5_ipc = root / "p5"
            p5 = P2PDaemon("join", port, "Draco", p5_ipc, host_addr=("127.0.0.1", port), enable_discovery=False)
            t5 = threading.Thread(target=p5.run, daemon=True)
            t5.start()
            time.sleep(0.5)
            assert p5.local_peer_id is None, "5th player should be rejected"
            p5.running = False
            t5.join(timeout=1.0)

            time.sleep(1.0)
            status = json.loads((host_ipc / "daemon_status.json").read_text(encoding="utf-8"))
            assert status["version"] == "0.5"
            assert status["players_online"] == 4
            print("ALL v0.5 P2P + UTILITY + COMBAT + REVIVE + 4P CAP TESTS PASSED!", status)
        finally:
            host.running = False
            p2.running = False
            p3.running = False
            for t in threads:
                t.join(timeout=2.0)


if __name__ == "__main__":
    test_v04_full_p2p_suite()
