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
mkdir -p "$BASE/kernel"
# Shared workflow concurrency serializes runner jobs. Do not remove live trees.
python3 "$ROOT/scripts/ci/cleanup-mainline.py" prior
test "$(df -PB1 "$BASE" | awk 'NR==2 {print $4}')" -ge 21474836480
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
# Experimental accounting port, using verified ACK patches and reviewed context rebases from runs 47794240977 and 47797414025.
# Failure preserves the new source and exact rejects; no invalid kernel is built.
python3 "$ROOT/scripts/ci/apply-ack-accounting.py" "$ART"
# Restore a sleepable direct exit hook rather than calling mutex-taking
# UID accounting from a non-sleepable tracepoint callback.
python3 - "$ART" <<'PY'
import pathlib,re,sys
art=pathlib.Path(sys.argv[1])
p=pathlib.Path("drivers/misc/uid_sys_stats.c")
e=pathlib.Path("kernel/exit.c")
s=p.read_text()
t=e.read_text()
reg="profile_event_register(PROFILE_TASK_EXIT, &process_notifier_block);"
if s.count(reg)!=1:sys.exit("Unexpected UID registration")
m=re.search(r"static struct notifier_block process_notifier_block\s*=\s*\{\s*\.notifier_call\s*=\s*(\w+)\s*,?\s*\};",s)
if not m:sys.exit("Unexpected notifier layout")
fn=m[1]
# Preserve original callback, including locking and accounting logic.
s=s[:m.start()]+"""void android_uid_task_exit(struct task_struct *task);
static bool uid_exit_ready;
void android_uid_task_exit(struct task_struct *task)
{
	if (smp_load_acquire(&uid_exit_ready))
		"""+fn+"""(NULL, 0, task);
}
"""+s[m.end():]
s=s.replace(reg,"smp_store_release(&uid_exit_ready, true);")
# The original notifier was sleepable. Call in do_exit before teardown,
# using the existing exit_signals marker; never use an atomic tracepoint.
marker="\texit_signals(tsk);"
if t.count(marker)!=1:sys.exit("Unexpected exit_signals anchor")
start=t.index("void __noreturn do_exit(") if "void __noreturn do_exit(" in t else t.index("void do_exit(")
if t.index(marker)<start:sys.exit("Unexpected do_exit ordering")
decl="#ifdef CONFIG_UID_SYS_STATS\nextern void android_uid_task_exit(struct task_struct *task);\n#endif\n\n"
t=t[:start]+decl+t[start:]
t=t.replace(marker,"#ifdef CONFIG_UID_SYS_STATS\n\tandroid_uid_task_exit(tsk);\n#endif\n"+marker)
p.write_text(s)
e.write_text(t)
(art/"uid-exit-port.txt").write_text("Original sleepable notifier callback retained; direct guarded do_exit hook before exit_signals; release/acquire initialization gate. Runtime accounting/locking tests required.\n")
PY

# Integrate the original Android metadata encryption target with verified common FScrypt merge callers; no fake Kconfig.
python3 "$ROOT/scripts/ci/apply-ack-dm-default-key.py" "$ART"
# Adapt the four actual compiler failures from run 47830121428.
python3 - "$ART" <<'PY'
import pathlib,re,sys
art=pathlib.Path(sys.argv[1])
p=pathlib.Path("drivers/md/dm-default-key.c")
s=p.read_text()
h=pathlib.Path("include/linux/blk-crypto.h").read_text()
if "BLK_CRYPTO_KEY_TYPE_RAW" not in h or "BLK_CRYPTO_KEY_TYPE_STANDARD" in h:
    sys.exit("Unexpected block key type API")
if "BLK_CRYPTO_KEY_TYPE_STANDARD" not in s:sys.exit("Missing original standard key type")
s=s.replace("BLK_CRYPTO_KEY_TYPE_STANDARD","BLK_CRYPTO_KEY_TYPE_RAW")
# hex2bin can be declared with attributes between the return type and name.
headers=[q for q in pathlib.Path("include/linux").rglob("*.h")
         if re.search(r"\bhex2bin\s*\([^;{}]*\)\s*;",q.read_text(errors="replace"),re.S)]
if len(headers)!=1:
    for q in pathlib.Path("include").rglob("*.h"):
        for i,line in enumerate(q.read_text(errors="replace").splitlines()):
            if re.search(r"\bhex2bin\b",line):
                print(f"{q}:{i+1}: {line}",flush=True)
    sys.exit("Unexpected hex2bin declaration: "+str(headers))
inc="#include <"+str(headers[0].relative_to("include"))+">\n"
if inc not in s:
    m=re.search(r"^#include ",s,re.M)
    if not m:sys.exit("Missing driver include block")
    s=s[:m.start()]+inc+s[m.start():]
# Preserve ACK hardware eligibility, including wrapped-key support.
# Android mainline passes BLK_CRYPTO_CFG_ALLOW_HW; zero is not equivalent.
if not re.search(r"int blk_crypto_init_key\([^;]+unsigned int data_unit_size,\s*int flags\);",h,re.S):
    sys.exit("Unexpected blk_crypto_init_key declaration")
crypto=pathlib.Path("block/blk-crypto.c").read_text()
if "BLK_CRYPTO_CFG_ALLOW_HW" not in h or not re.search(r"flags\s*&\s*~BLK_CRYPTO_CFG_ALLOW_HW",crypto) or not re.search(r"!\s*\(\s*flags\s*&\s*BLK_CRYPTO_CFG_ALLOW_HW\s*\)",crypto) or not re.search(r"!\s*\(\s*cfg->flags\s*&\s*BLK_CRYPTO_CFG_ALLOW_HW\s*\)",crypto):
    sys.exit("Unexpected hardware key policy; review actual blk-crypto implementation")
m=re.search(r"(blk_crypto_init_key\(&dkc->key,\s*raw_key,\s*raw_key_size,\s*dkc->key_type,\s*cipher->mode_num,\s*dun_bytes,\s*dkc->sector_size)\);",s)
if not m:sys.exit("Unexpected original key initialization")
s=s[:m.start()]+m[1]+", BLK_CRYPTO_CFG_ALLOW_HW);"+s[m.end():]
# The new forward argument is initialized true by DM core. A target
# changes it only when it handles an ioctl itself. Preserve positive
# return for a partial mapping, allowing core to enforce privileges.
linear=pathlib.Path("drivers/md/dm-linear.c").read_text()
core=pathlib.Path("drivers/md/dm.c").read_text()
m=re.search(r"^static int linear_prepare_ioctl\([\s\S]*?\n\}",linear,re.M)
old=re.search(r"^static int default_key_prepare_ioctl\([\s\S]*?\n\}",s,re.M)
core_ioctl=re.search(r"^static int dm_blk_ioctl\([\s\S]*?\n\}",core,re.M)
if not m or not old or not core_ioctl:sys.exit("Missing ioctl reference implementation")
ref=m[0]
print("=== Original DM ioctl ===\n"+old[0],flush=True)
print("=== Current linear ioctl contract ===\n"+ref,flush=True)
print("=== DM core ioctl contract ===\n"+core_ioctl[0],flush=True)
if not re.search(r"bool\s+forward\s*=\s*true\s*;",core_ioctl[0]) or not re.search(r"dm_prepare_ioctl\([^;]+&forward\);",core_ioctl[0]) or not re.search(r"if\s*\(\s*!forward\s*\|\|\s*r\s*<\s*0\s*\)",core_ioctl[0]) or not re.search(r"if\s*\(\s*r\s*>\s*0\s*\)",core_ioctl[0]) or "CAP_SYS_RAWIO" not in core_ioctl[0]:
    sys.exit("Unexpected DM core forwarding or partial mapping privilege contract")
sig=re.search(r"^static int default_key_prepare_ioctl\([^{}]+\)",old[0],re.M)
newsig=re.search(r"^static int linear_prepare_ioctl\([^{}]+\)",ref,re.M)
if not sig or not newsig or not re.search(r"unsigned int cmd,\s*unsigned long arg,\s*bool\s*\*\s*forward",newsig[0]):
    sys.exit("Unexpected ioctl signatures")
# Match the observed reference geometry and returns exactly after removing
# comments and whitespace. Do not copy any new forwarding side effects.
def normalized(code):
    return re.sub(r"\s+","",re.sub(r"/\*[\s\S]*?\*/","",code))
ref_tail=ref[ref.index("*bdev ="):]
old_tail=old[0][old[0].index("*bdev ="):]
if normalized(ref_tail)!="*bdev=dev->bdev;if(lc->start||ti->len!=bdev_nr_sectors(dev->bdev))return1;return0;}" or normalized(old_tail)!="*bdev=dev->bdev;if(dkc->start!=0||ti->len!=bdev_nr_sectors(dev->bdev))return1;return0;}":
    sys.exit("Unexpected ioctl geometry or forwarding implementation")
body=old[0].replace(sig[0],newsig[0].replace("linear_prepare_ioctl","default_key_prepare_ioctl"),1)
s=s[:old.start()]+body+s[old.end():]
p.write_text(s)
(art/"dm-api-port.txt").write_text("Raw key enum; hex2bin declaration "+str(headers[0])+"; BLK_CRYPTO_CFG_ALLOW_HW preserves original hardware eligibility; default-key ioctl retains core's forward=true and partial mapping privilege check.\n"+ref+"\n"+core_ioctl[0]+"\n"+body+"\n")
PY

cp "$RECIPE/${SOURCES[1]}" .config
export ARCH=arm64 LLVM=1
clang --version
ld.lld --version
if [[ -x scripts/min-tool-version.sh ]]; then
  echo "Kernel minimum LLVM: $(scripts/min-tool-version.sh llvm)"
fi
scripts/kconfig/merge_config.sh -m .config kernel/configs/gts3-android.config
make olddefconfig
cp .config "$ART/kernel-before-fcm.config"
# Apply only actual Kconfig symbols. Preserve platform-specific suspend and
# boot dependencies until their runtime behavior has been reviewed.
python3 - "$ROOT/scripts/ci/kernel-fcm-request.config" "$ART" <<'PY'
import pathlib,re,sys
req,art=map(pathlib.Path,sys.argv[1:])
symbols=set()
for p in pathlib.Path(".").rglob("Kconfig*"):
    if p.is_file():
        for m in re.finditer(r"^\s*(?:menuconfig|config)\s+([A-Z0-9_]+)\s*$",p.read_text(errors="replace"),re.M):
            symbols.add("CONFIG_"+m.group(1))
requested={}
for line in req.read_text().splitlines():
    m=re.fullmatch(r"(CONFIG_\w+)=(y|m|n)",line)
    if m:requested[m[1]]=m[2]
    m=re.fullmatch(r"# (CONFIG_\w+) is not set",line)
    if m:requested[m[1]]="n"
assert len(requested)==124
# PM_AUTOSLEEP is part of the existing mainline power design; disabling
# before reviewing the Android suspend service could regress suspend.
# NFS/FHANDLE/SYSVIPC are retained pending review of boot/debug dependencies.
# Third pass: standalone Android boots local ext4 loop images, not NFS.
# FHANDLE/SYSVIPC are not used by the standalone ramdisk; test the Android
# configuration without these features. Retain autosleep until suspend
# ownership is validated on the physical tablet.
hold=set()
# UID_SYS_STATS uses the original ACK PROFILING dependency.
# These are dependency requests for existing symbols, not fake definitions.
deps={"CONFIG_EXPERT":"y","CONFIG_PROFILING":"y","CONFIG_NETFILTER":"y","CONFIG_NETFILTER_ADVANCED":"y",
      "CONFIG_NET_SCHED":"y","CONFIG_NET_CLS_ACT":"y","CONFIG_NET_EMATCH":"y",
      "CONFIG_XFRM":"y","CONFIG_XFRM_USER":"y","CONFIG_INET":"y","CONFIG_IPV6":"y",
      "CONFIG_MD":"y","CONFIG_BLK_DEV_DM":"y","CONFIG_CRYPTO":"y",
      "CONFIG_BLK_INLINE_ENCRYPTION":"y","CONFIG_BLK_INLINE_ENCRYPTION_FALLBACK":"y","CONFIG_FS_ENCRYPTION_INLINE_CRYPT":"y",
      "CONFIG_HID":"y","CONFIG_INPUT":"y","CONFIG_USB_GADGET":"y",
      "CONFIG_SOUND":"y","CONFIG_SND":"y"}
# Second pass: legacy xtables/IP tables parent tristates, traffic shaping,
# HID and scheduler dependencies. Only symbols present in this tree are used.
deps.update({
    "CONFIG_NETFILTER_XTABLES":"y","CONFIG_NETFILTER_XTABLES_LEGACY":"y",
    "CONFIG_IP_NF_IPTABLES":"y","CONFIG_IP_NF_IPTABLES_LEGACY":"y",
    "CONFIG_IP6_NF_IPTABLES":"y","CONFIG_IP6_NF_IPTABLES_LEGACY":"y",
    "CONFIG_NETFILTER_XT_MATCH_SOCKET":"y","CONFIG_NETFILTER_XT_MATCH_POLICY":"y",
    "CONFIG_NETFILTER_XT_TARGET_CT":"y","CONFIG_NF_CONNTRACK":"y",
    "CONFIG_NF_CONNTRACK_EVENTS":"y","CONFIG_NF_CONNTRACK_ZONES":"y",
    "CONFIG_NF_NAT":"y","CONFIG_NETFILTER_NETLINK":"y",
    "CONFIG_NETFILTER_NETLINK_LOG":"y","CONFIG_NETFILTER_NETLINK_QUEUE":"y",
    "CONFIG_NF_DEFRAG_IPV4":"y","CONFIG_NF_DEFRAG_IPV6":"y",
    "CONFIG_NETFILTER_XT_TARGET_TPROXY":"y","CONFIG_NF_TPROXY_IPV4":"y",
    "CONFIG_NF_TPROXY_IPV6":"y","CONFIG_NET_SCH_INGRESS":"y",
    "CONFIG_NETDEVICES":"y","CONFIG_NET_CORE":"y","CONFIG_NET_ACT_MIRRED":"y",
    "CONFIG_HID":"y","CONFIG_HID_BATTERY_STRENGTH":"y","CONFIG_INPUT_FF_MEMLESS":"y",
    "CONFIG_LEDS_CLASS":"y","CONFIG_NEW_LEDS":"y","CONFIG_LEDS_CLASS_MULTICOLOR":"y",
    "CONFIG_DEBUG_KERNEL":"y","CONFIG_SCHEDSTATS":"y","CONFIG_CPU_FREQ":"y",
    "CONFIG_MEMFD_CREATE":"y","CONFIG_MEMFD_ASHMEM_SHIM":"y","CONFIG_SHMEM":"y","CONFIG_TASKSTATS":"y","CONFIG_TASK_DELAY_ACCT":"y",
    "CONFIG_TASK_XACCT":"y","CONFIG_TASK_IO_ACCOUNTING":"y",
})
active={k:v for k,v in deps.items() if k in symbols}
active.update({k:v for k,v in requested.items() if k in symbols and k not in hold})
def fragment(d):
    return "".join((k+"="+v if v!="n" else "# "+k+" is not set")+"\n" for k,v in sorted(d.items()))
(art/"fcm-effective-request.config").write_text(fragment(active))
(art/"fcm-missing-symbols.txt").write_text("\n".join(sorted(set(requested)-symbols))+"\n")
(art/"fcm-deferred-platform.txt").write_text("\n".join(sorted(hold & requested.keys()))+"\n")
print("Existing requested symbols:",len(set(requested)&symbols))
print("Absent symbols:",len(set(requested)-symbols))
print("Deferred platform-sensitive settings:",len(hold & requested.keys()))
PY
scripts/kconfig/merge_config.sh -m .config "$ART/fcm-effective-request.config"
cp "$ROOT/scripts/ci/kernel-mainline-adaptation.config" "$ART/"
scripts/kconfig/merge_config.sh -m .config "$ART/kernel-mainline-adaptation.config"
make olddefconfig
# Second VINTF clause group revealed by audit 47868112044.
# Request only real source-defined symbols, never manufacture old names.
python3 - "$ART" <<'PY'
import pathlib,re,sys
art=pathlib.Path(sys.argv[1])
wanted="ARM64_PAN ARM64_SW_TTBR0_PAN ARMV8_DEPRECATED CFI_CLANG CP15_BARRIER_EMULATION SETEND_EMULATION SWP_EMULATION BPF_JIT_ALWAYS_ON KFENCE INIT_STACK_ALL_ZERO".split()
deps="COMPAT SYSCTL BPF BPF_SYSCALL BPF_JIT CFI".split()
definitions={}
for p in pathlib.Path(".").rglob("Kconfig*"):
    if not p.is_file():continue
    lines=p.read_text(errors="replace").splitlines()
    for i,line in enumerate(lines):
        m=re.fullmatch(r"\s*(?:menuconfig|config)\s+([A-Z0-9_]+)\s*",line)
        if not m or m[1] not in wanted+deps:continue
        j=i+1
        while j<len(lines) and not re.match(r"^\s*(?:menuconfig|config|endmenu|endif|choice|endchoice)\b",lines[j]):j+=1
        definitions.setdefault(m[1],[]).append(str(p)+":"+str(i+1)+"\n"+"\n".join(lines[i:j]))
# CFI_CLANG may be transitional; prefer real CFI when available.
keys=[k for k in wanted+deps if k in definitions and k!="CFI_CLANG"]
if "CFI" not in definitions and "CFI_CLANG" in definitions:keys.append("CFI_CLANG")
(art/"fcm-conditional-request.config").write_text("".join("CONFIG_"+k+"=y\n" for k in dict.fromkeys(keys)))
report="\n\n".join(k+"\n"+("\n".join(definitions.get(k,[])) or "ABSENT") for k in wanted+deps)
(art/"fcm-conditional-kconfig.txt").write_text(report+"\n")
print(report,flush=True)
PY
scripts/kconfig/merge_config.sh -m .config "$ART/fcm-conditional-request.config"
# Explicitly select the zero-init member of the real Kconfig choice.
# Do not disable sanitizers to force this configuration.
scripts/config --disable INIT_STACK_NONE --disable INIT_STACK_ALL_PATTERN --enable INIT_STACK_ALL_ZERO
make olddefconfig
grep -qx 'CONFIG_INIT_STACK_ALL_ZERO=y' .config
grep -qx 'CONFIG_CC_HAS_AUTO_VAR_INIT_ZERO=y' .config
grep -Fq -- '-ftrivial-auto-var-init=zero' Makefile
grep -n -A8 -B2 'config INIT_STACK_ALL_ZERO' security/Kconfig.hardening | tee "$ART/stack-init-kconfig.txt"

python3 - "$ART" <<'PY'
import pathlib,sys
art=pathlib.Path(sys.argv[1])
cfg=dict(l.split("=",1) for l in pathlib.Path(".config").read_text().splitlines() if l.startswith("CONFIG_") and "=" in l)
keys="ARM64_PAN ARM64_SW_TTBR0_PAN ARMV8_DEPRECATED CFI_CLANG CP15_BARRIER_EMULATION SETEND_EMULATION SWP_EMULATION BPF_JIT_ALWAYS_ON KFENCE INIT_STACK_ALL_ZERO CC_HAS_AUTO_VAR_INIT_ZERO COMPAT SYSCTL BPF_JIT CFI CFI_PERMISSIVE".split()
report="\n".join("CONFIG_"+k+"="+cfg.get("CONFIG_"+k,"absent/not enabled") for k in keys)
(art/"fcm-conditional-resolution.txt").write_text(report+"\n")
print(report,flush=True)
if cfg.get("CONFIG_CFI_PERMISSIVE")=="y":
    sys.exit("Refusing permissive CFI configuration")
PY
python3 - "$ART" <<'PY'
import pathlib,sys,re
art=pathlib.Path(sys.argv[1])
def read(p):
    d={}
    for line in p.read_text().splitlines():
        m=re.fullmatch(r"(CONFIG_\w+)=(.*)",line)
        if m:d[m[1]]=m[2]
        m=re.fullmatch(r"# (CONFIG_\w+) is not set",line)
        if m:d[m[1]]="n"
    return d
want=read(art/"kernel-mainline-adaptation.config")
actual=read(pathlib.Path(".config"))
rows=[f"{k}: requested={v} actual={actual.get(k,'absent')}" for k,v in want.items()]
(art/"adaptation-profile-result.txt").write_text("\n".join(rows)+"\n")
print("\n".join(rows))
for k,v in want.items():
    if actual.get(k,"n")!=v:
        print("Unresolved profile dependency:",k)
# Do not silently restore kernel autosleep in the userspace-suspend candidate.
if actual.get("CONFIG_PM_AUTOSLEEP","n")!="n":
    sys.exit("Userspace suspend candidate still has kernel autosleep")
PY
# Inventory actual Android callers from the existing pinned AOSP tree.
# Missing source directories are reported, not treated as absence of callers.
{
  for d in frameworks/base frameworks/native system/core system/vold system/bpf packages/modules/Connectivity hardware/interfaces; do
    p="$BASE/aosp15/$d"
    if [[ ! -d "$p" ]]; then echo "Missing AOSP checkout: $d"; continue; fi
    echo "=== $d ==="
    git -C "$p" rev-parse HEAD || :
    git -C "$p" grep -n -I -E '(/proc/uid_(time_in_state|concurrent|cputime|io|cpu)|/proc/uid_cputime|/proc/uid_io|/sys/power/(autosleep|wakeup_count|state)|dm-default-key|default-key|BpfTimeInState)' -- '*.c' '*.cpp' '*.h' '*.java' '*.rs' '*.kt' '*.rc' || :
  done
} > "$ART/android-abi-consumers.txt"
echo "Android ABI consumer inventory: $(wc -l < "$ART/android-abi-consumers.txt") lines"

# Save actual Kconfig definitions and nearby constraints for unresolved
# requests; do not pretend old Android ABI symbols have equivalents.
python3 - "$ROOT/scripts/ci/kernel-fcm-request.config" "$ART" <<'PY'
import re,sys,pathlib
req,art=map(pathlib.Path,sys.argv[1:])
keys=set(re.findall(r"CONFIG_([A-Z0-9_]+)",req.read_text()))
cfg=pathlib.Path(".config").read_text().splitlines()
resolved=dict(l.split("=",1) for l in cfg if l.startswith("CONFIG_") and "=" in l)
want={m.group(1):m.group(2) for m in re.finditer(r"^CONFIG_(\w+)=(y|m|n)$",req.read_text(),re.M)}
pending={k for k in keys if k in want and resolved.get("CONFIG_"+k)!=want[k]}
out=[]
for p in pathlib.Path(".").rglob("Kconfig*"):
    if not p.is_file():continue
    lines=p.read_text(errors="replace").splitlines()
    for i,line in enumerate(lines):
        m=re.fullmatch(r"\s*(?:menuconfig|config)\s+([A-Z0-9_]+)\s*",line)
        if m and m.group(1) in pending:
            end=i+1
            while end<len(lines) and not re.match(r"^\s*(?:menuconfig|config|endmenu|endif|choice|endchoice)\b",lines[end]):
                end+=1
            out.append(str(p)+":"+str(i+1)+"\n"+"\n".join(lines[i:end]))
(art/"fcm-unresolved-kconfig-definitions.txt").write_text("\n\n".join(out)+"\n")
print("Unresolved Kconfig definitions recorded:",len(out))
PY
python3 - "$ROOT/scripts/ci/kernel-fcm-request.config" "$ART" <<'PY'
import pathlib,re,sys
req,art=map(pathlib.Path,sys.argv[1:])
def parse(p):
    d={}
    for l in p.read_text().splitlines():
        m=re.fullmatch(r"(CONFIG_\w+)=(.*)",l)
        if m:d[m[1]]=m[2]
        m=re.fullmatch(r"# (CONFIG_\w+) is not set",l)
        if m:d[m[1]]="n"
    return d
want=parse(req)
actual=parse(pathlib.Path(".config"))
before=parse(art/"kernel-before-fcm.config")
rows=[f"{k}: before={before.get(k,'absent')} requested={v} actual={actual.get(k,'absent')}" for k,v in want.items()]
remaining=[row for row,(k,v) in zip(rows,want.items()) if actual.get(k,"absent")!=v and not (v=="n" and k not in actual)]
(art/"fcm-config-resolution.txt").write_text("\n".join(rows)+"\n")
(art/"fcm-config-remaining.txt").write_text("\n".join(remaining)+"\n")
print("Resolved:",len(want)-len(remaining),"of",len(want))
print("Remaining (not suppressed):",len(remaining))
print("\n".join(remaining))
# Preserve boot-critical capabilities and existing device support.
critical=["CONFIG_ANDROID_BINDER_IPC","CONFIG_ANDROID_BINDERFS","CONFIG_SECURITY_SELINUX","CONFIG_EXT4_FS","CONFIG_BLK_DEV_LOOP","CONFIG_TMPFS","CONFIG_MODULES"]
for k in critical:
    if before.get(k) in ("y","m") and actual.get(k) not in ("y","m"):
        sys.exit("Boot-critical config regressed: "+k)
PY
# Require the actual new Kconfig implementations, not synthetic aliases.
grep -qx 'CONFIG_CPU_FREQ_TIMES=y' .config
grep -qx 'CONFIG_UID_SYS_STATS=y' .config
grep -qx 'CONFIG_DM_DEFAULT_KEY=y' .config
cp .config "$ART/kernel.config"
# Record source-level evidence for the remaining seven absent symbols.
# This is an inventory, not an assertion that replacement APIs are equivalent.
{
  echo '=== memfd ashmem compatibility ==='
  grep -nE 'ASHMEM_GET_SIZE|ashmem_memfd_ioctl|MEMFD_ASHMEM_SHIM' mm/memfd-ashmem-shim.c mm/shmem.c mm/Kconfig
  echo '=== scheduler, task and CPU accounting ==='
  grep -nE 'config (SCHEDSTATS|TASKSTATS|TASK_DELAY_ACCT|CPU_FREQ_STAT|TASK_XACCT|TASK_IO_ACCOUNTING)\b' init/Kconfig kernel/sched/Kconfig drivers/cpufreq/Kconfig 2>/dev/null || :
  echo '=== dm and fs encryption ==='
  grep -nE 'config (DM_CRYPT|DM_DEFAULT_KEY|BLK_INLINE_ENCRYPTION|FS_ENCRYPTION|DM_INLINECRYPT)\b' drivers/md/Kconfig block/Kconfig fs/crypto/Kconfig 2>/dev/null || :
  echo '=== conntrack protocol dispatch ==='
  grep -nE 'IPPROTO_(DCCP|UDPLITE)|nf_conntrack_l4proto_generic' net/netfilter/nf_conntrack_proto.c net/netfilter/nf_conntrack_core.c 2>/dev/null || :
  echo '=== actual selected features ==='
  grep -E '^CONFIG_(MEMFD_ASHMEM_SHIM|MEMFD_CREATE|SHMEM|CPU_FREQ_STAT|TASKSTATS|TASK_DELAY_ACCT|SCHEDSTATS|DM_CRYPT|FS_ENCRYPTION|PM_AUTOSLEEP)=' .config
} | tee "$ART/fcm-source-evidence.txt"
unset LDFLAGS
# Fail early on the modified translation units before compiling the full tree.
echo "=== Focused port compile gate ==="
make -j"${BUILD_JOBS:-6}" drivers/md/dm-default-key.o drivers/md/dm.o block/bio.o block/blk-crypto.o block/blk-crypto-fallback.o fs/crypto/block.o fs/f2fs/data.o fs/ext4/page-io.o fs/ext4/readpage.o drivers/misc/uid_sys_stats.o drivers/cpufreq/cpufreq_times.o
# Verify effective compiler command, not only the Kconfig selection.
grep -F -- '-ftrivial-auto-var-init=zero' drivers/md/.dm-default-key.o.cmd > "$ART/stack-init-compiler-evidence.txt"
echo "=== Focused port compile gate passed ==="
make -j"${BUILD_JOBS:-6}" KBUILD_BUILD_VERSION="$(("${VERSION[1]}" + 1))-postmarketos-qcom-msm8996" Image.gz modules dtbs
test -s drivers/md/dm-default-key.o
make modules_install INSTALL_MOD_PATH="$ART/modules" INSTALL_MOD_STRIP=1
make dtbs_install INSTALL_DTBS_PATH="$ART/dtbs"
cp arch/arm64/boot/Image.gz "$ART/"
cp include/config/kernel.release "$ART/"
cp "$WORK/SHA512SUMS" "$ART/source-SHA512SUMS"
(cd "$ART"; find . -type f ! -name build.log ! -name SHA256SUMS -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
echo "Kernel artifacts: $ART"
