# Audit 006 — preliminary static audit verdict and execution roadmap

## Scope and status
Architecture/configuration review complete for the initial pass; exhaustive source audit NOT complete. No independent build, hardware verification, CTS/VTS, complete tree inventory or release artifact provenance check. See 001–005 for exact coverage. Do not equate reported upstream tests with our tests. Only audit docs changed.

## Decision
Proceed from existing open vendor, not a rewrite. Initial target SM-T825 + AOSP 16 TrebleDroid vanilla GSI, AOSP 15 vendor, Wi-Fi-first. LTE and OneUI deferred; full LineageOS on mainline later. These are recommended engineering choices, not user-approved release scope. Do not flash automatically yet.

## Baselines
- main: 7f5aee8672713817ead99be15863af0870d210b1
- gsi: 29f6dc9da9f0ab84e84b6f5d40926c2d9a4829ba
- t825-modem: af2e4e682776d6b71310b34f46985ccc78c4669b
- ipa-v2: f9e3eaf9d1946a4c7b8c7763262c71a6e87d6421
- AOSP android-15.0.0_r36; Mesa mesa-26.3.0; kernel package 7.3.1-r25 per repository. Exact kernel/GSI artifact digests and complete resolved repo manifest still needed. Do not assume latest published release corresponds to these sources.

## Prioritized backlog
| ID | Priority | Work | Acceptance |
|---|---|---|---|
| B01 | P0 | Reproduce kernel/vendor/ramdisk build; capture resolved dependencies, toolchain, artifacts | clean build logs, SHA256, matching modules and kernel, pinned manifests |
| B02 | P0 | Backup and recovery; verify installer on disposable disk image; preserve calibration/EFS | stock restoration path, image bounds and hashes, no unintended partition writes |
| B03 | P0 | Physical display, input and S-Pen | AOSP16 reaches launcher, correct touch coordinates in all four rotations, brightness and pen pressure |
| B04 | P0 release | Remove permissive lock and unauthenticated debug shell from production path; audit overlays | getenforce Enforcing, no TCP23 root shell, VTS/security checks, controlled debug build separate |
| B05 | P0 release | Data protection, recovery wipe semantics | FBE and credential/key behavior verified or clearly documented unsupported; reset only intended data; release withheld if insecure |
| B06 | P1 | Health/power, suspend, honest sensor readings | measured temperature, no hidden fault reporting, charging limits confirmed, standby and wake reliable |
| B07 | P1 | HAL compatibility, audio, video, camera, Wi-Fi/USB | merged VINTF, VTS per HAL, routing, media and connectivity tests |
| B08 | P1 | Performance | compare same workloads with legacy LOS; launch time, frame timing, RAM, thermal and idle drain; optimize only measured bottlenecks |
| B09 | P2 | T825 modem and GNSS | selective port onto baseline, read-only modem storage, registration, GNSS fix, SMS if intended |
| B10 | P2 | IPA v2.5 and Android Radio HAL | kernel data path and actual IP traffic then Android mobile data; not required for Wi-Fi milestone |

## Test gates
G0: full checkout and inventory; inspect all remaining source/security/installer sections locally, run patch checks, no device writes. G1: build and archive artifacts; image-only installer tests. G2: user-approved first device boot; prefer RAM boot if compatible, otherwise documented backup/recovery then install. Use authenticated ADB where possible, collect logs with identifiers redacted. G3: functional testing and performance comparison. G4: release gates: enforcing, data protection, recovery, VTS; upstream soak targets 50 boots, 100 suspend cycles, 8 h video, 24 h Wi-Fi/memory. Test battery and temperature before unattended tests. No claim these pass.

## Build infrastructure decision pending
Upstream recommends Linux Ubuntu 22.04, 64 GB RAM and 300 GB free for full vendor build. MSI specs/free storage and actual host environment must be checked; 16 GB/100 GB host not suitable for full AOSP checkout by recommendation. Separate remote build worker and local USB test worker if necessary. No paid resources provisioned. No auto flash or merge into main.

## Resume here
Next checkpoint 007: obtain full pinned checkout on build worker, generate file inventory, audit remaining HAL/SELinux/installer and kernel source, capture exact dependency manifest and build environment. This is completion of initial triage, not a claim that full audit is finished. Keep appending numbered checkpoints in docs/audit, with source paths, SHA, coverage, findings, test evidence, open tasks. Production changes in separate commits; do not silently change baseline.
