# Audit 062 — final verdict and first-device gate

Final audit 48005077666 (#9), job 147269241649, commit e575f5937b6dd5480553c009c5b1d9bec5fe4fd9, succeeded on 2026-12-08. Actual checkvintf exit codes: original 65, inherited 65, experimental 0 (COMPATIBLE); HAL declaration check passed. Exact final kit test-kit-48001449954-1, standalone-48001045700-1, kernel-47892877596-1, audit fcm-audit-48005077666-1. All manifests and exact boot/vendor identity checked by CI. No image was modified by audit.

## Verdict
Offline build and experimental compatibility gates passed. NOT a production ROM or authorized flash candidate yet. Original GSI FCM remains incompatible; runtime handling of that difference is not proven. Android 16 SDK 36 security patch 2025-06-05; SELinux permissive, unencrypted data, nonsecure KeyMint and debug exposure. LTE DT path disabled. No actual SM-T825 boot, screen, touch, GPU, suspend or modem tests. Do not use sensitive accounts.

## Host preparation and read-only preflight
On the runner:
```bash
cd ~/android/mainline/artifacts/test-kit-48001449954-1
sha256sum -c SHA256SUMS
cd ~/android/mainline/artifacts/fcm-audit-48005077666-1
sha256sum -c SHA256SUMS
sha256sum -c final-input-manifests.txt
```
From a Linux host with physical USB access and current branch checkout, enumerate devices using adb devices -l. With existing Android booted and USB debugging authorized, run scripts/ci/t825-device-preflight.sh adb SERIAL OUTPUT_DIR, substituting the actual serial and a fresh directory. If already in lk2nd fastboot, enumerate using fastboot devices and run the same script with fastboot SERIAL OUTPUT_DIR. Do not install lk2nd merely to perform this check. Read-only preflight is not proof of unlock or backup readiness.

## Mandatory before any write
Confirm exact SM-T825, stock firmware region and bootloader revision, unlock/FRP status, working download/recovery modes, matching stock firmware available offline, external verified backups of user data and own EFS/modem/boot/recovery as applicable, USB transport and battery. Preserve stock system/APNHLOS/modem/EFS. Never restore another tablet's EFS. Userdata is destroyed by upstream installation route. Do not use upstream installer directly: it is not serial-pinned and performs boot/userdata writes and reboot. Reference only: upstream commit 29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba, gsi/release/install-gsi.sh and README.txt. Follow docs/audit/021-t825-first-boot-plan.md for hardware test order; its historical artifact IDs are superseded by this document.

Next: review device preflight, prepare offline store image using actual partition capacity and explicit serial-pinned installation plan, resolve boot-time FCM behavior and recovery plan, obtain explicit user approval before any device write. No automatic flash, no background task. Prior artifacts and T820 support retained.
