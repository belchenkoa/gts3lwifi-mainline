#!/usr/bin/env bash
set -Eeuo pipefail
G=$1 VENDOR=$2 INPUT=$3 OUT=$4
# Read-only inspection of actual pinned vendor filesystem.
for f in /firmware/ath10k/QCA6174/hw3.0 /firmware/ath10k/QCA6174/hw3.0/board.bin /firmware/ath10k/QCA6174/hw3.0/board-2.bin /firmware/ath10k/QCA6174/hw3.0/firmware-6.bin; do
  debugfs -R "stat $f" "$VENDOR"
done > "$OUT/wifi-vendor-evidence.txt" 2>&1
cp "$G/ramdisk/init" "$OUT/wifi-init.before"
# Optional local, user-provided original T825 stock board file with explicit checksum.
# No downloading or substituting generic calibration.
B="$INPUT/t825-stock-bdwlan30.bin"
if [[ -e "$B" || -e "$B.sha256" ]]; then
  test -f "$B" && test -f "$B.sha256"
  test "$(stat -c %s "$B")" = 8124
  EXPECTED=$(cat "$B.sha256")
  [[ "$EXPECTED" =~ ^[0-9a-f]{64}$ ]]
  printf '%s  %s\n' "$EXPECTED" "$B" | sha256sum -c -
  cp "$B" "$G/ramdisk/t825-stock-bdwlan30.bin"
  printf 'Local user-supplied T825 stock board: %s\n' "$EXPECTED" > "$OUT/wifi-input-status.txt"
else
  printf 'No local stock board supplied; runtime stock-path search only.\n' > "$OUT/wifi-input-status.txt"
fi
python3 - "$G/ramdisk/init" "$G/tools/mkgsiboot.sh" <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1]); s=p.read_text()
anchor="\t# A small root for busybox's modprobe and mdev,"
assert s.count(anchor)==1
patch=r'''	# T825 standalone Wi-Fi board-data candidate; no writes to stock partitions.
	if grep -aq 'samsung,gts3llte' /proc/device-tree/compatible && [ "$PARTS" = 0 ]; then
		WF=/vendor/firmware/ath10k/QCA6174/hw3.0
		BOARD=
		for candidate in "$FP/system/etc/firmware/bdwlan30.bin" \
			/fw/system/etc/firmware/bdwlan30.bin \
			/fw/system/system/etc/firmware/bdwlan30.bin \
			/fw/system/vendor/firmware/bdwlan30.bin \
			/fw/system/system/vendor/firmware/bdwlan30.bin \
			/t825-stock-bdwlan30.bin; do
			if [ -f "$candidate" ] && [ "$(stat -c %s "$candidate")" = 8124 ]; then
				BOARD=$candidate
				break
			fi
		done
		if [ -n "$BOARD" ] && [ -d "$WF" ]; then
			mkdir -p /fw/t825-wifi
			if mount -t tmpfs -o mode=0755,size=16m tmpfs /fw/t825-wifi; then
				if cp -a "$WF/." /fw/t825-wifi/ &&
					rm -f /fw/t825-wifi/board.bin &&
					cp "$BOARD" /fw/t825-wifi/board.bin &&
					chmod 0644 /fw/t825-wifi/board.bin &&
					mount --bind /fw/t825-wifi "$WF"; then
					log "T825 WIFI: board source $BOARD"
					log "T825 WIFI: board SHA256 $(sha256sum "$WF/board.bin")"
				else
					log "T825 WIFI: board overlay failed; original vendor preserved"
					umount /fw/t825-wifi 2>/dev/null || :
				fi
			else
				log "T825 WIFI: tmpfs failed"
			fi
		else
			log "T825 WIFI: no valid stock board (8124 bytes) or firmware directory"
		fi
		for f in board.bin board-2.bin firmware-6.bin; do
			if [ -s "$WF/$f" ]; then
				log "T825 WIFI: $f present ($(stat -Lc %s "$WF/$f") bytes)"
			else
				log "T825 WIFI: $f missing or dangling"
			fi
		done
	fi
'''
s=s.replace(anchor,patch+anchor);p.write_text(s)
q=Path(sys.argv[2]);s=q.read_text()
anchor='cp "$HERE/ramdisk/init" "$W/rd/init"'
assert s.count(anchor)==1
s=s.replace(anchor,anchor+'\nif [ -f "$HERE/ramdisk/t825-stock-bdwlan30.bin" ]; then\n\tcp "$HERE/ramdisk/t825-stock-bdwlan30.bin" "$W/rd/"\n\tchmod 0644 "$W/rd/t825-stock-bdwlan30.bin"\nfi')
q.write_text(s)
PY
sh -n "$G/ramdisk/init"
sh -n "$G/tools/mkgsiboot.sh"
diff -u "$OUT/wifi-init.before" "$G/ramdisk/init" > "$OUT/wifi-init.diff" || test "$?" = 1
rm "$OUT/wifi-init.before"
cat "$OUT/wifi-input-status.txt"
