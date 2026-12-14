#!/vendor/bin/sh
# Copyright (C) 2026 The gts3lwifi-mainline project
# SPDX-License-Identifier: Apache-2.0
#
# Mixer routes of the q6 card "S3" (WCD9335 behind the ADSP, four RT5508
# speaker amplifiers), from postmarketOS's UCM profile
# (Samsung/gts3lwifi/HiFi.conf), as the tinyhal setup had them:
#   playback PCM 0: MultiMedia1 -> PRIMARY_TDM_RX_0 (bottom pair) and
#                   QUAT_TDM_RX_0 (top pair); DAC Volume 255 is 0 dB in
#                   0.5 dB steps, 15 dB below full scale (no speaker
#                   protection in use), the rest in software
#   capture PCM 2:  MultiMedia3 <- SLIMBUS_0_TX <- AIF1_CAP <- SLIM TX0/TX1
#                   <- DEC0/DEC1 <- AMIC3 (main mic) / AMIC4 (sub mic)
# T825 deliberately omits the top DAI link due to unverified TrustZone pin ownership.

# The card appears once the ADSP has booted
n=0
until [ -e /dev/snd/controlC0 ] || [ $n -ge 60 ]; do sleep 1; n=$((n + 1)); done

# Don't silently report success if the mixer is unavailable.
log_audio() { echo "gts3-audio-init: $*"; /system/bin/log -t gts3-audio-init "$*" || :; }
if [ ! -e /dev/snd/controlC0 ]; then
    log_audio "ALSA controlC0 unavailable"
    exit 1
fi
if ! /vendor/bin/tinymix -D 0 >/dev/null 2>&1; then
    log_audio "Cannot enumerate ALSA card 0"
    exit 1
fi
failed=0
set_ctl() {
    if result=$(/vendor/bin/tinymix -D 0 "$1" "$2" 2>&1); then
        log_audio "OK: $1 = $2"
    else
        log_audio "FAILED: $1 = $2: $result"
        failed=1
    fi
}

# 195 is -30 dB relative to 255 (0 dB), more conservative than
# the existing 225 (-15 dB). Set gain before enabling DSP routes.
# The two pairs must be gated independently. Never enable the reserved
# quaternary bus on T825, even if a generic DSP mixer control exists.
compat=$(tr '\000' '\n' </proc/device-tree/compatible)
failed=0
bottom_gain=195
if printf '%s\n' "$compat" | grep -qx samsung,gts3llte; then
    bottom_gain=215
fi
set_ctl "Bottom 1 DAC Volume" "$bottom_gain"
set_ctl "Bottom 2 DAC Volume" "$bottom_gain"
if [ "$failed" -eq 0 ]; then
    set_ctl "PRIMARY_TDM_RX_0 Audio Mixer MultiMedia1" 1
else
    log_audio "Bottom route not enabled: gain setup incomplete"
fi
bottom_failed=$failed
failed=0
if printf '%s\n' "$compat" | grep -qx samsung,gts3lwifi; then
    set_ctl "Top 1 DAC Volume" 195
    set_ctl "Top 2 DAC Volume" 195
    if [ "$failed" -eq 0 ]; then
        set_ctl "QUAT_TDM_RX_0 Audio Mixer MultiMedia1" 1
    else
        log_audio "Top route not enabled: gain setup incomplete"
    fi
else
    log_audio "Top route intentionally skipped on non-T820 device"
fi
top_failed=$failed
failed=0

set_ctl "MultiMedia3 Mixer SLIMBUS_0_TX" 1
set_ctl "AIF1_CAP Mixer SLIM TX0" 1
set_ctl "AIF1_CAP Mixer SLIM TX1" 1
set_ctl "SLIM TX0 MUX" DEC0
set_ctl "SLIM TX1 MUX" DEC1
set_ctl "ADC MUX0" AMIC
set_ctl "ADC MUX1" AMIC
set_ctl "AMIC MUX0" ADC3
set_ctl "AMIC MUX1" ADC4
set_ctl "ADC3 Volume" 16
set_ctl "ADC4 Volume" 16

capture_failed=$failed
failed=0
# Headphones on PCM 1: MultiMedia2 -> SLIMBUS_6_RX -> AIF4_PB -> SLIM RX5/RX6
# -> the WCD9335's HPH amplifiers (class H, compander), postmarketOS's
# levels. Powered only while PCM 1 plays (DAPM); Android routes there only
# with something in the jack.
set_ctl "SLIM RX5 MUX" AIF4_PB
set_ctl "SLIM RX6 MUX" AIF4_PB
set_ctl "SLIMBUS_6_RX Audio Mixer MultiMedia2" 1
set_ctl "RX INT1_2 MUX" RX5
set_ctl "RX INT2_2 MUX" RX6
set_ctl "RX INT1 DEM MUX" CLSH_DSM_OUT
set_ctl "RX INT2 DEM MUX" CLSH_DSM_OUT
set_ctl "RX HPH Mode" "Class-H Low Power"
set_ctl "COMP1 Switch" 1
set_ctl "COMP2 Switch" 1
set_ctl "HPHL Volume" 20
set_ctl "HPHR Volume" 20
set_ctl "RX1 Mix Digital Volume" 74
set_ctl "RX2 Mix Digital Volume" 74

# Headset mic on PCM 3: MultiMedia4 <- SLIMBUS_1_TX <- AIF2_CAP <- SLIM TX2/TX3
# <- DEC2/DEC3 <- AMIC2 (one mic, the back end is always stereo)
set_ctl "MultiMedia4 Mixer SLIMBUS_1_TX" 1
set_ctl "AIF2_CAP Mixer SLIM TX2" 1
set_ctl "AIF2_CAP Mixer SLIM TX3" 1
set_ctl "SLIM TX2 MUX" DEC2
set_ctl "SLIM TX3 MUX" DEC3
set_ctl "ADC MUX2" AMIC
set_ctl "ADC MUX3" AMIC
set_ctl "AMIC MUX2" ADC2
set_ctl "AMIC MUX3" ADC2
set_ctl "ADC2 Volume" 20

log_audio "Mixer setup finished: bottom=$bottom_failed top=$top_failed capture=$capture_failed headset=$failed"
[ "$bottom_failed" -eq 0 ] && [ "$top_failed" -eq 0 ] && [ "$capture_failed" -eq 0 ] && [ "$failed" -eq 0 ]
