# Upstream codec integration, first pass

Source: wh1ter0z3/android_device_samsung_gts3 commit 9f69f116c525, pinned tree ae63bddb53fdf48043d8567ef1d1302cb074dbb2.
The complete patch 17 is an exact extension of the local patch: preserve existing C2/IGBA fixes and correct level mapping (H264/VP9 enum constants cannot be tested via #ifdef; HEVC queried using the VP9 identifier). Kernel patch 0248 is already in the main merge.
Keep the existing T825 codec XML unchanged: candidate HEVC/VP8/VP9 rank 1024, <=1080p; no forced hardware preference or 4K promotion without real T825 measurements.
Before integration build, use a fresh/isolated AOSP patch state or verified revert of previous exact patches. Cached AOSP checkout may already contain the shorter patch and gts3-real-alsa.py changes; do not reset the running Vendor22 build. Patch applicability, compilation and on-device decoding still required. No CI triggered from this branch.
