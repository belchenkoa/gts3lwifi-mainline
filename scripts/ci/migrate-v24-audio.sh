#!/usr/bin/env bash
set -Eeuo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
AOSP="${1:?AOSP}"
ART="${2:?artifacts}"
P="$ROOT/android/device-gts3/patches"
D="$AOSP/system/media"
git -C "$ROOT" show 8c893b65ddd1ca5f1ffc12e2eeda6acc63080212:android/device-gts3/patches/09-system-media.patch > "$ART/audio-v23-system-media.patch"
OLD="$ART/audio-v23-system-media.patch"
NEW="$P/09-system-media.patch"
# Reverse only the exact old patch; preserve all other project modifications.
if git -C "$D" apply --reverse --check "$NEW" 2>/dev/null; then
  echo "V24 system/media patch already applied"
elif git -C "$D" apply --check "$NEW" 2>/dev/null; then
  echo "Clean system/media source"
else
  git -C "$D" apply --reverse --check "$OLD"
  git -C "$D" apply --reverse "$OLD"
  if ! git -C "$D" apply --check "$NEW"; then
    git -C "$D" apply "$OLD"
    echo "New media patch incompatible; previous patch restored" >&2
    exit 2
  fi
fi
python3 "$ROOT/scripts/ci/migrate-v24-audio.py" "$AOSP" "$ART"
