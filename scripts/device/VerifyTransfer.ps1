# Windows-side immutable SMB/local transfer with SHA256 verification.
# Example: ./scripts/device/VerifyTransfer.ps1 -Source '\\oni-chan\t825-kits\kit-1' -ManifestSha256 '<64 hex>'
param([Parameter(Mandatory)][string]$Source,[Parameter(Mandatory)][string]$ManifestSha256,[string]$DestinationRoot='C:\T825-Device\kits')
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($ManifestSha256 -notmatch '^[a-fA-F0-9]{64}$'){throw 'Invalid SHA256'}
$expected=$ManifestSha256.ToLowerInvariant()
function HashFile([string]$path){(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()}
function Validate([string]$dir){
 $manifest=Join-Path $dir 'SHA256SUMS'
 if(-not (Test-Path -LiteralPath $manifest)){throw 'SHA256SUMS not found'}
 if((HashFile $manifest) -ne $expected){throw 'Manifest does not match trusted hash'}
 $names=@{}
 foreach($line in Get-Content -LiteralPath $manifest){
  if($line -notmatch '^([a-fA-F0-9]{64})  (.+)$'){throw "Bad manifest line"}
  $hash=$Matches[1].ToLowerInvariant();$name=$Matches[2]
  if($name -match '[\\/]' -or $name -in @('.','..') -or $names.ContainsKey($name)){throw 'Unexpected or duplicate entry'}
  $names[$name]=$true
  $full=Join-Path $dir $name
  if(-not (Test-Path -LiteralPath $full -PathType Leaf)){throw "Missing file: $name"}
  if((HashFile $full) -ne $hash){throw "Checksum mismatch: $name"}
 }
 foreach($name in @('boot-gts3llte.img','store.simg','provenance.txt','upstream-kit-SHA256SUMS')){
  if(-not $names.ContainsKey($name)){throw "Required file not in manifest: $name"}
 }
 $boot=Join-Path $dir 'boot-gts3llte.img'
 if((Get-Item -LiteralPath $boot).Length -gt 75497472){throw 'Boot too large'}
 $fs=[IO.File]::OpenRead($boot)
 try{$b=New-Object byte[] 8;[void]$fs.Read($b,0,8);if([Text.Encoding]::ASCII.GetString($b) -ne 'ANDROID!'){throw 'Invalid boot header'}}finally{$fs.Dispose()}
 $store=Join-Path $dir 'store.simg'
 $fs=[IO.File]::OpenRead($store)
 try{$b=New-Object byte[] 4;[void]$fs.Read($b,0,4);if([BitConverter]::ToString($b) -ne '3A-FF-26-ED'){throw 'Not Android sparse image'}}finally{$fs.Dispose()}
}
Validate $Source
New-Item -ItemType Directory -Force -Path $DestinationRoot | Out-Null
$dest=Join-Path $DestinationRoot $expected
if(Test-Path -LiteralPath $dest){Validate $dest;Write-Output "Already verified: $dest";exit 0}
$stage=Join-Path $DestinationRoot ("pending-"+[guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory -Force -Path $stage | Out-Null
& robocopy $Source $stage /E /Z /XJ /R:2 /W:2 /NP | Out-Null
if($LASTEXITCODE -ge 8){throw "robocopy error $LASTEXITCODE; partial stage retained"}
Validate $stage
Rename-Item -LiteralPath $stage -NewName $expected
@{manifestSha256=$expected;dir=$dest;validatedUtc=(Get-Date).ToUniversalTime().ToString('o')} |
 ConvertTo-Json | Set-Content -LiteralPath (Join-Path $DestinationRoot 'last-verified.json') -Encoding utf8
Write-Output "Verified and retained: $dest"
