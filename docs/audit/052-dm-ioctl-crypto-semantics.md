# Audit 052 — DM ioctl and hardware crypto API semantics

Runs 47840117522 (#16) and 47842493485 (#17) failed before compilation. The attributed hex2bin lookup succeeded in #17; ACK integration completed. The actual dm-linear reference has the new five-argument signature but leaves forward unchanged and returns 1 for partial mapping, 0 for whole device. The prior script wrongly required an explicit forward assignment.

Reviewed Linux DM core and Android mainline default-key:
- https://github.com/torvalds/linux/blob/master/drivers/md/dm.c
- https://android.googlesource.com/kernel/common/+/refs/heads/android-mainline/drivers/md/dm-default-key.c
- https://android-kvm.googlesource.com/linux/+/ea10c0b334e0dca944de2b5ecf57cf7e366674f4/block/blk-crypto.c

DM core initializes forward=true and retains privilege validation for positive return; forward=false instead signals target-side handling, not a partial mapping. Preserve original default-key body and only update signature, with strict geometry/reference/core guards. ACK mainline uses BLK_CRYPTO_CFG_ALLOW_HW; zero disables native crypto eligibility and rejects hardware-wrapped keys in the reviewed API. Preserve hardware eligibility with named flag and check the actual extracted tree before proceeding. No changes to cipher, DUN, key size, FCM policy, pinned sources or standalone fstab. Add DM core, block crypto and ext4 caller objects to focused compilation. Actual patched kernel build and runtime semantics still require verification; upstream reference is not proof of exact runner tree, hence guards. Baselines and cleanup protections unchanged. No flash.
