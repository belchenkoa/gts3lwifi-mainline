#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SDK="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-}}"
test -n "$SDK"
BT="$SDK/build-tools/35.0.0"
JAR="$SDK/platforms/android-35/android.jar"
for p in "$BT/aapt2" "$BT/d8" "$BT/zipalign" "$BT/apksigner"; do test -x "$p"; done
test -s "$JAR"
OUT="${1:?output directory required}"
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
W=$(mktemp -d)
trap 'rm -rf -- "$W"' EXIT
mkdir "$W/classes" "$W/dex"
APP="$ROOT/tools/hardware-test"
mapfile -d '' SOURCES < <(find "$APP/src" -type f -name '*.java' -print0 | sort -z)
test "${#SOURCES[@]}" -gt 0
javac -encoding UTF-8 -source 8 -target 8 -bootclasspath "$JAR" -d "$W/classes" "${SOURCES[@]}"
jar cf "$W/classes.jar" -C "$W/classes" .
"$BT/d8" --min-api 26 --lib "$JAR" --output "$W/dex" "$W/classes.jar"
"$BT/aapt2" link -I "$JAR" --manifest "$APP/AndroidManifest.xml" --min-sdk-version 26 --target-sdk-version 35 --version-code 1 --version-name 23.1 -o "$W/unsigned.apk"
(cd "$W/dex"; zip -q "$W/unsigned.apk" classes*.dex)
"$BT/zipalign" -f -p 4 "$W/unsigned.apk" "$W/aligned.apk"
# Ephemeral debug-only key. A rebuild may require uninstalling the previous APK.
keytool -genkeypair -keystore "$W/debug.jks" -storepass android -keypass android -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=GTS3 Diagnostic Debug" >/dev/null
"$BT/apksigner" sign --ks "$W/debug.jks" --ks-pass pass:android --key-pass pass:android --out "$OUT/Gts3HardwareTest.apk" "$W/aligned.apk"
"$BT/apksigner" verify --verbose --print-certs "$OUT/Gts3HardwareTest.apk" > "$OUT/signature.txt"
"$BT/aapt2" dump badging "$OUT/Gts3HardwareTest.apk" > "$OUT/package.txt"
grep -q "package: name='org.gts3.hardwaretest'" "$OUT/package.txt"
git -C "$ROOT" rev-parse HEAD > "$OUT/source-commit.txt"
(cd "$OUT"; sha256sum Gts3HardwareTest.apk signature.txt package.txt source-commit.txt > SHA256SUMS; sha256sum -c SHA256SUMS)
