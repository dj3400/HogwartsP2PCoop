@echo off
title HogwartsP2PCoop - F8 Host/Join Overlay
set MOD_DIR=%~dp0
set OVERLAY_PY=%MOD_DIR%Network\overlay.py
if not exist "%OVERLAY_PY%" set OVERLAY_PY=%MOD_DIR%..\Network\overlay.py

if not exist "%OVERLAY_PY%" (
    echo Could not find Network\overlay.py!
    pause
    exit /b 1
)

where pythonw >nul 2>nul
if %ERRORLEVEL%==0 (
    start "" pythonw "%OVERLAY_PY%"
) else (
    start "HogwartsP2PCoop F8 Overlay" python "%OVERLAY_PY%"
)
