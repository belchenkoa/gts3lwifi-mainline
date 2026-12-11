#!/bin/busybox sh
# Offline update / rollback. Never invoke under Android.
set -u
P=/dev/mmcblk0p47
OLD=@OLD@
NEW=@NEW@
SIZE=@SIZE@
MODE=@MODE@
LOOP=
stop() { echo "$*"; sync; while :; do sleep 60; done; }
fail() {
    echo "STOP: $*"
    sync
    if grep -q ' /source ' /proc/mounts; then umount /source || echo 'SOURCE STILL MOUNTED'; fi
    if [ -n "$LOOP" ]; then losetup -d "$LOOP" || echo 'LOOP STILL ATTACHED'; fi
    if grep -q ' /store ' /proc/mounts; then umount /store || echo 'STORE STILL MOUNTED'; fi
    blockdev --setro "$P" || echo 'WARNING: cannot restore read-only'
    stop 'Return to lk2nd manually. Do not retry blindly.'
}
hashok() { printf '%s  %s\n' "$1" "$2" | sha256sum -c -; }
checkfs() { /lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$1"; }
probe() { /lib/ld-linux-aarch64.so.1 --library-path /lib /bin/blkid -p -s "$1" -o value "$2"; }
/bin/busybox mkdir -p /proc /sys /dev /bin /store /source
/bin/busybox mount -t proc proc /proc || stop 'proc mount failed'
/bin/busybox mount -t sysfs sysfs /sys || stop 'sysfs mount failed'
/bin/busybox mount -t devtmpfs devtmpfs /dev || stop 'devtmpfs mount failed'
/bin/busybox --install -s /bin
export PATH=/bin
exec </dev/null >/dev/console 2>&1
for m in i2c_gpio msm panel_samsung_ams968hh01; do modprobe "$m" || :; done
for i in $(seq 30); do [ -e /sys/class/graphics/fb0 ] && break; sleep 1; done
[ -c /dev/tty0 ] && exec >/dev/tty0 2>&1
echo 1 >/proc/sys/kernel/printk
echo "T825 VENDOR $MODE - OFFLINE WRITE OPERATION"
tr '\000' '\n' </proc/device-tree/compatible | grep -qx samsung,gts3llte || stop 'Wrong device'
for i in $(seq 30); do [ -b "$P" ] && break; sleep 1; done
[ -b "$P" ] || stop 'No userdata'
grep -qx PARTNAME=userdata /sys/class/block/mmcblk0p47/uevent || stop 'Wrong partition'
[ "$(cat /sys/class/block/mmcblk0p47/size)" = 51224543 ] || stop 'Unexpected partition size'
grep -q mmcblk0p47 /proc/mounts && stop 'Partition mounted'
[ -z "$(ls /sys/class/block/mmcblk0p47/holders)" ] || stop 'Partition has holders'
blockdev --setro "$P" || stop 'Cannot enforce read-only'
[ "$(blockdev --getro "$P")" = 1 ] || stop 'Read-only guard failed'
[ "$(probe LABEL "$P")" = gsistore ] || stop 'Wrong label'
[ "$(probe TYPE "$P")" = ext4 ] || stop 'Wrong filesystem'
checkfs "$P" || stop 'Outer ext4 not clean; run separate maintenance'
mount -t ext4 -o ro,noload "$P" /store || stop 'Read-only mount failed'
D=/store/android
[ -d "$D" ] && [ ! -L "$D" ] || fail 'Invalid android directory'
for n in system userdata log vendor; do
    [ -f "$D/$n.img" ] && [ ! -L "$D/$n.img" ] || fail "Invalid $n image"
done
V=$D/vendor.img
B=$D/vendor.previous.img
T=$D/vendor.pending.img
[ ! -e "$T" ] && [ ! -L "$T" ] || fail 'Pending file exists: investigate before retry'
if [ "$MODE" = update ]; then
    hashok "$OLD" "$V" || fail 'Installed vendor does not match baseline'
    [ ! -e "$B" ] && [ ! -L "$B" ] || fail 'Backup already exists'
    # Android already received the exact image by adb push. No live vendor
    # replacement, no ADB root, no microSD, no new USB gadget required.
    # Userdata is a nested unencrypted ext4 file; mount it read-only.
    LOOP=$(losetup -f) || fail 'No free loop device'
    [ -b "$LOOP" ] || fail 'Invalid loop device'
    losetup -r "$LOOP" "$D/userdata.img" || fail 'Cannot attach data read-only'
    [ "$(blockdev --getro "$LOOP")" = 1 ] || fail 'Data loop read-only guard failed'
    mount -t ext4 -o ro,noload "$LOOP" /source || fail 'Cannot mount nested data read-only'
    # Refuse path traversal through symlinked directories.
    for p in /source/media /source/media/0 /source/media/0/Download; do
        [ -d "$p" ] && [ ! -L "$p" ] || fail "Invalid staging directory $p"
    done
    SRC=/source/media/0/Download/T825-vendor19.img
    [ -f "$SRC" ] && [ ! -L "$SRC" ] || fail 'Missing staged T825-vendor19.img'
    [ "$(stat -c %s "$SRC")" = "$SIZE" ] || fail 'Wrong source size'
    hashok "$NEW" "$SRC" || fail 'Wrong source SHA256'
    checkfs "$SRC" || fail 'Source ext4 check failed'
    FREE=$(df -k /store | awk 'END {print $4}')
    case "$FREE" in ''|*[!0-9]*) fail 'Unknown free space';; esac
    [ "$FREE" -ge $((SIZE / 1024 + 65536)) ] || fail 'Insufficient space'
elif [ "$MODE" = rollback ]; then
    hashok "$NEW" "$V" || fail 'Active vendor is not expected update'
    [ -f "$B" ] && [ ! -L "$B" ] || fail 'No rollback image'
    hashok "$OLD" "$B" || fail 'Rollback hash mismatch'
    checkfs "$B" || fail 'Rollback ext4 check failed'
else
    fail 'Invalid mode'
fi
# Detach source before changing outer filesystem mount state.
if [ "$MODE" = update ]; then
    umount /source || fail 'Cannot unmount source'
    losetup -d "$LOOP" || fail 'Cannot detach source'
    LOOP=
fi
umount /store || fail 'Cannot unmount read-only store'
blockdev --setrw "$P" || fail 'Cannot enable writes'
[ "$(blockdev --getro "$P")" = 0 ] || fail 'Write guard failed'
mount -t ext4 -o rw "$P" /store || fail 'Cannot mount store for update'
if [ "$MODE" = update ]; then
    LOOP=$(losetup -f) || fail 'No free loop device'
    [ -b "$LOOP" ] || fail 'Invalid loop device'
    losetup -r "$LOOP" "$D/userdata.img" || fail 'Cannot reattach data read-only'
    [ "$(blockdev --getro "$LOOP")" = 1 ] || fail 'Data loop read-only guard failed'
    mount -t ext4 -o ro,noload "$LOOP" /source || fail 'Cannot remount nested data'
    for p in /source/media /source/media/0 /source/media/0/Download; do
        [ -d "$p" ] && [ ! -L "$p" ] || fail "Invalid staging directory $p"
    done
    [ -f "$SRC" ] && [ ! -L "$SRC" ] || fail 'Source disappeared'
    hashok "$NEW" "$SRC" || fail 'Source changed after preflight'
fi
if [ "$MODE" = update ]; then
    [ ! -e "$T" ] && [ ! -L "$T" ] || fail 'Pending path appeared'
    cp "$SRC" "$T" || fail 'Copy failed (original vendor remains)'
    sync
    hashok "$NEW" "$T" || fail 'Staged copy hash mismatch'
    checkfs "$T" || fail 'Staged ext4 check failed'
    ln "$V" "$B" || fail 'Cannot preserve old vendor'
    sync
    hashok "$OLD" "$B" || fail 'Backup verification failed'
    mv -f "$T" "$V" || fail 'Atomic replacement failed'
    EXPECT=$NEW
else
    mv -f "$B" "$V" || fail 'Atomic rollback failed'
    EXPECT=$OLD
fi
sync
hashok "$EXPECT" "$V" || fail 'Final hash mismatch'
checkfs "$V" || fail 'Final vendor ext4 check failed'
if [ "$MODE" = update ]; then
    umount /source || fail 'Data unmount failed'
    losetup -d "$LOOP" || fail 'Data loop detach failed'
    LOOP=
fi
umount /store || fail 'Store unmount failed'
blockdev --setro "$P" || fail 'Cannot restore read-only'
[ "$(blockdev --getro "$P")" = 1 ] || fail 'Read-only restore failed'
checkfs "$P" || stop 'Postcheck failed; do not boot Android'
stop "VENDOR $MODE VERIFIED. Return to lk2nd manually."
