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
- **Party Utilities:** `F8` teleport to Peer 1, `F9` live diagnostics, and optional **Solo Ghost Test Mode** (`--ghost` / `F6`) that runs a real localhost UDP peer for single-PC testing.

### Experimental / Work-in-Progress (Not Yet Finalized In-Game)
- **Shared Enemy HP Sync:** *Hogwarts Legacy* uses Avalanche's custom Phoenix `ObjectStateManager` / `ObjectStateInfo` rather than standard UE4 `ApplyDamage`. v0.5 probes and verifies real HP drops (`hpBefore -> hpAfter`) before claiming co-op damage—still being verified across all enemy types.
- **Spell Projectile VFX:** Currently uses lightweight Movable `PointLight` cues rather than native Niagara spell particle systems.
- **Vanilla Story Quest Step Sync:** Each player still progresses their own save/story independently (stay on the same quest stage together).

---

## Quick Start (Real 2–4 Player P2P Co-op)

### Prerequisites
- Legitimate PC copy of *Hogwarts Legacy* (Steam) with **UE4SS 3.0.1** installed in `Phoenix\Binaries\Win64\`.
- **Python 3.10+** (standard library only — zero `pip` installs needed).

### Install
Run `Launcher\deploy_to_game.ps1` (deploys the mod to `Hogwarts Legacy\Mods\HogwartsP2PCoop` and `Phoenix\Binaries\Win64\Mods\HogwartsP2PCoop`).

### Play with Friends (2–4 Players — Ghost OFF)
1. **Host (Player 1):** Run `start_host.bat` (starts UDP host on port `27777` and displays your LAN IP).
2. **Joining Friends (Players 2–4):** Run `start_join.bat` (auto-scans LAN or enter the Host's LAN / Tailscale / ZeroTier IP).
3. Load your saves—friends appear in each other's worlds in real time.

### Solo Testing Only (1 PC)
- Run `start_solo_ghost_test.bat` (or press **`F6`** while hosting) to spawn a local UDP Ghost peer (`GhostWizard`) for testing movement, looks, and casts without a second PC.

---

## In-Game Hotkeys
| Key | Action |
| :--- | :--- |
| **`F8`** | Teleport to Peer 1 *(or summon Ghost in solo test)* |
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
  test_p2p.py        -- Automated 4-player P2P UDP integration test suite
Launcher/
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
