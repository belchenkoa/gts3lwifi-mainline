# Upstream integration baseline, 2026-12-13

- Stable T825 source (Vendor22): 598467c527520e87f3e391c4624e10e02759bf9a
- Vendor22 closeout pipeline: 13586604747cecc8dd5b8f11dfad12398c2aa8e0
- Upstream main: 8319a3925adef47e082863a79ba868321dccc4ac (40 changed paths, all matched merge base locally; real merge)
- GSI reference: e61cdb98a322a1cd9770f4c84b50bef9ef0b214a (gsi/ tree and docs/android.md imported, not active boot implementation)
- Android branch: e9a742d592640006d2e7c84b5782d053ae82e8ca; no unique blobs except README compared with shared tree. Do not merge its older kernel/boot stack.
- Android vendor: ae63bddb53fdf48043d8567ef1d1302cb074dbb2 (pinned as reference submodule; not built). Initialize with git submodule update --init upstream/android-device-gts3.
- LTE test2: db0652731aab9a04cc55bd6f4d050a00b38f00e0 (Nura only, no hardware confirmation on T825).
- Secure video branch: 92b45825a07e67235612eb481581525df3a773f4; vendor secure-video e7cc19d8610529ffadb6c7690156917f224c5d6a. Separate experimental work; no TrustZone activation, no redistribution of proprietary firmware.

## Device tree inventory
Upstream 275 blobs vs local 123: 86 identical, 160 only upstream, 29 different, 8 local only. Using the embedded device tree from upstream main as a provisional comparison baseline, 182 source paths can be staged without overwriting a differing local file; 7 require explicit resolution: bin/gts3-audio-init.sh, device.mk, hal/sensors/iio.cpp, init/init.gts3.rc, manifests/gts3.xml, media/media_codecs_v4l2_c2.xml, sepolicy/vendor/file_contexts. This is a path-level comparison, not proof of semantic compatibility.

Preserve local thermal HAL, brightness overlay, gts3-real-alsa.py, all CI, FCM and input adaptations. Upstream patch 0244-0251 present in main merge; validate kernel recipe/checksums and FCM conflicts before building. No new installer execution, no flash, no merge to main or stable T825 branch.
