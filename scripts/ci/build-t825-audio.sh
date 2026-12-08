#!/usr/bin/env bash
set -Eeuo pipefail
G=$1 K=$2 OUT=$3 REL=$4
M="$K/modules/lib/modules/$REL"
test -d "$M"
# Discover actual module filenames from the pinned kernel, not guessed aliases.
python3 - "$M" "$G/ramdisk/init" "$OUT" <<'PY'
import pathlib,sys,re,difflib
m,p,out=map(pathlib.Path,sys.argv[1:])
mods={}
for f in m.rglob('*.ko*'):
    name=re.sub(r'\.ko(?:\.(?:zst|xz|gz))?$','',f.name)
    if name==f.name: continue
    mods[name.replace('-','_')]=name
# Explicitly request late APR service drivers and their DAI providers.
required=['snd_soc_q6core','snd_soc_q6afe','snd_soc_q6afe_dai','snd_soc_q6adm','snd_soc_q6routing','snd_soc_q6asm','snd_soc_q6asm_dai']
missing=[n for n in required if n not in mods]
assert not missing, ('Missing expected audio modules; inspect actual build',missing,sorted(n for n in mods if 'q6' in n))
names=[mods[n] for n in required]
(out/'audio-module-evidence.txt').write_text('\n'.join(names)+'\n')
s=p.read_text()
anchor='[ "$VKMS" = 1 ] && { mp -a drm_kms_helper drm_shmem_helper; mp vkms || log "no vkms"; }'
assert s.count(anchor)==1
patch=r'''# T825: explicitly load late QDSP6 providers. The bundled BusyBox
# does not implement mdev -d, so the two modalias passes can miss APR children.
# No mixer writes, no amplifier gain changes, no playback during bring-up.
if [ "$STANDALONE" = 1 ] && grep -aq 'samsung,gts3llte' /proc/device-tree/compatible; then
	for a in @MODULES@; do
		if mp "$a"; then log "T825 AUDIO: loaded $a"
		else log "T825 AUDIO: modprobe failed $a"; fi
	done
	# Bounded wait for deferred ASoC probe; do not block Android indefinitely.
	i=0
	while [ "$i" -lt 12 ]; do
		if grep -qE '^[[:space:]]*[0-9]+[[:space:]]+\[' /proc/asound/cards 2>/dev/null; then break; fi
		sleep 1
		i=$((i+1))
	done
	log "T825 AUDIO: cards after explicit load"
	cat /proc/asound/cards 2>/dev/null | while IFS= read -r line; do log "T825 AUDIO: $line"; done
	for f in /sys/bus/apr/devices/*/driver; do
		[ -L "$f" ] && log "T825 AUDIO: $f -> $(readlink "$f")"
	done
fi
'''.replace('@MODULES@',' '.join(names))
new=s.replace(anchor,patch+anchor)
p.write_text(new)
(out/'audio-init.diff').write_text(''.join(difflib.unified_diff(s.splitlines(True),new.splitlines(True),fromfile='init.before',tofile='init.audio')))
PY
sh -n "$G/ramdisk/init"
cat "$OUT/audio-module-evidence.txt"
