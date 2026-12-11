#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
ID="$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
A="$BASE/artifacts/fcm-audit-48233728780-2"
V="$BASE/artifacts/standalone-48153719831-1"
P="$BASE/artifacts/package-48142321498-1"
K="$BASE/artifacts/kernel-47892877596-1"
OLD="$BASE/artifacts/standalone-48001045700-1"
OUT="$BASE/artifacts/vendor-usb-update-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/vendor-update-$ID.log" "$OUT/build.log") 2>&1
trap 'rc=$?; echo "Vendor update packaging exit: $rc"; exit "$rc"' EXIT
for d in "$A" "$V" "$P" "$K" "$OLD"; do (cd "$d"; sha256sum -c SHA256SUMS); done
test "$(cat "$A/mainline-policy-exit.txt")" = 0
grep -qx COMPATIBLE "$A/mainline-policy-vintf.log"
grep -Fxq "vendor=$V" "$A/input-artifacts.txt"
grep -Fxq "kernel=$K" "$A/input-artifacts.txt"
sha256sum -c "$A/final-input-manifests.txt"
cmp "$V/kernel-source-commit.txt" "$K/source-commit.txt"
cmp "$V/boot-gts3llte.img" "$P/boot-gts3llte-audio-sensors.img"
OLDHASH=$(sha256sum "$OLD/vendor.img" | cut -d' ' -f1)
test "$OLDHASH" = 19940a4ce675a8494ac3d7592203062436f11123c3e968fb68bdf8f6dabd00de
NEWHASH=$(sha256sum "$V/vendor.img" | cut -d' ' -f1)
SIZE=$(stat -c %s "$V/vendor.img")
test "$SIZE" -gt 0
e2fsck -fn "$V/vendor.img"
for c in MMC MMC_BLOCK MMC_SDHCI_MSM BLK_DEV_LOOP EXT4_FS; do grep -qx "CONFIG_$c=y" "$K/kernel.config"; done
W=$(mktemp -d "$BASE/vendor-update-$ID.XXXXXX")
trap 'rc=$?; echo "Vendor update packaging exit: $rc; workspace: $W"; exit "$rc"' EXIT
python3 - "$P/boot-gts3llte-maintenance.img" "$W" <<'PY'
import pathlib,struct,sys
p,w=map(pathlib.Path,sys.argv[1:])
b=p.read_bytes()
assert b[:8]==b'ANDROID!'
ks,ka,rs,ra,ss,sa,ta,page=struct.unpack_from('<8I',b,8)
assert page==4096 and ss==0 and ks>0 and rs>0
off=page+((ks+page-1)//page)*page
assert off+rs<=len(b)
(w/'kernel').write_bytes(b[page:page+ks])
(w/'ramdisk.gz').write_bytes(b[off:off+rs])
PY
mkdir "$W/rd"
(cd "$W/rd"; gzip -dc ../ramdisk.gz | cpio -id --quiet --no-absolute-filenames)
test -f "$W/rd/init"
test -x "$W/rd/bin/busybox"
test -x "$W/rd/bin/e2fsck"
test -x "$W/rd/bin/blkid"
# Check ARM64 BusyBox applet availability without executing on x86.
strings "$W/rd/bin/busybox" > "$W/busybox-strings.txt"
grep -Fx losetup "$W/busybox-strings.txt" > "$OUT/busybox-loop-evidence.txt"
grep -Fx sha256sum "$W/busybox-strings.txt" >> "$OUT/busybox-loop-evidence.txt"
MK="$BASE/aosp15/system/tools/mkbootimg/mkbootimg.py"
for mode in update rollback; do
  sed -e "s/@OLD@/$OLDHASH/g" -e "s/@NEW@/$NEWHASH/g" -e "s/@SIZE@/$SIZE/g" -e "s/@MODE@/$mode/g" "$ROOT/scripts/ci/t825-vendor-transaction-init.sh" > "$W/rd/init"
  chmod 755 "$W/rd/init"
  sh -n "$W/rd/init"
  cp "$W/rd/init" "$OUT/$mode-init.txt"
  (cd "$W/rd"; find . | cpio -o -H newc -R 0:0 --quiet | gzip -9) > "$W/$mode.gz"
  python3 "$MK" --kernel "$W/kernel" --ramdisk "$W/$mode.gz" --cmdline 'console=tty0 clk_ignore_unused pd_ignore_unused msm.separate_gpu_kms=1 sysctl.kernel.firmware_config.ignore_sysfs_fallback=1 printk.devkmsg=on panic=10 loglevel=4 log_buf_len=8M' --base 0x80000000 --kernel_offset 0x00008000 --ramdisk_offset 0x02200000 --tags_offset 0x02000000 --second_offset 0x00f00000 --pagesize 4096 --output "$OUT/boot-gts3llte-vendor-$mode.img"
  python3 - "$OUT/boot-gts3llte-vendor-$mode.img" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1])
assert p.stat().st_size<=75497472
with p.open('rb') as f: assert f.read(8)==b'ANDROID!'
PY
done
cp --reflink=auto --sparse=always "$V/vendor.img" "$OUT/vendor.img"
cp "$V/boot-gts3llte.img" "$OUT/boot-gts3llte-audio-sensors.img"
printf 'old=%s\nnew=%s\nbytes=%s\n' "$OLDHASH" "$NEWHASH" "$SIZE" > "$OUT/vendor-identities.txt"
cp "$ROOT/scripts/ci/T825-StageVendor.ps1" "$OUT/"
sha256sum "$A/SHA256SUMS" "$V/SHA256SUMS" "$P/SHA256SUMS" "$OLD/SHA256SUMS" > "$OUT/input-manifests.txt"
(cd "$OUT"; sha256sum vendor.img boot-*.img *-init.txt vendor-identities.txt input-manifests.txt busybox-loop-evidence.txt T825-StageVendor.ps1 > SHA256SUMS; sha256sum -c SHA256SUMS)
echo "Offline USB-staged vendor update kit: $OUT"
