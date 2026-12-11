# Stages only an ordinary file in Android shared storage. Never flashes.
[CmdletBinding()]
param(
    [string]$Serial = 'gts3gsi',
    [string]$AdbPath = 'C:\Temp\platform-tools\adb.exe',
    [string]$Kit = $PSScriptRoot
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $AdbPath -PathType Leaf)) { throw "ADB not found: $AdbPath" }
if ($Serial -notmatch '^[A-Za-z0-9._:-]+$') { throw 'Invalid ADB serial' }
$Image = Join-Path $Kit 'vendor.img'
$Ident = @{}
Get-Content -LiteralPath (Join-Path $Kit 'vendor-identities.txt') | ForEach-Object {
    if ($_ -match '^(old|new|bytes)=(.+)$') { $Ident[$Matches[1]] = $Matches[2] }
}
if ($Ident['new'] -notmatch '^[a-f0-9]{64}$' -or $Ident['bytes'] -notmatch '^[0-9]+$') { throw 'Invalid identity file' }
$Expected = $Ident['new'].ToLowerInvariant()
if ((Get-Item -LiteralPath $Image).Length -ne [int64]$Ident['bytes']) { throw 'Incorrect local vendor size' }
if ((Get-FileHash -LiteralPath $Image -Algorithm SHA256).Hash.ToLowerInvariant() -ne $Expected) { throw 'Local vendor SHA256 mismatch' }
function Read-Adb {
    param([string[]]$Arguments)
    $out = & $AdbPath -s $Serial @Arguments
    if ($LASTEXITCODE -ne 0) { throw "ADB failed: $($Arguments -join ' ')" }
    return (($out | Out-String).Trim())
}
if ((Read-Adb -Arguments @('get-state')) -ne 'device') { throw 'Device is not online' }
if ((Read-Adb -Arguments @('shell','getprop','sys.boot_completed')) -ne '1') { throw 'Wait for full Android boot' }
$Remote = '/sdcard/Download/T825-vendor19.img'
$Partial = "$Remote.partial"
Read-Adb -Arguments @('shell','mkdir','-p','/sdcard/Download') | Out-Null
Write-Host (Read-Adb -Arguments @('shell','df','-k','/sdcard/Download'))
Write-Host 'Keep the device awake during transfer. No firmware partitions will be written.'
& $AdbPath -s $Serial push $Image $Partial
if ($LASTEXITCODE -ne 0) { throw 'ADB push failed; do not boot update image' }
$RemoteHash = Read-Adb -Arguments @('shell','sha256sum',$Partial)
if (($RemoteHash -split '\s+')[0].ToLowerInvariant() -ne $Expected) { throw 'Remote hash mismatch; do not boot update image' }
Read-Adb -Arguments @('shell','mv','-f',$Partial,$Remote) | Out-Null
$FinalHash = Read-Adb -Arguments @('shell','sha256sum',$Remote)
if (($FinalHash -split '\s+')[0].ToLowerInvariant() -ne $Expected) { throw 'Final staged hash mismatch' }
Read-Adb -Arguments @('shell','sync') | Out-Null
Write-Host "STAGED AND VERIFIED: $Remote"
Write-Host 'Power off Android normally, then enter lk2nd fastboot manually.'
Write-Host 'This script does not reboot or flash anything.'
