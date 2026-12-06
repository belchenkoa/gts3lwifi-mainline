#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
AOSP="$BASE/aosp15"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
ART="$BASE/artifacts/vendor-$ID"
mkdir -p "$ART" "$BASE/logs" "$AOSP"
exec > >(tee "$BASE/logs/vendor-$ID.log" "$ART/build.log") 2>&1
trap 'rc=$?; echo "Vendor build exit: $rc"; exit "$rc"' EXIT
# Local lock is an additional guard against concurrent manual or CI builds.
exec 9>"$BASE/vendor-build.lock"
flock -n 9 || { echo "Another vendor build owns the local lock"; exit 75; }
# Thermal migration uses the last successful source manifest. Full sync is
# still available explicitly: VENDOR_SYNC_MODE=full.
SYNC_MODE="${VENDOR_SYNC_MODE:-cached}"
BASELINE="$BASE/artifacts/vendor-47423649196-1"
case "$SYNC_MODE" in cached|full) ;; *) echo "Invalid sync mode"; exit 2;; esac
# Only reclaim old CI-owned build workers for this exact checkout. Unknown
# or manually started workers are reported and block the build, not killed.
export VENDOR_CHECKOUT="$AOSP"
export VENDOR_STAGE_TOKEN="gts3-vendor-$ID-$"
export VENDOR_MIN_AVAILABLE_MIB="${VENDOR_MIN_AVAILABLE_MIB:-8192}"
PREFLIGHT="$ART/process-preflight.py"
cat > "$PREFLIGHT" <<'PY'
import os, sys, time, signal
from pathlib import Path
root=Path(os.environ["VENDOR_CHECKOUT"]).resolve()
uid=os.getuid()
names={"soong_build","soong_ui","ninja","ckati","kati","bpglob","microfactory"}
def under(p):
    try: return os.path.commonpath([str(root),str(p)])==str(root)
    except ValueError: return False
def scan():
    found=[]
    for p in Path("/proc").iterdir():
        if not p.name.isdigit(): continue
        try:
            if p.stat().st_uid!=uid: continue
            stat=(p/"stat").read_text().rsplit(")",1)[1].split()
            if stat[0]=="Z": continue
            comm=(p/"comm").read_text().strip()
            if comm not in names: continue
            cwd=Path(os.readlink(p/"cwd"))
            exe=Path(os.readlink(p/"exe"))
            if not (under(cwd) or under(exe)): continue
            env=(p/"environ").read_bytes().split(b"\0")
            e=dict(x.split(b"=",1) for x in env if b"=" in x)
            token=e.get(b"VENDOR_STAGE_TOKEN",b"").decode(errors="replace")
            # Only a token from our guarded vendor stage and matching checkout
            # authorizes cleanup. Legacy jobs without token require manual review.
            owned=token.startswith("gts3-vendor-") and token!=os.environ["VENDOR_STAGE_TOKEN"] and e.get(b"VENDOR_CHECKOUT")==os.fsencode(root)
            found.append((int(p.name),stat[19],comm,owned))
        except (OSError,ValueError,IndexError): continue
    return found
def send(item,sig):
    pid,start,comm,owned=item
    try:
        # pidfd prevents signaling a recycled PID; fail closed if unavailable.
        fd=os.pidfd_open(pid)
        try:
            if (Path("/proc")/str(pid)/"stat").read_text().rsplit(")",1)[1].split()[19]!=start:return
            signal.pidfd_send_signal(fd,sig)
        finally: os.close(fd)
    except ProcessLookupError: pass
    except FileNotFoundError: pass
found=scan()
for item in found: print("Existing build worker:",item,flush=True)
if any(not x[3] for x in found):
    sys.exit("Unverified build workers exist: stop them manually before retry")
if found:
    for x in found: send(x,signal.SIGTERM)
    time.sleep(10)
    remaining=scan()
    if any(not x[3] for x in remaining):sys.exit("Unverified worker appeared during cleanup")
    for x in remaining: send(x,signal.SIGKILL)
    time.sleep(3)
    if scan():sys.exit("Build workers remain after cleanup")
# Let the OS reclaim released pages; never drop caches or disable swap.
limit=int(os.environ["VENDOR_MIN_AVAILABLE_MIB"])*1024
for attempt in range(13):
    values=dict((l.split(":")[0],int(l.split()[1])) for l in Path("/proc/meminfo").read_text().splitlines() if ":" in l)
    available=values["MemAvailable"]
    print("Memory available MiB:",available//1024,"minimum:",limit//1024,flush=True)
    if available>=limit:break
    if attempt==12:sys.exit("Insufficient available RAM before build")
    time.sleep(5)
PY
/usr/bin/python3 -u "$PREFLIGHT"
WATCH="$ART/watch-stage.py"
cat > "$WATCH" <<'PY'
import os, sys, time, subprocess, selectors, signal, shutil, ctypes
from pathlib import Path
name, hard, quiet, log, *cmd = sys.argv[1:]
hard, quiet = int(hard)*60, int(quiet)*60
start = last = report = time.monotonic()
# Become a subreaper so detached descendants remain attributable to this stage.
if ctypes.CDLL(None,use_errno=True).prctl(36,1,0,0,0)!=0:
    raise OSError(ctypes.get_errno(),"PR_SET_CHILD_SUBREAPER")
stopping=False
pressure_since=None
pressure_sample=0
def diagnostic(reason):
    print("\n[watchdog] "+name+" "+reason, flush=True)
    for args in (["free","-h"],["df","-h","."],["df","-i","."],
                 ["ps","-eo","pid,ppid,stat,etime,time,pcpu,pmem,wchan:24,comm","--sort=-pcpu"]):
        try:
            p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=15)
            print("\n".join(p.stdout.splitlines()[:22]),flush=True)
        except Exception as e: print("diagnostic failed:",e,flush=True)
    for f in ("/proc/pressure/cpu","/proc/pressure/memory","/proc/pressure/io"):
        try: print(f,Path(f).read_text().strip(),flush=True)
        except OSError: pass
    print("[watchdog] elapsed=%ds output_idle=%ds"%(time.monotonic()-start,time.monotonic()-last),flush=True)
def descendants():
    parents={}
    for q in Path("/proc").iterdir():
        if not q.name.isdigit():continue
        try:
            fields=(q/"stat").read_text().rsplit(")",1)[1].split()
            if fields[0]!="Z":parents[int(q.name)]=(int(fields[1]),fields[19])
        except (OSError,IndexError,ValueError):pass
    ids={os.getpid()}
    while True:
        new={pid for pid,(ppid,_) in parents.items() if ppid in ids}-ids
        if not new:break
        ids.update(new)
    return [(pid,parents[pid][1]) for pid in ids if pid!=os.getpid() and pid in parents]
def signal_descendants(sig):
    for pid,starttime in descendants():
        try:
            fd=os.pidfd_open(pid)
            try:
                if (Path("/proc")/str(pid)/"stat").read_text().rsplit(")",1)[1].split()[19]==starttime:
                    signal.pidfd_send_signal(fd,sig)
            finally:os.close(fd)
        except (ProcessLookupError,FileNotFoundError):pass
def stop():
    global stopping
    if stopping:return
    stopping=True
    for sig,seconds in ((signal.SIGTERM,8),(signal.SIGKILL,5)):
        try:os.killpg(p.pid,sig)
        except ProcessLookupError:pass
        signal_descendants(sig)
        deadline=time.monotonic()+seconds
        while time.monotonic()<deadline and (p.poll() is None or descendants()):
            time.sleep(.25)
            if sig==signal.SIGKILL:signal_descendants(sig)
    if p.poll() is None or descendants():
        print("[watchdog] residual processes remain; next preflight must block or reclaim",flush=True)
    try:p.wait(timeout=1)
    except subprocess.TimeoutExpired:pass
def interrupted(signum,frame):
    stop()
    raise SystemExit(128+signum)
p=subprocess.Popen(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,start_new_session=True)
for sig in (signal.SIGTERM,signal.SIGINT,signal.SIGHUP):
    signal.signal(sig,interrupted)
sel=selectors.DefaultSelector()
sel.register(p.stdout,selectors.EVENT_READ)
diagnostic("started")
try:
    with open(log,"wb") as f:
        while True:
            for key,_ in sel.select(2):
                data=os.read(key.fd,65536)
                if data:
                    last=time.monotonic()
                    f.write(data); f.flush()
                    sys.stdout.buffer.write(data); sys.stdout.buffer.flush()
                else: sel.unregister(key.fileobj)
            now=time.monotonic()
            if p.poll() is not None and not sel.get_map(): break
            if now-report>=120:
                diagnostic("heartbeat"); report=time.monotonic()
            reason=None
            if now-start>=hard: reason="hard timeout"
            elif now-last>=quiet: reason="no stage output"
            elif shutil.disk_usage(".").free<20*1024**3: reason="guest free disk below 20 GiB"
            # Stop sustained swap thrashing, not transient low free memory.
            if name in ("thermal-compile","vendorimage") and now-pressure_sample>=10:
                pressure_sample=now
                try:
                    mem=dict((l.split(":")[0],int(l.split()[1])) for l in Path("/proc/meminfo").read_text().splitlines() if ":" in l)
                    io=next(l for l in Path("/proc/pressure/io").read_text().splitlines() if l.startswith("full "))
                    stall=float(io.split()[1].split("=")[1])
                    bad=mem["MemAvailable"]<512*1024 and stall>=70
                    if bad:
                        if pressure_since is None: pressure_since=now
                        elif now-pressure_since>=180:
                            reason="sustained RAM exhaustion and IO pressure (180s)"
                    else: pressure_since=None
                except (OSError,ValueError,KeyError,StopIteration) as e:
                    print("[watchdog] resource sample unavailable:",e,flush=True)
            if reason:
                diagnostic(reason); stop(); sys.exit(124)
        sys.exit(p.wait())
finally:
    if p.poll() is None or descendants(): stop()
PY
guarded() {
  local stage="$1" hard="$2" idle="$3"; shift 3
  /usr/bin/python3 -u "$WATCH" "$stage" "$hard" "$idle" "$ART/$stage.log" "$@" &
  local watcher_pid=$!
  trap 'kill -TERM "$watcher_pid" 2>/dev/null || :; wait "$watcher_pid" || :; exit 143' TERM HUP
  trap 'kill -INT "$watcher_pid" 2>/dev/null || :; wait "$watcher_pid" || :; exit 130' INT
  local rc=0
  wait "$watcher_pid" || rc=$?
  trap - TERM HUP INT
  return "$rc"
}

TOOLS="$BASE/vendor-tools"
REQ="$ROOT/scripts/ci/vendor-requirements.txt"
export PATH="$TOOLS/bin:$HOME/bin:/usr/bin:/bin:$PATH"
echo "::group::Vendor dependency preflight"
check_vendor_tools() {
  [[ -x "$TOOLS/bin/python" ]] || return 1
  "$TOOLS/bin/python" - "$REQ" <<'PY'
import sys
from importlib.metadata import version, PackageNotFoundError
from pathlib import Path
bad = []
for line in Path(sys.argv[1]).read_text().splitlines():
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    name, expected = line.strip().split("==", 1)
    try:
        actual = version(name)
    except PackageNotFoundError:
        actual = "missing"
    if actual != expected:
        bad.append(f"{name}: {actual}; required {expected}")
if bad:
    print("\n".join(bad))
    sys.exit(1)
import mesonbuild, jinja2, yaml, mako, ply
print("Pinned vendor Python dependencies OK")
PY
}
if ! check_vendor_tools; then
  if [[ "${AUTO_INSTALL_DEPS:-0}" != 1 ]]; then
    echo "Vendor tools missing or incompatible; set AUTO_INSTALL_DEPS=1 or install $REQ into $TOOLS." >&2
    exit 2
  fi
  if [[ ! -x "$TOOLS/bin/python" ]]; then
    /usr/bin/python3 -m venv "$TOOLS"
  fi
  "$TOOLS/bin/python" -m pip --disable-pip-version-check install --retries 3 --timeout 60 -r "$REQ"
  check_vendor_tools
fi
"$TOOLS/bin/python" -m pip check
"$TOOLS/bin/python" -m pip freeze > "$ART/vendor-python-packages.txt"
cp "$REQ" "$ART/vendor-requirements.txt"
echo "::endgroup::"
git -C "$ROOT" rev-parse HEAD > "$ART/source-commit.txt"
git -C "$ROOT" ls-tree -r HEAD > "$ART/project-tree.txt"
cp "$ROOT/android/device-gts3/manifests/gts3.xml" "$ART/local-manifest.xml"
free -h
df -h "$AOSP"
test "$(df -B1 --output=avail "$AOSP" | tail -1)" -ge 300000000000
for tool in repo git python3 meson ninja; do command -v "$tool"; done
python3 --version
meson --version
ninja --version
git --version
# Host disk check is explicit: guest VHD free space does not establish host free space.
if [[ ! -f "$BASE/host-storage-approved" ]]; then
  echo "Verify Windows VHD backing volume has at least 300 GB free, then create $BASE/host-storage-approved."
  exit 2
fi
cd "$AOSP"
if [[ "$SYNC_MODE" == cached ]]; then
  echo "Using cached AOSP checkout; no repo init or network sync"
  test -s "$BASELINE/resolved-manifest.xml"
  test -s "$BASELINE/local-manifest.xml"
  (cd "$BASELINE"; sha256sum -c SHA256SUMS)
  cmp "$ART/local-manifest.xml" "$BASELINE/local-manifest.xml"
  cmp "$ART/local-manifest.xml" .repo/local_manifests/gts3.xml
  guarded cached-manifest 15 10 repo manifest -r -o "$ART/resolved-manifest.xml"
  cmp "$ART/resolved-manifest.xml" "$BASELINE/resolved-manifest.xml" || {
    echo "Cached checkout revisions differ from successful baseline; use explicit full sync after review."
    exit 2
  }
else
echo "Initializing AOSP manifest: $(date -Is)"
guarded repo-init 30 15 repo init -u https://android.googlesource.com/platform/manifest -b android-15.0.0_r36 --depth=1
mkdir -p .repo/local_manifests
cp "$ART/local-manifest.xml" .repo/local_manifests/gts3.xml
echo "::group::AOSP source synchronization"
# Keep the persistent checkout and retry transient network failures, never
# proceed to compilation with an incomplete sync.
export GIT_HTTP_LOW_SPEED_LIMIT=1024
export GIT_HTTP_LOW_SPEED_TIME=180
# The libcamera manifest project name changed when its upstream moved.
# Only repair the specific metadata mismatch, and only on the dedicated
# build checkout. Preserve any checked-out files before forcing the repair.
migration_log="$ART/libcamera-migration.log"
if ! guarded libcamera-sync 60 30 repo sync -c -j1 --no-tags --verbose vendor/camera/libcamera; then
  cp "$ART/libcamera-sync.log" "$migration_log"
  cat "$migration_log"
  if grep -Fq -- '--force-sync not enabled' "$migration_log"; then
    backup="$ART/libcamera-before-migration"
    mkdir -p "$backup"
    if [[ -d vendor/camera/libcamera ]]; then
      cp -a vendor/camera/libcamera "$backup/worktree"
    fi
    if [[ -d .repo/projects/vendor/camera/libcamera.git ]]; then
      cp -a .repo/projects/vendor/camera/libcamera.git "$backup/project.git"
    fi
    echo "Repairing libcamera project metadata only; backup: $backup"
    guarded libcamera-repair 60 30 repo sync -c -j1 --no-tags --verbose --force-sync vendor/camera/libcamera
  else
    echo "Targeted sync failed for another reason; continuing with bounded full-sync retries."
  fi
else
  cp "$ART/libcamera-sync.log" "$migration_log"
fi
sync_ok=0
for attempt in 1 2 3; do
  echo "Source sync attempt $attempt/3: $(date -Is)"
  if guarded "repo-sync-$attempt" 180 45 repo sync -c -j"${SYNC_JOBS:-4}" --no-tags --verbose; then
    sync_ok=1
    break
  fi
  if [[ "$attempt" -lt 3 ]]; then
    echo "Sync failed; retrying with existing Git objects after $((attempt * 60)) seconds."
    sleep "$((attempt * 60))"
  fi
done
echo "::endgroup::"
if [[ "$sync_ok" != 1 ]]; then
  echo "Source synchronization failed after three attempts." >&2
  exit 1
fi
echo "Source sync complete: $(date -Is)"
guarded resolved-manifest 15 10 repo manifest -r -o "$ART/resolved-manifest.xml"
fi
mkdir -p device/samsung/gts3
rsync -a --delete "$ROOT/android/device-gts3/" device/samsung/gts3/
echo "Checking vendor patches: $(date -Is)"
guarded patch-check 30 15 bash device/samsung/gts3/patches/apply.sh --check
guarded patch-apply 30 15 bash device/samsung/gts3/patches/apply.sh
# Mesa's Android makefile explicitly puts /usr/bin before the inherited PATH.
# Patch only the known host-tool invocation, idempotently, in the build checkout.
python3 - "$AOSP/external/mesa3d-upstream/android" "$TOOLS/bin" <<'PY'
import sys
from pathlib import Path
root, tools = Path(sys.argv[1]), sys.argv[2]
old = "PATH=/usr/bin:/usr/local/bin:"
new = "PATH=" + tools + ":/usr/bin:/usr/local/bin:"
count = 0
for p in root.rglob("*"):
    if not p.is_file() or p.suffix != ".mk":
        continue
    text = p.read_text()
    if old in text:
        count += text.count(old)
        p.write_text(text.replace(old, new))
        print("Mesa host tool PATH fixed:", p)
    elif new in text:
        count += text.count(new)
if not count:
    sys.exit("Mesa host tool PATH invocation not found; inspect upstream makefile")
PY
PATH="$TOOLS/bin:/usr/bin:/usr/local/bin:$PATH" meson --version
# AOSP envsetup is isolated to each guarded stage. First compile the new
# HAL; don't run vendorimage if its actual generated AIDL contract fails.
# Soong bootstrap launches soong_build with a cleared environment. Inject
# explicit runtime settings at main() rather than relying on exported vars.
# Keep the original file and reject unexpected source changes.
export GOMEMLIMIT=16GiB GOGC=40 GOMAXPROCS=4
export BUILD_JOBS="${BUILD_JOBS:-4}"
if (( BUILD_JOBS > 2 )); then BUILD_JOBS=2; fi
/usr/bin/python3 - "$AOSP/build/soong/cmd/soong_build/main.go" "$ART" <<'PY'
import re,sys,hashlib
from pathlib import Path
p,art=Path(sys.argv[1]),Path(sys.argv[2])
s=p.read_text()
marker="// GTS3 CI memory tuning"
block='''func main() {
    // GTS3 CI memory tuning
    runtime.GOMAXPROCS(4)
    debug.SetGCPercent(40)
    debug.SetMemoryLimit(16 * 1024 * 1024 * 1024)
    fmt.Fprintln(os.Stderr, "[gts3-soong] GOMAXPROCS=4 GOGC=40 GOMEMLIMIT=16GiB")
'''
if marker not in s:
    if s.count("func main() {")!=1 or s.count("import (")!=1:
        sys.exit("Unexpected soong_build source; inspect before tuning")
    (art/"soong-main.original.go").write_text(s)
    for pkg in ("runtime","runtime/debug"):
        if not re.search(r'^\s*(?:\w+\s+)?"'+re.escape(pkg)+r'"\s*
/usr/bin/python3 -u "$PREFLIGHT"
guarded thermal-compile 120 45 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" android.hardware.thermal-service.gts3
'
test -s out/target/product/gts3/vendor/bin/hw/android.hardware.thermal-service.gts3
/usr/bin/python3 -u "$PREFLIGHT"
guarded vendorimage 180 45 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" vendorimage
'

test -s out/target/product/gts3/vendor.img
cp out/target/product/gts3/vendor.img "$ART/vendor.img"
(cd "$ART"; sha256sum vendor.img resolved-manifest.xml local-manifest.xml source-commit.txt > SHA256SUMS)
echo "Raw vendor artifacts: $ART"
,s,re.M):
            s=s.replace("import (","import (\n\t\""+pkg+"\"",1)
    if not re.search(r'^\s*"fmt"\s*
/usr/bin/python3 -u "$PREFLIGHT"
guarded thermal-compile 90 30 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" android.hardware.thermal-service.gts3
'
test -s out/target/product/gts3/vendor/bin/hw/android.hardware.thermal-service.gts3
/usr/bin/python3 -u "$PREFLIGHT"
guarded vendorimage 180 45 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" vendorimage
'

test -s out/target/product/gts3/vendor.img
cp out/target/product/gts3/vendor.img "$ART/vendor.img"
(cd "$ART"; sha256sum vendor.img resolved-manifest.xml local-manifest.xml source-commit.txt > SHA256SUMS)
echo "Raw vendor artifacts: $ART"
,s,re.M) or not re.search(r'^\s*"os"\s*
/usr/bin/python3 -u "$PREFLIGHT"
guarded thermal-compile 90 30 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" android.hardware.thermal-service.gts3
'
test -s out/target/product/gts3/vendor/bin/hw/android.hardware.thermal-service.gts3
/usr/bin/python3 -u "$PREFLIGHT"
guarded vendorimage 180 45 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" vendorimage
'

test -s out/target/product/gts3/vendor.img
cp out/target/product/gts3/vendor.img "$ART/vendor.img"
(cd "$ART"; sha256sum vendor.img resolved-manifest.xml local-manifest.xml source-commit.txt > SHA256SUMS)
echo "Raw vendor artifacts: $ART"
,s,re.M):
        sys.exit("Unexpected fmt/os imports")
    s=s.replace("func main() {",block,1)
    p.write_text(s)
elif block not in s:
    sys.exit("Unexpected existing memory tuning block")
(art/"soong-main.tuned.go").write_text(s)
print("Soong source tuning SHA256:",hashlib.sha256(s.encode()).hexdigest())
PY
echo "Build tuning: GOMEMLIMIT=$GOMEMLIMIT GOGC=$GOGC GOMAXPROCS=$GOMAXPROCS BUILD_JOBS=$BUILD_JOBS"
/usr/bin/python3 -u "$PREFLIGHT"
guarded thermal-compile 90 30 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" android.hardware.thermal-service.gts3
'
test -s out/target/product/gts3/vendor/bin/hw/android.hardware.thermal-service.gts3
/usr/bin/python3 -u "$PREFLIGHT"
guarded vendorimage 180 45 bash -c '
  set -e
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j"$BUILD_JOBS" vendorimage
'

test -s out/target/product/gts3/vendor.img
cp out/target/product/gts3/vendor.img "$ART/vendor.img"
(cd "$ART"; sha256sum vendor.img resolved-manifest.xml local-manifest.xml source-commit.txt > SHA256SUMS)
echo "Raw vendor artifacts: $ART"
