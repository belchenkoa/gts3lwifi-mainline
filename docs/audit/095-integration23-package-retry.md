# Integration23 packaging recovery

Failed run 49153383634-1: package stage completed with exit 0 and verified SHA256SUMS, standalone failed at line 8 (ID read before initialization under set -u).
Initialize ID before package path; introduce validated T825_PACKAGE_ID override shared by standalone and NCM packaging. Reuse package-49153383634-1 only after validating its completion log, checksum manifest, exact kernel/vendor provenance and kernel release. Fresh standalone and FCM audit use the new run ID. No kernel, raw vendor, SDK APK or boot package rebuild. No flashing. Stable branch unchanged.
