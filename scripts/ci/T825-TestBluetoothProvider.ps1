param([string]$Serial="gts3gsi", [switch]$Apply, [switch]$RestoreSystem)
$ErrorActionPreference='Stop'
if ($Apply -and $RestoreSystem) { throw 'Choose one mode' }
$adb = Join-Path (Get-Location) 'adb.exe'
if (!(Test-Path $adb)) { throw 'Run in platform-tools directory' }
function ReadProp([string]$p) { (& $adb -s $Serial shell getprop $p | Out-String).Trim() }
$before = ReadProp 'persist.bluetooth.system_audio_hal.enabled'
Write-Host "Current system_audio_hal.enabled=$before"
& $adb -s $Serial shell service list | Select-String 'IBluetoothAudioProviderFactory|IModule/bluetooth'
if ($Apply -or $RestoreSystem) {
    $desired = if ($RestoreSystem) { 'true' } else { 'false' }
    & $adb -s $Serial shell su 0 setprop persist.bluetooth.system_audio_hal.enabled $desired
    if ($LASTEXITCODE -ne 0 -or (ReadProp 'persist.bluetooth.system_audio_hal.enabled') -ne $desired) { throw 'Property change not verified' }
    Write-Host "Property changed: $desired. System may restart audio services. Reconnect Bluetooth if necessary; verify music route. No automatic reboot."
    Write-Host "Restore original system provider using -RestoreSystem."
}
Write-Host "Software A2DP offload disabled: $(ReadProp 'persist.bluetooth.a2dp_offload.disabled')"
