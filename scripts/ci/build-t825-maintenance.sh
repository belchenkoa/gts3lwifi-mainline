#!/usr/bin/env bash
set -Eeuo pipefail
W=$1 G=$2 IMAGE=$3 DTB=$4 MK=$5 BB=$6 OUT=$7 REL=$8
D="$W/maintenance"
mkdir -p "$D"/{lists/partial,cache/archives/partial,root,rd/bin,rd/lib}
cd "$D"
echo 'deb [arch=arm64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://ports.ubuntu.com/ubuntu-ports jammy main universe' > sources.list
opts=(-o "Dir::Etc::sourcelist=$PWD/sources.list" -o Dir::Etc::sourceparts=- -o "Dir::State::lists=$PWD/lists" -o "Dir::Cache=$PWD/cache" -o APT::Architecture=arm64 -o APT::Architectures=arm64)
apt-get "${opts[@]}" update
apt-get "${opts[@]}" download util-linux:arm64 e2fsprogs:arm64 libext2fs2:arm64 libcom-err2:arm64 libblkid1:arm64 libuuid1:arm64 libc6:arm64 libss2:arm64
for p in *.deb; do dpkg-deb -x "$p" root; done
sha256sum *.deb > "$OUT/maintenance-dependencies.txt"
cp "$BB" rd/bin/busybox
cp root/sbin/e2fsck rd/bin/e2fsck
cp root/sbin/blkid rd/bin/blkid
cp root/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 rd/lib/
python3 - "$D" <<'PY'
from pathlib import Path
import subprocess,re,sys,shutil
d=Path(sys.argv[1])
dirs=[d/'root/lib/aarch64-linux-gnu',d/'root/usr/lib/aarch64-linux-gnu']
todo=[d/'rd/bin/e2fsck',d/'rd/bin/blkid',d/'rd/lib/ld-linux-aarch64.so.1']
seen=set()
while todo:
    p=todo.pop()
    if p.name in seen:continue
    seen.add(p.name)
    h=subprocess.check_output(['readelf','-h',str(p)],text=True)
    assert 'AArch64' in h,p
    for name in re.findall(r'NEEDED.*?\[(.*?)\]',subprocess.check_output(['readelf','-d',str(p)],text=True)):
        if name in seen:continue
        src=next((x/name for x in dirs if (x/name).is_file()),None)
        assert src is not None,name
        dst=d/'rd/lib'/name
        shutil.copyfile(src,dst)
        todo.append(dst)
print('ARM64 e2fsck and blkid dependency closure:',sorted(seen))
PY
# The previous hardware log proves MSM DRM and the AMOLED panel are modular.
# Use the exact uncompressed module tree from this package.
command -v depmod
mkdir -p "$W/module-root/lib/modules"
ln -s "$W/modules/$REL" "$W/module-root/lib/modules/$REL"
depmod -b "$W/module-root" "$REL"
python3 - "$W/modules/$REL" "$D/rd/lib/modules/$REL" "$OUT/maintenance-modules.txt" <<'PY'
from pathlib import Path
import sys,shutil
src,dst,report=map(Path,sys.argv[1:])
deps={}
for line in (src/'modules.dep').read_text().splitlines():
    p,ds=line.split(':',1)
    deps[p]=ds.split()
def name(p):return Path(p).name.removesuffix('.ko').replace('-','_')
byname={name(p):p for p in deps}
wanted=['msm','panel_samsung_ams968hh01','i2c_gpio']
selected=set()
def visit(p):
    if p in selected:return
    assert p in deps,p
    selected.add(p)
    for d in deps[p]:visit(d)
for n in wanted:
    assert n in byname,n
    visit(byname[n])
for p in sorted(selected):
    target=dst/p
    target.parent.mkdir(parents=True,exist_ok=True)
    shutil.copyfile(src/p,target)
for n in ('modules.builtin','modules.builtin.modinfo','modules.order'):
    if (src/n).is_file():shutil.copyfile(src/n,dst/n)
report.write_text('\n'.join(sorted(selected))+'\n')
print('Maintenance display module closure:',len(selected))
PY
depmod -b "$D/rd" "$REL"
cat > rd/init <<'INIT'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc /sys /dev /bin
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sysfs /sys
/bin/busybox mount -t devtmpfs devtmpfs /dev
/bin/busybox --install -s /bin
export PATH=/bin
exec </dev/null >/dev/console 2>&1
stop() { echo "$*"; echo "<3>maintenance: $*" >/dev/kmsg; while :; do sleep 60; done; }
echo '<3>maintenance: init entered' >/dev/kmsg
for m in i2c_gpio msm panel_samsung_ams968hh01; do
    modprobe "$m" || echo "<3>maintenance: modprobe $m failed" >/dev/kmsg
done
for i in $(seq 30); do [ -e /sys/class/graphics/fb0 ] && break; sleep 1; done
if [ -c /dev/tty0 ]; then exec >/dev/tty0 2>&1; fi
echo 'T825 MAINTENANCE - READ ONLY'
echo "Framebuffer: $(ls /sys/class/graphics)"
echo '<3>maintenance: starting model and partition guards' >/dev/kmsg
tr '\000' '\n' </proc/device-tree/compatible | grep -qx samsung,gts3llte || stop 'Wrong device'
P=/dev/mmcblk0p47
for i in $(seq 30); do [ -b "$P" ] && break; sleep 1; done
[ -b "$P" ] || stop 'No userdata device'
grep -qx PARTNAME=userdata /sys/class/block/mmcblk0p47/uevent || stop 'Wrong partition'
[ "$(cat /sys/class/block/mmcblk0p47/size)" = 51224543 ] || stop 'Unexpected partition size'
blockdev --setro "$P" || stop 'Cannot set block device read-only'
[ "$(blockdev --getro "$P")" = 1 ] || stop 'Read-only guard failed'
grep -q mmcblk0p47 /proc/mounts && stop 'Partition mounted'
echo 'Checking unmounted userdata; no repair will be performed.'
/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$P"
rc=$?
echo "E2FSCK EXIT: $rc"
stop 'Check complete. Photograph output. Return to lk2nd manually.'
INIT
chmod 755 rd/init rd/bin/busybox rd/bin/e2fsck rd/bin/blkid rd/lib/ld-linux-aarch64.so.1
sh -n rd/init
cp rd/init "$OUT/maintenance-init.txt"
(cd rd; find . | cpio -o -H newc -R 0:0 --quiet | gzip -9) > ramdisk.gz
dtc -q -I dtb -O dtb -o board.dtb "$DTB"
cat "$IMAGE" board.dtb > kernel
python3 "$MK" --kernel kernel --ramdisk ramdisk.gz --cmdline 'console=tty0 clk_ignore_unused pd_ignore_unused msm.separate_gpu_kms=1 sysctl.kernel.firmware_config.ignore_sysfs_fallback=1 printk.devkmsg=on panic=10 loglevel=7 log_buf_len=8M' --base 0x80000000 --kernel_offset 0x00008000 --ramdisk_offset 0x02200000 --tags_offset 0x02000000 --second_offset 0x00f00000 --pagesize 4096 --output "$OUT/boot-gts3llte-maintenance.img"
python3 - "$OUT/boot-gts3llte-maintenance.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: assert f.read(8)==b'ANDROID!'
assert os.path.getsize(p)<=75497472
PY

# Separate, conspicuously named repair candidate. Booting it is a write
# operation; never select it automatically or flash it persistently.
python3 - rd/init <<'PY'
from pathlib import Path
import sys
p=Path(sys.argv[1])
s=p.read_text()
old="""blockdev --setro "$P" || stop 'Cannot set block device read-only'
[ "$(blockdev --getro "$P")" = 1 ] || stop 'Read-only guard failed'
grep -q mmcblk0p47 /proc/mounts && stop 'Partition mounted'
echo 'Checking unmounted userdata; no repair will be performed.'
/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$P"
rc=$?
echo "E2FSCK EXIT: $rc"
stop 'Check complete. Photograph output. Return to lk2nd manually.'"""
new="""grep -q mmcblk0p47 /proc/mounts && stop 'Partition mounted'
[ -z "$(ls /sys/class/block/mmcblk0p47/holders)" ] || stop 'Partition has holders'
blockdev --setro "$P" || stop 'Cannot set block device read-only'
[ "$(blockdev --getro "$P")" = 1 ] || stop 'Read-only guard failed'
label=$(/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/blkid -p -s LABEL -o value "$P") || stop 'Cannot identify filesystem label'
fstype=$(/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/blkid -p -s TYPE -o value "$P") || stop 'Cannot identify filesystem type'
echo "Filesystem: $label ($fstype)"
[ "$label" = gsistore ] || stop 'Wrong filesystem label'
[ "$fstype" = ext4 ] || stop 'Wrong filesystem type'
echo 'PRE-REPAIR READ ONLY CHECK'
/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$P"
rc=$?
echo "PRECHECK EXIT: $rc"
case "$rc" in
    0) stop 'Filesystem already clean. No repair needed.' ;;
    4) ;;
    *) stop 'Unexpected precheck status; no writes performed.' ;;
esac
blockdev --setrw "$P" || stop 'Cannot enable writes for repair'
[ "$(blockdev --getro "$P")" = 0 ] || stop 'Write guard failed'
echo 'REPAIR: e2fsck preen only, no forced yes'
/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -p "$P"
rc=$?
sync
blockdev --setro "$P" || stop 'Cannot restore block read-only'
[ "$(blockdev --getro "$P")" = 1 ] || stop 'Read-only guard failed'
echo "REPAIR EXIT: $rc"
case "$rc" in
    0|1|2|3) ;;
    *) stop 'Repair incomplete or failed; do not boot Android.' ;;
esac
echo 'POST-REPAIR READ ONLY CHECK'
/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$P"
rc=$?
echo "POSTCHECK EXIT: $rc"
[ "$rc" = 0 ] || stop 'Filesystem not clean; do not boot Android.'
stop 'Repair verified clean. Photograph output. Return to lk2nd manually.'"""
assert s.count(old)==1
s=s.replace(old,new).replace('T825 MAINTENANCE - READ ONLY','T825 REPAIR - USERDATA WRITE ENABLED FOR PREEN')
# Avoid display log spam after the console is available.
s=s.replace("echo 'T825 REPAIR - USERDATA WRITE ENABLED FOR PREEN'","echo 1 > /proc/sys/kernel/printk\necho 'T825 REPAIR - USERDATA WRITE ENABLED FOR PREEN'")
p.write_text(s)
PY
sh -n rd/init
cp rd/init "$OUT/repair-init.txt"
(cd rd; find . | cpio -o -H newc -R 0:0 --quiet | gzip -9) > repair-ramdisk.gz
python3 "$MK" --kernel kernel --ramdisk repair-ramdisk.gz --cmdline 'console=tty0 clk_ignore_unused pd_ignore_unused msm.separate_gpu_kms=1 sysctl.kernel.firmware_config.ignore_sysfs_fallback=1 printk.devkmsg=on panic=10 loglevel=4 log_buf_len=8M' --base 0x80000000 --kernel_offset 0x00008000 --ramdisk_offset 0x02200000 --tags_offset 0x02000000 --second_offset 0x00f00000 --pagesize 4096 --output "$OUT/boot-gts3llte-repair.img"
python3 - "$OUT/boot-gts3llte-repair.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: assert f.read(8)==b'ANDROID!'
assert os.path.getsize(p)<=75497472
PY

# Independent integrity check, no writes, using the proven maintenance init.
python3 - "$OUT/maintenance-init.txt" rd/init <<'PY'
from pathlib import Path
import sys
s=Path(sys.argv[1]).read_text()
old="stop 'Check complete. Photograph output. Return to lk2nd manually.'"
new="""[ "$rc" = 0 ] || stop 'Outer filesystem not clean'
mkdir -p /store
mount -t ext4 -o ro,noload "$P" /store || stop 'Read-only mount failed'
bad=0
for name in system vendor userdata log; do
    f=/store/android/$name.img
    [ -f "$f" ] && [ ! -L "$f" ] || stop "Missing or unexpected $name image"
    echo "IMAGE $name bytes=$(wc -c < "$f")"
    /lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$f"
    rc=$?
    echo "IMAGE $name FSCK EXIT: $rc"
    [ "$rc" = 0 ] || bad=1
    case "$name" in
      system|vendor) /bin/busybox sha256sum "$f" || bad=1 ;;
    esac
done
umount /store || stop 'Unmount failed'
echo "NESTED CHECK STATUS: $bad"
stop 'Integrity check complete. Photograph hashes and exit codes. Return to lk2nd manually.'"""
assert s.count(old)==1
s=s.replace(old,new).replace("echo 'T825 MAINTENANCE - READ ONLY'","echo 1 > /proc/sys/kernel/printk\necho 'T825 INTEGRITY - READ ONLY'")
Path(sys.argv[2]).write_text(s)
PY
sh -n rd/init
cp rd/init "$OUT/integrity-init.txt"
(cd rd; find . | cpio -o -H newc -R 0:0 --quiet | gzip -9) > integrity-ramdisk.gz
python3 "$MK" --kernel kernel --ramdisk integrity-ramdisk.gz --cmdline 'console=tty0 clk_ignore_unused pd_ignore_unused msm.separate_gpu_kms=1 sysctl.kernel.firmware_config.ignore_sysfs_fallback=1 printk.devkmsg=on panic=10 loglevel=4 log_buf_len=8M' --base 0x80000000 --kernel_offset 0x00008000 --ramdisk_offset 0x02200000 --tags_offset 0x02000000 --second_offset 0x00f00000 --pagesize 4096 --output "$OUT/boot-gts3llte-integrity.img"
python3 - "$OUT/boot-gts3llte-integrity.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: assert f.read(8)==b'ANDROID!'
assert os.path.getsize(p)<=75497472
PY
