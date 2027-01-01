# HogwartsP2PCoop

Open-source **1–4 player Peer-to-Peer (P2P) Co-op Mod** for *Hogwarts Legacy* (PC / Steam) built on **UE4SS 3.0.1 (Lua)** + a zero-dependency **Python 3 UDP P2P networking daemon**.

> **Save Safety:** Writes nothing to your *Hogwarts Legacy* save files. All runtime IPC and logs live in `%LOCALAPPDATA%\HogwartsP2PCoop`.

---

## Current Status (v1.0 — Split-Screen Co-op v115 Converted to Tailscale P2P Online!)

### What's Included
- **Full Split-Screen Co-op v115 Core (`Mod/HLSplitProbe/`):** Keeps **100%** of Split Screen Co-op v115 intact — real 2nd `Biped_Player` pawn, Character Creator, **"Play as" 32+ Hogwarts Legacy NPCs** (Poppy, Sebastian, Natty, Professor Fig, Deek, etc.), broom flight, spell wheel, potions/plants, equipment, `AvaStreamingManager` world streaming, castle room collision handling, safe graphics, and local split-screen support.
- **Full-Screen Tailscale P2P Online Mode (`p2p_bridge.lua`):** When a remote friend connects over **Tailscale** (or LAN) via the **`F8`** Overlay, Player 2's real `Biped_Player` automatically joins in **Full-Screen Mode** (no 50/50 split viewport, no local controller hijack) and is driven smoothly at 30 Hz with native walking/running/flying animations, Niagara/Cascade spell casts, "Play as" character sync, and co-op damage/revive.
- **Automatic Tailscale Peer Discovery (`p2p_daemon.py` + `overlay.py`):** Queries `tailscale status --json` to detect your Tailscale IP (`100.x.y.z`) and probes all online Tailnet peers directly over UDP (`27777` / `27778`) so friends show up in the **SCAN SESSIONS** tab automatically — no port forwarding needed!
- **Custom Antigravity Spell (`F4` / `antigravity_spell.lua`):** Zeroes gravity scale, floats NPCs/enemies/props/peers upward with glowing vortex VFX and smooth 5-second gravity restoration, synced over P2P UDP.
- **F8 In-Game Host/Join Overlay:** Press **`F8`** at any time to Host, copy your Tailscale/LAN IP, scan Tailscale + LAN peers, Join a friend, or disconnect without restarting the game.
- **Hotkeys:** `F1` Split/Co-op menu ("Play as", Character Creator, Safe Graphics), `F4` Antigravity spell, `F5` Teleport to Peer, `F8` Tailscale P2P Overlay, `F9` Live Diagnostics, `F11` Rennervate Party Revive.

---

## Quick Start (Real 2–4 Player P2P Co-op)

### Prerequisites
- Legitimate PC copy of *Hogwarts Legacy* (Steam) with **UE4SS 3.0.1** installed in `Phoenix\Binaries\Win64\`.
- **Python 3.10+** (standard library only — zero `pip` installs needed).

### Install (1-Click Installer)
Double-click **`Install_HogwartsP2PCoop.bat`** in the repo folder:
- Auto-detects *Hogwarts Legacy* across all Steam library drives (or click **Browse...**).
- Checks for **UE4SS 3.0.1**, installs/updates the mod into `Phoenix\Binaries\Win64\Mods\HogwartsP2PCoop`, and optionally creates a **Desktop shortcut** for the F8 Host/Join Overlay.
- Also supports clean **Uninstall** and silent CLI mode (`python Installer\installer.py --silent`).

*(PowerShell alternative: `Launcher\deploy_to_game.ps1`)*

### Play with Friends (2–4 Players — Ghost OFF)
**Option A — In-Game F8 Overlay (Recommended):**
1. Launch *Hogwarts Legacy* normally from Steam (the mod automatically starts the F8 overlay hidden in the background).
2. Press **`F8`** in-game to pop up the overlay.
3. **Host:** Click **Start Hosting** in the **HOST** tab (and click **Allow Firewall (UDP)** once if Windows Firewall asks).
4. **Friends (up to 3):** Open the **SCAN SESSIONS** tab to auto-find your host on LAN and click **Join**, or enter the Host IP in the **JOIN** tab.

**Option B — Command-Line Launchers:**
1. **Host (Player 1):** Run `start_host.bat` (starts UDP host on port `27777` and displays your LAN IP).
2. **Joining Friends (Players 2–4):** Run `start_join.bat` (auto-scans LAN or enter the Host's LAN / Tailscale / ZeroTier IP).
3. Load your saves—friends appear in each other's worlds in real time.

### Solo Testing Only (1 PC)
- Run `start_solo_ghost_test.bat` (or press **`F6`** while hosting) to spawn a local UDP Ghost peer (`GhostWizard`) for testing movement, looks, and casts without a second PC.

---

## In-Game Hotkeys
| Key | Action |
| :--- | :--- |
| **`F8`** | Toggle Host / Join Overlay *(when `start_overlay.bat` is running)* |
| **`F5`** | Teleport to Peer 1 *(or summon Ghost in solo test)* |
| **`F9`** | Dump live P2P status & enemy API diagnostics to `%LOCALAPPDATA%\HogwartsP2PCoop\mod.log` |
| **`F11`** | Broadcast Rennervate party revive/heal ping |
| **`F6`** | *(Solo Test Only)* Toggle Ghost UDP peer ON / OFF |
| **`F7`** | *(Solo Test Only)* Cycle Ghost mode (`follow` / `orbit` / `mirror`) |
| **`F10`** | *(Solo Test Only)* Toggle Ghost Combat Assist |

---

## Architecture
```text
Mod/HogwartsP2PCoop/Scripts/
  main.lua           -- 20 Hz UE4SS game loop, hotkeys, world transitions
  ipc.lua            -- Zero-flicker atomic file IPC (%LOCALAPPDATA%\HogwartsP2PCoop)
  appearance.lua     -- Character mesh, outfit, wand & dynamic material serializer
  remote_player.lua  -- Remote peer SkeletalMeshActor builder, animator & VFX
  coop_sync.lua      -- Wand hooks, hostile enemy filter, Phoenix health probe, P2P combat/revive
Network/
  p2p_daemon.py      -- Pure-Python 1-4 player P2P UDP daemon + LAN discovery + optional GhostPeer
  overlay.py         -- Pure-Python F8 Host/Join overlay (tkinter + Win32 global F8 hotkey)
  test_p2p.py        -- Automated 4-player P2P UDP integration test suite
Install_HogwartsP2PCoop.bat -- One-click GUI installer launcher
Installer/
  installer.py              -- Pure-Python GUI installer/uninstaller (auto-detects Steam + UE4SS)
Launcher/
  start_overlay.bat         -- Launch F8 Host/Join overlay
  start_host.bat            -- Host 1-4 player P2P session
  start_join.bat            -- Discover / Join P2P session
  start_solo_ghost_test.bat -- Solo testing only (localhost Ghost UDP peer)
  deploy_to_game.ps1        -- Deploys mod to Hogwarts Legacy
  restore_melty.ps1         -- Restores original UE4SS config if previously using Melty
```

## Running Automated P2P Tests
```bash
python Network/test_p2p.py
```

## License
MIT License — see [LICENSE](LICENSE).
