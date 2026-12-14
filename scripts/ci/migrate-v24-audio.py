#!/usr/bin/env python3
"""Remove exact V21-V23 generated ALSA modifications before upstream patch."""
from pathlib import Path
import sys
top, art = map(Path, sys.argv[1:])
stream = top / "hardware/interfaces/audio/aidl/default/primary/StreamPrimary.cpp"
profile = top / "system/media/alsa_utils/alsa_device_profile.c"
playback, capture, old_position, new_position, capture_config = ["    // GTS3 physical PCM: ALSA owns pacing; never discard client frames.\n    if (!mIsInput && mCurrAlsaDeviceId.first == 0 &&\n        mCurrAlsaDeviceId.second == 0 &&\n        GetBoolProperty(\"ro.vendor.gts3.audio.real_pcm\", false)) {\n        return StreamAlsa::transfer(buffer, frameCount, actualFrameCount, latencyMs);\n    }\n","    // GTS3 real built-in microphone, not an emulator stream.\n    if (mIsInput && mCurrAlsaDeviceId.first == 0 &&\n        mCurrAlsaDeviceId.second == 2 &&\n        GetBoolProperty(\"ro.vendor.gts3.audio.real_pcm\", false)) {\n        return StreamAlsa::transfer(buffer, frameCount, actualFrameCount, latencyMs);\n    }\n","::android::status_t StreamPrimary::refinePosition(StreamDescriptor::Position*) {\n","::android::status_t StreamPrimary::refinePosition(StreamDescriptor::Position* position) {\n    // Use ALSA presentation position when valid; retain estimate on failure.\n    if (!mIsInput && mCurrAlsaDeviceId.first == 0 &&\n        mCurrAlsaDeviceId.second == 0 && !mAlsaDeviceProxies.empty() &&\n        GetBoolProperty(\"ro.vendor.gts3.audio.real_pcm\", false) &&\n        GetBoolProperty(\"persist.vendor.gts3.audio.hw_position\", true)) {\n        auto hw = *position;\n        if (StreamAlsa::refinePosition(&hw) == ::android::OK &&\n            hw.frames >= 0 && hw.frames <= position->frames && hw.timeNs > 0) {\n            *position = hw;\n        }\n    }\n","    // GTS3 q6asm capture: 4096-byte maximum period, not playback sizing.\n    if (profile->card == 0 && profile->device == 2 &&\n        profile->direction == PCM_IN && config->format == PCM_FORMAT_S16_LE &&\n        config->channels == 2 && config->rate == 48000 &&\n        property_get_bool(\"ro.vendor.gts3.audio.real_pcm\", false)) {\n        profile->default_config.period_size = 1024;\n        profile->default_config.period_count = 4;\n        ALOGI(\"GTS3 built-in capture: 1024 frames x 4 periods\");\n    }\n"]
s = stream.read_text()
p = profile.read_text()
old = [playback in s, capture in s, new_position in s, capture_config in p]
if any(old):
    if not all(old):
        sys.exit("Partial legacy audio migration; inspect source before proceeding")
    for block in (playback, capture, new_position):
        assert s.count(block) == 1
    assert p.count(capture_config) == 1
    (art / "StreamPrimary-v23.cpp").write_text(s)
    (art / "alsa_device_profile-v23.c").write_text(p)
    s = s.replace(playback, "").replace(capture, "").replace(new_position, old_position)
    p = p.replace(capture_config, "")
    stream.write_text(s)
    profile.write_text(p)
elif any(mark in s for mark in ("GTS3 physical PCM:", "GTS3 real built-in microphone", "persist.vendor.gts3.audio.hw_position")) or "GTS3 q6asm capture:" in p:
    sys.exit("Unexpected legacy audio source")
print("Legacy audio migration checked", flush=True)
