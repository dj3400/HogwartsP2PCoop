r"""
HogwartsP2PCoop - One-Click GUI Installer
=========================================
Zero external dependencies (Python 3.10+ standard library: tkinter + pathlib + shutil).

Features:
  - Auto-detects Hogwarts Legacy across all Steam library folders (reads libraryfolders.vdf)
  - Detects UE4SS installation in Phoenix\Binaries\Win64
  - One-click Install / Update and clean Uninstall
  - Optionally creates a Desktop shortcut for the F8 Host/Join Overlay
  - Never touches Hogwarts Legacy save files
"""

from __future__ import annotations

import argparse
import ctypes
import os
import re
import shutil
import subprocess
import sys
import tkinter as tk
from pathlib import Path
from tkinter import filedialog, messagebox
from typing import Callable, List, Optional, Tuple
import webbrowser

if sys.platform == "win32":
    import winreg
else:
    winreg = None  # type: ignore[assignment]

UE4SS_RELEASES_URL = "https://github.com/UE4SS-RE/RE-UE4SS/releases/tag/v3.0.1"
MOD_FOLDER_NAME = "HogwartsP2PCoop"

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
    "amber": "#f0b429",
    "red": "#e05263",
    "blue": "#4da3ff",
    "input_bg": "#0d0f15",
}


def find_source_root() -> Path:
    """Locate the HogwartsP2PCoop repository / release root folder."""
    here = Path(__file__).resolve().parent
    for candidate in (here, here.parent):
        if (candidate / "Mod" / MOD_FOLDER_NAME / "Scripts" / "main.lua").exists() and (
            candidate / "Network" / "p2p_daemon.py"
        ).exists():
            return candidate
        if (candidate / "Scripts" / "main.lua").exists() and (candidate / "Network" / "p2p_daemon.py").exists():
            return candidate
    return here.parent


def _read_steam_path_from_registry() -> Optional[Path]:
    if winreg is None:
        return None
    for hive in (winreg.HKEY_CURRENT_USER, winreg.HKEY_LOCAL_MACHINE):
        for subkey in (r"Software\Valve\Steam", r"Software\WOW6432Node\Valve\Steam"):
            try:
                with winreg.OpenKey(hive, subkey) as key:
                    for val_name in ("SteamPath", "InstallPath"):
                        try:
                            val, _ = winreg.QueryValueEx(key, val_name)
                            if val:
                                p = Path(str(val))
                                if p.exists():
                                    return p
                        except OSError:
                            continue
            except OSError:
                continue
    return None


def _steam_library_roots() -> List[Path]:
    roots: List[Path] = []
    steam_dirs: List[Path] = []
    reg_path = _read_steam_path_from_registry()
    if reg_path:
        steam_dirs.append(reg_path)
    for default_dir in (
        Path(r"C:\Program Files (x86)\Steam"),
        Path(r"C:\Program Files\Steam"),
    ):
        if default_dir.exists() and default_dir not in steam_dirs:
            steam_dirs.append(default_dir)

    for sdir in steam_dirs:
        if sdir not in roots:
            roots.append(sdir)
        vdf = sdir / "steamapps" / "libraryfolders.vdf"
        if vdf.exists():
            try:
                text = vdf.read_text(encoding="utf-8", errors="replace")
                for match in re.finditer(r'"path"\s+"([^"]+)"', text):
                    raw = match.group(1).replace("\\\\", "\\")
                    p = Path(raw)
                    if p.exists() and p not in roots:
                        roots.append(p)
            except OSError:
                pass
    return roots


def detect_hogwarts_legacy_dir() -> Optional[Path]:
    """Auto-detect Hogwarts Legacy installation directory."""
    candidates: List[Path] = []
    for lib in _steam_library_roots():
        candidates.append(lib / "steamapps" / "common" / "Hogwarts Legacy")

    for drive in ("C", "D", "E", "F", "G"):
        candidates.extend(
            [
                Path(f"{drive}:\\SteamLibrary\\steamapps\\common\\Hogwarts Legacy"),
                Path(f"{drive}:\\Games\\Hogwarts Legacy"),
                Path(f"{drive}:\\Program Files\\Epic Games\\HogwartsLegacy"),
            ]
        )

    for c in candidates:
        if is_valid_game_dir(c):
            return c
    return None


def is_valid_game_dir(path: Path) -> bool:
    return (path / "Phoenix" / "Binaries" / "Win64").is_dir()


def inspect_game_dir(game_dir: Path) -> dict:
    """Inspect UE4SS and existing HogwartsP2PCoop installation status."""
    win64 = game_dir / "Phoenix" / "Binaries" / "Win64"
    ue4ss_dll = (win64 / "UE4SS.dll").exists() or (win64 / "dwmapi.dll").exists() or (win64 / "xinput1_3.dll").exists()
    ue4ss_ini = (win64 / "UE4SS-settings.ini").exists()
    mod_installed = (win64 / "Mods" / MOD_FOLDER_NAME / "Scripts" / "main.lua").exists()
    overlay_installed = (win64 / "Mods" / MOD_FOLDER_NAME / "Network" / "overlay.py").exists()
    return {
        "valid_game": is_valid_game_dir(game_dir),
        "ue4ss_present": ue4ss_dll or ue4ss_ini,
        "ue4ss_ini": ue4ss_ini,
        "mod_installed": mod_installed,
        "overlay_installed": overlay_installed,
        "win64": win64,
    }


def _copy_mod_tree(src_root: Path, dest_dir: Path) -> int:
    """Copy HogwartsP2PCoop mod, network scripts, and launchers into dest_dir."""
    dest_scripts = dest_dir / "Scripts"
    dest_network = dest_dir / "Network"
    dest_scripts.mkdir(parents=True, exist_ok=True)
    dest_network.mkdir(parents=True, exist_ok=True)

    # Support both repo layout (Mod/HogwartsP2PCoop/...) and flat release zip layout
    mod_src = src_root / "Mod" / MOD_FOLDER_NAME
    if not (mod_src / "Scripts").is_dir():
        mod_src = src_root

    copied = 0
    for meta_file in ("enabled.txt", "README.md"):
        src_file = mod_src / meta_file
        if src_file.exists():
            shutil.copy2(src_file, dest_dir / meta_file)
            copied += 1

    if not (dest_dir / "enabled.txt").exists():
        (dest_dir / "enabled.txt").write_text("", encoding="utf-8")
        copied += 1

    scripts_src = mod_src / "Scripts"
    if scripts_src.is_dir():
        for lua_file in scripts_src.glob("*.lua"):
            shutil.copy2(lua_file, dest_scripts / lua_file.name)
            copied += 1

    network_src = src_root / "Network"
    if network_src.is_dir():
        for py_file in network_src.glob("*.py"):
            shutil.copy2(py_file, dest_network / py_file.name)
            copied += 1

    launcher_src = src_root / "Launcher"
    if not launcher_src.is_dir():
        launcher_src = src_root
    for bat_file in launcher_src.glob("*.bat"):
        if bat_file.name.lower().startswith("install_"):
            continue
        shutil.copy2(bat_file, dest_dir / bat_file.name)
        copied += 1

    return copied


def create_desktop_shortcut(target_bat: Path, shortcut_name: str = "Hogwarts P2P Co-op (F8 Overlay)") -> Tuple[bool, str]:
    """Create a Windows Desktop .lnk shortcut pointing to start_overlay.bat."""
    if sys.platform != "win32":
        return False, "Desktop shortcuts are only supported on Windows."
    desktop = Path(os.environ.get("USERPROFILE", str(Path.home()))) / "Desktop"
    if not desktop.is_dir():
        return False, f"Desktop folder not found: {desktop}"

    lnk_path = desktop / f"{shortcut_name}.lnk"
    ps_script = (
        "$ws = New-Object -ComObject WScript.Shell; "
        f"$sc = $ws.CreateShortcut('{str(lnk_path).replace(chr(39), chr(39)*2)}'); "
        f"$sc.TargetPath = '{str(target_bat).replace(chr(39), chr(39)*2)}'; "
        f"$sc.WorkingDirectory = '{str(target_bat.parent).replace(chr(39), chr(39)*2)}'; "
        "$sc.Description = 'HogwartsP2PCoop F8 Host/Join Overlay'; "
        "$sc.Save()"
    )
    try:
        res = subprocess.run(
            ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", ps_script],
            capture_output=True,
            text=True,
            timeout=10,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        if res.returncode == 0 and lnk_path.exists():
            return True, str(lnk_path)
        return False, res.stderr.strip() or "PowerShell shortcut creation failed."
    except Exception as exc:
        return False, str(exc)


def add_windows_firewall_rules(port: int = 27777, discovery_port: int = 27778) -> Tuple[bool, str]:
    """Allow inbound UDP game & discovery ports in Windows Firewall (prompts UAC once)."""
    if sys.platform != "win32":
        return False, "Windows Firewall rules only apply on Windows."
    cmd = (
        f'netsh advfirewall firewall delete rule name="HogwartsP2PCoop UDP {port}" >nul 2>&1 & '
        f'netsh advfirewall firewall add rule name="HogwartsP2PCoop UDP {port}" '
        f'dir=in action=allow protocol=UDP localport={port} profile=any & '
        f'netsh advfirewall firewall delete rule name="HogwartsP2PCoop Discovery {discovery_port}" >nul 2>&1 & '
        f'netsh advfirewall firewall add rule name="HogwartsP2PCoop Discovery {discovery_port}" '
        f'dir=in action=allow protocol=UDP localport={discovery_port} profile=any'
    )
    try:
        rc = ctypes.windll.shell32.ShellExecuteW(None, "runas", "cmd.exe", f"/c {cmd}", None, 0)
        if rc > 32:
            return True, f"Added Windows Firewall rules for UDP {port} & {discovery_port}."
        return False, "Windows Firewall prompt was cancelled."
    except Exception as exc:
        return False, f"Firewall setup failed: {exc}"


def install_mod(
    src_root: Path,
    game_dir: Path,
    configure_firewall: bool = True,
    configure_ue4ss: bool = True,
    log: Optional[Callable[[str], None]] = None,
) -> Tuple[bool, str, Optional[Path]]:
    """Install HogwartsP2PCoop into Hogwarts Legacy. Returns (ok, summary, overlay_bat_path)."""

    def emit(msg: str) -> None:
        if log:
            log(msg)

    if not is_valid_game_dir(game_dir):
        return False, f"Invalid Hogwarts Legacy folder (missing Phoenix\\Binaries\\Win64): {game_dir}", None

    win64 = game_dir / "Phoenix" / "Binaries" / "Win64"
    win64_mods = win64 / "Mods"
    root_mods = game_dir / "Mods"

    dest_win64 = win64_mods / MOD_FOLDER_NAME
    dest_root = root_mods / MOD_FOLDER_NAME
    dest_split_ue4ss = win64 / "ue4ss" / "Mods" / "HLSplitProbe"

    try:
        emit(f"Installing mod files to {dest_win64} ...")
        c1 = _copy_mod_tree(src_root, dest_win64)
        emit(f"  Copied {c1} files to Win64\\Mods\\{MOD_FOLDER_NAME}")

        emit(f"Mirroring mod files to {dest_root} ...")
        c2 = _copy_mod_tree(src_root, dest_root)
        emit(f"  Copied {c2} files to Mods\\{MOD_FOLDER_NAME}")

        # Install HLSplitProbe (Split-Screen v115 converted to Tailscale P2P Online)
        split_src = src_root / "Mod" / "HLSplitProbe"
        if split_src.is_dir():
            emit(f"Installing HLSplitProbe Tailscale P2P mod to {dest_split_ue4ss} ...")
            dest_split_ue4ss.mkdir(parents=True, exist_ok=True)
            shutil.copytree(split_src, dest_split_ue4ss, dirs_exist_ok=True)
            net_src = src_root / "Network"
            if net_src.is_dir():
                (dest_split_ue4ss / "Network").mkdir(parents=True, exist_ok=True)
                for py_file in net_src.glob("*.py"):
                    shutil.copy2(py_file, dest_split_ue4ss / "Network" / py_file.name)
            emit("  Installed HLSplitProbe (real Biped_Player + Tailscale P2P Bridge)")

        # Remove stale mods.txt if present (enabled.txt is cleaner and avoids UTF-8 BOM issues)
        for mods_dir in (win64_mods, root_mods):
            mods_txt = mods_dir / "mods.txt"
            if mods_txt.exists():
                try:
                    mods_txt.unlink()
                    emit(f"  Removed legacy {mods_txt.name} in {mods_dir}")
                except OSError:
                    pass

        # Configure UE4SS-settings.ini safely if present
        if configure_ue4ss:
            ini_path = win64 / "UE4SS-settings.ini"
            if ini_path.exists():
                bak_path = win64 / "UE4SS-settings.ini.hlp2p-bak"
                if not bak_path.exists():
                    shutil.copy2(ini_path, bak_path)
                    emit("  Backed up UE4SS-settings.ini -> UE4SS-settings.ini.hlp2p-bak")
                ini_text = ini_path.read_text(encoding="utf-8", errors="replace")
                ini_text = re.sub(r"(?m)^ModsFolderPath\s*=.*$", "ModsFolderPath =", ini_text)
                ini_text = re.sub(r"(?m)^EnableHotReloadSystem\s*=.*$", "EnableHotReloadSystem = 0", ini_text)
                # Required for Hogwarts Legacy (UE 4.27) so UE4SS 3.0.1 does not fail PS EngineVersion scan or crash on streaming!
                ini_text = re.sub(r"(?m)^MajorVersion\s*=.*$", "MajorVersion = 4", ini_text)
                ini_text = re.sub(r"(?m)^MinorVersion\s*=.*$", "MinorVersion = 27", ini_text)
                ini_text = re.sub(r"(?m)^bUseUObjectArrayCache\s*=.*$", "bUseUObjectArrayCache = false", ini_text)
                ini_path.write_text(ini_text, encoding="utf-8")
                emit("  Configured UE4SS-settings.ini (EngineVersion = 4.27, bUseUObjectArrayCache = false)")

            dwm_off = win64 / "dwmapi.dll.melty-off"
            dwm_on = win64 / "dwmapi.dll"
            if dwm_off.exists() and not dwm_on.exists():
                shutil.copy2(dwm_off, dwm_on)
                emit("  Activated UE4SS proxy DLL (dwmapi.dll)")

        # Record exact overlay.py and pythonw.exe paths in IPC dir so UE4SS main.lua can always launch it cleanly
        ipc_dir = Path(os.environ.get("LOCALAPPDATA") or os.path.expanduser("~")) / MOD_FOLDER_NAME
        ipc_dir.mkdir(parents=True, exist_ok=True)
        overlay_py = dest_win64 / "Network" / "overlay.py"
        if overlay_py.exists():
            (ipc_dir / "overlay_path.txt").write_text(str(overlay_py) + "\n", encoding="utf-8")
        py_exe = Path(sys.executable)
        pyw_exe = py_exe.with_name("pythonw.exe")
        if pyw_exe.exists():
            (ipc_dir / "pythonw_path.txt").write_text(str(pyw_exe) + "\n", encoding="utf-8")
        elif py_exe.exists():
            (ipc_dir / "pythonw_path.txt").write_text(str(py_exe) + "\n", encoding="utf-8")

        if configure_firewall:
            ok_fw, fw_msg = add_windows_firewall_rules(27777, 27778)
            emit(f"  Firewall: {fw_msg}")

        overlay_bat = dest_win64 / "start_overlay.bat"
        emit("Installation complete! Launch Hogwarts Legacy and press F8 in-game.")
        return True, f"HogwartsP2PCoop installed successfully to {dest_win64}", overlay_bat
    except Exception as exc:
        emit(f"ERROR: {exc}")
        return False, f"Install failed: {exc}", None


def uninstall_mod(game_dir: Path, log: Optional[Callable[[str], None]] = None) -> Tuple[bool, str]:
    """Remove HogwartsP2PCoop mod folders and Desktop shortcut."""

    def emit(msg: str) -> None:
        if log:
            log(msg)

    removed_any = False
    for target in (
        game_dir / "Phoenix" / "Binaries" / "Win64" / "Mods" / MOD_FOLDER_NAME,
        game_dir / "Mods" / MOD_FOLDER_NAME,
    ):
        if target.exists():
            shutil.rmtree(target)
            emit(f"Removed {target}")
            removed_any = True

    if sys.platform == "win32":
        try:
            desktop_lnk = (
                Path(os.environ.get("USERPROFILE", str(Path.home())))
                / "Desktop"
                / "Hogwarts P2P Co-op (F8 Overlay).lnk"
            )
            if desktop_lnk.exists():
                desktop_lnk.unlink()
                emit(f"Removed Desktop shortcut: {desktop_lnk}")
        except OSError:
            pass

    if removed_any:
        return True, "HogwartsP2PCoop was uninstalled cleanly."
    return True, "HogwartsP2PCoop was not installed in that folder."


class InstallerApp:
    WIDTH = 560
    HEIGHT = 540

    def __init__(self, src_root: Optional[Path] = None) -> None:
        self.src_root = src_root or find_source_root()
        self.installed_overlay_bat: Optional[Path] = None

        self.root = tk.Tk()
        self.root.title("HogwartsP2PCoop — One-Click Installer")
        self.root.configure(bg=COLORS["bg"])
        self.root.resizable(False, False)

        sw = self.root.winfo_screenwidth()
        sh = self.root.winfo_screenheight()
        x = max(20, (sw - self.WIDTH) // 2)
        y = max(20, (sh - self.HEIGHT) // 2)
        self.root.geometry(f"{self.WIDTH}x{self.HEIGHT}+{x}+{y}")

        detected = detect_hogwarts_legacy_dir()
        default_dir = str(detected) if detected else r"C:\Program Files (x86)\Steam\steamapps\common\Hogwarts Legacy"

        self.var_game_dir = tk.StringVar(value=default_dir)
        self.var_firewall = tk.BooleanVar(value=True)
        self.var_ue4ss_cfg = tk.BooleanVar(value=True)

        self._build_ui()
        self._refresh_status()

    def _build_ui(self) -> None:
        outer = tk.Frame(self.root, bg=COLORS["bg"], padx=20, pady=16)
        outer.pack(fill="both", expand=True)

        # Header
        tk.Label(
            outer,
            text="HOGWARTS P2P CO-OP",
            fg=COLORS["gold"],
            bg=COLORS["bg"],
            font=("Segoe UI", 16, "bold"),
        ).pack(anchor="w")
        tk.Label(
            outer,
            text="One-Click Installer for Hogwarts Legacy (1–4 Player P2P Mod + F8 Overlay)",
            fg=COLORS["muted"],
            bg=COLORS["bg"],
            font=("Segoe UI", 9),
        ).pack(anchor="w", pady=(2, 14))

        # Game folder picker
        dir_box = tk.Frame(outer, bg=COLORS["panel"], padx=12, pady=10, highlightbackground=COLORS["border"], highlightthickness=1)
        dir_box.pack(fill="x", pady=(0, 10))

        tk.Label(
            dir_box,
            text="HOGWARTS LEGACY FOLDER",
            fg=COLORS["muted"],
            bg=COLORS["panel"],
            font=("Segoe UI", 8, "bold"),
        ).pack(anchor="w")

        row = tk.Frame(dir_box, bg=COLORS["panel"])
        row.pack(fill="x", pady=(4, 0))

        self.entry_dir = tk.Entry(
            row,
            textvariable=self.var_game_dir,
            bg=COLORS["input_bg"],
            fg=COLORS["text"],
            insertbackground=COLORS["gold"],
            relief="flat",
            highlightbackground=COLORS["border"],
            highlightcolor=COLORS["gold"],
            highlightthickness=1,
            font=("Consolas", 9),
        )
        self.entry_dir.pack(side="left", fill="x", expand=True, ipady=5, padx=(0, 8))
        self.entry_dir.bind("<KeyRelease>", lambda _e: self._refresh_status())

        tk.Button(
            row,
            text="Browse...",
            command=self._on_browse,
            bg=COLORS["panel_alt"],
            fg=COLORS["text"],
            activebackground=COLORS["border"],
            activeforeground=COLORS["text"],
            bd=0,
            font=("Segoe UI", 9, "bold"),
            cursor="hand2",
            padx=12,
            pady=5,
        ).pack(side="right")

        # Pre-flight Status Card
        status_box = tk.Frame(outer, bg=COLORS["panel"], padx=12, pady=10, highlightbackground=COLORS["border"], highlightthickness=1)
        status_box.pack(fill="x", pady=(0, 10))

        self.lbl_game_check = tk.Label(status_box, text="", bg=COLORS["panel"], font=("Segoe UI", 9), anchor="w")
        self.lbl_game_check.pack(fill="x", pady=1)

        ue4ss_row = tk.Frame(status_box, bg=COLORS["panel"])
        ue4ss_row.pack(fill="x", pady=1)
        self.lbl_ue4ss_check = tk.Label(ue4ss_row, text="", bg=COLORS["panel"], font=("Segoe UI", 9), anchor="w")
        self.lbl_ue4ss_check.pack(side="left")

        self.btn_get_ue4ss = tk.Button(
            ue4ss_row,
            text="Download UE4SS 3.0.1",
            command=lambda: webbrowser.open(UE4SS_RELEASES_URL),
            bg=COLORS["panel_alt"],
            fg=COLORS["blue"],
            activebackground=COLORS["border"],
            activeforeground=COLORS["blue"],
            bd=0,
            font=("Segoe UI", 8, "bold"),
            cursor="hand2",
            padx=8,
            pady=1,
        )

        self.lbl_mod_check = tk.Label(status_box, text="", bg=COLORS["panel"], font=("Segoe UI", 9), anchor="w")
        self.lbl_mod_check.pack(fill="x", pady=1)

        # Options
        opts_box = tk.Frame(outer, bg=COLORS["bg"])
        opts_box.pack(fill="x", pady=(0, 10))

        tk.Checkbutton(
            opts_box,
            text="Allow UDP ports 27777 & 27778 in Windows Firewall (required for LAN Co-op)",
            variable=self.var_firewall,
            bg=COLORS["bg"],
            fg=COLORS["text"],
            activebackground=COLORS["bg"],
            activeforeground=COLORS["text"],
            selectcolor=COLORS["input_bg"],
            font=("Segoe UI", 9),
        ).pack(anchor="w")

        tk.Checkbutton(
            opts_box,
            text="Configure UE4SS-settings.ini (recommended; backs up original)",
            variable=self.var_ue4ss_cfg,
            bg=COLORS["bg"],
            fg=COLORS["text"],
            activebackground=COLORS["bg"],
            activeforeground=COLORS["text"],
            selectcolor=COLORS["input_bg"],
            font=("Segoe UI", 9),
        ).pack(anchor="w")

        # Main Action Buttons
        btn_row = tk.Frame(outer, bg=COLORS["bg"])
        btn_row.pack(fill="x", pady=(2, 10))

        self.btn_install = tk.Button(
            btn_row,
            text="Install Mod",
            command=self._on_install,
            bg=COLORS["gold"],
            fg=COLORS["bg"],
            activebackground=COLORS["gold_hover"],
            activeforeground=COLORS["bg"],
            bd=0,
            font=("Segoe UI", 11, "bold"),
            cursor="hand2",
            pady=9,
        )
        self.btn_install.pack(side="left", fill="x", expand=True, padx=(0, 8))

        self.btn_uninstall = tk.Button(
            btn_row,
            text="Uninstall",
            command=self._on_uninstall,
            bg=COLORS["panel_alt"],
            fg=COLORS["red"],
            activebackground=COLORS["border"],
            activeforeground=COLORS["red"],
            bd=0,
            font=("Segoe UI", 10, "bold"),
            cursor="hand2",
            padx=16,
            pady=9,
        )
        self.btn_uninstall.pack(side="right")

        # Log Output
        log_frame = tk.Frame(outer, bg=COLORS["input_bg"], highlightbackground=COLORS["border"], highlightthickness=1)
        log_frame.pack(fill="both", expand=True, pady=(0, 10))

        self.txt_log = tk.Text(
            log_frame,
            height=7,
            bg=COLORS["input_bg"],
            fg=COLORS["muted"],
            font=("Consolas", 8),
            relief="flat",
            padx=8,
            pady=6,
            state="disabled",
            wrap="word",
        )
        self.txt_log.pack(fill="both", expand=True)

        # Bottom Row
        bottom = tk.Frame(outer, bg=COLORS["bg"])
        bottom.pack(fill="x")

        tk.Label(
            bottom,
            text="Save-safe. After installing, launch Hogwarts Legacy and press F8 in-game.",
            fg=COLORS["muted"],
            bg=COLORS["bg"],
            font=("Segoe UI", 8),
        ).pack(side="left")

    def _log(self, msg: str) -> None:
        self.txt_log.config(state="normal")
        self.txt_log.insert("end", msg + "\n")
        self.txt_log.see("end")
        self.txt_log.config(state="disabled")
        self.root.update_idletasks()

    def _on_browse(self) -> None:
        chosen = filedialog.askdirectory(
            title="Select your Hogwarts Legacy folder",
            initialdir=self.var_game_dir.get() if Path(self.var_game_dir.get()).exists() else "C:\\",
        )
        if chosen:
            self.var_game_dir.set(chosen)
            self._refresh_status()

    def _refresh_status(self) -> None:
        game_dir = Path(self.var_game_dir.get().strip())
        info = inspect_game_dir(game_dir)

        if info["valid_game"]:
            self.lbl_game_check.config(text="✓ Hogwarts Legacy folder detected", fg=COLORS["green"])
            self.btn_install.config(state="normal")
        else:
            self.lbl_game_check.config(
                text="✕ Game folder not found (select folder containing Phoenix\\Binaries\\Win64)",
                fg=COLORS["red"],
            )
            self.btn_install.config(state="disabled")

        if info["ue4ss_present"]:
            self.lbl_ue4ss_check.config(text="✓ UE4SS detected in Phoenix\\Binaries\\Win64", fg=COLORS["green"])
            self.btn_get_ue4ss.pack_forget()
        else:
            self.lbl_ue4ss_check.config(text="⚠ UE4SS 3.0.1 not detected yet (required to load Lua mods)", fg=COLORS["amber"])
            self.btn_get_ue4ss.pack(side="right")

        if info["mod_installed"]:
            self.lbl_mod_check.config(text="● HogwartsP2PCoop is installed (click to Update / Reinstall)", fg=COLORS["blue"])
            self.btn_install.config(text="Update / Reinstall Mod")
            self.btn_uninstall.config(state="normal")
        else:
            self.lbl_mod_check.config(text="○ HogwartsP2PCoop not installed yet", fg=COLORS["muted"])
            self.btn_install.config(text="Install Mod")
            self.btn_uninstall.config(state="disabled")

    def _on_install(self) -> None:
        game_dir = Path(self.var_game_dir.get().strip())
        self.txt_log.config(state="normal")
        self.txt_log.delete("1.0", "end")
        self.txt_log.config(state="disabled")

        ok, summary, _ = install_mod(
            src_root=self.src_root,
            game_dir=game_dir,
            configure_firewall=self.var_firewall.get(),
            configure_ue4ss=self.var_ue4ss_cfg.get(),
            log=self._log,
        )
        self._refresh_status()
        if ok:
            messagebox.showinfo(
                "Install Complete",
                f"{summary}\n\nNext step: Launch Hogwarts Legacy normally from Steam and press F8 in-game to Host, Join, or Scan Sessions!",
            )
        else:
            messagebox.showerror("Install Failed", summary)

    def _on_uninstall(self) -> None:
        game_dir = Path(self.var_game_dir.get().strip())
        if not messagebox.askyesno("Uninstall HogwartsP2PCoop", "Remove HogwartsP2PCoop mod files and Desktop shortcut?"):
            return
        ok, summary = uninstall_mod(game_dir, log=self._log)
        self._refresh_status()
        if ok:
            messagebox.showinfo("Uninstalled", summary)

    def _on_launch_overlay(self) -> None:
        if self.installed_overlay_bat and self.installed_overlay_bat.exists():
            try:
                os.startfile(str(self.installed_overlay_bat))
                self._log(f"Launched {self.installed_overlay_bat}")
            except Exception as exc:
                messagebox.showerror("Launch Failed", str(exc))

    def run(self) -> None:
        self.root.mainloop()


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="HogwartsP2PCoop One-Click Installer")
    parser.add_argument("--silent", action="store_true", help="Install headlessly into auto-detected or --game-dir path")
    parser.add_argument("--game-dir", type=Path, default=None, help="Target Hogwarts Legacy installation directory")
    parser.add_argument("--no-firewall", action="store_true", help="Skip Windows Firewall rule setup")
    args = parser.parse_args(argv)

    src_root = find_source_root()
    if args.silent:
        target = args.game_dir or detect_hogwarts_legacy_dir()
        if not target:
            print("Could not auto-detect Hogwarts Legacy. Pass --game-dir <path>.", file=sys.stderr)
            return 1
        ok, summary, _ = install_mod(src_root, target, configure_firewall=not args.no_firewall, log=print)
        print(summary)
        return 0 if ok else 1

    app = InstallerApp(src_root=src_root)
    app.run()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
