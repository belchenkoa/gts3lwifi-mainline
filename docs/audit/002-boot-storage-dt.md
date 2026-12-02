# Audit 002 — boot, storage, T825 device tree

Baseline: upstream 7f5aee8672713817ead99be15863af0870d210b1. See 001-baseline.md.

## Source inspected
- `dts/msm8996-samsung-gts3llte.dts` (complete): includes Wi-Fi DTS, sets msm-id 246, board revisions 00/02/04/05, reserves 0x93000000–0x99000000 (96 MiB), disables `mss_pil`, reserves GPIO 25–28 and 58–61, deletes top speaker DAI. These are source-confirmed limitations. TrustZone pin ownership and possible reset are upstream comments, not independently tested. Do not enable pins or modem blindly.
- `scripts/dualboot/gts3-layout` (complete): destructive generic GPT/MBR layout helper; default system 8G/data 6G differ from current install defaults documented elsewhere; inspect caller overrides before declaring bug. Accepts arbitrary existing disk path and `yes` bypass; no target identity check locally. High impact misuse risk; test only on disposable image. Uses 512-byte sectors explicitly, no independent sector-size validation; review supported media. Temporary files under /tmp use PID; cleanup on failures not guaranteed. No runtime tests.
- `pmaports/device-samsung-gts3lwifi/20-gts3-dualboot.sh` (complete): detects nested GPT, maps spans via dm-linear, falls back to loop device. Fallback may lose inline crypto; verify actual encryption mode, failure diagnostics and cleanup. This is Nura code, not Android gsi-init.

## Documentation inspected
- `docs/kernel-7.3.md`: upstream reports 70 msm8996 patches, 133 board patches, 31 Android/recovery patches at documented baseline (not current count). Shared config gts3-android.config merged in prepare; patch 0198 extended by 0203/0205. SELinux permissive lock, ashmem shim, DRM fence, qseecom and codec2 changes need source review. No independent build.
- `docs/partitions.md`: current installer may overwrite stock system/cache/hidden/userdata contents while retaining Samsung GPT. Earlier install documentation says system untouched: do not rely on that assertion. Firmware extraction/preservation before destructive writes must be traced in current installer. Android uses loop devices, Nura dm-linear. Android-only documented 4 GiB system, 1 GiB vendor; dual boot data 4 GiB. T820 all five layouts reported tested 2026-11-23, not independently verified.
- `docs/dual-boot.md`: reviewed first 20,000 characters and tail from line 450; middle/tail overlap not established, do not mark full review. S-Boot -> lk2nd v2 -> extlinux -> kernel/initramfs/DTB; v2 increases kernel window to 70 MiB, hybrid MBR for nested GPT. Upstream T820 AOSP16 sys.boot_completed=1; not evidence of physical display readiness. T825 image-only assembly reported. RTC writes with allow-set-time reportedly hang; clock offset shared via /gts3/clock. Mainline OrangeFox lacks MTP gadget, uses ADB.

## Next
Locate external Android source branch/repo and pinned commit; inspect gsi-init, actual vendor build, HAL manifest/config, SELinux patches, installer firmware staging, DTB generation, and current APKBUILD. Review remainder of dual-boot doc. Audit source tree coverage still incomplete. No device or build access, no firmware code changes.
