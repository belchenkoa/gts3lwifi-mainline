#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
K="$BASE/artifacts/kernel-49152979011-1"
V="$BASE/artifacts/standalone-$ID"
ORIGINAL_KIT="$BASE/artifacts/test-kit-48001449954-1"
KIT="$BASE/artifacts/fcm-input-$ID"
ART="$BASE/artifacts/fcm-audit-$ID"
mkdir -p "$ART" "$BASE/logs"
exec > >(tee "$BASE/logs/fcm-audit-$ID.log" "$ART/audit.log") 2>&1
trap 'rc=$?; echo "FCM audit exit: $rc"; exit "$rc"' EXIT
# Verify both independent immutable inputs before constructing a new audit kit.
for p in "$K" "$V" "$ORIGINAL_KIT"; do (cd "$p"; sha256sum -c SHA256SUMS); done
test "$(cat "$ORIGINAL_KIT/source-commit.txt")" = "7e6f8b92ba0afe61f3d73d2e971d33be46d7de6e"
test "$(cat "$V/source-commit.txt")" = "$(git -C "$ROOT" rev-parse HEAD)"
test "$(cat "$V/raw-vendor-source-commit.txt")" = "d3dae5a13d1dd9007f358e86de6ea30bafe1bf74"
grep -Fxq "raw-vendor=$BASE/artifacts/vendor-49255518180-1" "$V/v24-inputs.txt"
cmp "$V/kernel-source-commit.txt" "$K/source-commit.txt"
cmp "$V/kernel.release" "$K/kernel.release"
sha256sum -c "$V/raw-vendor-manifest-SHA256SUMS"
sha256sum -c "$V/package-manifest-SHA256SUMS"
grep -qx 'ro.build.version.sdk=36' "$ORIGINAL_KIT/system-build.prop"
# New audit kit contains only validated copies; no mutation of source kits.
mkdir "$KIT"
cp --reflink=auto --sparse=always "$ORIGINAL_KIT/system-td-arm64-vanilla.img.xz" "$KIT/"
cp --reflink=auto --sparse=always "$V/vendor.img" "$V/boot-gts3llte.img" "$KIT/"
cmp "$KIT/vendor.img" "$V/vendor.img"
cmp "$KIT/system-td-arm64-vanilla.img.xz" "$ORIGINAL_KIT/system-td-arm64-vanilla.img.xz"
cmp "$KIT/boot-gts3llte.img" "$V/boot-gts3llte.img"
(cd "$KIT"; sha256sum system-td-arm64-vanilla.img.xz vendor.img boot-gts3llte.img > SHA256SUMS)
sha256sum "$KIT/SHA256SUMS" "$K/SHA256SUMS" "$V/SHA256SUMS" "$ORIGINAL_KIT/SHA256SUMS" > "$ART/final-input-manifests.txt"
python3 "$ROOT/scripts/ci/cleanup-mainline.py" prior
df -h "$BASE"
test "$(df -PB1 "$BASE" | awk 'NR==2 {print $4}')" -ge 21474836480
test "$(cat "$K/source-commit.txt")" = "448bee6a44064e88eb12ad279ce0fb49c175c7eb"
for symbol in CPU_FREQ_TIMES UID_SYS_STATS DM_DEFAULT_KEY ARM64_SW_TTBR0_PAN ARMV8_DEPRECATED CP15_BARRIER_EMULATION SETEND_EMULATION SWP_EMULATION BPF_JIT_ALWAYS_ON KFENCE CFI INIT_STACK_ALL_ZERO CC_HAS_AUTO_VAR_INIT_ZERO; do
  grep -qx "CONFIG_${symbol}=y" "$K/kernel.config"
done
printf "kernel=%s\nvendor=%s\ngsi-source-kit=%s\n" "$K" "$V" "$KIT" | tee "$ART/input-artifacts.txt"
cp "$K/kernel.release" "$K/source-commit.txt" "$K/fcm-config-resolution.txt" "$K/fcm-config-remaining.txt" "$K/dm-api-port.txt" "$ART/"
cp "$K/stack-init-kconfig.txt" "$K/stack-init-compiler-evidence.txt" "$ART/"
grep -Fq -- '-ftrivial-auto-var-init=zero' "$ART/stack-init-compiler-evidence.txt"
cat "$ART/fcm-config-remaining.txt"
cp "$K/adaptation-profile-result.txt" "$K/android-abi-consumers.txt" "$ART/"
# The pinned ACK patches are already integrated and compiled in this input.
# The historical applicability probe uses an obsolete pre-port tree, which
# cleanup may remove. Preserve the existing probe script for historical use.
printf '%s\n' 'Not applicable: post-port kernel; original probe retained in fcm-audit-47792934308-1' > "$ART/ack-probe-status.txt"

grep -E '^CONFIG_(MEMFD_CREATE|MEMFD_ASHMEM_SHIM|SHMEM|TASKSTATS|TASK_DELAY_ACCT|SCHEDSTATS|NF_CONNTRACK|PM_AUTOSLEEP|FS_ENCRYPTION|DM_CRYPT)=' "$K/kernel.config" | tee "$ART/feature-evidence.txt"

# Audit the exact immutable final kit, not a reconstruction from raw vendor.
# The validator extracts files into its own scratch directory.
export VALIDATION_KIT="$KIT"
# Generate a private copy of the existing validator; do not alter its
# actual checkvintf arguments or pretend Linux 7.3 is another version.
python3 - "$ROOT/scripts/ci/validate-t825-kit.sh" "$ART" <<'PY'
import sys
from pathlib import Path
src,art=map(Path,sys.argv[1:])
s=src.read_text()
old='KIT="$BASE/artifacts/test-kit-47378496852-1"'
if s.count(old)!=1:sys.exit("Unexpected validator input anchor")
s=s.replace(old,'KIT="$VALIDATION_KIT"')
# The temporary validator is outside the repo; pass the actual root.
old='ROOT=$(cd "$(dirname "$0")/../.." && pwd)'
if s.count(old)!=1:sys.exit("Unexpected validator root anchor")
s=s.replace(old,'ROOT="$VALIDATION_ROOT"')
old='K="$BASE/artifacts/kernel-47086905950-2"'
if s.count(old)!=1:sys.exit("Unexpected validator kernel anchor")
s=s.replace(old,'K="$VALIDATION_KERNEL"')
(art/"validate-current.sh").write_text(s)
PY
export VALIDATION_ROOT="$ROOT"
export VALIDATION_KERNEL="$K"
bash -n "$ART/validate-current.sh"
test -x "$BASE/aosp15/out/host/linux-x86/bin/checkvintf"
test -x "$BASE/aosp15/out/host/linux-x86/bin/deapexer"
set +e
timeout --kill-after=30s 70m bash "$ART/validate-current.sh"
rc=$?
set -e
printf '%s\n' "$rc" > "$ART/strict-vintf-exit.txt"
D="$BASE/artifacts/final-validation-$ID"
test -s "$D/vintf.log"
cp "$D/vintf.log" "$ART/strict-vintf.log"
# The validator extracts real factory APEX manifests and the GSI's matrices.
# Inventory actual kernel clauses and HAL declarations for the next change.
python3 - "$BASE" "$ID" "$ART" <<'PY'
import sys,xml.etree.ElementTree as ET
from pathlib import Path
base,id,art=Path(sys.argv[1]),sys.argv[2],Path(sys.argv[3])
work=list(base.glob("final-validation-"+id+".*"))
if len(work)!=1:sys.exit("Unexpected validation workspace inventory")
root=work[0]/"extract"
lines=[]
for part in ("system","system_ext","product","vendor","odm"):
    for p in sorted((root/part/"etc/vintf").rglob("*.xml")):
        try: tree=ET.parse(p).getroot()
        except ET.ParseError: continue
        if tree.tag not in ("manifest","compatibility-matrix"):continue
        lines.append(str(p.relative_to(root))+" "+str(tree.attrib))
        for k in tree.findall("kernel"):
            lines.append("  kernel "+str(k.attrib))
        for h in tree.findall("hal"):
            n=h.findtext("name") or ""
            if "thermal" in n or "health" in n or "samsung" in n:
                lines.append("  "+ET.tostring(h,encoding="unicode"))
(art/"matrix-inventory.txt").write_text("\n".join(lines)+"\n")
print("\n".join(lines))
PY
# Preserve upstream verdict separately. Only the known missing kernel entry
# may proceed to the experimental downstream policy check.
if [[ "$rc" == 0 ]]; then
  echo "Original GSI already passes; no extension required."
  grep -qx COMPATIBLE "$ART/strict-vintf.log"
  (cd "$ART"; sha256sum strict-vintf.log strict-vintf-exit.txt input-artifacts.txt final-input-manifests.txt source-commit.txt kernel.release > SHA256SUMS; sha256sum -c SHA256SUMS)
  exit 0
fi
if [[ "$rc" != 65 ]] || ! grep -Fq 'No kernel entry found for kernel version 7.3 at kernel FCM version 202404' "$ART/strict-vintf.log"; then
  echo "Unexpected upstream validation failure; refusing extension."
  exit "$rc"
fi
mapfile -t work < <(find "$BASE" -maxdepth 1 -type d -name "final-validation-$ID.*")
test "${#work[@]}" = 1
EXTRACT="${work[0]}/extract"
MATRIX="$EXTRACT/system/etc/vintf/compatibility_matrix.202404.xml"
mkdir -p "$ART/original" "$ART/downstream"
cp "$MATRIX" "$ART/original/"
python3 -m py_compile "$ROOT/scripts/ci/extend-kernel-fcm.py"
python3 "$ROOT/scripts/ci/extend-kernel-fcm.py" "$ART/original/$(basename "$MATRIX")" "$ART/downstream/$(basename "$MATRIX")" "$K/kernel.release" "$ART/fcm-extension-report.txt"
cp "$ART/downstream/$(basename "$MATRIX")" "$MATRIX"
# Retain exact same real kernel and config, and all checkvintf checks.
# Only the extracted experimental matrix is modified; input images stay intact.
CHECK="$BASE/aosp15/out/host/linux-x86/bin/checkvintf"
set +e
timeout --kill-after=15s 10m "$CHECK" --check-compat \
  --dirmap "/apex:$EXTRACT/apex" \
  --dirmap "/system:$EXTRACT/system" \
  --dirmap "/vendor:$EXTRACT/vendor" \
  --dirmap "/odm:$EXTRACT/odm" \
  --dirmap "/product:$EXTRACT/product" \
  --dirmap "/system_ext:$EXTRACT/system_ext" \
  --property ro.product.first_api_level=33 \
  --kernel "$(cat "$K/kernel.release"):$K/kernel.config" 2>&1 | tee "$ART/downstream-vintf.log"
down_rc=${PIPESTATUS[0]}
set -e
printf '%s\n' "$down_rc" > "$ART/downstream-vintf-exit.txt"
(cd "$ART"; sha256sum original/*.xml downstream/*.xml fcm-extension-report.txt strict-vintf.log downstream-vintf.log > SHA256SUMS)
echo "Upstream verdict: $rc; experimental downstream verdict: $down_rc"
# Preserve inherited result and evaluate a third, explicitly local policy.
if [[ "$down_rc" != 65 && "$down_rc" != 0 ]]; then exit "$down_rc"; fi
mkdir -p "$ART/mainline-policy"
# Verify retained successful source and its exact configuration.
mapfile -t sources < <(find "$BASE/kernel" -maxdepth 2 -type d -path "$BASE/kernel/build-49152979011-1.*/linux-7.3.1")
test "${#sources[@]}" = 1
grep -Fxq "Build exit: 0; workspace: $(dirname "${sources[0]}")" "$BASE/logs/kernel-49152979011-1.log"
cmp "${sources[0]}/.config" "$K/kernel.config"
cp "$K/fcm-conditional-resolution.txt" "$K/fcm-conditional-kconfig.txt" "$ART/"
python3 "$ROOT/scripts/ci/adapt-mainline-fcm.py" "$ART/downstream/$(basename "$MATRIX")" "$ART/mainline-policy/$(basename "$MATRIX")" "$K/kernel.config" "$ART/mainline-policy-report.txt" "${sources[0]}" "$ART/pan-cfi-source-evidence.txt"
cp "$ART/mainline-policy/$(basename "$MATRIX")" "$MATRIX"
set +e
timeout --kill-after=15s 10m "$CHECK" --check-compat \
  --dirmap "/apex:$EXTRACT/apex" \
  --dirmap "/system:$EXTRACT/system" \
  --dirmap "/vendor:$EXTRACT/vendor" \
  --dirmap "/odm:$EXTRACT/odm" \
  --dirmap "/product:$EXTRACT/product" \
  --dirmap "/system_ext:$EXTRACT/system_ext" \
  --property ro.product.first_api_level=33 \
  --kernel "$(cat "$K/kernel.release"):$K/kernel.config" 2>&1 | tee "$ART/mainline-policy-vintf.log"
local_rc=${PIPESTATUS[0]}
set -e
printf '%s\n' "$local_rc" > "$ART/mainline-policy-exit.txt"
(cd "$ART"; sha256sum original/*.xml downstream/*.xml mainline-policy/*.xml *report.txt *vintf.log *exit.txt input-artifacts.txt kernel.release source-commit.txt fcm-config-resolution.txt fcm-config-remaining.txt dm-api-port.txt ack-probe-status.txt fcm-conditional-resolution.txt fcm-conditional-kconfig.txt pan-cfi-source-evidence.txt stack-init-kconfig.txt stack-init-compiler-evidence.txt final-input-manifests.txt > SHA256SUMS)
echo "Upstream: $rc; inherited: $down_rc; local experimental: $local_rc"
echo "No system image changed. No installation approval or Android certification."
exit "$local_rc"
