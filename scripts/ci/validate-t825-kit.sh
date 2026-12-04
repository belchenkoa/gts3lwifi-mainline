#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BASE="$HOME/android/mainline"
KIT="$BASE/artifacts/test-kit-47378496852-1"
K="$BASE/artifacts/kernel-47086905950-2"
AOSP="$BASE/aosp15"
ID="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}"
OUT="$BASE/artifacts/final-validation-$ID"
mkdir -p "$OUT" "$BASE/logs"
exec > >(tee "$BASE/logs/final-validation-$ID.log") 2>&1
trap 'rc=$?; echo "Final validation exit: $rc"; exit "$rc"' EXIT
(cd "$KIT"; sha256sum -c SHA256SUMS)
(cd "$K"; sha256sum -c SHA256SUMS)
W=$(mktemp -d "$BASE/final-validation-$ID.XXXXXX")
echo "Workspace: $W"
xz -dc "$KIT/system-td-arm64-vanilla.img.xz" > "$W/system.img"
if [[ "$(od -An -tx1 -N4 "$W/system.img" | tr -d ' \n')" == 3aff26ed ]]; then
  "$AOSP/out/host/linux-x86/bin/simg2img" "$W/system.img" "$W/system.raw"
  mv "$W/system.raw" "$W/system.img"
fi
e2fsck -fn "$W/system.img"
e2fsck -fn "$KIT/vendor.img"
# Extract only the real VINTF trees, including system-as-root and nested
# product/system_ext when present. Never follow image symlinks on the host.
mkdir -p "$W/extract/system" "$W/extract/vendor"
python3 - "$W" "$KIT/vendor.img" <<'PY'
import pathlib, subprocess, sys
w=pathlib.Path(sys.argv[1])
def debug(img,cmd):
    p=subprocess.run(["debugfs","-R",cmd,str(img)],capture_output=True,text=True,check=True)
    return p.stdout+p.stderr
def directory(img,path):
    return "Type: directory" in debug(img,"stat "+path)
def extract(img,path,dest,required=False):
    if not directory(img,path):
        if required: raise RuntimeError("Missing "+path)
        return
    dest.mkdir(parents=True,exist_ok=True)
    print(debug(img,"rdump "+path+" "+str(dest)))
    assert (dest/path.rsplit("/",1)[1]).is_dir()
system=w/"system.img"
vendor=pathlib.Path(sys.argv[2])
prefix="/system" if directory(system,"/system/etc/vintf") else ""
extract(system,prefix+"/etc/vintf",w/"extract/system/etc",True)
extract(vendor,"/etc/vintf",w/"extract/vendor/etc",True)
for part in ("product","system_ext"):
    for path in (prefix+"/"+part+"/etc/vintf","/"+part+"/etc/vintf"):
        if directory(system,path):
            extract(system,path,w/"extract"/part/"etc")
            break
for part in ("odm","product","system_ext"):
    (w/"extract"/part).mkdir(exist_ok=True)
# AOSP dump_apex_info expects installed APEX trees under PRODUCT_OUT/apex
# and partition directories. Extract actual packages from both images.
extract(system,prefix+"/apex",w/"extract/system")
extract(vendor,"/apex",w/"extract/vendor")
for part in ("product","system_ext"):
    for path in (prefix+"/"+part+"/apex","/"+part+"/apex"):
        if directory(system,path):
            extract(system,path,w/"extract"/part)
            break
PY
CHECK="$AOSP/out/host/linux-x86/bin/checkvintf"
if [[ ! -x "$CHECK" ]]; then
  echo "Building host-only checkvintf"
  cd "$AOSP"
  set +u
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j4 checkvintf
  set -u
fi
test -x "$CHECK"
"$CHECK" --help > "$OUT/checkvintf-help.txt" 2>&1 || :
# Build official AOSP host tools for the offline APEX inventory.
HOST="$AOSP/out/host/linux-x86/bin"
if [[ ! -x "$HOST/deapexer" ]]; then
  cd "$AOSP"
  set +u
  source build/envsetup.sh
  lunch aosp_gts3-bp1a-userdebug
  m -j4 deapexer
  set -u
fi
test -x "$HOST/deapexer"
"$HOST/deapexer" --help > "$OUT/deapexer-help.txt" 2>&1 || :
# Use the actual installed APEX packages, including CAPEX original_apex.
# Extract each into the canonical module-name directory expected by libvintf.
python3 - "$W/extract" "$HOST" <<'PY'
import pathlib, subprocess, sys, zipfile, shutil, tempfile, re, xml.etree.ElementTree as ET
root,host=map(pathlib.Path,sys.argv[1:])
out=root/"apex"
out.mkdir()
def varint(data,i):
    v=0
    for shift in range(0,70,7):
        b=data[i]; i+=1; v|=(b&127)<<shift
        if not b&128:return v,i
    raise ValueError("invalid varint")
def manifest(data):
    # ApexManifest protobuf: field 1 name, field 2 version.
    i=0; name=None; version=None; version_name=""
    while i<len(data):
        tag,i=varint(data,i); field,wire=tag>>3,tag&7
        if wire==0:
            value,i=varint(data,i)
            if field==2:version=value
        elif wire==2:
            n,i=varint(data,i); val=data[i:i+n]; i+=n
            if field==1:name=val.decode()
        elif wire==1:i+=8
        elif wire==5:i+=4
        else:raise ValueError("unexpected wire type")
    if not name or not re.fullmatch(r"[A-Za-z0-9_.-]+",name):raise ValueError("invalid APEX name")
    if version is None:raise ValueError("Missing APEX version: "+name)
    return name,version,version_name
seen=set()
inventory=ET.Element("apex-info-list")
for partition in ("system","system_ext","product","vendor","odm"):
    directory=root/partition/"apex"
    if not directory.is_dir():continue
    for p in sorted(directory.iterdir()):
        if p.is_symlink():raise RuntimeError("Unexpected APEX symlink: "+str(p))
        if p.is_dir():
            name,version,version_name=manifest((p/"apex_manifest.pb").read_bytes())
            if name in seen:raise RuntimeError("Duplicate APEX: "+name)
            shutil.copytree(p,out/name,symlinks=True)
        elif p.suffix in (".apex",".capex"):
            with tempfile.TemporaryDirectory(dir=root.parent) as tmp:
                package=p
                if p.suffix==".capex":
                    package=pathlib.Path(tmp)/"original.apex"
                    with zipfile.ZipFile(p) as z, z.open("original_apex") as src, package.open("wb") as dst:
                        shutil.copyfileobj(src,dst)
                with zipfile.ZipFile(package) as z:
                    name,version,version_name=manifest(z.read("apex_manifest.pb"))
                if name in seen:raise RuntimeError("Duplicate APEX: "+name)
                args=[str(host/"deapexer")]
                if (host/"debugfs").is_file():args+=["--debugfs_path",str(host/"debugfs")]
                else:args+=["--debugfs_path","/usr/sbin/debugfs"]
                if (host/"fsck.erofs").is_file():args+=["--fsckerofs_path",str(host/"fsck.erofs")]
                args+=["extract",str(package),str(out/name)]
                subprocess.run(args,check=True)
        else:continue
        installed="/"+partition+"/apex/"+p.name
        ET.SubElement(inventory,"apex-info",moduleName=name,modulePath=installed,preinstalledModulePath=installed,versionCode=str(version),versionName=version_name,isFactory="true",isActive="true",lastUpdateMillis="0",provideSharedApexLibs="false")
        seen.add(name)
        print("Extracted APEX:",partition,name,flush=True)
if not seen:raise RuntimeError("No APEX modules extracted")
ET.ElementTree(inventory).write(out/"apex-info-list.xml",encoding="utf-8",xml_declaration=True)
PY
# Offline factory-only inventory derived from actual package manifests, not a runtime activation report.
test -s "$W/extract/apex/apex-info-list.xml"
cp "$W/extract/apex/apex-info-list.xml" "$OUT/"
python3 - "$W/extract/apex" <<'PY'
import sys,pathlib,xml.etree.ElementTree as ET
p=pathlib.Path(sys.argv[1])
entries=ET.parse(p/"apex-info-list.xml").getroot().findall("apex-info")
assert entries, "Empty APEX inventory"
for e in entries:
    if e.get("isActive")=="true":
        assert (p/e.attrib["moduleName"]).is_dir(),e.attrib
print("APEX inventory entries:",len(entries))
PY
# Record kernel feature inventory without claiming Android certification.
python3 - "$K/kernel.config" "$OUT/kernel-features.txt" <<'PY'
import pathlib,sys
cfg=dict(x.split("=",1) for x in pathlib.Path(sys.argv[1]).read_text().splitlines() if x.startswith("CONFIG_") and "=" in x)
required=["ANDROID_BINDER_IPC","ANDROID_BINDERFS","SECURITY_SELINUX","EXT4_FS","BLK_DEV_LOOP","TMPFS","CGROUPS","NAMESPACES","NET","UNIX","INET"]
optional=["EROFS_FS","MEMFD_CREATE","ZRAM","SECCOMP","SECCOMP_FILTER","CPUSETS","MODULES","DM_VERITY","FS_ENCRYPTION"]
lines=[f"{k}={cfg.get('CONFIG_'+k,'not set')}" for k in required+optional]
pathlib.Path(sys.argv[2]).write_text("\n".join(lines)+"\n")
print("\n".join(lines))
missing=[k for k in required if cfg.get("CONFIG_"+k) not in ("y","m")]
if missing: raise RuntimeError("Missing basic kernel features: "+str(missing))
PY
# Report actual checkvintf verdict; no ignore/disable option. Kernel release
# and config are supplied, not inferred from the Android system image.
set +e
"$CHECK" --check-compat \
  --dirmap "/apex:$W/extract/apex" \
  --dirmap "/system:$W/extract/system" \
  --dirmap "/vendor:$W/extract/vendor" \
  --dirmap "/odm:$W/extract/odm" \
  --dirmap "/product:$W/extract/product" \
  --dirmap "/system_ext:$W/extract/system_ext" \
  --property ro.product.first_api_level=33 \
  --kernel "$(cat "$K/kernel.release"):$K/kernel.config" 2>&1 | tee "$OUT/vintf.log"
rc=${PIPESTATUS[0]}
set -e
printf '%s\n' "$rc" > "$OUT/vintf-exit.txt"
cp "$ROOT/scripts/ci/t825-device-preflight.sh" "$OUT/"
cp "$ROOT/docs/audit/021-t825-first-boot-plan.md" "$OUT/"
bash -n "$OUT/t825-device-preflight.sh"
echo "Read-only preflight prepared. No flash authorization."
exit "$rc"
