#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
ID="$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT"
A="$BASE/artifacts/fcm-audit-$ID"
V="$BASE/artifacts/standalone-$ID"
P="$BASE/artifacts/package-48142321498-1"
K="$BASE/artifacts/kernel-47892877596-1"
NEWK="$BASE/artifacts/kernel-49152979011-1"
PACKAGE_ID="${T825_PACKAGE_ID:-$ID}"
[[ "$PACKAGE_ID" =~ ^([0-9]+|local)-[0-9]+$ ]]
NEWP="$BASE/artifacts/package-$PACKAGE_ID"
OLD="$BASE/artifacts/standalone-49212459690-1"
V21="$BASE/artifacts/standalone-48792964014-1"
PREV23="$BASE/artifacts/vendor-ncm-update-49212459690-1"
OUT="$BASE/artifacts/vendor-ncm-update-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/vendor-ncm-update-$ID.log" "$OUT/build.log") 2>&1
trap 'rc=$?; echo "Vendor update packaging exit: $rc"; exit "$rc"' EXIT
for d in "$A" "$V" "$P" "$K" "$OLD" "$NEWK" "$NEWP" "$V21" "$PREV23"; do (cd "$d"; sha256sum -c SHA256SUMS); done
if [[ -f "$A/mainline-policy-exit.txt" ]]; then
  test "$(cat "$A/mainline-policy-exit.txt")" = 0
  grep -qx COMPATIBLE "$A/mainline-policy-vintf.log"
else
  test "$(cat "$A/strict-vintf-exit.txt")" = 0
  grep -qx COMPATIBLE "$A/strict-vintf.log"
fi
grep -Fxq "vendor=$V" "$A/input-artifacts.txt"
grep -Fxq "kernel=$NEWK" "$A/input-artifacts.txt"
sha256sum -c "$A/final-input-manifests.txt"
cmp "$V/kernel-source-commit.txt" "$NEWK/source-commit.txt"
cmp "$V/boot-gts3llte.img" "$NEWP/boot-gts3llte-audio-sensors.img"
sha256sum -c "$V/package-manifest-SHA256SUMS"
cmp "$NEWP/kernel-source-commit.txt" "$NEWK/source-commit.txt"
grep -Fxq "raw-vendor=$BASE/artifacts/vendor-49255518180-1" "$V/v24-inputs.txt"
grep -Fxq "boot-package=$NEWP" "$V/v24-inputs.txt"
test "$(cat "$NEWP/raw-vendor-source-commit.txt")" = "d46e2ec14bfdb6360e5092eb4217bee92c6e818e"
grep -Fxq "kernel=$NEWK" "$NEWP/package-inputs.txt"
grep -Fxq "vendor=$BASE/artifacts/vendor-49153088806-1" "$NEWP/package-inputs.txt"
cmp "$OLD/kernel-source-commit.txt" "$NEWK/source-commit.txt"
cmp "$OLD/boot-gts3llte.img" "$NEWP/boot-gts3llte-audio-sensors.img"
cmp "$OLD/boot-gts3llte.img" "$V/boot-gts3llte.img"
cmp "$OLD/vendor.img" "$PREV23/vendor.img"
cmp "$OLD/boot-gts3llte.img" "$PREV23/boot-gts3llte-audio-sensors.img"
cmp "$V21/kernel-source-commit.txt" "$K/source-commit.txt"
cmp "$V21/boot-gts3llte.img" "$P/boot-gts3llte-audio-sensors.img"
test "$(cat "$NEWK/source-commit.txt")" = "448bee6a44064e88eb12ad279ce0fb49c175c7eb"
OLDHASH=$(sha256sum "$OLD/vendor.img" | cut -d' ' -f1)
V21HASH=$(sha256sum "$V21/vendor.img" | cut -d' ' -f1)
grep -Fxq "old=$V21HASH" "$PREV23/vendor-identities.txt"
grep -Fxq "new=$OLDHASH" "$PREV23/vendor-identities.txt"
PREV="$BASE/artifacts/vendor-ncm-update-48796587578-1"
V20="$BASE/artifacts/standalone-48757857652-1"
(cd "$V20"; sha256sum -c SHA256SUMS)
V20HASH=$(sha256sum "$V20/vendor.img" | cut -d' ' -f1)

(cd "$PREV"; sha256sum -c SHA256SUMS)
grep -Fxq "new=$V21HASH" "$PREV/vendor-identities.txt"
V19="$BASE/artifacts/standalone-48153719831-1"
(cd "$V19"; sha256sum -c SHA256SUMS)
V19HASH=$(sha256sum "$V19/vendor.img" | cut -d' ' -f1)
grep -Fxq "old=$V20HASH" "$PREV/vendor-identities.txt"
PREV20="$BASE/artifacts/vendor-ncm-update-48774911822-1"
(cd "$PREV20"; sha256sum -c SHA256SUMS)
grep -Fxq "old=$V19HASH" "$PREV20/vendor-identities.txt"
grep -Fxq "new=$V20HASH" "$PREV20/vendor-identities.txt"
test "$(cat "$V20/source-commit.txt")" = 32eca9ac871de081c4a9279ec08fd892a14cfad3
test "$(cat "$V19/source-commit.txt")" = 416022a69bacc8371a1bd43bab25c031e32d13a0
test "$(cat "$V21/source-commit.txt")" = 3743f08194261e991f453c765f6b4da9276f465e
test "$(cat "$OLD/source-commit.txt")" = 8c893b65ddd1ca5f1ffc12e2eeda6acc63080212
test "$(cat "$V/source-commit.txt")" = "$(git -C "$ROOT" rev-parse HEAD)"
test "$(cat "$V/raw-vendor-source-commit.txt")" = d3dae5a13d1dd9007f358e86de6ea30bafe1bf74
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
# Private cross-toolchain, using the same signed Ubuntu archive method
# already proven by the maintenance and standalone builders. No sudo.
SRC="$ROOT/scripts/ci/t825-ncm-receive-v24.c"
DEST="$W/rd/bin/t825-receive"
D="$W/cross-toolchain"
mkdir -p "$D"/{lists/partial,cache/archives/partial,root}
(
cd "$D"
printf '%s\n' \
  'deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu jammy main universe' \
  'deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu jammy-updates main universe' \
  'deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://security.ubuntu.com/ubuntu jammy-security main universe' > sources.list
# Do not let installed host package versions influence this private toolchain.
: > status
opts=(-o "Dir::Etc::sourcelist=$PWD/sources.list" -o Dir::Etc::sourceparts=- -o "Dir::State::lists=$PWD/lists" -o "Dir::State::status=$PWD/status" -o "Dir::Cache=$PWD/cache" -o APT::Architecture=amd64 -o APT::Architectures=amd64 -o Acquire::Retries=3)
apt-get "${opts[@]}" update
apt-get "${opts[@]}" download gcc-11-aarch64-linux-gnu cpp-11-aarch64-linux-gnu gcc-11-aarch64-linux-gnu-base binutils-aarch64-linux-gnu libgcc-11-dev-arm64-cross libc6-dev-arm64-cross libc6-arm64-cross linux-libc-dev-arm64-cross libgcc-s1-arm64-cross libisl23 libmpc3 libmpfr6 libgmp10 libzstd1 zlib1g binutils-common libbinutils libctf0 libctf-nobfd0
for pkg in *.deb; do dpkg-deb -x "$pkg" root; done
sha256sum *.deb > "$OUT/cross-toolchain-packages.txt"
)
R="$D/root"
CC="$R/usr/bin/aarch64-linux-gnu-gcc-11"
test -x "$CC"
export PATH="$R/usr/bin:$PATH"
export LD_LIBRARY_PATH="$R/usr/lib/x86_64-linux-gnu:$R/lib/x86_64-linux-gnu"
export GCC_EXEC_PREFIX="$R/usr/lib/gcc-cross/"
FLAGS=(--sysroot="$R" -B"$R/usr/lib/gcc-cross/aarch64-linux-gnu/11/" -B"$R/usr/aarch64-linux-gnu/bin/" -B"$R/usr/aarch64-linux-gnu/lib/" -isystem "$R/usr/aarch64-linux-gnu/include" -L"$R/usr/aarch64-linux-gnu/lib")
"$CC" --version
printf 'int main(void){return 0;}\n' | "$CC" "${FLAGS[@]}" -static -x c - -o "$W/cross-probe"
"$CC" "${FLAGS[@]}" -static -O2 -Wall -Wextra -Werror "$SRC" -o "$DEST"
unset GCC_EXEC_PREFIX LD_LIBRARY_PATH
readelf -h -l "$W/rd/bin/t825-receive" > "$OUT/receiver-elf.txt"
grep -q AArch64 "$OUT/receiver-elf.txt"
! grep -q INTERP "$OUT/receiver-elf.txt"
cp "$SRC" "$OUT/t825-ncm-receive.c"
MK="$BASE/aosp15/system/tools/mkbootimg/mkbootimg.py"
for mode in update rollback; do
  sed -e "s/@OLD@/$OLDHASH/g" -e "s/@NEW@/$NEWHASH/g" -e "s/@SIZE@/$SIZE/g" -e "s/@MODE@/$mode/g" -e "s/@V19@/$V19HASH/g" -e "s/@V20@/$V20HASH/g" -e "s/@V21@/$V21HASH/g" "$ROOT/scripts/ci/t825-ncm-update-init-v24.sh" > "$W/rd/init"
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
cp "$OLD/boot-gts3llte.img" "$OUT/boot-gts3llte-rollback-normal.img"
printf '%s\n' 'Experimental: V23-only exact-hash upgrade; use proven service kernel for update/rollback. Normal boot is byte-identical to V23. Rollback restores vendor23. Preserve original and V19/V20/V21 backups. No automatic flash. Original system and userdata images untouched.' > "$OUT/INSTALL-STATUS.txt"
printf 'old=%s\nnew=%s\nbytes=%s\n' "$OLDHASH" "$NEWHASH" "$SIZE" > "$OUT/vendor-identities.txt"
cp "$ROOT/scripts/ci/T825-SendVendorNcm-v24.ps1" "$OUT/T825-SendVendorNcm.ps1"
sha256sum "$A/SHA256SUMS" "$V/SHA256SUMS" "$P/SHA256SUMS" "$OLD/SHA256SUMS" "$PREV/SHA256SUMS" "$V19/SHA256SUMS" "$V20/SHA256SUMS" "$PREV20/SHA256SUMS" "$K/SHA256SUMS" "$NEWK/SHA256SUMS" "$NEWP/SHA256SUMS" "$V21/SHA256SUMS" "$PREV23/SHA256SUMS" > "$OUT/input-manifests.txt"
(cd "$OUT"; sha256sum vendor.img boot-*.img *-init.txt INSTALL-STATUS.txt vendor-identities.txt input-manifests.txt ncm-modules.txt receiver-elf.txt cross-toolchain-packages.txt t825-ncm-receive.c T825-SendVendorNcm.ps1 > SHA256SUMS; sha256sum -c SHA256SUMS)
echo "Offline USB NCM vendor24 update kit: $OUT"
