#!/usr/bin/env bash
set -Eeuo pipefail
W=$1 DTB=$2 OUT=$3
SRC="$HOME/android/mainline/kernel/build-47892877596-1.hPQWUd/linux-7.3.1"
command -v fdtget
command -v fdtput
test -f "$SRC/drivers/input/rmi4/rmi_2d_sensor.c"
{
  grep -n -C 5 -E 'touchscreen-swapped-x-y|touchscreen-inverted-y|flip_y|swap_axes' "$SRC/drivers/input/rmi4/rmi_2d_sensor.c"
  grep -n -C 4 -E 'rmi_2d_sensor_of_probe|axis_align|swap_axes' "$SRC/drivers/input/rmi4/rmi_f11.c" "$SRC/drivers/input/rmi4/rmi_f12.c"
} > "$OUT/touch-source-evidence.txt"
grep -q 'touchscreen-swapped-x-y' "$OUT/touch-source-evidence.txt"
grep -q 'touchscreen-inverted-y' "$OUT/touch-source-evidence.txt"
fdtget -t s "$DTB" / compatible | grep -qw samsung,gts3llte
cp "$DTB" "$W/t825-touch.dtb"
# Find only RMI4 F11/F12 nodes under the measured I2C controller/address.
# RMI4 function nodes need a per-function OF node, not a parent property.
python3 - "$W/t825-touch.dtb" "$SRC/drivers/input/rmi4/rmi_2d_sensor.c" <<'PY'
import subprocess,sys
from pathlib import Path
p=sys.argv[1]
source=Path(sys.argv[2]).read_text()
body=source.split('void rmi_2d_sensor_abs_process(',1)[1].split('EXPORT_SYMBOL',1)[0]
assert body.index('if (axis_align->flip_x)') < body.index('if (axis_align->swap_axes)'), 'Unexpected RMI4 transform order'
def get(*args):
    return subprocess.check_output(['fdtget',*args],text=True).strip()
def children(n):
    return get('-l',p,n).splitlines()
def props(n):
    return get('-p',p,n).splitlines()
def walk(n):
    yield n
    for c in children(n):
        yield from walk(n.rstrip('/')+'/'+c)
nodes=list(walk('/'))
parents=[n for n in nodes if n.split('/')[-1].endswith('@20') and '75b7000' in n and 'compatible' in props(n) and 'syna,rmi4-i2c' in get('-t','s',p,n,'compatible').split()]
assert len(parents)==1,parents
parent=parents[0]
functions=[]
for n in nodes:
    if n.rsplit('/',1)[0]!=parent or 'reg' not in props(n):continue
    reg=get('-t','x',p,n,'reg')
    if reg in ('11','12'):functions.append(n)
assert functions == [parent+'/rmi4-f12@12'], functions
for n in functions:
    existing=set(props(n))
    transforms={'touchscreen-swapped-x-y','touchscreen-inverted-x','touchscreen-inverted-y'}
    assert existing.intersection(transforms)=={'touchscreen-inverted-x','touchscreen-swapped-x-y'}, (n,existing)
    # getevent is downstream of the existing driver transform:
    # old=(native_y, max_native_x-native_x).
    # desired=(max_old_y-old_y, old_x)=(native_x,native_y).
    # Thus remove both original properties, not add another rotation.
    for prop in ('touchscreen-inverted-x','touchscreen-swapped-x-y'):
        subprocess.run(['fdtput','-d',p,n,prop],check=True)
    assert not transforms.intersection(props(n))
    print('T825 touchscreen candidate, native axes:',n)
PY
dtc -q -I dtb -O dts "$DTB" > "$W/touch-before.dts"
dtc -q -I dtb -O dts "$W/t825-touch.dtb" > "$W/touch-after.dts"
diff -u "$W/touch-before.dts" "$W/touch-after.dts" > "$OUT/touch-dtb.diff" || test "$?" = 1
grep -q '^-.*touchscreen-inverted-x;' "$OUT/touch-dtb.diff"
grep -q '^-.*touchscreen-swapped-x-y;' "$OUT/touch-dtb.diff"
