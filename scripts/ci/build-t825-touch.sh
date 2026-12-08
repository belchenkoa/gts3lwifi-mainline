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
python3 - "$W/t825-touch.dtb" <<'PY'
import subprocess,sys
p=sys.argv[1]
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
assert functions, 'No RMI4 F11/F12 child in original DTB; review before adding nodes'
for n in functions:
    existing=set(props(n))
    # Do not silently compose with an unknown pre-existing axis transform.
    assert not existing.intersection({'touchscreen-swapped-x-y','touchscreen-inverted-x','touchscreen-inverted-y'}), (n,existing)
    for prop in ('touchscreen-inverted-y','touchscreen-swapped-x-y'):
        subprocess.run(['fdtput',p,n,prop],check=True)
    assert {'touchscreen-inverted-y','touchscreen-swapped-x-y'}<=set(props(n))
    print('T825 touchscreen candidate:',n)
PY
dtc -q -I dtb -O dts "$DTB" > "$W/touch-before.dts"
dtc -q -I dtb -O dts "$W/t825-touch.dtb" > "$W/touch-after.dts"
diff -u "$W/touch-before.dts" "$W/touch-after.dts" > "$OUT/touch-dtb.diff" || test "$?" = 1
grep -q '^+.*touchscreen-inverted-y;' "$OUT/touch-dtb.diff"
grep -q '^+.*touchscreen-swapped-x-y;' "$OUT/touch-dtb.diff"
