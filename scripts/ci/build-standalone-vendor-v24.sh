#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
K="$BASE/artifacts/kernel-49152979011-1"
V="$BASE/artifacts/vendor-49255518180-1"
PREV="$BASE/artifacts/standalone-49212459690-1"
BOOT_VENDOR="$BASE/artifacts/vendor-49153088806-1"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
PACKAGE_ID="${T825_PACKAGE_ID:-$ID}"
[[ "$PACKAGE_ID" =~ ^([0-9]+|local)-[0-9]+$ ]]
P="$BASE/artifacts/package-$PACKAGE_ID"
AOSP="$BASE/aosp15"
OUT="$BASE/artifacts/standalone-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/standalone-$ID.log" "$OUT/build.log") 2>&1
trap 'rc=$?; echo "Standalone exit: $rc"; exit "$rc"' EXIT
for t in python3 debugfs e2fsck resize2fs dumpe2fs depmod apt-get dpkg-deb xz zstd tar; do command -v "$t"; done
for item in "$K" "$V" "$P" "$PREV" "$BOOT_VENDOR"; do (cd "$item"; sha256sum -c SHA256SUMS > "$OUT/$(basename "$item")-check.log"); done
sha256sum -c "$P/input-manifest-SHA256SUMS"
cmp "$P/kernel-source-commit.txt" "$K/source-commit.txt"
grep -Fxq "kernel=$K" "$P/package-inputs.txt"
grep -Fxq "vendor=$BOOT_VENDOR" "$P/package-inputs.txt"
test "$(cat "$P/vendor-input.txt")" = "$BOOT_VENDOR/vendor.img"
test "$(cat "$K/source-commit.txt")" = "448bee6a44064e88eb12ad279ce0fb49c175c7eb"
test "$(cat "$V/source-commit.txt")" = "d3dae5a13d1dd9007f358e86de6ea30bafe1bf74"
test "$(cat "$PREV/source-commit.txt")" = "8c893b65ddd1ca5f1ffc12e2eeda6acc63080212"
cmp "$P/raw-vendor-source-commit.txt" "$BOOT_VENDOR/source-commit.txt"
cmp "$PREV/boot-gts3llte.img" "$P/boot-gts3llte-audio-sensors.img"
cmp "$PREV/kernel.release" "$K/kernel.release"
printf 'boot-package=%s\nraw-vendor=%s\nprevious-standalone=%s\n' "$P" "$V" "$PREV" > "$OUT/v24-inputs.txt"
# Package FCM evidence applies to old vendor only, not this new image.
printf '%s\n' "PENDING: exact integration kernel and standalone vendor require fresh VINTF audit." > "$OUT/fcm-status.txt"
sha256sum "$V/SHA256SUMS" > "$OUT/raw-vendor-manifest-SHA256SUMS"
cp "$V/source-commit.txt" "$OUT/raw-vendor-source-commit.txt"
cp "$P/kernel-source-commit.txt" "$P/package-inputs.txt" "$P/input-manifest-SHA256SUMS" "$OUT/"
sha256sum "$P/SHA256SUMS" > "$OUT/package-manifest-SHA256SUMS"
REL=$(cat "$K/kernel.release")
test "$REL" = "$(cat "$P/kernel.release")"
W=$(mktemp -d "$BASE/standalone-$ID.XXXXXX")
echo "Workspace: $W"
ST="$W/stage"
mkdir -p "$ST/lib/modules" "$ST/bin" "$ST/etc/modprobe.d" "$ST/firmware"
tar -xf "$P/modules.tar" -C "$ST/lib/modules"
test -d "$ST/lib/modules/$REL"
test -z "$(find "$ST/lib/modules" -name '*.ko.zst' -o -name '*.ko.xz' -o -name '*.ko.gz')"
# Rebuild the module indexes for the actual uncompressed files.
depmod -b "$ST" "$REL"
test -s "$ST/lib/modules/$REL/modules.dep"
test -s "$ST/lib/modules/$REL/modules.alias"
cp "$P/busybox-arm64" "$ST/bin/busybox"
cp "$P/gts3-bdaddr" "$P/gsi-login" "$ST/bin/"
printf '# No additional modprobe options for the initial standalone candidate.\n' > "$ST/etc/modprobe.d/gts3.conf"

# Obtain redistributable firmware from a private, signed Ubuntu archive index.
# No package is installed on the runner. Preserve the package versions and hashes.
FW="$W/firmware-packages"
mkdir -p "$FW/lists/partial" "$FW/cache/archives/partial"
cd "$FW"
cat > sources.list <<'EOF'
deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu jammy main restricted universe
deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu jammy-updates main restricted universe
EOF
opts=(-o "Dir::Etc::sourcelist=$PWD/sources.list" -o Dir::Etc::sourceparts=- -o "Dir::State::lists=$PWD/lists" -o "Dir::Cache=$PWD/cache" -o APT::Architecture=amd64 -o APT::Architectures=amd64 -o Acquire::Retries=3)
apt-get "${opts[@]}" update
apt-get "${opts[@]}" download linux-firmware wireless-regdb
mkdir extracted
for pkg in ./*.deb; do
  dpkg-deb -f "$pkg" Package Version >> "$OUT/firmware-package-versions.txt"
  sha256sum "$pkg" >> "$OUT/firmware-package-SHA256SUMS"
  dpkg-deb -x "$pkg" extracted
done
cmp "$OUT/firmware-package-versions.txt" "$PREV/firmware-package-versions.txt"
cmp "$OUT/firmware-package-SHA256SUMS" "$PREV/firmware-package-SHA256SUMS"
mkdir -p "$OUT/firmware-licenses"
for name in linux-firmware wireless-regdb; do
  if [[ -f "extracted/usr/share/doc/$name/copyright" ]]; then
    cp "extracted/usr/share/doc/$name/copyright" "$OUT/firmware-licenses/$name.txt"
  fi
done
python3 - "$FW/extracted" "$ST/firmware" <<'PY'
import os, shutil, subprocess, sys
from pathlib import Path
src, dst = map(Path, sys.argv[1:])
# Explicit allowlist from upstream mkvendor-standalone.sh; no stock partition data.
names = [
 "ath10k/QCA6174/hw3.0/firmware-6.bin",
 "ath10k/QCA6174/hw3.0/board-2.bin",
 "qca/rampatch_00440302.bin", "qca/nvm_00440302.bin",
 "qcom/a530_pfp.fw", "qcom/a530_pm4.fw", "qcom/a530v3_gpmu.fw2",
]
def copy_fw(name, candidates):
    target = dst / name
    target.parent.mkdir(parents=True, exist_ok=True)
    for candidate in candidates:
        for root in (src / "lib/firmware", src / "usr/lib/firmware"):
            for suffix in ("", ".zst", ".xz"):
                p = root / (candidate + suffix)
                if not p.is_file():
                    continue
                if not p.resolve().is_relative_to(src.resolve()):
                    raise RuntimeError("Firmware path escapes package: " + str(p))
                if suffix:
                    with target.open("wb") as out:
                        subprocess.run(["zstd" if suffix == ".zst" else "xz", "-dc", str(p)], stdout=out, check=True)
                else:
                    shutil.copyfile(p, target)
                if not target.stat().st_size:
                    raise RuntimeError("Empty firmware: " + name)
                print("Firmware:", name, "<-", p)
                return
    raise RuntimeError("Required redistributable firmware not found: " + name)
for name in names:
    copy_fw(name, [name])
# Ubuntu packages use alternative names for the regulatory database.
for suffix in (".upstream", ".debian", ""):
    db = "regulatory.db" + suffix
    sig = "regulatory.db.p7s" + suffix
    try:
        copy_fw("regulatory.db", [db])
        copy_fw("regulatory.db.p7s", [sig])
        break
    except RuntimeError:
        pass
else:
    raise RuntimeError("Matching regulatory.db and signature not found")
def link(name, target):
    p = dst / name
    p.parent.mkdir(parents=True, exist_ok=True)
    p.symlink_to(target)
for n in ("apnhlos", "modem", "system", "efs"):
    (dst / ".part" / n).mkdir(parents=True, exist_ok=True)
g = "qcom/msm8996/samsung/gts3"
def segments(directory, name, partition):
    parent = dst / directory
    for ext in ["mdt"] + [f"b{i:02d}" for i in range(32)]:
        target = dst / ".part" / partition / "image" / f"{name}.{ext}"
        link(f"{directory}/{name}.{ext}", os.path.relpath(target, parent))
for n in ("a530_zap", "venus", "slpi"):
    segments(g, n, "apnhlos")
for n in ("adsp", "modem"):
    segments(g, n, "modem")
for n in ("cmnlib", "cmnlib64", "skeymast", "dualfp", "authhat", "widevine"):
    segments(g + "/tz", n, "apnhlos")
for n in ("mba.mbn", "modem_pr"):
    link(g + "/" + n, "../../../../.part/modem/image/" + n)
link("ath10k/QCA6174/hw3.0/board.bin", "../../../.part/system/etc/firmware/bdwlan30.bin")
for n in ("samsung,gts3lwifi", "samsung,gts3llte"):
    link("qcom/sensors/sns.reg-" + n, "../../.part/efs/FactoryApp/sensors/sns.reg")
PY

# Use a private ext4 copy, never mount it or change the source artifact.
IMG="$OUT/vendor.img"
if [[ "$(od -An -tx1 -N4 "$V/vendor.img" | tr -d ' \n')" == 3aff26ed ]]; then
  SIMG="$AOSP/out/host/linux-x86/bin/simg2img"
  test -x "$SIMG"
  "$SIMG" "$V/vendor.img" "$IMG"
else
  cp --sparse=always "$V/vendor.img" "$IMG"
fi
e2fsck -fn "$IMG"
# Allocate adequate free blocks for the module and firmware payload; retain the
# 1 GiB partition size where possible. Any larger image is loop-layout only.
read -r blocksize freeblocks < <(dumpe2fs -h "$IMG" 2>/dev/null | awk '/^Block size:/ {b=$3} /^Free blocks:/ {f=$3} END {print b,f}')
need=$(( $(du -sb "$ST" | cut -f1) + 64*1024*1024 ))
free=$((blocksize*freeblocks))
if (( free < need )); then
  current=$(stat -c %s "$IMG")
  target=$(( ((current+need-free+67108863)/67108864)*67108864 ))
  echo "Growing standalone copy to $target bytes (loop layout only)"
  truncate -s "$target" "$IMG"
  resize2fs "$IMG"
fi
# Use the platform policy's explicit firmware type when it exists.
FW_CONTEXT=u:object_r:vendor_file:s0
if grep -R -qE '^/vendor/firmware[^[:space:]]*[[:space:]]+u:object_r:vendor_firmware_file:s0' "$AOSP/system/sepolicy"; then
  FW_CONTEXT=u:object_r:vendor_firmware_file:s0
fi
python3 "$ROOT/scripts/ci/standalone-overlay.py" "$IMG" "$ST" "$W" "$FW_CONTEXT"
e2fsck -fn "$IMG" | tee "$OUT/ext4-check.log"
cp "$P/boot-gts3llte-audio-sensors.img" "$OUT/boot-gts3llte.img"
# Assert the new vendor payload is actually present in the offline image.
for f in /apex/com.android.hardware.audio.apex /overlay/Gts3BrightnessOverlay.apk /lib64/android.hardware.sensors@2.1-gts3-iio-subhal.so /bin/gts3-audio-init.sh; do
  debugfs -R "stat $f" "$IMG" 2>&1 | tee -a "$OUT/new-vendor-payload.txt" | grep -q "Inode:"
done
cp "$P/gsi-source-commit.txt" "$OUT/"
printf '%s\n' "$REL" > "$OUT/kernel.release"
git -C "$ROOT" rev-parse HEAD > "$OUT/source-commit.txt"
printf '%s\n' "EXPERIMENTAL: new vendor not yet VINTF-audited or hardware-tested. No historical FCM verdict is carried forward. SELinux permissive and unencrypted data remain limitations. Do not flash." > "$OUT/STATUS.txt"
(cd "$OUT"; sha256sum vendor.img boot-gts3llte.img kernel.release gsi-source-commit.txt source-commit.txt firmware-package-versions.txt firmware-package-SHA256SUMS kernel-source-commit.txt package-inputs.txt input-manifest-SHA256SUMS package-manifest-SHA256SUMS raw-vendor-manifest-SHA256SUMS raw-vendor-source-commit.txt fcm-status.txt new-vendor-payload.txt v24-inputs.txt STATUS.txt > SHA256SUMS; sha256sum -c SHA256SUMS)
echo "Standalone vendor candidate: $OUT"
