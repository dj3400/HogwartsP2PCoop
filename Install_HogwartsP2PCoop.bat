@echo off
title HogwartsP2PCoop - One-Click Installer
set ROOT_DIR=%~dp0
set INSTALLER_PY=%ROOT_DIR%Installer\installer.py

if not exist "%INSTALLER_PY%" (
    echo Could not find Installer\installer.py!
    pause
    exit /b 1
)

where pythonw >nul 2>nul
if %ERRORLEVEL%==0 (
    start "" pythonw "%INSTALLER_PY%"
    exit /b 0
)

where python >nul 2>nul
if %ERRORLEVEL%==0 (
    start "HogwartsP2PCoop Installer" python "%INSTALLER_PY%"
    exit /b 0
)

echo Python 3.10+ is required to run HogwartsP2PCoop and its installer.
echo Download Python from: https://www.python.org/downloads/
echo Make sure to check "Add Python to PATH" during Python setup.
pause
exit /b 1
