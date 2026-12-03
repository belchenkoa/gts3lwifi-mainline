#!/usr/bin/env bash
# Build the checked-out project kernel, without flashing or installing packages.
set -Eeuo pipefail
export LC_ALL=C
# Keep the host default LLVM untouched; use the dedicated kernel toolchain.
export PATH="/usr/lib/llvm-22/bin:$PATH"
if [[ ! -x /usr/lib/llvm-22/bin/clang || ! -x /usr/lib/llvm-22/bin/ld.lld ]]; then
  echo "Install clang-22, lld-22 and llvm-22 from apt.llvm.org on the runner first." >&2
  exit 1
fi
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
WORK=$(mktemp -d "$BASE/kernel/build-$ID.XXXXXX")
ART="$BASE/artifacts/kernel-$ID"
mkdir -p "$ART" "$BASE/logs" "$BASE/kernel/downloads"
exec > >(tee "$BASE/logs/kernel-$ID.log" "$ART/build.log") 2>&1
trap 'rc=$?; echo "Build exit: $rc; workspace: $WORK"; exit "$rc"' EXIT
RECIPE="$ROOT/pmaports/linux-postmarketos-qcom-msm8996"
git -C "$ROOT" rev-parse HEAD > "$ART/source-commit.txt"
# Parse only the simple source and checksum blocks, without executing APKBUILD.
python3 - "$RECIPE/APKBUILD.pmaports" "$WORK" <<'PY'
import re, sys, pathlib
p, w = map(pathlib.Path, sys.argv[1:])
s = p.read_text()
version = re.search(r'^pkgver=([0-9.]+)$', s, re.M).group(1)
rel = re.search(r'^pkgrel=([0-9]+)$', s, re.M).group(1)
flavor = 'postmarketos-qcom-msm8996'
src = re.search(r'^source="\n(.*?)\n"$', s, re.M|re.S).group(1).split()
src = [x.replace('${pkgver%%.*}', version.split('.')[0]).replace('$pkgver',version).replace('$_flavor',flavor).replace('$arch','aarch64') for x in src]
assert len(src) >= 3 and src[0].startswith('https://cdn.kernel.org/') and src[1] == f'config-{flavor}.aarch64'
assert all(re.fullmatch(r'[A-Za-z0-9_.-]+\.patch', x) for x in src[2:])
sums = re.search(r'^sha512sums="\n(.*?)\n"$', s, re.M|re.S).group(1).splitlines()
entries = [x.split() for x in sums if x.strip()]
assert all(len(x)==2 and re.fullmatch(r'[0-9a-f]{128}',x[0]) for x in entries)
assert [x[1] for x in entries] == [src[0].rsplit('/',1)[1]]+src[1:]
(w/'sources.txt').write_text('\n'.join(src)+'\n')
(w/'SHA512SUMS').write_text('\n'.join('  '.join(x) for x in entries)+'\n')
(w/'version.txt').write_text(version+'\n'+rel+'\n')
PY
mapfile -t SOURCES < "$WORK/sources.txt"
mapfile -t VERSION < "$WORK/version.txt"
URL="${SOURCES[0]}"
TAR="${URL##*/}"
CACHE="$BASE/kernel/downloads/$TAR"
cd "$WORK"
if [[ ! -f "$CACHE" ]]; then
  curl --fail --location --retry 3 "$URL" -o "$WORK/$TAR.partial"
  head -n1 SHA512SUMS | sed "s/  $TAR$/  $TAR.partial/" | sha512sum -c -
  mv "$WORK/$TAR.partial" "$CACHE"
fi
ln -s "$CACHE" "$TAR"
for f in "${SOURCES[@]:1}"; do ln -s "$RECIPE/$f" "$f"; done
sha512sum -c SHA512SUMS
tar -xf "$TAR"
cd "linux-${VERSION[0]}"
for p in "${SOURCES[@]:2}"; do
  echo "Applying $p"
  patch --batch --forward -p1 < "$RECIPE/$p"
done
cp "$RECIPE/${SOURCES[1]}" .config
export ARCH=arm64 LLVM=1
clang --version
ld.lld --version
if [[ -x scripts/min-tool-version.sh ]]; then
  echo "Kernel minimum LLVM: $(scripts/min-tool-version.sh llvm)"
fi
scripts/kconfig/merge_config.sh -m .config kernel/configs/gts3-android.config
make olddefconfig
cp .config "$ART/kernel.config"
unset LDFLAGS
make -j"${BUILD_JOBS:-6}" KBUILD_BUILD_VERSION="$(("${VERSION[1]}" + 1))-postmarketos-qcom-msm8996" Image.gz modules dtbs
make modules_install INSTALL_MOD_PATH="$ART/modules" INSTALL_MOD_STRIP=1
make dtbs_install INSTALL_DTBS_PATH="$ART/dtbs"
cp arch/arm64/boot/Image.gz "$ART/"
cp include/config/kernel.release "$ART/"
cp "$WORK/SHA512SUMS" "$ART/source-SHA512SUMS"
(cd "$ART"; find . -type f ! -name build.log ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
echo "Kernel artifacts: $ART"
