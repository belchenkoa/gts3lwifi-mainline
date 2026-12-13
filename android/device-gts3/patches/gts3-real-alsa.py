#!/usr/bin/env python3
"""Disable emulator-only pacing on actual speaker PCM, preserving other paths."""
import hashlib
import sys
from pathlib import Path
p, art, profile = map(Path, sys.argv[1:])
s = p.read_text()
anchor = """    // This is a workaround for the emulator implementation"""
marker = "    // GTS3 physical PCM: ALSA owns pacing; never discard client frames."
block = """    // GTS3 physical PCM: ALSA owns pacing; never discard client frames.
    if (!mIsInput && mCurrAlsaDeviceId.first == 0 &&
        mCurrAlsaDeviceId.second == 0 &&
        GetBoolProperty("ro.vendor.gts3.audio.real_pcm", false)) {
        return StreamAlsa::transfer(buffer, frameCount, actualFrameCount, latencyMs);
    }
"""
if marker not in s:
    if s.count(anchor) != 1 or 'mCurrAlsaDeviceId' not in s or 'using android::base::GetBoolProperty;' not in s or 'skipping transfer (' not in s:
        sys.exit("Unexpected StreamPrimary source; refusing unverified patch")
    (art / "StreamPrimary-original.cpp").write_text(s)
    s = s.replace(anchor, block + anchor, 1)
    p.write_text(s)
elif s.count(block) != 1:
    sys.exit("Unexpected existing GTS3 audio patch")
(art / "StreamPrimary-patched.cpp").write_text(s)
print("GTS3 physical playback patch SHA256:", hashlib.sha256(s.encode()).hexdigest())

# Preserve the original v21 playback block for idempotent cached builds.
s = p.read_text()
capture = """    // GTS3 real built-in microphone, not an emulator stream.
    if (mIsInput && mCurrAlsaDeviceId.first == 0 &&
        mCurrAlsaDeviceId.second == 2 &&
        GetBoolProperty("ro.vendor.gts3.audio.real_pcm", false)) {
        return StreamAlsa::transfer(buffer, frameCount, actualFrameCount, latencyMs);
    }
"""
if capture not in s:
    if s.count(anchor) != 1:
        sys.exit("Unexpected microphone transfer anchor")
    s = s.replace(anchor, capture + anchor, 1)
old_position = """::android::status_t StreamPrimary::refinePosition(StreamDescriptor::Position*) {
"""
new_position = """::android::status_t StreamPrimary::refinePosition(StreamDescriptor::Position* position) {
    // Use ALSA presentation position when valid; retain estimate on failure.
    if (!mIsInput && mCurrAlsaDeviceId.first == 0 &&
        mCurrAlsaDeviceId.second == 0 && !mAlsaDeviceProxies.empty() &&
        GetBoolProperty("ro.vendor.gts3.audio.real_pcm", false) &&
        GetBoolProperty("persist.vendor.gts3.audio.hw_position", true)) {
        auto hw = *position;
        if (StreamAlsa::refinePosition(&hw) == ::android::OK &&
            hw.frames >= 0 && hw.frames <= position->frames && hw.timeNs > 0) {
            *position = hw;
        }
    }
"""
if new_position not in s:
    if s.count(old_position) != 1:
        sys.exit("Unexpected position implementation")
    s = s.replace(old_position, new_position, 1)
p.write_text(s)
(art / "StreamPrimary-patched.cpp").write_text(s)
print("GTS3 v22 PCM SHA256:", hashlib.sha256(s.encode()).hexdigest())

# The documented q6asm capture period limit is 4096 bytes.
s = profile.read_text()
anchor = "    profile->min_period_size = profile->max_period_size = profile->default_config.period_size;"
capture_config = """    // GTS3 q6asm capture: 4096-byte maximum period, not playback sizing.
    if (profile->card == 0 && profile->device == 2 &&
        profile->direction == PCM_IN && config->format == PCM_FORMAT_S16_LE &&
        config->channels == 2 && config->rate == 48000 &&
        property_get_bool("ro.vendor.gts3.audio.real_pcm", false)) {
        profile->default_config.period_size = 1024;
        profile->default_config.period_count = 4;
        ALOGI("GTS3 built-in capture: 1024 frames x 4 periods");
    }
"""
if capture_config not in s:
    if s.count(anchor) != 1 or '#include <cutils/properties.h>' not in s:
        sys.exit("Unexpected ALSA capture profile source")
    (art / "alsa_device_profile-original.c").write_text(s)
    s = s.replace(anchor, capture_config + anchor, 1)
    profile.write_text(s)
(art / "alsa_device_profile-patched.c").write_text(s)
print("GTS3 v22 capture profile SHA256:", hashlib.sha256(s.encode()).hexdigest())
