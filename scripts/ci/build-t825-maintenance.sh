#!/usr/bin/env bash
set -Eeuo pipefail
W=$1 G=$2 IMAGE=$3 DTB=$4 MK=$5 BB=$6 OUT=$7
D="$W/maintenance"
mkdir -p "$D"/{lists/partial,cache/archives/partial,root,rd/bin,rd/lib}
cd "$D"
echo 'deb [arch=arm64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://ports.ubuntu.com/ubuntu-ports jammy main universe' > sources.list
opts=(-o "Dir::Etc::sourcelist=$PWD/sources.list" -o Dir::Etc::sourceparts=- -o "Dir::State::lists=$PWD/lists" -o "Dir::Cache=$PWD/cache" -o APT::Architecture=arm64 -o APT::Architectures=arm64)
apt-get "${opts[@]}" update
apt-get "${opts[@]}" download e2fsprogs:arm64 libext2fs2:arm64 libcom-err2:arm64 libblkid1:arm64 libuuid1:arm64 libc6:arm64 libss2:arm64
for p in *.deb; do dpkg-deb -x "$p" root; done
sha256sum *.deb > "$OUT/maintenance-dependencies.txt"
cp "$BB" rd/bin/busybox
cp root/sbin/e2fsck rd/bin/e2fsck
cp root/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 rd/lib/
python3 - "$D" <<'PY'
from pathlib import Path
import subprocess,re,sys,shutil
d=Path(sys.argv[1])
dirs=[d/'root/lib/aarch64-linux-gnu',d/'root/usr/lib/aarch64-linux-gnu']
todo=[d/'rd/bin/e2fsck',d/'rd/lib/ld-linux-aarch64.so.1']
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
print('ARM64 e2fsck dependency closure:',sorted(seen))
PY
cat > rd/init <<'INIT'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc /sys /dev /bin
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sysfs /sys
/bin/busybox mount -t devtmpfs devtmpfs /dev
/bin/busybox --install -s /bin
export PATH=/bin
exec </dev/null >/dev/console 2>&1
echo 'T825 MAINTENANCE - READ ONLY'
stop() { echo "$*"; while :; do sleep 60; done; }
tr '\000' '\n' </proc/device-tree/compatible | grep -qx samsung,gts3llte || stop 'Wrong device'
P=/dev/mmcblk0p47
for i in $(seq 30); do [ -b "$P" ] && break; sleep 1; done
[ -b "$P" ] || stop 'No userdata device'
grep -qx PARTNAME=userdata /sys/class/block/mmcblk0p47/uevent || stop 'Wrong partition'
[ "$(cat /sys/class/block/mmcblk0p47/size)" = 51224543 ] || stop 'Unexpected partition size'
grep -q mmcblk0p47 /proc/mounts && stop 'Partition mounted'
echo 'Checking unmounted userdata; no repair will be performed.'
/lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$P"
rc=$?
echo "E2FSCK EXIT: $rc"
stop 'Check complete. Photograph output. Return to lk2nd manually.'
INIT
chmod 755 rd/init rd/bin/busybox rd/bin/e2fsck rd/lib/ld-linux-aarch64.so.1
sh -n rd/init
cp rd/init "$OUT/maintenance-init.txt"
(cd rd; find . | cpio -o -H newc -R 0:0 --quiet | gzip -9) > ramdisk.gz
dtc -q -I dtb -O dtb -o board.dtb "$DTB"
cat "$IMAGE" board.dtb > kernel
python3 "$MK" --kernel kernel --ramdisk ramdisk.gz --cmdline 'console=tty0 clk_ignore_unused pd_ignore_unused msm.separate_gpu_kms=1 loglevel=4' --base 0x80000000 --kernel_offset 0x00008000 --ramdisk_offset 0x02200000 --tags_offset 0x02000000 --second_offset 0x00f00000 --pagesize 4096 --output "$OUT/boot-gts3llte-maintenance.img"
python3 - "$OUT/boot-gts3llte-maintenance.img" <<'PY'
import os,sys
p=sys.argv[1]
with open(p,'rb') as f: assert f.read(8)==b'ANDROID!'
assert os.path.getsize(p)<=75497472
PY
