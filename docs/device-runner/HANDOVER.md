# SM-T825 hardware runner — HANDOVER

## Status (2026-12-08)

Infrastructure files committed to **android-mainline-t825**. NO LIVE HARDWARE TESTS OR FLASH PERFORMED. Do not equate green offline FCM audit with a working ROM. New Windows runner registration must be performed on the physical laptop.

Repository: https://github.com/belchenkoa/gts3lwifi-mainline (PUBLIC).
Existing Linux runner: oni-chan, labels self-hosted/Linux/X64/android-mainline; root ~/android/mainline; artifacts ~/android/mainline/artifacts. Existing build workflows unchanged.
New Windows runner: t825-device, labels self-hosted/Windows/X64/t825-device; platform tools at C:\Temp\platform-tools; runner C:\ActionsRunner\t825-device; kits C:\T825-Device\kits; private logs C:\T825-Device\logs.
Device: SM-T825/gts3llte, USB serial 9fa7fa31, lk2nd compatible samsung,gts3llte. Expected boot 75497472 bytes; userdata 26226966016 bytes. Mismatch blocks preflight.
Last successful offline audit: https://github.com/belchenkoa/gts3lwifi-mainline/actions/runs/48005077666
Authoritative gating: docs/audit/062-final-verdict-device-preflight.md. Original/inherited FCM exits 65; experimental FCM exits 0. First Android 16 boot not proven. Preserve current kernel, GSI, vendor build pipeline.

## Setup on Windows laptop

1. Install PowerShell 7 or newer, Samsung device USB drivers and Platform Tools in C:\Temp\platform-tools. Verify adb.exe and fastboot.exe from PowerShell.
2. Visit GitHub repository Settings > Actions > Runners > New self-hosted runner > Windows x64. Follow the generated runner release download and integrity verification instructions. Do not paste the short-lived registration token into chat.
3. Extract the official runner to C:\ActionsRunner\t825-device. Run the GitHub-generated config.cmd command with the one-time token; specify name t825-device, custom label t825-device and work folder _work. Retain the automatically supplied system labels. Configure as Windows service at installation time, using a dedicated low-privilege account.
4. Give the service account read access to C:\Temp\platform-tools, own runner directory and C:\T825-Device\kits and logs. Grant restricted read-only access to the Linux-side SMB share only when transferring. Keep private logs out of public shares.
5. Set GitHub Actions runner service to Automatic and start. Under the ACTUAL service identity run a read-only test with scripts/device/Device.ps1 -Mode preflight. Compare results with interactive adb devices -l, fastboot devices, Get-PnpDevice -PresentOnly. Interactive USB visibility alone does not establish service-account USB visibility.
6. Confirm runner online/idle at GitHub Settings > Actions > Runners. Prevent Windows sleep and USB autosuspend during active tests. Do not run external PR workloads on this host.

GitHub warns that permanent self-hosted runners should generally not be used in public repositories; moving this hardware runner to a restricted private repository is recommended before production usage.

## Device scripts

- scripts/device/Device.ps1 -Mode host: inspect host tools/service identity and enumerated USB; no writes.
- Mode preflight: serial and model checked in ADB mode, serial and lk2nd compatible checked in fastboot; partition capacity checked in fastboot. No writes/reboot.
- Mode diagnostics: best-effort logcat all buffers, dmesg, getprop, dumpsys, lshal/service list, VINTF, SELinux, tombstones listing, pstore, boot.prev.log, gsi-init, GPU, Wi-Fi, Bluetooth, audio, thermal, memory/storage. Command timeouts, partial results persist. Full logs stored locally, not uploaded.
- Mode smoke: await sys.boot_completed=1 (240 s default), record kernel/SDK and available service properties, monitor available /proc/sys/kernel/random/boot_id across polls; two observed boot-ID changes are recorded as a bootloop. A timeout without confirmed boot-ID changes only SUGGESTS a bootloop; it does not prove one. Never reboot or write.
- Mode reboot: manual CLI only, requires -Approval REBOOT-SM-T825-9fa7fa31 and verified serial/model or lk2nd compatible; no automatic workflow uses it. Device reboot is operationally disruptive but is not a partition write.
- Mode flash: intentionally ALWAYS fails closed. No fastboot flash/erase command is implemented.

The upstream gsi/ramdisk/init (commit 29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba) logs gsi-init to /dev/kmsg and writes /android/boot.log and boot.prev.log on gsistore. USB=android suppresses the normal USB NCM telnet interface; upstream fail() can re-enable a debug gadget on failure. Do not assume port 23 is available.

## Workflows

- .github/workflows/device-preflight.yml: safe preflight; push only on docs/device-runner/requests/preflight.request in android-mainline-t825 plus declared workflow_dispatch.
- .github/workflows/device-diagnostics.yml: read-only collection; push on docs/device-runner/requests/diagnostics.request, plus declared workflow_dispatch.
- .github/workflows/device-smoke-test.yml: non-destructive boot check; push on docs/device-runner/requests/smoke.request, plus declared workflow_dispatch.
- .github/workflows/device-flash.yml: checksum and explicit approval fields; hard fail with NO FLASH, even if correctly filled.
- .github/workflows/device-static-check.yml: GitHub-hosted syntax/safety validation on trusted branch pushes; NO physical device access.

All use self-hosted/Windows/X64/t825-device, shared concurrency t825-physical, cancel-in-progress false, contents: read, pinned checkout and upload actions, no PR trigger, repository/branch/actor checks, timeouts. They upload only a redacted device-output/public-summary.json with seven-day retention; raw logs remain in C:\T825-Device\logs. Do not upload personal/sensitive logs to a public repo.

**GitHub limitation:** workflow_dispatch can only be used when the workflow file is present on the DEFAULT branch. The current default branch is main, and these files were deliberately added ONLY to android-mainline-t825. Thus manual Actions UI/gh workflow run --ref cannot yet be assumed to work; registering minimal dispatchers on main requires a separate owner decision. The linked GitHub connector does NOT expose the API to create a new workflow_dispatch run. For branch-only manual read-only execution WITHOUT touching main, create or update the specific request marker under docs/device-runner/requests/ in android-mainline-t825 and commit/push as belchenkoa. E.g. edit docs/device-runner/requests/diagnostics.request to a new unique UTC timestamp; this queues only diagnostics. Similarly preflight.request or smoke.request. GitHub web editor or GitHub connector create_file/update_file can make this trusted commit. Keep these marker files inert plaintext; they are not executed. There is NO marker trigger for flashing. Old queued read-only preflight jobs from infrastructure-development pushes (e.g. 48021998404) may remain: CANCEL them in Actions UI before attaching the runner to avoid unexpected read-only runs. The runner must be online before any read-only test can be considered validated. Do not merge firmware changes into main to work around this limitation.

## Kit build, transfer and retention

1. On oni-chan, verify cd ~/android/mainline/artifacts/test-kit-48001449954-1 && sha256sum -c SHA256SUMS.
2. Ensure Linux tools e2fsprogs, xz, img2simg (android-sdk-libsparse-utils), coreutils.
3. From the repository checkout run:
   bash scripts/device/PrepareStore.sh "$HOME/android/mainline/artifacts/test-kit-48001449954-1" "$HOME/android/mainline/artifacts/t825-store-VERSION" 26226966016
4. This creates OFFLINE Android sparse store.simg containing ext4 gsistore with android/system.img, vendor.img, userdata.img, log.img. It also retains boot-gts3llte.img, a provenance record and SHA256SUMS. Original source GSI and kernel/vendor artifacts are not altered. Check sha256sum on the release SHA256SUMS and record the precise result.
5. Transfer over a local wired LAN via a read-only SMB share. For other network conditions, Tailscale plus SMB is an option if installed and authenticated. In Windows PowerShell run:
   ./scripts/device/VerifyTransfer.ps1 -Source '\\HOST\share\t825-store-VERSION' -ManifestSha256 'EXACT_SHA256_FROM_LINUX'
   The destination is C:\T825-Device\kits\<manifesthash>. A completed verified kit is never overwritten; last-verified.json points at the newest. Failed partial transfers remain in separate pending folders for inspection.
WSL2-specific staging on the existing oni-chan Windows host: Linux's ~/android/mainline/artifacts normally lives inside the WSL virtual disk, not a directly shared SMB folder. After successful store assembly in WSL, copy only the finished release folder (NOT the 26-GB raw temporary image) to a Windows host path:
   mkdir -p /mnt/c/T825-Kits
   cp -a "$HOME/android/mainline/artifacts/t825-store-VERSION" /mnt/c/T825-Kits/
   (cd /mnt/c/T825-Kits/t825-store-VERSION && sha256sum -c SHA256SUMS)
On that Windows host, expose C:\T825-Kits over SMB as read-only for a dedicated authenticated account, restrict Windows firewall access to trusted LAN/Tailscale peers (no guest/public share), then from the second notebook use \\ONI-CHAN\T825-Kits\t825-store-VERSION. Do not directly expose Linux WSL internal home via Windows sharing.

6. Relative transfer choice: direct LAN and SMB avoid internet egress and cloud storage caps; Tailscale adds encrypted routing and may use a relay that reduces throughput; GitHub Actions Artifacts have per-plan quotas/retention and require cloud upload and download of multi-GB objects. Use Actions artifacts for SMALL REDACTED test summaries, not canonical ROM storage. Never assume a transfer rate before measurement.
7. No automated cleanup of verified kits. Never remove previously successful images. Temporary failed staging requires operator review before deletion. For PRIVATE diagnostic logs ONLY, run scripts/device/Cleanup.ps1 -OlderThanDays 30 to preview eligible files, then use -Execute only after reviewing the list. This script never removes C:\T825-Device\kits.

## Safety and authorization

No auto flashing on commits. Each future write operation must be scoped to exact kit manifest SHA256 and separately explicitly approved. Allow only lk2nd boot and physical userdata, never PIT, XBL, ABOOT, EFS, modem, APNHLOS, recovery or stock system. No Odin automation and no automatic flash retry. No parallel physical tasks. No untrusted PR execution. Verify offline matching Samsung firmware/region and primary bootloader revision, download/recovery paths, device-specific EFS/boot/recovery/modem backups as appropriate, USB stability, physical battery and tested rollback BEFORE implementing a flash step. Do not restore EFS from another tablet. The preflight serial/model checks are NOT proof of successful recovery.

## Actual checks, remaining blockers

Confirmed by GitHub connector: repo is public, android-mainline-t825 exists, audit 48005077666 succeeded, upstream installer and gsi/ramdisk/init inspected, infrastructure files published in development branch. Static GitHub-hosted syntax and hard-flash-denial gate succeeded at https://github.com/belchenkoa/gts3lwifi-mainline/actions/runs/48021837560. After fixing a duplicate trailing PowerShell fragment, both Linux syntax/safety and Windows mock-transfer CI jobs succeeded for the current Device.ps1 at https://github.com/belchenkoa/gts3lwifi-mainline/actions/runs/48023639924 (jobs 147330702802 and 147330702233). Additional functional Windows-hosted mock transfer verification (SHA256, repeat transfer, tamper rejection and retention) succeeded at https://github.com/belchenkoa/gts3lwifi-mainline/actions/runs/48022471058 (Windows job 147326723816). This is NOT a hardware test. Windows preflight jobs remain queued pending Windows runner registration. Existing offline kit remains marked experimental.

Unverified: Windows service registration, physical USB in service account, actual PowerShell script execution on Windows, store.simg build and SHA256 verification, LAN/SMB/Tailscale transfer, real diagnostic retrieval, Android first boot or hardware functionality. No successful hardware workflow/run URL exists yet. The user must operate the Windows laptop and register the service using the one-time GitHub token. The GitHub connector cannot directly access the laptop.

## Compact prompt for primary ROM development chat

The Windows hardware infrastructure is in belchenkoa/gts3lwifi-mainline branch android-mainline-t825: scripts/device/Device.ps1, scripts/device/PrepareStore.sh, scripts/device/VerifyTransfer.ps1, four device-*.yml workflows and docs/device-runner/HANDOVER.md. Intended runner t825-device labels self-hosted/Windows/X64/t825-device; device fixed SM-T825 serial 9fa7fa31. Host Linux oni-chan unchanged. Current source kit test-kit-48001449954-1; audit 48005077666 experimental FCM compatible, original incompatible; no Android runtime confirmation. USB=android may suppress NCM telnet; logs via ADB or gsistore boot.prev.log. GitHub public repository and workflow_dispatch requires files on main (not yet done), so no manual dispatch available through connector. All flashing is HARD DISABLED; actual laptop runner, artifact transfer and hardware tests are not verified. Continue kernel/vendor development separately; use HANDOVER interfaces once Windows runner is registered. Never flash until exact checksum, recovery readiness and separate user approval are confirmed.
