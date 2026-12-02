# Audit 005 — HAL, installer, LTE

Main baseline 7f5aee8672713817ead99be15863af0870d210b1. GSI baseline see 004.

## Source evidence
- `android/device-gts3/fstab/fstab.gts3` complete: loop7 ext4 /data without fileencryption or metadata encryption; misc recovery command, SD/USB vold. Comment warns factory reset can destroy store; current OrangeFox claims isolation, so test actual recovery route and both layouts before reset.
- `pmaports/linux-postmarketos-qcom-msm8996/0200-selinux-Add-a-permissive-lock.patch` complete: under SECURITY_SELINUX_DEVELOP, lock cannot be cleared, enforcing request succeeds but new_value=false. Remove from production kernel or ensure impossible to activate; actual enforcing test mandatory.
- `android/device-gts3/hal/sensors/iio.cpp` complete: four IIO sensors, mount matrix, boottime timestamp request, scan alignment, rates. Verify axis matrix, fallback timestamp, scale and parseType bounds (shift and zero bits not validated here), VTS, suspend/resume. This is not the complete sensor HAL.
- `android/device-gts3/hal/health/health-mainline.c` keyword scan and lines 100–270: default 50% battery, 25 C if temp unavailable, unknown health becomes good if present, non-good health suppressed for 10s. These are reporting issues, not proof hardware charging safeguards disabled. Prioritize honest reporting and verify kernel thermal protections independently before long unattended charging. Inspect rest of Binder implementation later.
- `android/device-gts3/hal/gnss/Gnss.cpp` keyword scan and lines 45–230: start reports SESSION_BEGIN and success even if request failed, waits for modem; injectLocation returns success even if invalid/failed; deleteAidingData ignores request failure; unsupported extensions. Validate callback behavior and reconnect, VTS. No GNSS claim on current T825 DT.
- `scripts/dualboot/twrp/update-binary` keyword scan and lines 559–675: explicitly extracts Wi-Fi bdwlan30.bin and stock fingerprint libraries before destructive layout; missing files warn rather than abort, Wi-Fi calibration loss and unavailable fingerprint possible. New whole-storage layout overwrites stock system contents. Hash stream checked after writing (lines 328–348), so failure may leave partial image; require recovery plan, verify size and checksum before commit to boot. Exact complete installer and PC script still not audited.
- `pmaports/linux-postmarketos-qcom-msm8996/APKBUILD.pmaports` lines 1–35: version 7.3.1, pkgrel 25, kernel.org tarball, clang/LLVM, !check. Full source list/checksums not yet audited.

## LTE branch comparison against upstream main
- `t825-modem` af2e4e682776d6b71310b34f46985ccc78c4669b: 3 ahead, 176 behind at comparison; DTS reviewed in full: removes MSS disable, retains reserved pins/memory and missing top DAI. Ten changed paths including tester script, firmware and package changes. Selectively port and retest, do not wholesale merge.
- `ipa-v2` f9e3eaf9d1946a4c7b8c7763262c71a6e87d6421: 3 ahead, 176 behind; eight WIP patches under wip/ipa-v2. `docs/ipa-v2.md` read fully: author reports compile-tested only, not packaged or hardware tested. Register/status/IRQ and DMA prerequisites implemented; BAM transport, command tables, endpoints/QMI, device data and DT missing. Mobile data is substantial development, Android Radio HAL additional task. No claim LTE works.

## Remaining limits
GitHub connector code search on fork returned no results; upstream search gives partial indexed paths. No full checkout/tree enumeration, compilation, VTS/CTS or hardware tests. HAL review is selective, not exhaustive. Next: consolidated decision and execution plan; deep audit continues with pinned local checkout and build environment. No firmware changes.
