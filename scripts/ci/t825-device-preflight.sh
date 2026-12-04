#!/usr/bin/env bash
# Read-only device checks. No flashing, erasing, unlocking or rebooting.
set -Eeuo pipefail
export LC_ALL=C
MODE="${1:-}"
SERIAL="${2:-}"
[[ -n "$SERIAL" ]] || { echo "Usage: $0 adb|fastboot SERIAL [output-dir]"; exit 2; }
OUT="${3:-t825-preflight-$(date -u +%Y%m%dT%H%M%SZ)}"
mkdir -p "$OUT"
case "$MODE" in
adb)
  command -v adb
  a=(adb -s "$SERIAL")
  "${a[@]}" get-state
  model=$("${a[@]}" shell getprop ro.product.model | tr -d '\r')
  [[ "$model" == SM-T825 ]] || { echo "Unexpected model: $model"; exit 2; }
  for p in ro.product.model ro.product.device ro.bootloader ro.boot.flash.locked ro.boot.verifiedbootstate ro.build.version.release ro.build.fingerprint; do
    printf '%s=' "$p"
    "${a[@]}" shell getprop "$p" | tr -d '\r'
  done | tee "$OUT/device-properties.txt"
  "${a[@]}" shell 'ls -l /dev/block/by-name /dev/block/bootdevice/by-name 2>/dev/null; df -h /data /system' > "$OUT/storage.txt" || :
  "${a[@]}" shell 'getprop sys.boot_completed; uname -a; cat /proc/meminfo' > "$OUT/runtime.txt" || :
  ;;
fastboot)
  command -v fastboot
  f=(fastboot -s "$SERIAL")
  "${f[@]}" getvar lk2nd:compatible 2>&1 | tee "$OUT/compatible.txt"
  grep -Eq '^lk2nd:compatible:[[:space:]]*samsung,gts3llte[[:space:]]*$' "$OUT/compatible.txt"
  for p in version version-bootloader partition-size:boot partition-size:userdata; do
    "${f[@]}" getvar "$p" 2>&1 | tee "$OUT/${p//:/-}.txt"
  done
  ;;
*) echo "Expected adb or fastboot mode"; exit 2;;
esac
echo "Read-only preflight completed; backup/recovery verification remains mandatory."
