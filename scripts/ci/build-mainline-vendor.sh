#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
AOSP="$BASE/aosp15"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
ART="$BASE/artifacts/vendor-$ID"
mkdir -p "$ART" "$BASE/logs" "$AOSP"
exec > >(tee "$BASE/logs/vendor-$ID.log" "$ART/build.log") 2>&1
trap 'rc=$?; echo "Vendor build exit: $rc"; exit "$rc"' EXIT
export PATH="$HOME/bin:/usr/bin:/bin:$PATH"
git -C "$ROOT" rev-parse HEAD > "$ART/source-commit.txt"
git -C "$ROOT" ls-tree -r HEAD > "$ART/project-tree.txt"
cp "$ROOT/android/device-gts3/manifests/gts3.xml" "$ART/local-manifest.xml"
free -h
df -h "$AOSP"
test "$(df -B1 --output=avail "$AOSP" | tail -1)" -ge 300000000000
for tool in repo git python3 meson ninja; do command -v "$tool"; done
python3 --version
meson --version
ninja --version
git --version
# Host disk check is explicit: guest VHD free space does not establish host free space.
if [[ ! -f "$BASE/host-storage-approved" ]]; then
  echo "Verify Windows VHD backing volume has at least 300 GB free, then create $BASE/host-storage-approved."
  exit 2
fi
cd "$AOSP"
repo init -u https://android.googlesource.com/platform/manifest -b android-15.0.0_r36 --depth=1
mkdir -p .repo/local_manifests
cp "$ART/local-manifest.xml" .repo/local_manifests/gts3.xml
repo sync -c -j"${SYNC_JOBS:-4}" --no-tags --fail-fast
repo manifest -r -o "$ART/resolved-manifest.xml"
mkdir -p device/samsung/gts3
rsync -a --delete "$ROOT/android/device-gts3/" device/samsung/gts3/
bash device/samsung/gts3/patches/apply.sh --check
bash device/samsung/gts3/patches/apply.sh
# AOSP envsetup is not nounset-safe.
set +u
source build/envsetup.sh
lunch aosp_gts3-bp1a-userdebug
m -j"${BUILD_JOBS:-4}" vendorimage
set -u
test -s out/target/product/gts3/vendor.img
cp out/target/product/gts3/vendor.img "$ART/vendor.img"
(cd "$ART"; sha256sum vendor.img resolved-manifest.xml local-manifest.xml source-commit.txt > SHA256SUMS)
echo "Raw vendor artifacts: $ART"
