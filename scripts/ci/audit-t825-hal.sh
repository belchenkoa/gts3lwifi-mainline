#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
AOSP="$BASE/aosp15"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
readonly HAL_ARTIFACT_DIR="$BASE/artifacts/hal-audit-$ID"
mkdir -p "$HAL_ARTIFACT_DIR" "$BASE/logs"
exec > >(tee "$BASE/logs/hal-audit-$ID.log") 2>&1
trap 'rc=$?; echo "HAL audit exit: $rc"; exit "$rc"' EXIT
cd "$AOSP"
for spec in health:3 thermal:2; do
  hal=${spec%:*}; ver=${spec#*:}
  dir="hardware/interfaces/$hal/aidl"
  test -d "$dir/aidl_api/android.hardware.$hal/$ver"
  mkdir -p "$HAL_ARTIFACT_DIR/$hal"
  cp -a "$dir/aidl_api/android.hardware.$hal/$ver" "$HAL_ARTIFACT_DIR/$hal/frozen-$ver"
  cp -a "$dir/default" "$HAL_ARTIFACT_DIR/$hal/reference"
  cp "$dir/Android.bp" "$HAL_ARTIFACT_DIR/$hal/interface.Android.bp"
  git -C "$dir" rev-parse HEAD > "$HAL_ARTIFACT_DIR/$hal/source-commit.txt"
  find "$HAL_ARTIFACT_DIR/$hal/frozen-$ver" -type f -name '*.aidl' -print | sort
done
# Extract actual reference service manifests and build rules for review.
find "$HAL_ARTIFACT_DIR" -name '*.xml' -exec grep -H -A5 -B2 '<hal' {} + || :
grep -nE 'name:|android.hardware.health-V[0-9]+-ndk' hardware/interfaces/health/aidl/default/Android.bp
# Compile the generated-interface reference Health service (not the hand-written
# v1 binder or the thermal example). No change to production vendor image.
(
  set +u
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j4 android.hardware.health-service.example
  get_build_var PRODUCT_OUT > "$HAL_ARTIFACT_DIR/product-out.txt"
)
TARGET="$(cat "$HAL_ARTIFACT_DIR/product-out.txt")/vendor"
[[ "$TARGET" = /* ]] || TARGET="$AOSP/$TARGET"
test -d "$HAL_ARTIFACT_DIR/health"
test -f "$TARGET/bin/hw/android.hardware.health-service.example"
cp "$TARGET/bin/hw/android.hardware.health-service.example" "$HAL_ARTIFACT_DIR/health/"
readelf -h "$HAL_ARTIFACT_DIR/health/android.hardware.health-service.example" | tee "$HAL_ARTIFACT_DIR/health/elf-header.txt"
grep -q AArch64 "$HAL_ARTIFACT_DIR/health/elf-header.txt"
readelf -d "$HAL_ARTIFACT_DIR/health/android.hardware.health-service.example" > "$HAL_ARTIFACT_DIR/health/elf-dynamic.txt"
# Kernel matrix inventory, without fabricating a new version or editing GSI.
cp -a hardware/interfaces/compatibility_matrices "$HAL_ARTIFACT_DIR/aosp-compatibility-matrices"
find "$HAL_ARTIFACT_DIR/aosp-compatibility-matrices" -name '*.xml' -exec grep -H '<kernel' {} + > "$HAL_ARTIFACT_DIR/kernel-matrix-entries.txt" || :
cp "$BASE/artifacts/kernel-47086905950-2/kernel.config" "$HAL_ARTIFACT_DIR/kernel.config"
cp "$ROOT/android/device-gts3/device.mk" "$ROOT/android/device-gts3/BoardConfig.mk" "$HAL_ARTIFACT_DIR/"
cp -a "$ROOT/android/device-gts3/hal/health" "$HAL_ARTIFACT_DIR/health/current-device"
cp -a "$ROOT/android/device-gts3/hal/samsung" "$HAL_ARTIFACT_DIR/samsung-current"
(cd "$HAL_ARTIFACT_DIR"; find . -type f ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
echo "Reference candidate compiled; runtime and VINTF are NOT approved."
