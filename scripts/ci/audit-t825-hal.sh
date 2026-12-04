#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
AOSP="$BASE/aosp15"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
OUT="$BASE/artifacts/hal-audit-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/hal-audit-$ID.log") 2>&1
trap 'rc=$?; echo "HAL audit exit: $rc"; exit "$rc"' EXIT
cd "$AOSP"
for spec in health:3 thermal:2; do
  hal=${spec%:*}; ver=${spec#*:}
  dir="hardware/interfaces/$hal/aidl"
  test -d "$dir/aidl_api/android.hardware.$hal/$ver"
  mkdir -p "$OUT/$hal"
  cp -a "$dir/aidl_api/android.hardware.$hal/$ver" "$OUT/$hal/frozen-$ver"
  cp -a "$dir/default" "$OUT/$hal/reference"
  cp "$dir/Android.bp" "$OUT/$hal/interface.Android.bp"
  git -C "$dir" rev-parse HEAD > "$OUT/$hal/source-commit.txt"
  find "$OUT/$hal/frozen-$ver" -type f -name '*.aidl' -print | sort
done
# Extract actual reference service manifests and build rules for review.
find "$OUT" -name '*.xml' -exec grep -H -A5 -B2 '<hal' {} + || :
grep -nE 'name:|android.hardware.health-V[0-9]+-ndk' hardware/interfaces/health/aidl/default/Android.bp
# Compile the generated-interface reference Health service (not the hand-written
# v1 binder or the thermal example). No change to production vendor image.
set +u
source build/envsetup.sh
lunch aosp_gts3-bp1a-userdebug
m -j4 android.hardware.health-service.example
set -u
TARGET="$AOSP/out/target/product/gts3/vendor"
# Some products choose a different PRODUCT_OUT directory.
PRODUCT_OUT=$(get_build_var PRODUCT_OUT)
TARGET="$PRODUCT_OUT/vendor"
test -f "$TARGET/bin/hw/android.hardware.health-service.example"
cp "$TARGET/bin/hw/android.hardware.health-service.example" "$OUT/health/"
readelf -h "$OUT/health/android.hardware.health-service.example" | tee "$OUT/health/elf-header.txt"
grep -q AArch64 "$OUT/health/elf-header.txt"
readelf -d "$OUT/health/android.hardware.health-service.example" > "$OUT/health/elf-dynamic.txt"
# Kernel matrix inventory, without fabricating a new version or editing GSI.
cp -a hardware/interfaces/compatibility_matrices "$OUT/aosp-compatibility-matrices"
find "$OUT/aosp-compatibility-matrices" -name '*.xml' -exec grep -H '<kernel' {} + > "$OUT/kernel-matrix-entries.txt" || :
cp "$BASE/artifacts/kernel-47086905950-2/kernel.config" "$OUT/kernel.config"
cp "$ROOT/android/device-gts3/device.mk" "$ROOT/android/device-gts3/BoardConfig.mk" "$OUT/"
cp -a "$ROOT/android/device-gts3/hal/health" "$OUT/health/current-device"
cp -a "$ROOT/android/device-gts3/hal/samsung" "$OUT/samsung-current"
(cd "$OUT"; find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
echo "Reference candidate compiled; runtime and VINTF are NOT approved."
