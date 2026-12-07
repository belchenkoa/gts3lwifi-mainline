#!/usr/bin/env python3
"""Stage Google's real patch series in disposable source, check applicability."""
import base64, pathlib, re, subprocess, sys, tempfile, urllib.request, hashlib
base=pathlib.Path.home()/"android/mainline"
art=pathlib.Path(sys.argv[1])
kernel=base/"artifacts/kernel-47755478404-1"
subprocess.run(["sha256sum","--quiet","-c","SHA256SUMS"],cwd=kernel,check=True)
sources=list((base/"kernel").glob("build-47755478404-1.*/linux-7.3.1"))
if len(sources)!=1:raise SystemExit("Expected one preserved kernel source")
source=sources[0]
# Pinned public Google common-patches snapshot, not mutable HEAD.
revision="53b655773660493e75c74c6ed6bab6381ad5835e"
url="https://android.googlesource.com/kernel/common-patches/+/"+revision+"/android-mainline/"
def fetch(name):
    with urllib.request.urlopen(url+name+"?format=TEXT",timeout=60) as f:
        return base64.b64decode(f.read(),validate=False)
series=fetch("series").decode()
(art/"ack-series.txt").write_text(series)
selected=[]
for line in series.splitlines():
    name=line.strip()
    if not re.fullmatch(r"[A-Za-z0-9_.+-]+\.patch",name):continue
    if re.search(r"uid.sys.stats|cpufreq.*(?:time.in.state|cpufreq.times)|dm.*default.key",name,re.I):
        selected.append(name)
if not selected:raise SystemExit("No ACK candidates")
patchdir=art/"ack-patches"
patchdir.mkdir(exist_ok=True)
report=[]
# Dry runs individually, never mutate the known-good source. A success is
# only context applicability, not a complete port or a dependency proof.
for name in selected:
    p=patchdir/name
    p.write_bytes(fetch(name))
    result=subprocess.run(["git","apply","--check","--verbose",str(p)],cwd=source,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=60)
    (patchdir/(name+".check.log")).write_text(result.stdout)
    row=f"{name}: {'CONTEXT_OK' if result.returncode==0 else 'NEEDS_REBASE'} sha256={hashlib.sha256(p.read_bytes()).hexdigest()}"
    report.append(row)
    print(row,flush=True)
(art/"ack-port-candidates.txt").write_text("\n".join(report)+"\n")
# Publish existing userspace inventory in the CI log for remote review.
print("=== AOSP15 consumer inventory ===",flush=True)
print((kernel/"android-abi-consumers.txt").read_text(),flush=True)
