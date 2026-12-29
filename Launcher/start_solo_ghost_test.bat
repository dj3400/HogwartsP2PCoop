@echo off
title HogwartsP2PCoop - SOLO Ghost Test Mode (Testing Only)
set MOD_DIR=%~dp0
echo Starting HogwartsP2PCoop Host + SOLO Ghost Test Peer (127.0.0.1:27777)...
echo NOTE: Ghost mode is ONLY for solo testing without a 2nd PC.
echo For real 2-4 player co-op, use start_host.bat and start_join.bat instead!
echo.
start "HogwartsP2PCoop Solo Ghost Host" python "%MOD_DIR%Network\p2p_daemon.py" --host --ghost --name Player1
echo Launching Hogwarts Legacy via Steam...
start "" "steam://rungameid/990080"
echo.
echo In-game hotkeys:
echo   F6  = [Solo Test] Toggle Ghost ON/OFF
echo   F7  = [Solo Test] Cycle Ghost mode (follow / orbit / mirror)
echo   F8  = Teleport to Peer 1 (or Summon Ghost in solo test)
echo   F9  = Log live P2P diagnostics
echo   F10 = [Solo Test] Toggle Ghost Combat Assist
echo   F11 = Rennervate Party Revive ping
pause
