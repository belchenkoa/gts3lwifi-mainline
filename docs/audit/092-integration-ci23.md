# Integration 23.1: CI and upstream kernel

Vendor22 final kit 49095568205 succeeded; exact original GSI FCM 65, inherited 65, local policy 0. APK attempt 49082673740-2 was cancelled at 6976/8279 (90-minute job limit).
Independent SDK APK uses public Android 35 API, build-tools 35.0.0, javac/D8/aapt2/zipalign/apksigner. Public GitHub-hosted job is separate from the WSL queue. Debug signature is ephemeral; uninstall older test APK if signature mismatch. No AOSP mutation.
Integration kernel uses r33 (0244–0251), same existing FCM ports, adaptive bounded jobs, original WSL queue and checksummed source. Preserve pinned kernel source 47892877596-1 for Vendor22 audit reproduction.
No installation, no forced clean of AOSP/out or .repo. Boot, vendor, full FCM audit and installable kit for the new kernel still require successful integration builds.
