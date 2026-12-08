# Controlled cleanup of PRIVATE diagnostic logs only; never touches verified kits.
param([ValidateRange(1,3650)][int]$OlderThanDays=30,[switch]$Execute)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root='C:\T825-Device\logs'
if(-not (Test-Path -LiteralPath $root -PathType Container)){
 Write-Output "Log root absent: $root"
 exit 0
}
$cutoff=(Get-Date).AddDays(-$OlderThanDays)
$items=@(Get-ChildItem -LiteralPath $root -Force | Where-Object {
 $_.Name -match '^(diag-|report-)' -and
 $_.LastWriteTime -lt $cutoff -and
 -not (($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
})
if($items.Count -eq 0){Write-Output 'No old diagnostic log items';exit 0}
foreach($item in $items){
 if((Split-Path -Parent $item.FullName) -ine $root){throw 'Safety refusal: path escaped designated logs root'}
 if($Execute){
  Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
  Write-Output "Removed old diagnostic log: $($item.Name)"
 }else{
  Write-Output "DRY-RUN: would remove $($item.FullName)"
 }
}
if(-not $Execute){Write-Output 'Dry-run only. Re-run with -Execute to delete listed old logs.'}
