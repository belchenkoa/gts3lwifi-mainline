#!/bin/busybox sh
# Offline update / rollback. Never invoke under Android.
set -u
P=/dev/mmcblk0p47
OLD=@OLD@
NEW=@NEW@
SIZE=@SIZE@
MODE=@MODE@
ORIGINAL=19940a4ce675a8494ac3d7592203062436f11123c3e968fb68bdf8f6dabd00de
stop() { echo "$*"; sync; while :; do sleep 60; done; }
fail() {
    echo "STOP: $*"
    sync
    if grep -q ' /store ' /proc/mounts; then umount /store || echo 'STORE STILL MOUNTED'; fi
    blockdev --setro "$P" || echo 'WARNING: cannot restore read-only'
    stop 'Return to lk2nd manually. Do not retry blindly.'
}
hashok() { printf '%s  %s\n' "$1" "$2" | sha256sum -c -; }
checkfs() { /lib/ld-linux-aarch64.so.1 --library-path /lib /bin/e2fsck -f -n "$1"; }
probe() { /lib/ld-linux-aarch64.so.1 --library-path /lib /bin/blkid -p -s "$1" -o value "$2"; }
/bin/busybox mkdir -p /proc /sys /dev /bin /store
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
B=$D/vendor.previous-v23.img
L=$D/vendor.previous-v21.img
V21=@V21@
J=$D/vendor.previous-v20.img
V20=@V20@
H=$D/vendor.previous-v19.img
V19=@V19@
F=$D/vendor.previous.img
[ -f "$F" ] && [ ! -L "$F" ] || fail 'Original backup missing'
hashok "$ORIGINAL" "$F" || fail 'Original backup hash mismatch'
[ -f "$H" ] && [ ! -L "$H" ] || fail 'Vendor19 backup missing'
hashok "$V19" "$H" || fail 'Vendor19 backup hash mismatch'
[ -f "$J" ] && [ ! -L "$J" ] || fail 'Vendor20 backup missing'
hashok "$V20" "$J" || fail 'Vendor20 backup hash mismatch'
[ -f "$L" ] && [ ! -L "$L" ] || fail 'Vendor21 backup missing'
hashok "$V21" "$L" || fail 'Vendor21 backup hash mismatch'
T=$D/vendor.pending.img
[ ! -e "$T" ] && [ ! -L "$T" ] || fail 'Pending file exists: investigate before retry'
if [ "$MODE" = update ]; then
    hashok "$OLD" "$V" || fail 'Installed vendor does not match baseline'
    [ ! -e "$B" ] && [ ! -L "$B" ] || fail 'Backup already exists'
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
# USB NCM only. No remote shell, Wi-Fi, or default route.
usb_start() {
    for m in sm5705_muic extcon_sm5705 sm5705_charger s2mm005 phy_qcom_qusb2 phy_qcom_qmp_usb dwc3 dwc3_qcom dwc3_qcom_legacy libcomposite usb_f_ncm; do
        modprobe "$m" 2>/dev/null || :
    done
    for pass in 1 2 3; do
        find /sys/devices -name modalias | while read -r f; do
            a=$(cat "$f" 2>/dev/null) || continue
            case "$a" in *sm5705*|*s2mm005*|*dwc3*|*qusb*|*qmp-usb*) modprobe -q -b "$a" 2>/dev/null || :;; esac
        done
        sleep 1
    done
    C=/sys/kernel/config
    mount -t configfs none "$C" || fail 'Cannot mount configfs'
    U=
    for i in $(seq 30); do
        U=$(ls /sys/class/udc | head -1)
        [ -n "$U" ] && break
        sleep 1
    done
    [ -n "$U" ] || fail 'USB UDC unavailable'
    g=$C/usb_gadget/t825service
    mkdir "$g" || fail 'Cannot create gadget'
    echo 0x04e8 >"$g/idVendor" || fail 'VID'
    echo 0x6860 >"$g/idProduct" || fail 'PID'
    mkdir "$g/strings/0x409" || fail 'strings'
    echo Samsung >"$g/strings/0x409/manufacturer" || fail 'manufacturer'
    echo 'Galaxy Tab S3 offline service' >"$g/strings/0x409/product" || fail 'product'
    echo t825service >"$g/strings/0x409/serialnumber" || fail 'serial'
    mkdir "$g/functions/ncm.usb0" || fail 'NCM unavailable'
    echo 9e:74:30:4f:0e:e6 >"$g/functions/ncm.usb0/host_addr" || fail 'host MAC'
    echo 0a:f5:5d:00:34:59 >"$g/functions/ncm.usb0/dev_addr" || fail 'device MAC'
    echo 'gsi%d' >"$g/functions/ncm.usb0/ifname" || fail 'interface name'
    mkdir -p "$g/configs/c.1/strings/0x409" || fail 'configuration'
    echo ncm >"$g/configs/c.1/strings/0x409/configuration" || fail 'config string'
    ln -s "$g/functions/ncm.usb0" "$g/configs/c.1/" || fail 'NCM link'
    echo "$U" >"$g/UDC" || fail 'Cannot bind UDC'
    for i in $(seq 20); do [ -d /sys/class/net/gsi0 ] && break; sleep 1; done
    [ -d /sys/class/net/gsi0 ] || fail 'NCM interface unavailable'
    ifconfig gsi0 172.16.42.1 netmask 255.255.255.0 up || fail 'NCM address'
    echo 'USB NCM: tablet 172.16.42.1/24; PC 172.16.42.2/24'
}
if [ "$MODE" = update ]; then usb_start; fi
umount /store || fail 'Cannot unmount read-only store'
blockdev --setrw "$P" || fail 'Cannot enable writes'
[ "$(blockdev --getro "$P")" = 0 ] || fail 'Write guard failed'
mount -t ext4 -o rw "$P" /store || fail 'Cannot mount store for update'
if [ "$MODE" = update ]; then
    [ ! -e "$T" ] && [ ! -L "$T" ] || fail 'Pending path appeared'
    [ ! -e "$B" ] && [ ! -L "$B" ] || fail 'Backup path appeared'
    echo 'READY: send exact vendor with T825-SendVendorNcm.ps1 (TCP 8765)'
    /bin/t825-receive "$T" "$SIZE" "$NEW" || fail 'Transfer failed; active vendor remains'
    [ "$(stat -c %s "$T")" = "$SIZE" ] || fail 'Received size mismatch'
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
hashok "$ORIGINAL" "$F" || fail 'Original backup changed'
hashok "$V19" "$H" || fail 'Vendor19 backup changed'
hashok "$V20" "$J" || fail 'Vendor20 backup changed'
hashok "$V21" "$L" || fail 'Vendor21 backup changed'
umount /store || fail 'Store unmount failed'
blockdev --setro "$P" || fail 'Cannot restore read-only'
[ "$(blockdev --getro "$P")" = 1 ] || fail 'Read-only restore failed'
checkfs "$P" || stop 'Postcheck failed; do not boot Android'
stop "VENDOR24 $MODE VERIFIED. Return to lk2nd manually."
