#!/usr/bin/env python3
"""Disable emulator-only pacing on actual speaker PCM, preserving other paths."""
import hashlib
import sys
from pathlib import Path
p, art = map(Path, sys.argv[1:])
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
