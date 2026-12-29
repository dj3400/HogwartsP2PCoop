@echo off
title HogwartsP2PCoop - Host (1-4 Players P2P)
set MOD_DIR=%~dp0
set /p PNAME="Your Wizard Name [Player1]: "
if "%PNAME%"=="" set PNAME=Player1
echo.
echo Starting 1-4 Player P2P Host on UDP port 27777 (Ghost OFF)...
echo Share your LAN IP (printed below) or Tailscale/ZeroTier IP with up to 3 friends!
echo Friends run start_join.bat and connect to YOUR_IP:27777.
echo.
start "HogwartsP2PCoop P2P Host" python "%MOD_DIR%Network\p2p_daemon.py" --host --port 27777 --name "%PNAME%"
echo Launching Hogwarts Legacy via Steam...
start "" "steam://rungameid/990080"
pause
