# Iteration 22: hardware PCM position, microphone, Bluetooth and multimedia

MultimediaDiagnostics-V21: default and sysbta factories both registered, sysbta started PCM A2DP 44100 stereo, vendor port reports not ready. Apply one-time persisted property migration after persistent properties loaded; existing reversible host script can restore true. No offload change; actual A2DP test still required. GSI property permissions/boot timing require validation.

ALSA: preserve vendor21 speaker transfer, use existing StreamAlsa::refinePosition for actual playback when valid; fallback to original estimate if not available. Toggle persist.vendor.gts3.audio.hw_position=false to compare. Capture card0/device2 bypasses emulator dropping and uses 1024x4 at 48k stereo S16 (documented q6asm period byte ceiling). No claims about microphone capture quality or startup stutter until hardware.

Camera: archive has two camera devices enumerated and no active client, no capture event. Add Camera2 YUV frame test (15s per camera); no blind sensor changes. APK adds explicit named hardware decoder tests with <=1080p user-selected clips, counts output frames, not a visual quality or bit-exact assertion. Candidate HEVC/VP8/VP9 entries limited to 1080p, rank 1024 to preserve software preference when ranked higher; AOSP implements named components (https://android.googlesource.com/platform/external/v4l2_codec2/+/b4c7f490fd687d60f9b9b72d878edd8d3718da25), upstream Venus documentation supports formats on T820. No claim T825 Android decoding works until tests. No secure/10-bit/4K claims.

APK first CI 49081355205 failed before compilation (envsetup TOP unbound with nounset); disable nounset during envsetup/build.

Vibrator: exact downstream SM-T825 board r00/r02/r04/r05 DTS, https://github.com/awesometic/android_kernel_samsung_msm8996/tree/lineage-18.1-caf/arch/arm64/boot/dts/samsung, uses samsung_vib chip_model=4, GPIO57 GP1 clock, GPIO120 enable, tuning M=3 N=137 strength=94. Defconfig CONFIG_SS_VIBRATOR=y, QPNP_VIBRATOR/HAPTIC disabled. Do not enable SPMI haptics. Need correct GP1 PWM/clock provider, pinmux, shutdown and enable ordering plus real vibrator HAL. No kernel changes yet.

Wired headset: getevent shows SW_HEADPHONE_INSERT, SW_MICROPHONE_INSERT, SW_LINEOUT_INSERT; mixer controls available. Need proper jack routing and separate PCM1/PCM3; do not advertise always-attached headphones or alter verified speakers. No TrustZone/top TDM, LTE, bootchain changes.
