# Deploy HogwartsP2PCoop to both Hogwarts Legacy\Mods and Phoenix\Binaries\Win64\Mods
$ErrorActionPreference = 'Stop'

$SrcRoot = Split-Path -Parent $PSScriptRoot
$GameRoot = 'C:\Program Files (x86)\Steam\steamapps\common\Hogwarts Legacy'
$RootMods = Join-Path $GameRoot 'Mods'
$Win64 = Join-Path $GameRoot 'Phoenix\Binaries\Win64'
$Win64Mods = Join-Path $Win64 'Mods'

function Copy-ModFiles([string]$DestDir) {
    New-Item -ItemType Directory -Force -Path $DestDir | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $DestDir 'Scripts') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $DestDir 'Network') | Out-Null
    Copy-Item -Force -Path (Join-Path $SrcRoot 'Mod\HogwartsP2PCoop\enabled.txt') -Destination $DestDir
    Copy-Item -Force -Path (Join-Path $SrcRoot 'Mod\HogwartsP2PCoop\README.md') -Destination $DestDir
    Copy-Item -Force -Path (Join-Path $SrcRoot 'Mod\HogwartsP2PCoop\Scripts\*.lua') -Destination (Join-Path $DestDir 'Scripts')
    Copy-Item -Force -Path (Join-Path $SrcRoot 'Network\*.py') -Destination (Join-Path $DestDir 'Network')
    Copy-Item -Force -Path (Join-Path $SrcRoot 'Launcher\*.bat') -Destination $DestDir
}

# Deploy to user-requested Hogwarts Legacy\Mods AND UE4SS's actual Win64\Mods folder
Copy-ModFiles (Join-Path $RootMods 'HogwartsP2PCoop')
Copy-ModFiles (Join-Path $Win64Mods 'HogwartsP2PCoop')

# Deploy HLSplitProbe (Split-Screen v115 -> Tailscale P2P Online) to Win64\ue4ss\Mods\HLSplitProbe
$SplitSrc = Join-Path $SrcRoot 'Mod\HLSplitProbe'
$SplitDest = Join-Path $Win64 'ue4ss\Mods\HLSplitProbe'
if (Test-Path $SplitSrc) {
    New-Item -ItemType Directory -Force -Path $SplitDest | Out-Null
    Copy-Item -Recurse -Force -Path (Join-Path $SplitSrc '*') -Destination $SplitDest
    New-Item -ItemType Directory -Force -Path (Join-Path $SplitDest 'Network') | Out-Null
    Copy-Item -Force -Path (Join-Path $SrcRoot 'Network\*.py') -Destination (Join-Path $SplitDest 'Network')
}

# Remove mods.txt (PowerShell 5.1 UTF-8 BOM breaks UE4SS parser; enabled.txt is cleaner)
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $RootMods 'mods.txt')
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $Win64Mods 'mods.txt')

# Pause MeltyNet and HogwartsLanCoop so they don't conflict while testing HogwartsP2PCoop
foreach ($other in @('MeltyNet', 'HogwartsLanCoop')) {
    $en = Join-Path $Win64Mods "$other\enabled.txt"
    $bak = Join-Path $Win64Mods "$other\enabled.txt.melty-bak"
    if (Test-Path $en) {
        Move-Item -Force -LiteralPath $en -Destination $bak
    }
}

# Keep default ModsFolderPath (Win64\Mods) and enable HotReloadSystem = 1
$IniPath = Join-Path $Win64 'UE4SS-settings.ini'
$IniBak = Join-Path $Win64 'UE4SS-settings.ini.melty-bak'
if (-not (Test-Path $IniBak)) {
    Copy-Item -Force -Path $IniPath -Destination $IniBak
}
$iniText = Get-Content -Raw -LiteralPath $IniBak
$iniText = [regex]::Replace($iniText, '(?m)^ModsFolderPath\s*=.*$', 'ModsFolderPath =')
$iniText = [regex]::Replace($iniText, '(?m)^EnableHotReloadSystem\s*=.*$', 'EnableHotReloadSystem = 0')
$iniText = [regex]::Replace($iniText, '(?m)^MajorVersion\s*=.*$', 'MajorVersion = 4')
$iniText = [regex]::Replace($iniText, '(?m)^MinorVersion\s*=.*$', 'MinorVersion = 27')
$iniText = [regex]::Replace($iniText, '(?m)^bUseUObjectArrayCache\s*=.*$', 'bUseUObjectArrayCache = false')
Set-Content -LiteralPath $IniPath -Value $iniText -NoNewline

# Activate UE4SS proxy DLL in Win64 (keeping dwmapi.dll.melty-off intact)
$DwmOff = Join-Path $Win64 'dwmapi.dll.melty-off'
$DwmOn = Join-Path $Win64 'dwmapi.dll'
if ((Test-Path $DwmOff) -and (-not (Test-Path $DwmOn))) {
    Copy-Item -Force -LiteralPath $DwmOff -Destination $DwmOn
}

Write-Output "Deployed HogwartsP2PCoop to:"
Write-Output "  - $(Join-Path $RootMods 'HogwartsP2PCoop')"
Write-Output "  - $(Join-Path $Win64Mods 'HogwartsP2PCoop')"
Write-Output "UE4SS ModsFolderPath -> default (Win64\Mods), HotReloadSystem = 0"
Write-Output "Paused MeltyNet & HogwartsLanCoop (reversible via restore_melty.ps1)"
