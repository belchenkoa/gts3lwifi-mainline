#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
S="$BASE/artifacts/standalone-48001045700-1"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
OUT="$BASE/artifacts/test-kit-$ID"
CACHE="$BASE/inputs/downloads"
mkdir -p "$OUT" "$CACHE" "$BASE/logs"
exec > >(tee "$BASE/logs/test-kit-$ID.log") 2>&1
trap 'rc=$?; echo "Test kit exit: $rc"; exit "$rc"' EXIT
(cd "$S"; sha256sum -c SHA256SUMS)
test "$(cat "$S/source-commit.txt")" = "110dc982c69203640a90ae827c6257a7eeebd311"
test "$(cat "$S/kernel-source-commit.txt")" = "fe2bc2d6321d1616136ff0b5d9c5e51639a3bb16"
test "$(cat "$S/fcm-experimental-exit.txt")" = 0
sha256sum -c "$S/input-manifest-SHA256SUMS"
sha256sum -c "$S/package-manifest-SHA256SUMS"
cp "$S/kernel-source-commit.txt" "$S/fcm-input-artifacts.txt" "$S/fcm-experimental-exit.txt" "$S/input-manifest-SHA256SUMS" "$S/package-manifest-SHA256SUMS" "$OUT/"
cp "$S/source-commit.txt" "$OUT/standalone-source-commit.txt"
sha256sum "$S/SHA256SUMS" > "$OUT/standalone-manifest-SHA256SUMS"
for t in curl xz python3 debugfs e2fsck tar; do command -v "$t"; done
fetch() {
  local name=$1 url=$2 hash=$3 size=$4
  local dst="$CACHE/$name"
  if ! [[ -f "$dst" && "$(stat -c %s "$dst")" == "$size" ]] || ! printf '%s  %s\n' "$hash" "$dst" | sha256sum -c -; then
    curl --fail --location --retry 3 --connect-timeout 30 --speed-limit 1024 --speed-time 180 -o "$dst.partial" "$url"
    test "$(stat -c %s "$dst.partial")" = "$size"
    printf '%s  %s\n' "$hash" "$dst.partial" | sha256sum -c -
    mv "$dst.partial" "$dst"
  fi
  cp "$dst" "$OUT/$name"
  printf '%s  %s  %s\n' "$hash" "$size" "$url" >> "$OUT/download-sources.txt"
}
: > "$OUT/download-sources.txt"
fetch system-td-arm64-vanilla.img.xz https://github.com/TrebleDroid/treble_experimentations/releases/download/ci-20250617/system-td-arm64-vanilla.img.xz d06c66e45c6d1e8d61b45d1261a65cb7ccf2e7946739602011e500a12ae55ad6 774420196
fetch lk2nd-gts3llte.img https://github.com/wh1ter0z3/gts3lwifi-mainline/releases/download/dualboot-test4/lk2nd-gts3llte.img a1b536960dccb127c8169c6c1fde47fc9f4f860ca1a0cb4b8a0c0e05c516cdbc 2383888
fetch lk2nd-gts3llte-odin.tar https://github.com/wh1ter0z3/gts3lwifi-mainline/releases/download/dualboot-test4/lk2nd-gts3llte-odin.tar 27fda168e59c37174d2361b0853f3d81fbf81d6cde6e9ac084b2ab28d820860f 2385920
W=$(mktemp -d "$BASE/test-kit-$ID.XXXXXX")
xz -dc "$OUT/system-td-arm64-vanilla.img.xz" > "$W/system.img"
if [[ "$(od -An -tx1 -N4 "$W/system.img" | tr -d ' \n')" == 3aff26ed ]]; then
  "$BASE/aosp15/out/host/linux-x86/bin/simg2img" "$W/system.img" "$W/system.raw"
  mv "$W/system.raw" "$W/system.img"
fi
# Validate actual filesystem and Android version; this is not a boot test.
python3 - "$W/system.img" <<'PY'
import sys
with open(sys.argv[1],"rb") as f:
    f.seek(1024)
    h=f.read(64)
assert h[56:58]==b"\x53\xef" or h[:4]==b"\xe2\xe1\xf5\xe0", "Unknown system filesystem"
print("System image filesystem signature OK")
PY
if [[ "$(od -An -tx1 -j1080 -N2 "$W/system.img" | tr -d ' \n')" == 53ef ]]; then
  e2fsck -fn "$W/system.img" > "$OUT/system-fs-check.log" 2>&1
  debugfs -R 'cat /system/build.prop' "$W/system.img" > "$OUT/system-build.prop" 2>/dev/null
  if ! grep -q '^ro.build.version.sdk=36$' "$OUT/system-build.prop"; then
    debugfs -R 'cat /build.prop' "$W/system.img" > "$OUT/system-build.prop" 2>/dev/null
  fi
else
  echo "EROFS: filesystem signature verified; full structural/SDK checks require EROFS tools" >&2
  exit 2
fi
grep -q '^ro.build.version.sdk=36$' "$OUT/system-build.prop"
grep -E '^(ro.build.version.release|ro.build.version.sdk|ro.build.version.security_patch|ro.product.cpu.abi)' "$OUT/system-build.prop" || :
cp --sparse=always "$S/vendor.img" "$OUT/vendor.img"
cp "$S/boot-gts3llte.img" "$S/kernel.release" "$S/gsi-source-commit.txt" "$OUT/"
cp "$S/firmware-package-versions.txt" "$S/firmware-package-SHA256SUMS" "$OUT/"
if [[ -d "$S/firmware-licenses" ]]; then cp -a "$S/firmware-licenses" "$OUT/"; fi
e2fsck -fn "$OUT/vendor.img" > "$OUT/vendor-fs-check.log" 2>&1
# Odin archive must contain only the model's boot payload and match the raw lk2nd.
python3 - "$OUT" <<'PY'
from pathlib import Path
import tarfile,sys
p=Path(sys.argv[1])
with tarfile.open(p/"lk2nd-gts3llte-odin.tar") as t:
    m=t.getmembers()
    assert len(m)==1 and m[0].isfile() and m[0].name in ("boot.img","./boot.img")
    assert t.extractfile(m[0]).read()==(p/"lk2nd-gts3llte.img").read_bytes()
assert (p/"boot-gts3llte.img").open("rb").read(8)==b"ANDROID!"
print("lk2nd archive and Android boot header validated")
PY
UPSTREAM=$(cat "$S/gsi-source-commit.txt")
test "$UPSTREAM" = 29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba
git init -q "$W/upstream"
git -C "$W/upstream" fetch --depth=1 https://github.com/wh1ter0z3/gts3lwifi-mainline.git "$UPSTREAM"
git -C "$W/upstream" checkout --detach FETCH_HEAD
# Store the original installer for audit, not for automatic execution.
cp "$W/upstream/gsi/release/install-gsi.sh" "$OUT/install-gsi.upstream.sh.txt"
cp "$W/upstream/gsi/release/README.txt" "$OUT/README.upstream.txt"
cp "$ROOT/docs/audit/021-t825-first-boot-plan.md" "$OUT/FIRST-BOOT-PLAN.md"
printf '%s\n' 'EXPERIMENTAL OFFLINE KIT — DO NOT FLASH' 'Raw vendor passed local experimental FCM; this standalone image still needs final validation.' 'Original GSI FCM remains incompatible; no system image policy change has been applied.' 'SELinux permissive, unencrypted userdata, physical hardware and recovery readiness unverified.' > "$OUT/STATUS.txt"
git -C "$ROOT" rev-parse HEAD > "$OUT/source-commit.txt"
(cd "$OUT"; find . -type f ! -name build.log ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS; sha256sum -c SHA256SUMS)
echo "Offline test kit prepared: $OUT"
echo "NO FLASH: VINTF/runtime compatibility and recovery readiness are not established."
