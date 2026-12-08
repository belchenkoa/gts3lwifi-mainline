#!/usr/bin/env bash
set -Eeuo pipefail
G=$1 K=$2 OUT=$3 REL=$4
python3 - "$K/modules/lib/modules/$REL" "$G/ramdisk/init" "$OUT" <<'PY'
import pathlib,sys,re,difflib
m,p,out=map(pathlib.Path,sys.argv[1:])
mods={}
for f in m.rglob('*.ko*'):
    name=re.sub(r'\.ko(?:\.(?:zst|xz|gz))?$','',f.name)
    if name!=f.name: mods[name.replace('-','_')]=name
required=['qcom_sns_reg','qcom_smgr']
assert all(n in mods for n in required), ('Missing sensors providers', sorted(n for n in mods if 'smgr' in n or 'sns' in n))
# Load registry and SMGR core before modalias scan can start SLPI;
# actual transport dependencies are handled by modprobe.
names=[mods[n] for n in required]
# Explicitly load available per-sensor drivers as well.
names += [mods[n] for n in sorted(mods) if n.startswith('qcom_smgr_')]
(out/'sensors-module-evidence.txt').write_text('\n'.join(names)+'\n')
s=p.read_text()
anchor='\tMD=/vendor/lib/modules/$(uname -r)\n\tmp -a erofs libcomposite usb_f_ncm fuse'
assert s.count(anchor)==1, ('standalone module anchor', s.count(anchor))
early=r'''
	if grep -aq 'samsung,gts3llte' /proc/device-tree/compatible; then
		REG=/vendor/firmware/qcom/sensors/sns.reg-samsung,gts3llte
		if [ -s "$REG" ]; then
			log "T825 SENSORS: factory registry present ($(stat -Lc %s "$REG") bytes)"
		else
			log "T825 SENSORS: factory registry missing or dangling"
		fi
		for a in @MODULES@; do
			if mp "$a"; then log "T825 SENSORS: loaded $a"
			else log "T825 SENSORS: modprobe failed $a"; fi
		done
	fi
'''.replace('@MODULES@',' '.join(names))
new=s.replace(anchor,anchor+early)
anchor2='[ "$VKMS" = 1 ] && { mp -a drm_kms_helper drm_shmem_helper; mp vkms || log "no vkms"; }'
assert new.count(anchor2)==1, ('pre-Android wait anchor', new.count(anchor2))
late=r'''# SensorsSubHal enumerates IIO once, so wait before Android starts.
if [ "$STANDALONE" = 1 ] && grep -aq 'samsung,gts3llte' /proc/device-tree/compatible; then
	i=0
	while [ "$i" -lt 20 ]; do
		count=0
		for f in /sys/bus/iio/devices/iio:device*/name; do
			[ -r "$f" ] || continue
			case "$(cat "$f")" in qcom-smgr-*) count=$((count+1));; esac
		done
		[ "$count" -ge 4 ] && break
		sleep 1
		i=$((i+1))
	done
	log "T825 SENSORS: $count SMGR IIO devices before Android"
	for f in /sys/bus/iio/devices/iio:device*/name; do
		[ -r "$f" ] && log "T825 SENSORS: $f $(cat "$f")"
	done
fi
'''
new=new.replace(anchor2,late+anchor2)
p.write_text(new)
(out/'sensors-init.diff').write_text(''.join(difflib.unified_diff(s.splitlines(True),new.splitlines(True),fromfile='init.before',tofile='init.sensors')))
PY
sh -n "$G/ramdisk/init"
cat "$OUT/sensors-module-evidence.txt"
