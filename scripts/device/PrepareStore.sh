#!/usr/bin/env bash
# Builds an offline gsistore bundle. No USB access; never flashes a device.
set -Eeuo pipefail
export LC_ALL=C
KIT="$1"
OUT="$2"
CAP="$3"
if [[ ! "$CAP" =~ ^[0-9]+$ ]] || ((CAP != 26226966016)); then echo 'Unexpected T825 userdata capacity' >&2; exit 2; fi
if [[ -e "$OUT" ]]; then echo 'Output already exists; preserve successful kits' >&2; exit 2; fi
for t in sha256sum mke2fs img2simg simg2img xz truncate stat du cp mktemp awk od; do command -v "$t"; done
for p in SHA256SUMS boot-gts3llte.img vendor.img system-td-arm64-vanilla.img.xz; do
  [[ -f "$KIT/$p" ]] || { echo "Missing $p" >&2; exit 2; }
done
(cd "$KIT" && sha256sum -c SHA256SUMS)
[[ -f "$KIT/gsi-source-commit.txt" && -f "$KIT/standalone-source-commit.txt" ]] || { echo 'Missing provenance files' >&2; exit 2; }
[[ "$(cat "$KIT/gsi-source-commit.txt")" == '29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba' ]] || { echo 'Unexpected upstream commit' >&2; exit 2; }
[[ "$(cat "$KIT/standalone-source-commit.txt")" == '110dc982c69203640a90ae827c6257a7eeebd311' ]] || { echo 'Unexpected vendor standalone source' >&2; exit 2; }
printf '%s  %s\n' 'd06c66e45c6d1e8d61b45d1261a65cb7ccf2e7946739602011e500a12ae55ad6' "$KIT/system-td-arm64-vanilla.img.xz" | sha256sum -c -
BOOTSIZE=$(stat -c %s "$KIT/boot-gts3llte.img")
((BOOTSIZE <= 75497472)) || { echo 'boot too large' >&2; exit 2; }
mkdir -p "$(dirname "$OUT")"
STAGE=$(mktemp -d "$(dirname "$OUT")/.t825-store.XXXXXXXX")
trap 'echo "Partial stage retained for inspection: $STAGE" >&2' ERR
mkdir -p "$STAGE/root/android" "$STAGE/release"
R="$STAGE/root/android"
xz -dc "$KIT/system-td-arm64-vanilla.img.xz" > "$R/system.img"
SPARSE_MAGIC=$(od -An -tx1 -N4 "$R/system.img" | tr -d ' \n')
if [[ "$SPARSE_MAGIC" == '3aff26ed' ]]; then
  simg2img "$R/system.img" "$STAGE/system.raw"
  mv "$STAGE/system.raw" "$R/system.img"
fi
MAGIC=$(od -An -tx1 -j1080 -N2 "$R/system.img" | tr -d ' \n')
[[ "$MAGIC" == '53ef' ]] || { echo 'Unknown system image filesystem (expected raw ext4)' >&2; exit 2; }
cp --sparse=always "$KIT/vendor.img" "$R/vendor.img"
for d in odm system-add vendor-bind; do
  [[ ! -d "$KIT/$d" ]] || cp -a "$KIT/$d" "$R/"
done
[[ ! -f "$KIT/system-hide" ]] || cp "$KIT/system-hide" "$R/"
USED=$(du -sb --apparent-size "$STAGE/root" | awk '{print $1}')
MIB=1048576
DATA=$(( (CAP - USED - CAP / 100 - 512 * MIB) / MIB * MIB ))
((DATA > 4 * 1024 * MIB)) || { echo 'No room for Android data' >&2; exit 2; }
truncate -s "$DATA" "$R/userdata.img"
mke2fs -q -F -t ext4 -L data "$R/userdata.img"
truncate -s 16M "$R/log.img"
mke2fs -q -F -t ext4 -L gsilog "$R/log.img"
chmod -R u+rwX,go+rX,go-w "$STAGE/root"
truncate -s "$CAP" "$STAGE/store.raw.img"
mke2fs -q -F -t ext4 -L gsistore -m 0 -i "$MIB" -d "$STAGE/root" "$STAGE/store.raw.img"
img2simg "$STAGE/store.raw.img" "$STAGE/release/store.simg"
cp "$KIT/boot-gts3llte.img" "$STAGE/release/"
cp "$KIT/SHA256SUMS" "$STAGE/release/upstream-kit-SHA256SUMS"
printf 'source_kit=%s\nuserdata_bytes=%s\nboot_bytes=%s\n' "$(basename "$KIT")" "$CAP" "$BOOTSIZE" > "$STAGE/release/provenance.txt"
(cd "$STAGE/release" && sha256sum boot-gts3llte.img store.simg upstream-kit-SHA256SUMS provenance.txt > SHA256SUMS && sha256sum -c SHA256SUMS)
mv "$STAGE/release" "$OUT"
# Remove only this unique mktemp workspace, never a successful kit.
rm -rf -- "$STAGE"
sha256sum "$OUT/SHA256SUMS"
echo 'OFFLINE GSISTORE ONLY — FLASH NOT AUTHORIZED'
