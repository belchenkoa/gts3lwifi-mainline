#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
K="$BASE/artifacts/kernel-47086905950-2"
V="$BASE/artifacts/vendor-47625322913-1"
KIT="$BASE/artifacts/test-kit-47378496852-1"
ART="$BASE/artifacts/fcm-audit-$ID"
mkdir -p "$ART" "$BASE/logs"
exec > >(tee "$BASE/logs/fcm-audit-$ID.log" "$ART/audit.log") 2>&1
trap 'rc=$?; echo "FCM audit exit: $rc"; exit "$rc"' EXIT
for p in "$K" "$V" "$KIT"; do (cd "$p"; sha256sum -c SHA256SUMS); done
# Reuse the already validated system image and host tools, but use the
# newly built raw vendor for the HAL/FCM check. This is not a flashable kit.
export VALIDATION_KIT="$ART/validation-input"
mkdir -p "$VALIDATION_KIT"
cp --reflink=auto "$KIT/system-td-arm64-vanilla.img.xz" "$VALIDATION_KIT/"
if [[ "$(od -An -tx1 -N4 "$V/vendor.img" | tr -d ' \n')" == 3aff26ed ]]; then
  "$BASE/aosp15/out/host/linux-x86/bin/simg2img" "$V/vendor.img" "$VALIDATION_KIT/vendor.img"
else
  cp --sparse=always "$V/vendor.img" "$VALIDATION_KIT/vendor.img"
fi
(cd "$VALIDATION_KIT"; sha256sum vendor.img system-td-arm64-vanilla.img.xz > SHA256SUMS)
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
(art/"validate-current.sh").write_text(s)
PY
export VALIDATION_ROOT="$ROOT"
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
# Preserve the strict incompatibility as a failing verdict, never hide it.
exit "$rc"
