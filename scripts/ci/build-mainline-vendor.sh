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
TOOLS="$BASE/vendor-tools"
REQ="$ROOT/scripts/ci/vendor-requirements.txt"
export PATH="$TOOLS/bin:$HOME/bin:/usr/bin:/bin:$PATH"
echo "::group::Vendor dependency preflight"
check_vendor_tools() {
  [[ -x "$TOOLS/bin/python" ]] || return 1
  "$TOOLS/bin/python" - "$REQ" <<'PY'
import sys
from importlib.metadata import version, PackageNotFoundError
from pathlib import Path
bad = []
for line in Path(sys.argv[1]).read_text().splitlines():
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    name, expected = line.strip().split("==", 1)
    try:
        actual = version(name)
    except PackageNotFoundError:
        actual = "missing"
    if actual != expected:
        bad.append(f"{name}: {actual}; required {expected}")
if bad:
    print("\n".join(bad))
    sys.exit(1)
import mesonbuild, jinja2, yaml, mako, ply
print("Pinned vendor Python dependencies OK")
PY
}
if ! check_vendor_tools; then
  if [[ "${AUTO_INSTALL_DEPS:-0}" != 1 ]]; then
    echo "Vendor tools missing or incompatible; set AUTO_INSTALL_DEPS=1 or install $REQ into $TOOLS." >&2
    exit 2
  fi
  if [[ ! -x "$TOOLS/bin/python" ]]; then
    /usr/bin/python3 -m venv "$TOOLS"
  fi
  "$TOOLS/bin/python" -m pip --disable-pip-version-check install --retries 3 --timeout 60 -r "$REQ"
  check_vendor_tools
fi
"$TOOLS/bin/python" -m pip check
"$TOOLS/bin/python" -m pip freeze > "$ART/vendor-python-packages.txt"
cp "$REQ" "$ART/vendor-requirements.txt"
echo "::endgroup::"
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
echo "Initializing AOSP manifest: $(date -Is)"
repo init -u https://android.googlesource.com/platform/manifest -b android-15.0.0_r36 --depth=1
mkdir -p .repo/local_manifests
cp "$ART/local-manifest.xml" .repo/local_manifests/gts3.xml
echo "::group::AOSP source synchronization"
# Keep the persistent checkout and retry transient network failures, never
# proceed to compilation with an incomplete sync.
export GIT_HTTP_LOW_SPEED_LIMIT=1024
export GIT_HTTP_LOW_SPEED_TIME=180
# The libcamera manifest project name changed when its upstream moved.
# Only repair the specific metadata mismatch, and only on the dedicated
# build checkout. Preserve any checked-out files before forcing the repair.
migration_log="$ART/libcamera-migration.log"
if ! repo sync -c -j1 --no-tags --verbose vendor/camera/libcamera > "$migration_log" 2>&1; then
  cat "$migration_log"
  if grep -Fq -- '--force-sync not enabled' "$migration_log"; then
    backup="$ART/libcamera-before-migration"
    mkdir -p "$backup"
    if [[ -d vendor/camera/libcamera ]]; then
      cp -a vendor/camera/libcamera "$backup/worktree"
    fi
    if [[ -d .repo/projects/vendor/camera/libcamera.git ]]; then
      cp -a .repo/projects/vendor/camera/libcamera.git "$backup/project.git"
    fi
    echo "Repairing libcamera project metadata only; backup: $backup"
    repo sync -c -j1 --no-tags --verbose --force-sync vendor/camera/libcamera
  else
    echo "Targeted sync failed for another reason; continuing with bounded full-sync retries."
  fi
else
  cat "$migration_log"
fi
sync_ok=0
for attempt in 1 2 3; do
  echo "Source sync attempt $attempt/3: $(date -Is)"
  if repo sync -c -j"${SYNC_JOBS:-4}" --no-tags --verbose; then
    sync_ok=1
    break
  fi
  if [[ "$attempt" -lt 3 ]]; then
    echo "Sync failed; retrying with existing Git objects after $((attempt * 60)) seconds."
    sleep "$((attempt * 60))"
  fi
done
echo "::endgroup::"
if [[ "$sync_ok" != 1 ]]; then
  echo "Source synchronization failed after three attempts." >&2
  exit 1
fi
echo "Source sync complete: $(date -Is)"
repo manifest -r -o "$ART/resolved-manifest.xml"
mkdir -p device/samsung/gts3
rsync -a --delete "$ROOT/android/device-gts3/" device/samsung/gts3/
echo "Checking vendor patches: $(date -Is)"
bash device/samsung/gts3/patches/apply.sh --check
bash device/samsung/gts3/patches/apply.sh
# Mesa's Android makefile explicitly puts /usr/bin before the inherited PATH.
# Patch only the known host-tool invocation, idempotently, in the build checkout.
python3 - "$AOSP/external/mesa3d-upstream/android" "$TOOLS/bin" <<'PY'
import sys
from pathlib import Path
root, tools = Path(sys.argv[1]), sys.argv[2]
old = "PATH=/usr/bin:/usr/local/bin:"
new = "PATH=" + tools + ":/usr/bin:/usr/local/bin:"
count = 0
for p in root.rglob("*"):
    if not p.is_file() or p.suffix != ".mk":
        continue
    text = p.read_text()
    if old in text:
        count += text.count(old)
        p.write_text(text.replace(old, new))
        print("Mesa host tool PATH fixed:", p)
    elif new in text:
        count += text.count(new)
if not count:
    sys.exit("Mesa host tool PATH invocation not found; inspect upstream makefile")
PY
PATH="$TOOLS/bin:/usr/bin:/usr/local/bin:$PATH" meson --version
# AOSP envsetup is not nounset-safe.
set +u
source build/envsetup.sh
lunch aosp_gts3-bp1a-userdebug
echo "Building vendorimage: $(date -Is)"
m -j"${BUILD_JOBS:-4}" vendorimage
set -u
test -s out/target/product/gts3/vendor.img
cp out/target/product/gts3/vendor.img "$ART/vendor.img"
(cd "$ART"; sha256sum vendor.img resolved-manifest.xml local-manifest.xml source-commit.txt > SHA256SUMS)
echo "Raw vendor artifacts: $ART"
