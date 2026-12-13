#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
BASE="$HOME/android/mainline"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# CI runs on the dedicated packaging runner; local invocation is opt-in.
export AUTO_INSTALL_DEPS="${AUTO_INSTALL_DEPS:-${GITHUB_ACTIONS:+1}}"

K="$BASE/artifacts/kernel-49152979011-1"
V="$BASE/artifacts/vendor-49153088806-1"
AOSP="$BASE/aosp15"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
OUT="$BASE/artifacts/package-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/package-$ID.log") 2>&1
trap 'rc=$?; echo "Packaging exit: $rc"; exit "$rc"' EXIT
(cd "$K"; sha256sum -c SHA256SUMS > "$OUT/kernel-check.log")
(cd "$V"; sha256sum -c SHA256SUMS > "$OUT/vendor-check.log")
# Intermediate boot/module package: FCM runs after final standalone assembly.
test "$(cat "$K/source-commit.txt")" = "448bee6a44064e88eb12ad279ce0fb49c175c7eb"
test "$(cat "$V/source-commit.txt")" = "d46e2ec14bfdb6360e5092eb4217bee92c6e818e"
cp "$K/source-commit.txt" "$OUT/kernel-source-commit.txt"
cp "$V/source-commit.txt" "$OUT/raw-vendor-source-commit.txt"
printf 'kernel=%s\nvendor=%s\n' "$K" "$V" > "$OUT/package-inputs.txt"
printf '%s\n' 'PENDING: no FCM approval until exact standalone image audit' > "$OUT/fcm-status.txt"
sha256sum "$K/SHA256SUMS" "$V/SHA256SUMS" > "$OUT/input-manifest-SHA256SUMS"
mapfile -t sources < <(find "$BASE/kernel" -maxdepth 2 -type d -path "$BASE/kernel/build-49152979011-1.*/linux-7.3.1")
test "${#sources[@]}" = 1
cmp "${sources[0]}/.config" "$K/kernel.config"
grep -Fxq "Build exit: 0; workspace: $(dirname "${sources[0]}")" "$BASE/logs/kernel-49152979011-1.log"
export T825_KERNEL_SOURCE="${sources[0]}"
python3 "$ROOT/scripts/ci/cleanup-mainline.py" prior
REL=$(cat "$K/kernel.release")
test -d "$K/modules/lib/modules/$REL"
DTB=$(find "$K/dtbs" -name msm8996-samsung-gts3llte.dtb -type f)
test -f "$DTB"
W=$(mktemp -d "$BASE/package-$ID.XXXXXX")
echo "Workspace: $W"
UPSTREAM=29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba
# Persistent commit-addressed object cache; private checkout for local patches.
CACHE="$BASE/inputs/gsi-upstream.git"
mkdir -p "$BASE/inputs"
if [[ ! -d "$CACHE" ]]; then git init --bare -q "$CACHE"; fi
if ! git --git-dir="$CACHE" cat-file -e "$UPSTREAM^{commit}" 2>/dev/null; then
  for attempt in 1 2 3; do
    if timeout 600 git --git-dir="$CACHE" -c http.version=HTTP/1.1 -c http.lowSpeedLimit=1024 -c http.lowSpeedTime=90 fetch --depth=1 https://github.com/wh1ter0z3/gts3lwifi-mainline.git "$UPSTREAM"; then
      break
    fi
    echo "Upstream fetch attempt $attempt failed" >&2
    if [[ "$attempt" = 3 ]]; then exit 128; fi
    sleep $((attempt * 10))
  done
fi
git --git-dir="$CACHE" cat-file -e "$UPSTREAM^{commit}"
git --git-dir="$CACHE" update-ref "refs/heads/pinned-$UPSTREAM" "$UPSTREAM"
git --git-dir="$CACHE" fsck --connectivity-only --no-dangling
git init -q "$W/upstream"
git -C "$W/upstream" fetch --depth=1 "$CACHE" "refs/heads/pinned-$UPSTREAM"
git -C "$W/upstream" checkout --detach FETCH_HEAD
test "$(git -C "$W/upstream" rev-parse HEAD)" = "$UPSTREAM"
G="$W/upstream/gsi"
for cmd in dtc cpio gzip readelf file curl python3 tar e2fsck resize2fs debugfs; do command -v "$cmd"; done
# The official BusyBox binary must be supplied or obtained from the Ubuntu
# signed package index. Download only; never install an ARM package on x86.
BB="${BUSYBOX_ARM64:-$BASE/inputs/busybox-arm64}"
if [[ ! -s "$BB" ]]; then
  mkdir -p "$W/busybox"
  cd "$W/busybox"
  # Ubuntu's ARM64 archive is separate from amd64; use a private apt index.
  mkdir -p lists/partial cache/archives/partial
  echo 'deb [arch=arm64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://ports.ubuntu.com/ubuntu-ports jammy main universe' > sources.list
  opts=(-o "Dir::Etc::sourcelist=$PWD/sources.list" -o Dir::Etc::sourceparts=- -o "Dir::State::lists=$PWD/lists" -o "Dir::Cache=$PWD/cache" -o APT::Architecture=arm64 -o APT::Architectures=arm64)
  apt-get "${opts[@]}" update
  apt-get "${opts[@]}" download busybox-static:arm64
  dpkg-deb -x busybox-static_*_arm64.deb extracted
  BB="$PWD/extracted/bin/busybox"
fi
readelf -h "$BB" | grep -q AArch64
if readelf -l "$BB" | grep -q INTERP; then echo "BusyBox must be static"; exit 1; fi
# Provision a fixed NDK release, without sudo or system-wide changes.
# Official Android NDK r27c release metadata (Linux x86_64):
# https://github.com/android/ndk/wiki/Home/24fe2d7ee3591346e0e8ae615977a15c0a4fba40
NDK="${ANDROID_NDK_HOME:-$BASE/inputs/android-ndk-r27c}"
NDK_REV=27.2.12479018
NDK_SHA1=090e8083a715fdb1a3e402d0763c388abb03fb4e
NDK_SIZE=663987688
NDK_URL=https://dl.google.com/android/repository/android-ndk-r27c-linux.zip
ndk_valid() {
  [[ -x "$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android33-clang" && -f "$NDK/source.properties" ]] &&
  grep -Eq '^Pkg\.Revision[[:space:]]*=[[:space:]]*27\.2\.12479018[[:space:]]*$' "$NDK/source.properties"
}
if ! ndk_valid; then
  if [[ -n "${ANDROID_NDK_HOME:-}" || -e "$NDK" ]]; then
    echo "Existing NDK is invalid or incompatible: $NDK; refusing to overwrite." >&2
    exit 2
  fi
  if [[ "${AUTO_INSTALL_DEPS:-0}" != 1 ]]; then
    echo "NDK r27c missing; enable AUTO_INSTALL_DEPS=1." >&2
    exit 2
  fi
  command -v unzip
  mkdir -p "$BASE/inputs/downloads"
  ZIP="$BASE/inputs/downloads/android-ndk-r27c-linux.zip"
  verify_ndk_zip() {
    [[ -f "$1" && "$(stat -c %s "$1")" == "$NDK_SIZE" ]] &&
    printf '%s  %s\n' "$NDK_SHA1" "$1" | sha1sum -c -
  }
  if ! verify_ndk_zip "$ZIP"; then
    echo "Downloading official Android NDK r27c"
    curl --fail --location --retry 3 --connect-timeout 30 --speed-limit 1024 --speed-time 180 --output "$ZIP.partial" "$NDK_URL"
    verify_ndk_zip "$ZIP.partial"
    mv -f "$ZIP.partial" "$ZIP"
  fi
  STAGE=$(mktemp -d "$BASE/inputs/ndk-stage.XXXXXX")
  unzip -q "$ZIP" -d "$STAGE"
  test -x "$STAGE/android-ndk-r27c/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android33-clang"
  mv -T "$STAGE/android-ndk-r27c" "$NDK"
  rmdir "$STAGE"
fi
ndk_valid
cat "$NDK/source.properties" | tee "$OUT/ndk-source.properties"
printf '%s\n' "$NDK_URL" "$NDK_SHA1" "$NDK_SIZE" > "$OUT/ndk-release.txt"
NDK="$NDK" sh "$G/dhcpd/build.sh"
NDK="$NDK" sh "$G/bdaddr/build.sh"
for f in "$G/dhcpd/gsi-dhcpd" "$G/bdaddr/gts3-bdaddr"; do
  readelf -h "$f" | grep -q AArch64
  if readelf -l "$f" | grep -q INTERP; then exit 1; fi
done
MK="$AOSP/system/tools/mkbootimg/mkbootimg.py"
test -f "$MK"
# Fix the observed BusyBox swapon incompatibility in the private upstream checkout.
python3 - "$G/ramdisk/init" <<'PY'
import sys
from pathlib import Path
p=Path(sys.argv[1]); s=p.read_text()
old="swapon -p 32767 /dev/zram0"
assert s.count(old)==1
p.write_text(s.replace(old,"swapon /dev/zram0"))
PY
sh -n "$G/ramdisk/init"
git -C "$W/upstream" diff -- gsi/ramdisk/init > "$OUT/zram-fix.diff"
# No watchdog DT modification; no VKMS.
MKBOOTIMG="$MK" BUSYBOX="$BB" USB=android sh "$G/tools/mkgsiboot.sh" "$K/Image.gz" "$DTB" - "$OUT/boot-gts3llte.img"
# T825-only experimental touch correction; preserve the normal ZRAM-only boot.
bash "$ROOT/scripts/ci/build-t825-touch-v23.sh" "$W" "$DTB" "$OUT"
MKBOOTIMG="$MK" BUSYBOX="$BB" USB=android sh "$G/tools/mkgsiboot.sh" "$K/Image.gz" "$W/t825-touch.dtb" - "$OUT/boot-gts3llte-touch-zram.img"
python3 - "$OUT/boot-gts3llte-touch-zram.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: h=f.read(4096)
assert h[:8]==b'ANDROID!'
assert b'gsi.usb=android' in h
assert os.path.getsize(p)<=75497472
PY
# Separate diagnostic boot: same kernel, DTB and ramdisk, USB NCM instead of Android USB.
MKBOOTIMG="$MK" BUSYBOX="$BB" USB=net sh "$G/tools/mkgsiboot.sh" "$K/Image.gz" "$DTB" - "$OUT/boot-gts3llte-debug.img"
python3 - "$OUT/boot-gts3llte-debug.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,"rb") as f: h=f.read(4096)
assert h[:8]==b"ANDROID!"
assert b"gsi.usb=net" in h and b"gsi.usb=android" not in h
assert os.path.getsize(p)<=75497472
print("Diagnostic boot header, NCM cmdline and T825 boot capacity OK")
PY
python3 - "$OUT/boot-gts3llte.img" <<'PY'
import sys,struct,os
with open(sys.argv[1],"rb") as f:
    h=f.read(4096)
assert h[:8]==b"ANDROID!"
k,_,r=struct.unpack_from("<III",h,8)
assert k>0 and r>0 and os.path.getsize(sys.argv[1])>=4096+k+r
print("Boot header and payload sizes OK")
PY
# Combined experiment: preserve baseline and touch/ZRAM-only control.
bash "$ROOT/scripts/ci/build-t825-wifi.sh" "$G" "$V/vendor.img" "$BASE/inputs" "$OUT"
MKBOOTIMG="$MK" BUSYBOX="$BB" USB=android sh "$G/tools/mkgsiboot.sh" "$K/Image.gz" "$W/t825-touch.dtb" - "$OUT/boot-gts3llte-touch-zram-wifi.img"
python3 - "$OUT/boot-gts3llte-touch-zram-wifi.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: h=f.read(4096)
assert h[:8]==b"ANDROID!" and b"gsi.usb=android" in h
assert os.path.getsize(p)<=75497472
PY
# Audio registration candidate, retaining all hardware-confirmed fixes.
bash "$ROOT/scripts/ci/build-t825-audio.sh" "$G" "$K" "$OUT" "$REL"
MKBOOTIMG="$MK" BUSYBOX="$BB" USB=android sh "$G/tools/mkgsiboot.sh" "$K/Image.gz" "$W/t825-touch.dtb" - "$OUT/boot-gts3llte-audio.img"
python3 - "$OUT/boot-gts3llte-audio.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: h=f.read(4096)
assert h[:8]==b"ANDROID!" and b"gsi.usb=android" in h
assert os.path.getsize(p)<=75497472
PY
# Sensors candidate, retaining audio experiment and confirmed fixes.
bash "$ROOT/scripts/ci/build-t825-sensors.sh" "$G" "$K" "$OUT" "$REL"
MKBOOTIMG="$MK" BUSYBOX="$BB" USB=android sh "$G/tools/mkgsiboot.sh" "$K/Image.gz" "$W/t825-touch.dtb" - "$OUT/boot-gts3llte-audio-sensors.img"
python3 - "$OUT/boot-gts3llte-audio-sensors.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: h=f.read(4096)
assert h[:8]==b"ANDROID!" and b"gsi.usb=android" in h
assert os.path.getsize(p)<=75497472
PY
cp "$G/bdaddr/gts3-bdaddr" "$OUT/"
cp "$BB" "$OUT/busybox-arm64"
cp "$G/vendor-overlay/bin/gsi-login" "$OUT/"
# Preserve the original vendor image. Stage modules as an uncompressed tree.
mkdir -p "$W/modules"
cp -a "$K/modules/lib/modules/$REL" "$W/modules/"
find "$W/modules" -type l \( -name build -o -name source \) -delete
while IFS= read -r -d '' f; do zstd -d --rm "$f"; done < <(find "$W/modules" -name '*.ko.zst' -print0)
while IFS= read -r -d '' f; do xz -d "$f"; done < <(find "$W/modules" -name '*.ko.xz' -print0)
bash "$ROOT/scripts/ci/build-t825-maintenance.sh" "$W" "$G" "$K/Image.gz" "$DTB" "$MK" "$BB" "$OUT" "$REL"
tar -C "$W/modules" -cf "$OUT/modules.tar" "$REL"
printf '%s\n' "$UPSTREAM" > "$OUT/gsi-source-commit.txt"
printf '%s\n' "$REL" > "$OUT/kernel.release"
printf '%s\n' "$V/vendor.img" > "$OUT/vendor-input.txt"
(cd "$OUT"; sha256sum boot-gts3llte.img boot-gts3llte-audio-sensors.img sensors-init.diff sensors-module-evidence.txt boot-gts3llte-audio.img audio-init.diff audio-module-evidence.txt boot-gts3llte-touch-zram-wifi.img wifi-init.diff wifi-vendor-evidence.txt wifi-input-status.txt boot-gts3llte-touch-zram.img touch-dtb.diff touch-source-evidence.txt boot-gts3llte-debug.img boot-gts3llte-maintenance.img boot-gts3llte-repair.img boot-gts3llte-integrity.img integrity-init.txt repair-init.txt maintenance-dependencies.txt maintenance-init.txt maintenance-modules.txt zram-fix.diff gts3-bdaddr busybox-arm64 gsi-login modules.tar gsi-source-commit.txt kernel.release vendor-input.txt ndk-source.properties ndk-release.txt package-inputs.txt fcm-status.txt kernel-source-commit.txt raw-vendor-source-commit.txt input-manifest-SHA256SUMS > SHA256SUMS; sha256sum -c SHA256SUMS)
cd "$ROOT"
python3 "$ROOT/scripts/ci/cleanup-mainline.py" package-current "$W" "$OUT"
echo "Normal, diagnostic, read-only maintenance and separately named repair boot candidates prepared. No device writes by CI."
