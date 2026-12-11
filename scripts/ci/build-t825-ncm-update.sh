#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
ID="$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
A="$BASE/artifacts/fcm-audit-48769083330-1"
V="$BASE/artifacts/standalone-48757857652-1"
P="$BASE/artifacts/package-48142321498-1"
K="$BASE/artifacts/kernel-47892877596-1"
OLD="$BASE/artifacts/standalone-48153719831-1"
OUT="$BASE/artifacts/vendor-ncm-update-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/vendor-ncm-update-$ID.log" "$OUT/build.log") 2>&1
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
PREV="$BASE/artifacts/vendor-usb-update-48738273493-1"
(cd "$PREV"; sha256sum -c SHA256SUMS)
grep -Fxq "new=$OLDHASH" "$PREV/vendor-identities.txt"
grep -Fxq "old=19940a4ce675a8494ac3d7592203062436f11123c3e968fb68bdf8f6dabd00de" "$PREV/vendor-identities.txt"
test "$(cat "$OLD/source-commit.txt")" = 416022a69bacc8371a1bd43bab25c031e32d13a0
test "$(cat "$V/source-commit.txt")" = 32eca9ac871de081c4a9279ec08fd892a14cfad3
NEWHASH=$(sha256sum "$V/vendor.img" | cut -d' ' -f1)
SIZE=$(stat -c %s "$V/vendor.img")
test "$SIZE" -gt 0
test "$SIZE" -le 4294967296
for c in CONFIGFS_FS USB_GADGET USB_CONFIGFS USB_CONFIGFS_NCM INET; do grep -Eq "^CONFIG_$c=[ym]$" "$K/kernel.config"; done
e2fsck -fn "$V/vendor.img"
for c in MMC MMC_BLOCK MMC_SDHCI_MSM BLK_DEV_LOOP EXT4_FS; do grep -qx "CONFIG_$c=y" "$K/kernel.config"; done
W=$(mktemp -d "$BASE/vendor-ncm-update-$ID.XXXXXX")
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
# Include USB-specific module dependencies from the pinned package.
REL=$(cat "$K/kernel.release")
mkdir -p "$W/module-root/lib/modules"
tar -xf "$P/modules.tar" -C "$W/module-root/lib/modules"
test -d "$W/module-root/lib/modules/$REL"
depmod -b "$W/module-root" "$REL"
python3 - "$W/module-root/lib/modules/$REL" "$W/rd/lib/modules/$REL" "$OUT/ncm-modules.txt" <<'PY'
from pathlib import Path
import re,sys,shutil
src,dst,report=map(Path,sys.argv[1:])
deps={}
for line in (src/'modules.dep').read_text().splitlines():
    p,ds=line.split(':',1)
    deps[p]=ds.split()
def name(p):return Path(p).name.removesuffix('.ko').replace('-','_')
pattern=re.compile(r'^(dwc3.*|libcomposite|usb_f_ncm|u_ether|udc_core|phy_qcom_(qusb2|qmp_usb).*|s2mm005|.*sm5705.*|typec.*|usb_role_switch|roles|configfs)$')
selected=set()
def visit(p):
    if p in selected:return
    assert p in deps,p
    selected.add(p)
    for d in deps[p]:visit(d)
for p in deps:
    if pattern.fullmatch(name(p)):visit(p)
for p in sorted(selected):
    target=dst/p;target.parent.mkdir(parents=True,exist_ok=True)
    shutil.copyfile(src/p,target)
for n in ('modules.builtin','modules.builtin.modinfo','modules.order'):
    if (src/n).is_file():shutil.copyfile(src/n,dst/n)
report.write_text('\n'.join(sorted(selected))+'\n')
print('USB module closure:',len(selected))
PY
depmod -b "$W/rd" "$REL"
# Prefer existing GNU cross compiler, otherwise build with AOSP clang
# and the checked-in NDK sysroot. No sudo or host package installation.
SRC="$ROOT/scripts/ci/t825-ncm-receive.c"
DEST="$W/rd/bin/t825-receive"
if command -v aarch64-linux-gnu-gcc >/dev/null && printf 'int main(void){return 0;}\n' | aarch64-linux-gnu-gcc -static -x c - -o "$W/cross-probe"; then
    aarch64-linux-gnu-gcc -static -O2 -Wall -Wextra -Werror "$SRC" -o "$DEST"
    echo "Receiver compiler: GNU cross compiler"
else
    AOSP="$BASE/aosp15"
    # AOSP's Soong NDK sysroot is assembled from prebuilts/ndk.
    # Resolve clang and sysroot from this exact local checkout.
    mapfile -t clangs < <(find "$AOSP/prebuilts/clang/host/linux-x86" -mindepth 3 -maxdepth 3 -path '*/bin/clang' | sort -V -r)
    mapfile -t roots < <(find "$AOSP/prebuilts/ndk" "$AOSP/out/soong/ndk" -type d -name sysroot 2>/dev/null | sort -u)
    # Some AOSP tags ship the NDK headers and libraries without a
    # sysroot directory name. Discover roots by their target crt object.
    while IFS= read -r crt; do
        root=$(dirname "$(dirname "$(dirname "$(dirname "$crt")")")")
        roots+=("$root")
    done < <(find "$AOSP/prebuilts/ndk" "$AOSP/out/soong/ndk" -type f -path '*/aarch64-linux-android/*/crtbegin_static.o' 2>/dev/null)
    built=0
    for clang in "${clangs[@]}"; do
        [ -x "$clang" ] || continue
        for root in "${roots[@]}"; do
            [ -f "$root/usr/include/stdio.h" ] || continue
            [ -d "$root/usr/lib/aarch64-linux-android/29" ] || continue
            if "$clang" --target=aarch64-linux-android29 --sysroot="$root" -fuse-ld=lld -static -O2 -Wall -Wextra -Werror "$SRC" -o "$DEST"; then
                echo "Receiver compiler: $clang; sysroot: $root"
                built=1
                break 2
            fi
        done
    done
    if [ "$built" != 1 ]; then
        # Soong also supports a static bionic executable natively, but
        # do not modify its tree or recompile vendor as a fallback.
        echo "No usable local Android NDK static sysroot; inspecting available paths"
        printf 'clang: %s\n' "${clangs[@]}"
        printf 'sysroot: %s\n' "${roots[@]}"
        exit 1
    fi
fi
readelf -h -l "$W/rd/bin/t825-receive" > "$OUT/receiver-elf.txt"
grep -q AArch64 "$OUT/receiver-elf.txt"
! grep -q INTERP "$OUT/receiver-elf.txt"
cp "$ROOT/scripts/ci/t825-ncm-receive.c" "$OUT/"
MK="$BASE/aosp15/system/tools/mkbootimg/mkbootimg.py"
for mode in update rollback; do
  sed -e "s/@OLD@/$OLDHASH/g" -e "s/@NEW@/$NEWHASH/g" -e "s/@SIZE@/$SIZE/g" -e "s/@MODE@/$mode/g" "$ROOT/scripts/ci/t825-ncm-update-init.sh" > "$W/rd/init"
  chmod 755 "$W/rd/init"
  sh -n "$W/rd/init"
  cp "$W/rd/init" "$OUT/$mode-init.txt"
  (cd "$W/rd"; find . | cpio -o -H newc -R 0:0 --quiet | gzip -9) > "$W/$mode.gz"
  python3 "$MK" --kernel "$W/kernel" --ramdisk "$W/$mode.gz" --cmdline 'console=tty0 clk_ignore_unused pd_ignore_unused msm.separate_gpu_kms=1 sysctl.kernel.firmware_config.ignore_sysfs_fallback=1 printk.devkmsg=on panic=10 loglevel=4 log_buf_len=8M' --base 0x80000000 --kernel_offset 0x00008000 --ramdisk_offset 0x02200000 --tags_offset 0x02000000 --second_offset 0x00f00000 --pagesize 4096 --output "$OUT/boot-gts3llte-ncm-vendor-$mode.img"
  python3 - "$OUT/boot-gts3llte-ncm-vendor-$mode.img" <<'PY'
import pathlib,sys
p=pathlib.Path(sys.argv[1])
assert p.stat().st_size<=75497472
with p.open('rb') as f: assert f.read(8)==b'ANDROID!'
PY
done
cp --reflink=auto --sparse=always "$V/vendor.img" "$OUT/vendor.img"
cp "$V/boot-gts3llte.img" "$OUT/boot-gts3llte-audio-sensors.img"
printf 'old=%s\nnew=%s\nbytes=%s\n' "$OLDHASH" "$NEWHASH" "$SIZE" > "$OUT/vendor-identities.txt"
cp "$ROOT/scripts/ci/T825-SendVendorNcm.ps1" "$OUT/"
sha256sum "$A/SHA256SUMS" "$V/SHA256SUMS" "$P/SHA256SUMS" "$OLD/SHA256SUMS" "$PREV/SHA256SUMS" > "$OUT/input-manifests.txt"
(cd "$OUT"; sha256sum vendor.img boot-*.img *-init.txt vendor-identities.txt input-manifests.txt ncm-modules.txt receiver-elf.txt t825-ncm-receive.c T825-SendVendorNcm.ps1 > SHA256SUMS; sha256sum -c SHA256SUMS)
echo "Offline USB NCM vendor20 update kit: $OUT"
