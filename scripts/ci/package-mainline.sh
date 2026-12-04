#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
BASE="$HOME/android/mainline"
K="$BASE/artifacts/kernel-47086905950-2"
V="$BASE/artifacts/vendor-47345942035-1"
AOSP="$BASE/aosp15"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
OUT="$BASE/artifacts/package-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/package-$ID.log") 2>&1
trap 'rc=$?; echo "Packaging exit: $rc"; exit "$rc"' EXIT
(cd "$K"; sha256sum -c SHA256SUMS > "$OUT/kernel-check.log")
(cd "$V"; sha256sum -c SHA256SUMS > "$OUT/vendor-check.log")
REL=$(cat "$K/kernel.release")
test -d "$K/modules/lib/modules/$REL"
DTB=$(find "$K/dtbs" -name msm8996-samsung-gts3llte.dtb -type f)
test -f "$DTB"
W=$(mktemp -d "$BASE/package-$ID.XXXXXX")
echo "Workspace: $W"
UPSTREAM=29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba
git init -q "$W/upstream"
git -C "$W/upstream" fetch --depth=1 https://github.com/wh1ter0z3/gts3lwifi-mainline.git "$UPSTREAM"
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
# Use AOSP's already downloaded Clang and NDK sysroot, not a host compiler.
CLANG="$AOSP/prebuilts/clang/host/linux-x86/clang-r536225/bin/clang"
SYSROOT="$AOSP/prebuilts/ndk/current/platforms/android-33/arch-arm64"
# Modern AOSP prebuilts use a unified NDK sysroot instead.
if [[ ! -d "$SYSROOT/usr/include" ]]; then
  SYSROOT="$AOSP/prebuilts/ndk/current"
fi
# Prefer an installed NDK, otherwise obtain an official pinned revision.
NDK="${ANDROID_NDK_HOME:-$BASE/inputs/android-ndk-r27c}"
if [[ ! -x "$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android33-clang" ]]; then
  echo "Android NDK r27c required at $NDK (or set ANDROID_NDK_HOME)."
  echo "Official archive: https://dl.google.com/android/repository/android-ndk-r27c-linux.zip"
  exit 2
fi
NDK="$NDK" sh "$G/dhcpd/build.sh"
NDK="$NDK" sh "$G/bdaddr/build.sh"
for f in "$G/dhcpd/gsi-dhcpd" "$G/bdaddr/gts3-bdaddr"; do
  readelf -h "$f" | grep -q AArch64
  if readelf -l "$f" | grep -q INTERP; then exit 1; fi
done
MK="$AOSP/system/tools/mkbootimg/mkbootimg.py"
test -f "$MK"
# No watchdog DT modification on the first offline build; no VKMS.
MKBOOTIMG="$MK" BUSYBOX="$BB" USB=android sh "$G/tools/mkgsiboot.sh" "$K/Image.gz" "$DTB" - "$OUT/boot-gts3llte.img"
python3 - "$OUT/boot-gts3llte.img" <<'PY'
import sys,struct,os
with open(sys.argv[1],"rb") as f:
    h=f.read(4096)
assert h[:8]==b"ANDROID!"
k,_,r=struct.unpack_from("<III",h,8)
assert k>0 and r>0 and os.path.getsize(sys.argv[1])>=4096+k+r
print("Boot header and payload sizes OK")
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
tar -C "$W/modules" -cf "$OUT/modules.tar" "$REL"
printf '%s\n' "$UPSTREAM" > "$OUT/gsi-source-commit.txt"
printf '%s\n' "$REL" > "$OUT/kernel.release"
printf '%s\n' "$V/vendor.img" > "$OUT/vendor-input.txt"
(cd "$OUT"; sha256sum boot-gts3llte.img gts3-bdaddr busybox-arm64 gsi-login modules.tar gsi-source-commit.txt kernel.release vendor-input.txt > SHA256SUMS)
echo "Boot and integration inputs prepared. Standalone vendor assembly is not yet implemented; DO NOT FLASH."
