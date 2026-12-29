# Restore original Melty UE4SS config, MeltyNet/HogwartsLanCoop enabled.txt, and proxy state
$ErrorActionPreference = 'Stop'
$Win64 = 'C:\Program Files (x86)\Steam\steamapps\common\Hogwarts Legacy\Phoenix\Binaries\Win64'
$Win64Mods = Join-Path $Win64 'Mods'
$IniPath = Join-Path $Win64 'UE4SS-settings.ini'
$IniBak = Join-Path $Win64 'UE4SS-settings.ini.melty-bak'
$DwmOn = Join-Path $Win64 'dwmapi.dll'

foreach ($other in @('MeltyNet', 'HogwartsLanCoop')) {
    $en = Join-Path $Win64Mods "$other\enabled.txt"
    $bak = Join-Path $Win64Mods "$other\enabled.txt.melty-bak"
    if (Test-Path $bak) {
        Move-Item -Force -LiteralPath $bak -Destination $en
        Write-Output "Restored $other\enabled.txt"
    }
}
if (Test-Path $IniBak) {
    Copy-Item -Force -LiteralPath $IniBak -Destination $IniPath
    Write-Output "Restored original UE4SS-settings.ini"
}
if (Test-Path $DwmOn) {
    Remove-Item -Force -LiteralPath $DwmOn
    Write-Output "Removed active dwmapi.dll (dwmapi.dll.melty-off preserved)"
}
