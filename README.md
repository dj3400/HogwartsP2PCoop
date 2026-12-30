# HogwartsP2PCoop

Open-source **1–4 player Peer-to-Peer (P2P) Co-op Mod** for *Hogwarts Legacy* (PC / Steam) built on **UE4SS 3.0.1 (Lua)** + a zero-dependency **Python 3 UDP P2P networking daemon**.

> **Save Safety:** Writes nothing to your *Hogwarts Legacy* save files. All runtime IPC and logs live in `%LOCALAPPDATA%\HogwartsP2PCoop`.

---

## Current Status (v0.5 — Honest Breakdown)

### Verified Working in Live Gameplay
- **1–4 Player Peer-to-Peer UDP Networking:** Direct Host/Join over LAN, Tailscale, ZeroTier, or port-forwarded UDP (`27777`), plus automatic LAN discovery (`27778`).
- **Full Character Appearance Sync:** Reads and transfers each player's head mesh, hair, robes, outfit pieces, wand, and dynamic material colors/textures in chunks over UDP (`7/7` pieces rendered on remote peers).
- **20 Hz Movement & Animations:** Smooth interpolated walking, sprinting, idling, falling, and turning animations on remote peers with zero flicker (3-second disconnect grace period).
- **Spell Cast Sync:** Hooks `WandTool:OnSpellCasted` / `OnSpell_Pressed` to sync basic casts (`BP_StupefySpell_C`), heavy finishers (`BP_StupefyHeavySpell_C`), utility casts (`BP_RevelioSpell_C`), and `BP_LumosSpell_C` animations + wand draw across peers.
- **F8 In-Game Host/Join Overlay:** Press **`F8`** at any time (in Windowed Fullscreen / Borderless) to open a dark overlay to Host a room, copy your LAN/Tailscale IP, scan LAN, Join a friend, view connected players, or disconnect without restarting the game.
- **Party Utilities:** `F5` teleport to Peer 1, `F9` live diagnostics, and optional **Solo Ghost Test Mode** (`--ghost` / `F6`) that runs a real localhost UDP peer for single-PC testing.

### Experimental / Work-in-Progress (Not Yet Finalized In-Game)
- **Shared Enemy HP Sync:** *Hogwarts Legacy* uses Avalanche's custom Phoenix `ObjectStateManager` / `ObjectStateInfo` rather than standard UE4 `ApplyDamage`. v0.5 probes and verifies real HP drops (`hpBefore -> hpAfter`) before claiming co-op damage—still being verified across all enemy types.
- **Spell Projectile VFX:** Currently uses lightweight Movable `PointLight` cues rather than native Niagara spell particle systems.
- **Vanilla Story Quest Step Sync:** Each player still progresses their own save/story independently (stay on the same quest stage together).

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
