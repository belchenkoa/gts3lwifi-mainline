# T825 physical runner: strictly read-only until recovery approval is implemented.
# Requires Windows PowerShell 7+, adb/fastboot at C:\Temp\platform-tools.
param(
 [ValidateSet('host','preflight','diagnostics','smoke','reboot','flash')][string]$Mode='preflight',
 [string]$OutputDir='device-output',
 [int]$BootWaitSeconds=240,
 [string]$KitDir='',
 [string]$ManifestSha256='',
 [string]$Approval=''
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($PSVersionTable.PSVersion.Major -lt 7){throw 'PowerShell 7+ is required'}
$Serial='9fa7fa31'
$PlatformTools='C:\Temp\platform-tools'
$LocalLogs='C:\T825-Device\logs'
New-Item -ItemType Directory -Force -Path $OutputDir,$LocalLogs | Out-Null
$Report=[ordered]@{utc=(Get-Date).ToUniversalTime().ToString('o');mode=$Mode;device='unknown';status='failed';checks=@{};unavailable=@()}
function Run([string]$Tool,[string[]]$Arguments,[int]$Seconds=30,[bool]$AllowFailure=$false) {
 $exe=Join-Path $PlatformTools "$Tool.exe"
 if(-not (Test-Path -LiteralPath $exe -PathType Leaf)){throw "Tool unavailable: $exe"}
 $psi=[Diagnostics.ProcessStartInfo]::new($exe)
 $psi.UseShellExecute=$false
 $psi.CreateNoWindow=$true
 $psi.RedirectStandardOutput=$true
 $psi.RedirectStandardError=$true
 foreach($a in $Arguments){[void]$psi.ArgumentList.Add($a)}
 $p=[Diagnostics.Process]::new();$p.StartInfo=$psi
 try {
  if(-not $p.Start()){throw "Cannot start $Tool"}
  $stdout=$p.StandardOutput.ReadToEndAsync()
  $stderr=$p.StandardError.ReadToEndAsync()
  if(-not $p.WaitForExit($Seconds*1000)){
   $p.Kill($true);$p.WaitForExit();throw "$Tool timeout ($Seconds s)"
  }
  $txt=([string]$stdout.GetAwaiter().GetResult()+"`n"+[string]$stderr.GetAwaiter().GetResult()).Trim()
  if($p.ExitCode -ne 0 -and -not $AllowFailure){throw "$Tool failed: exit $($p.ExitCode), $txt"}
  return [pscustomobject]@{code=$p.ExitCode;text=$txt}
 } finally {$p.Dispose()}
}
function ADB([string[]]$a,[int]$secs=30,[bool]$allow=$false){
 return Run 'adb' (@('-s',$Serial)+$a) $secs $allow
}
function FB([string[]]$a,[int]$secs=30,[bool]$allow=$false){
 return Run 'fastboot' (@('-s',$Serial)+$a) $secs $allow
}
function Identify {
 $ad=(Run 'adb' @('devices') 15).text
 $fb=(Run 'fastboot' @('devices') 15).text
 $adRows=@($ad -split "\r?\n" | Where-Object {$_ -match '^\S+\s+(device|recovery|sideload|offline|unauthorized)\b'})
 $fbRows=@($fb -split "\r?\n" | Where-Object {$_ -match '^\S+\s+fastboot\b'})
 $other=@($adRows+$fbRows | Where-Object {$_ -notmatch "^$([regex]::Escape($Serial))\s+"})
 if($other.Count){throw 'Unexpected other USB Android device'}
 $a=@($adRows | Where-Object {$_ -match "^$([regex]::Escape($Serial))\s+"})
 $f=@($fbRows | Where-Object {$_ -match "^$([regex]::Escape($Serial))\s+"})
 if($a.Count+$f.Count -gt 1){throw 'Ambiguous device state'}
 if($f.Count){
  $compat=(FB @('getvar','lk2nd:compatible')).text
  if($compat -notmatch '(?m)^\s*(?:\(bootloader\)\s*)?lk2nd:compatible:\s*samsung,gts3llte\s*$'){throw 'Not T825 lk2nd'}
  $sn=(FB @('getvar','serialno') 15 $true).text
  if($sn -match '(?im)^\s*(?:\(bootloader\)\s*)?serialno:\s*(\S+)' -and $Matches[1] -ne $Serial){throw 'Fastboot serial mismatch'}
  return 'fastboot'
 }
 if($a.Count){
  $state=($a[0] -split '\s+')[1]
  if($state -notin @('device','recovery')){throw "ADB authorization/state: $state"}
  $model=(ADB @('shell','getprop','ro.product.model') 20 $true).text.Trim()
  if($model -ne 'SM-T825'){throw "ADB model mismatch: $model"}
  $sn=(ADB @('get-serialno')).text.Trim()
  if($sn -ne $Serial){throw 'ADB serial mismatch'}
  return $state
 }
 return 'absent'
}
function Partition([string]$name) {
 if($name -notin @('boot','userdata')){throw 'Partition not permitted'}
 $raw=(FB @('getvar',"partition-size:$name")).text
 $match=[regex]::Match($raw,"(?im)^\s*(?:\(bootloader\)\s*)?partition-size:$name\s*:\s*(0x[0-9a-f]+|[0-9]+)")
 if(-not $match.Success){throw "Partition size missing: $name"}
 $v=$match.Groups[1].Value
 if($v.StartsWith('0x')){return [Convert]::ToInt64($v.Substring(2),16)}
 return [long]::Parse($v)
}
function Save([object]$obj,[string]$path){
 $obj | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath $path -Encoding utf8
}
function Capture([string]$path,[string[]]$args,[int]$secs=35){
 try {
  $r=ADB $args $secs $true
  $r.text | Set-Content -LiteralPath (Join-Path $RunFolder $path) -Encoding utf8
  if($r.code -ne 0){$Report.unavailable+=("$path (exit "+$r.code+")")}
  else {$Report.checks[$path]='saved'}
 }catch{$Report.unavailable+="$path (unavailable)"}
}
$RunFolder=''
try {
 $Report.checks.identity=[Security.Principal.WindowsIdentity]::GetCurrent().Name
 $Report.checks.adb=(Run 'adb' @('version') 15).text.Split([char]10)[0]
 $Report.checks.fastboot=(Run 'fastboot' @('--version') 15 $true).text.Split([char]10)[0]
 $Report.device=Identify
 if($Mode -eq 'host'){
  $Report.checks.usb=@(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object {$_.FriendlyName -match 'ADB|Fastboot|Samsung|Android'} | Select-Object -ExpandProperty Status)
  $Report.status='completed'
 } elseif($Mode -eq 'preflight'){
  if($Report.device -eq 'absent'){throw 'USB device not found under runner identity'}
  if($Report.device -eq 'fastboot'){
   $Report.checks.bootSize=Partition 'boot'
   $Report.checks.userdataSize=Partition 'userdata'
   if($Report.checks.bootSize -ne 75497472 -or $Report.checks.userdataSize -ne 26226966016){throw 'Unexpected partition geometry'}
   $Report.checks.lk2nd=(FB @('getvar','version')).text
  }else{
   $Report.checks.bootCompleted=(ADB @('shell','getprop','sys.boot_completed') 15 $true).text.Trim()
  }
  $Report.status='verified'
 } elseif($Mode -eq 'diagnostics'){
  $RunFolder=Join-Path $LocalLogs ("diag-"+(Get-Date -Format 'yyyyMMdd-HHmmss')+"-"+[guid]::NewGuid().ToString('n'))
  New-Item -ItemType Directory -Force -Path $RunFolder | Out-Null
  if($Report.device -in @('device','recovery')){
   Capture 'getprop.txt' @('shell','getprop')
   Capture 'logcat-all.txt' @('logcat','-d','-b','all','-v','threadtime') 100
   Capture 'dmesg.txt' @('shell','dmesg')
   Capture 'dumpsys.txt' @('shell','dumpsys') 120
   Capture 'hal-services.txt' @('shell','service','list')
   Capture 'hal-lshal.txt' @('shell','lshal')
   Capture 'vintf.txt' @('shell','ls -l /vendor/etc/vintf /system/etc/vintf 2>&1; getprop | grep -Ei "vintf|vndk|treble"')
   Capture 'selinux.txt' @('shell','getenforce; dmesg | grep -i "avc:" | tail -n 150')
   Capture 'tombstones.txt' @('shell','ls -l /data/tombstones /data/anr 2>&1')
   # Best-effort pull of crash artifacts. Never abort already collected evidence.
   foreach($pullPath in @('/data/tombstones','/sys/fs/pstore','/mnt/vendor/store/android/boot.prev.log')){
    $dest='boot-prev-file.log'
    if($pullPath -eq '/data/tombstones'){$dest='tombstones-files'}
    if($pullPath -eq '/sys/fs/pstore'){$dest='pstore-files'}
    try{
     $target=Join-Path $RunFolder $dest
     $result=ADB @('pull',$pullPath,$target) 60 $true
     if($result.code -eq 0){$Report.checks["pull:$dest"]='saved'}
     else{$Report.unavailable+="pull $dest unavailable or permission denied"}
    }catch{$Report.unavailable+="pull $dest unavailable"}
   }
   Capture 'vintf-selinux-logcat.txt' @('shell','logcat -d -b all | grep -Ei "vintf|avc: denied|selinux|hwservicemanager|servicemanager" | tail -n 400') 65
   Capture 'thermal-sysfs.txt' @('shell','for f in /sys/class/thermal/thermal_zone*/temp; do echo "$f"; cat "$f" 2>/dev/null; done')
   Capture 'pstore.txt' @('shell','cat /sys/fs/pstore/* 2>/dev/null')
   Capture 'previous-boot.txt' @('shell','cat /mnt/vendor/store/android/boot.prev.log 2>&1; cat /mnt/vendor/store/android/boot.log 2>&1')
   Capture 'gsi-init.txt' @('shell','dmesg | grep -i gsi-init')
   Capture 'gpu.txt' @('shell','ls -l /dev/dri /sys/class/drm; getprop | grep -i egl')
   Capture 'wifi.txt' @('shell','dumpsys','wifi')
   Capture 'bluetooth.txt' @('shell','dumpsys','bluetooth_manager')
   Capture 'audio.txt' @('shell','dumpsys','audio')
   Capture 'thermal.txt' @('shell','dumpsys','thermalservice')
   Capture 'memory-storage.txt' @('shell','cat /proc/meminfo; df -h; cat /proc/uptime')
  } elseif($Report.device -eq 'fastboot') {
   foreach($v in @('version','version-bootloader','lk2nd:compatible','partition-size:boot','partition-size:userdata')){
    try {(FB @('getvar',$v) 20 $true).text | Set-Content (Join-Path $RunFolder (($v -replace ':','-')+'.txt'))}
    catch {$Report.unavailable+="fastboot $v unavailable"}
   }
  }else{$Report.unavailable+='No authorized USB connection; no ADB logs'}
  $Report.checks.localLogFolder=$RunFolder
  $Report.status='partial-or-complete'
 } elseif($Mode -eq 'smoke'){
  if($Report.device -ne 'device'){throw 'ADB unavailable; no reboot is attempted'}
  $limit=(Get-Date).AddSeconds($BootWaitSeconds)
  $boot='0'
  $lastBootId=''
  $restarts=0
  $unavailable=0
  while((Get-Date) -lt $limit){
   try {
    $bootId=(ADB @('shell','cat','/proc/sys/kernel/random/boot_id') 12 $true).text.Trim()
    if($bootId -match '^[a-fA-F0-9-]{36}$'){
     if($lastBootId -and ($bootId -ne $lastBootId)){$restarts=$restarts+1}
     $lastBootId=$bootId
    }
   } catch {
    $unavailable=$unavailable+1
   }
   $Report.checks.observedKernelRestarts=$restarts
   if($restarts -ge 2){throw 'Bootloop observed: multiple kernel boot IDs'}
   try {
    $boot=(ADB @('shell','getprop','sys.boot_completed') 15 $true).text.Trim()
   } catch {
    $boot='unavailable'
    $unavailable=$unavailable+1
   }
   if($boot -eq '1'){break}
   Start-Sleep -Seconds 5
  }
  $Report.checks.usbAdbProbeFailures=$unavailable
  if($boot -ne '1'){throw 'Boot timeout; bootloop possible but not independently proven'}
  $Report.checks.kernel=(ADB @('shell','uname','-r')).text.Trim()
  $Report.checks.sdk=(ADB @('shell','getprop','ro.build.version.sdk')).text.Trim()
  foreach($p in @('init.svc.audioserver','init.svc.wificond','ro.hardware.egl')){
   $Report.checks[$p]=(ADB @('shell','getprop',$p) 20 $true).text.Trim()
  }
  $Report.status='boot-completed'
 } elseif($Mode -eq 'reboot'){
  if($Approval -cne "REBOOT-SM-T825-$Serial"){throw 'Reboot requires explicit serial-bound approval'}
  if($Report.device -eq 'device'){
   [void](ADB @('reboot') 25)
  }elseif($Report.device -eq 'fastboot'){
   [void](FB @('reboot') 25)
  }else{throw 'Reboot requires verified ADB or lk2nd fastboot'}
  $Report.status='reboot-command-sent'
 } elseif($Mode -eq 'flash'){
  if($Report.device -ne 'fastboot'){throw 'Flash denied: not lk2nd'}
  if($ManifestSha256 -notmatch '^[a-f0-9]{64}$' -or $Approval -cne "FLASH-SM-T825-$Serial-$ManifestSha256"){throw 'Flash denied: approval or checksum mismatch'}
  throw 'FLASH DISABLED: restoration, device-specific backup, stock firmware and manual authorization gates are unverified. No writes performed.'
 }
}catch{
 $Report.unavailable+='Operation failed or incomplete'
 $Report.checks.privateError=$_.Exception.Message
 $Report.status='failed'
 Write-Warning 'Device operation failed; error details retained in local private report'
}finally{
 # Public report contains no serial, props, USB identifiers, or raw logs.
 $bootSizeValue=$null; $userdataSizeValue=$null
 if($Report.checks.Contains('bootSize')){$bootSizeValue=$Report.checks['bootSize']}
 if($Report.checks.Contains('userdataSize')){$userdataSizeValue=$Report.checks['userdataSize']}
 Save ([ordered]@{mode=$Mode;device=$Report.device;status=$Report.status;bootSize=$bootSizeValue;userdataSize=$userdataSizeValue;unavailableCount=$Report.unavailable.Count}) (Join-Path $OutputDir 'public-summary.json')
 $private=Join-Path $LocalLogs ("report-"+(Get-Date -Format 'yyyyMMdd-HHmmss')+"-"+[guid]::NewGuid().ToString('n')+'.json')
 Save $Report $private
}
if($Report.status -eq 'failed'){exit 2}
Write-Output "T825 $Mode status: $($Report.status). Private report: $private"
){
     if($lastBootId -and $id -ne $lastBootId){$restarts++}
     $lastBootId=$id
    }
   }catch{$unavailable++}
   $Report.checks.observedKernelRestarts=$restarts
   if($restarts -ge 2){throw 'Bootloop observed: multiple kernel boot IDs'}
   try{$boot=(ADB @('shell','getprop','sys.boot_completed') 15 $true).text.Trim()}
   catch{$boot='unavailable';$unavailable++}
   if($boot -eq '1'){break}
   Start-Sleep -Seconds 5
  }while((Get-Date) -lt $limit)
  $Report.checks.usbAdbProbeFailures=$unavailable
  if($boot -ne '1'){throw 'Boot timeout; bootloop possible but not independently proven'}
  $Report.checks.kernel=(ADB @('shell','uname','-r')).text.Trim()
  $Report.checks.sdk=(ADB @('shell','getprop','ro.build.version.sdk')).text.Trim()
  foreach($p in @('init.svc.audioserver','init.svc.wificond','ro.hardware.egl')){
   $Report.checks[$p]=(ADB @('shell','getprop',$p) 20 $true).text.Trim()
  }
  $Report.status='boot-completed'
 } elseif($Mode -eq 'flash'){
  if($Report.device -ne 'fastboot'){throw 'Flash denied: not lk2nd'}
  if($ManifestSha256 -notmatch '^[a-f0-9]{64}$' -or $Approval -cne "FLASH-SM-T825-$Serial-$ManifestSha256"){throw 'Flash denied: approval or checksum mismatch'}
  throw 'FLASH DISABLED: restoration, device-specific backup, stock firmware and manual authorization gates are unverified. No writes performed.'
 }
}catch{
 $Report.unavailable+='Operation failed or incomplete'
 $Report.checks.privateError=$_.Exception.Message
 $Report.status='failed'
 Write-Warning 'Device operation failed; error details retained in local private report'
}finally{
 # Public report contains no serial, props, USB identifiers, or raw logs.
 $bootSizeValue=$null; $userdataSizeValue=$null
 if($Report.checks.Contains('bootSize')){$bootSizeValue=$Report.checks['bootSize']}
 if($Report.checks.Contains('userdataSize')){$userdataSizeValue=$Report.checks['userdataSize']}
 Save ([ordered]@{mode=$Mode;device=$Report.device;status=$Report.status;bootSize=$bootSizeValue;userdataSize=$userdataSizeValue;unavailableCount=$Report.unavailable.Count}) (Join-Path $OutputDir 'public-summary.json')
 $private=Join-Path $LocalLogs ("report-"+(Get-Date -Format 'yyyyMMdd-HHmmss')+"-"+[guid]::NewGuid().ToString('n')+'.json')
 Save $Report $private
}
if($Report.status -eq 'failed'){exit 2}
Write-Output "T825 $Mode status: $($Report.status). Private report: $private"
