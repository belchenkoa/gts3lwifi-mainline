# Android mainline SM-T825 — audit checkpoint 001

Baseline upstream commit: `7f5aee8672713817ead99be15863af0870d210b1`. Scope: Open Android, not legacy LineageOS or Waydroid. No firmware modifications.

## Reviewed in full
- `README.md`
- `docs/install.md`
- `docs/dual-boot-install.md`

## Findings (documentation evidence, not independent hardware verification)
- AOSP 15 open vendor + arm64 A/B GSI 15–17, mainline 7.3.1 as named by upstream. TrebleDroid AOSP 16 is the documented tested image; do not assume all GSIs work.
- Upstream explicitly pauses Open Android and recommends LineageOS 24 for daily use. Screenless T820 test board means Android display unproven; real tablet touch does not follow rotation. T825 Android not validated in install guide. Linux/Plasma results are not Android HAL validation.
- T825 main disables modem; separate `t825-modem` branch enables it. IPA 2.5 mainline data path missing per README; SIM/SMS/registration unverified. Top speakers omitted until tested. T825 GNSS off.
- No Samsung vendor blobs does not mean blob-free: installer reads stock firmware from system/modem/apnhlos/efs; fingerprint uses Samsung HAL and libraries according to README. Preserve partitions. Inventory exact dependency and licenses.
- Installer erases userdata; old recovery can erase both systems. Wrong lk2nd model can loop. Windows installer not tested per guide. Require recovery/stock image and backup before hardware tests.
- Documentation drift: dual-boot-install title test 1, examples test 3, general install test 4; README reports fingerprint/Widevine test advances, install guide says not yet. Verify release vs main and artifact provenance.
- T825 Linux tests reported for UI/Wi-Fi/audio, not general Android support. T825 model ID 246 vs 291 T820; board revisions 00/02/04/05 per README.

## Next checkpoint
1. Enumerate repository paths, locate Android vendor manifests/build scripts, external repos and pinned revisions.
2. Read dual-boot, partition, kernel and T825 DTS sources. Trace boot, storage, firmware and recovery.
3. Audit HALs, graphics/input rotation, SELinux, VINTF, encryption, power, modem and build CI. Record exact paths and findings separately. Use evidence levels: source verified / upstream reported / build verified / hardware verified / unknown.
4. No build or device testing performed yet. Do not mark audit complete until source coverage and outstanding gaps are recorded.
