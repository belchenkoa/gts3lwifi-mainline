# Audit 004 — boot init, security, dependency baseline

Main baseline `7f5aee8672713817ead99be15863af0870d210b1`; upstream gsi branch pinned at `29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba` (compare gsi to itself). This is a source baseline, not proof of released artifact provenance.

## Reviewed full files (main)
- `android/device-gts3/manifests/gts3.xml`: AOSP 15 r36 (README), Mesa tag mesa-26.3.0, libcamera df8e348d64b4932a0676256ed24f0da3ee9438bc, libyaml 2c891fc7a770e8ba2fec34fc6b545c672beb37e6, aospext 8c3075ffb6005b1c317e69d4da4071dc2403e0f9, peripheral camera 8a63cd4a0e8b8a0511e424953b041b38c9e6c0d6. Resolve tags to SHAs, capture repo manifest -r and toolchain/image hashes after sync. No sync/build executed.
- `android/device-gts3/patches/apply.sh`: seven explicit patches, reverse-check skips applied, --check mode, fail-fast. No transaction across projects; clean checkout required after partial failure. Check all seven patches on pinned tree.
- `android/device-gts3/vintf/manifest.xml`: empty top-level manifest, FCM 202404; HAL fragments supply declarations; effective merged VINTF still unverified.
- `android/device-gts3/init/init.gts3.rc`: renderD128 chmod 0666 (SELinux must provide isolation), forced memfd, CPU groups background 0-1, rmtfs root read-only (-r), tqftpserv root, both oneshot; no modem on main T825.
- `android/device-gts3/PLAN.md`: upstream reports display/touch/S-Pen on a T825 tester with **older GloDroid vendor**, not current open vendor. Important correction to earlier blanket statements: physical display has some prior evidence. Rotation remains unresolved; test current baseline. Plan is historical (proposed physical repartition conflicts with newer nested layout). Upstream acceptance targets: 100 suspend cycles, 50 boots, 8 h video, 24 h Wi-Fi and memory soak, VTS, both models. Full LineageOS 24 on new kernel is future phase, not existing legacy ROM.

## GSI source review (selected lines and keyword scan; not every line)
`gsi/ramdisk/init` blob b785da1d6c1ec608702dfe1ce6a3659c6d888408, 886 lines:
- P0 lines 123–136, 878–884: default SELINUX=permissive, sets kernel permissive_lock, then bypasses standard first-stage init by switch_root to selinux_setup. Enforcing must be tested, not merely toggled.
- P0 lines 123–133, 775–778: failure path starts unauthenticated nc root shell without bind restriction, normal NCM debug path binds 172.16.42.1 port 23; gate both behind explicit debug flag, remove in release, use authenticated ADB. Failure path comment says 5 min but code sleeps 120 seconds. Default USB=net; actual release cmdline still needs verification.
- P0 line 540–541: /data expected unencrypted, mounted ext4 with loop7. No release-grade FBE confirmed. Verify fstab and storage/key protection.
- P0 lines 514–536, 700–713: optional system/vendor/odm overlays from store; verify trust boundaries, eliminate uncontrolled overrides in release.
- P1 lines 170–205: nested GPT via loop device starting at stock partition offset, then second loop for data; check partition validation and encryption compatibility.
- P1 lines 680–719: picks DRM card with connectors (or vkms); injects SurfaceFlinger orientation 90, while DT rotation is 270 counterclockwise. Need compare touch coordinate transforms, input device properties and physical four-way rotation; no blind change.
- P1 lines 303–308: reads preserved bdwlan30.bin from boot partition when stock system no longer contains it; partially addresses checkpoint 002 concern. Installer preservation of all other required assets still not verified.
- P1 lines 780–790: watchdog and log streaming, sync every second; quantify storage and standby cost; gate debug logging in release.
`gsi/tools/mkvendor-standalone.sh` keyword scan: postprocess modules and firmware symlinks, redistributable firmware, zero free blocks. Full script review and reproducibility pending.

## Next
Audit actual installer, HAL source and security policy fragments, kernel package and patch details. Pin modem and IPA branch revisions. Document limits of connector enumeration; build/hardware test absent. No code modified.
