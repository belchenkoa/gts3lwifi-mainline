#!/usr/bin/env bash
# Migrate exact append-only upstream Codec2 patch without resetting AOSP.
set -Eeuo pipefail
AOSP="${1:?AOSP checkout}"
ART="${2:?artifact directory}"
P="$AOSP/device/samsung/gts3/patches/17-external-v4l2_codec2.patch"
D="$AOSP/external/v4l2_codec2"
if git -C "$D" apply --reverse --check "$P"; then
  echo "Full Codec2 patch already applied"
  exit 0
fi
if git -C "$D" apply --check "$P"; then
  echo "Clean Codec2 checkout; normal patch application will handle it"
  exit 0
fi
python3 - "$P" "$ART" <<'PY'
from pathlib import Path
import sys, hashlib
p, art = map(Path,sys.argv[1:])
s=p.read_bytes()
marker=b"diff --git a/v4l2/V4L2Device.cpp b/v4l2/V4L2Device.cpp\n"
assert s.count(marker)==1
i=s.index(marker)
old,new=s[:i],s[i:]
sha=hashlib.sha1(b"blob "+str(len(old)).encode()+b"\0"+old).hexdigest()
assert sha=="38d7c1f6da4de21606d42ef2b9c9962fae27dace",sha
(art/"codec2-previous.patch").write_bytes(old)
(art/"codec2-upstream-extension.patch").write_bytes(new)
PY
git -C "$D" apply --reverse --check "$ART/codec2-previous.patch"
git -C "$D" apply --check "$ART/codec2-upstream-extension.patch"
git -C "$D" apply "$ART/codec2-upstream-extension.patch"
git -C "$D" apply --reverse --check "$P"
echo "Verified full upstream Codec2 patch after exact migration"
