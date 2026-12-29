@echo off
title HogwartsP2PCoop - Join P2P Room (1-4 Players)
set MOD_DIR=%~dp0
echo Scanning LAN for open HogwartsP2PCoop P2P rooms...
python "%MOD_DIR%Network\p2p_daemon.py" --discover
echo.
set /p HOSTIP="Enter Host IP (e.g. 192.168.1.50 or Tailscale IP): "
if "%HOSTIP%"=="" (
    echo No Host IP entered. Exiting.
    pause
    exit /b 1
)
set /p PNAME="Your Wizard Name [Player2]: "
if "%PNAME%"=="" set PNAME=Player2
echo Connecting to %HOSTIP% as %PNAME%...
start "HogwartsP2PCoop P2P Client" python "%MOD_DIR%Network\p2p_daemon.py" --join "%HOSTIP%" --name "%PNAME%"
echo Launching Hogwarts Legacy via Steam...
start "" "steam://rungameid/990080"
pause
