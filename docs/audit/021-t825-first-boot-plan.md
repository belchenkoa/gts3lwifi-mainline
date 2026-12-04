# SM-T825 — experimental Android 16 first boot plan

## Inputs
- Linux 7.3.1 and T825 DTB, local kernel build 47086905950-2.
- AOSP 15 standalone vendor from successful run 47367949899-1.
- Boot ramdisk at upstream commit 29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba, USB=android, no VKMS.
- TrebleDroid ci-20250617, ARM64 vanilla, exact asset SHA256 d06c66e45c6d1e8d61b45d1261a65cb7ccf2e7946739602011e500a12ae55ad6. This older GSI is deliberately selected because upstream reported it booting on the T820 headless board; it is not the latest security-patched Android.
- lk2nd T825 from dualboot-test4 (same digest as dualboot-test1..3).

## Before installation — mandatory
Do not use the generated kit as a ready-to-flash ROM. Verify the exact device model SM-T825, bootloader unlock/FRP status, current firmware and recovery. Obtain matching Samsung stock firmware for its region and bootloader revision, verify recovery/download mode, and make independent external backups of personal data, EFS and modem-related partitions, current boot/recovery and stock firmware. Do not copy or restore another device's EFS. Verify backups by reading them back and hashing; keep them off internal storage. Confirm USB transport and available free space. Do not erase stock system, APNHLOS, modem or EFS: firmware links depend on them.

## Offline gates
Verify kit SHA256SUMS, ext4 checks, Android API 36, ARM64 system image layout, vendor VINTF manifests, linker/VNDK expectations, boot image and lk2nd layout. A green packaging workflow is not proof of VINTF compatibility. Check VINTF using AOSP checkvintf with extracted system/vendor trees and appropriate SKU/properties; investigate failures, do not disable checks silently. No automated device writes.

## Installation approval gate
Only after review and explicit user approval: choose lk2nd boot-partition route (not recovery/dualboot route) and confirm current device state. Upstream installer is copied as reference, not executed or approved. It overwrites userdata, builds a store filesystem and flashes the kernel through lk2nd. Adapt to T825-only, serial-pinned operation, validate lk2nd version, partition size and boot capacity, and add explicit destructive confirmation. Do not mix direct stock boot image flashing with lk2nd fastboot. Preserve the stock system partition. A recovery-ready user and working USB connection are required.

## Hardware tests
1. Boot and reboot, log capture, display at native resolution, touch in four rotations, S Pen.
2. GPU rendering, Wi-Fi, Bluetooth, audio, cameras and sensors; test each separately.
3. Charging, temperature, suspend and battery drain; do not leave first test unattended.
4. LTE/GNSS are deferred: modem path is disabled in current kernel DT. Do not claim working cellular service.
5. Roll back via matching stock firmware/recovery if boot fails; restoring user data requires verified backups.

## Security
Experimental SELinux permissive and unencrypted /data, nonsecure KeyMint, upstream failure debug shell. No sensitive accounts or daily use. USB=android selected in existing boot candidate, so upstream USB NCM shell instructions do not necessarily apply. Confirm actual adb/log availability before test. No public release or automated flashing.
