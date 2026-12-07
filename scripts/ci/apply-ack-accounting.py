#!/usr/bin/env python3
"""Try the pinned ACK accounting patches in order, never build rejected hunks."""
import hashlib
import pathlib
import re
import subprocess
import sys

art=pathlib.Path(sys.argv[1]).resolve()
source=pathlib.Path.cwd()
base=pathlib.Path.home()/"android/mainline"
old=base/"artifacts/fcm-audit-47792934308-1/ack-patches"
patches=[
("ANDROID-uid_sys_stats-Adds-accounting-for-the-cputimes-per-uid.patch","7b5c56614a7d719618eefb5886cdbdb0a70d04b0cb1e6698234bc3ba5a3656c7"),
("ANDROID-cpufreq-track-per-task-time-in-state.patch","36bc57dd405ce8663678614baabb281f86634b0ee711fe2296219edc105125ce"),
]
out=art/"ack-accounting-port"
out.mkdir()
def run(cmd):
    p=subprocess.run(cmd,cwd=source,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=120)
    print(p.stdout,flush=True)
    return p
if not (source/"Makefile").is_file() or source.parent.parent != base/"kernel":
    raise SystemExit("Not a disposable kernel build tree")
for name,digest in patches:
    patch=old/name
    data=patch.read_bytes()
    if hashlib.sha256(data).hexdigest()!=digest:raise SystemExit("Unexpected patch digest: "+name)
    saved=out/name
    saved.write_bytes(data)
    print("=== Ordered ACK patch: "+name+" ===",flush=True)
    check=run(["git","apply","--check","--ignore-space-change","--verbose",str(saved)])
    if check.returncode==0:
        result=run(["git","apply","--ignore-space-change",str(saved)])
        if result.returncode:raise SystemExit("Checked patch application failed")
        continue
    check=run(["patch","--batch","--forward","--fuzz=0","--dry-run","-p1","-i",str(saved)])
    if check.returncode==0:
        result=run(["patch","--batch","--forward","--fuzz=0","-p1","-i",str(saved)])
        if result.returncode:raise SystemExit("Checked offset patch application failed")
        continue
    # Salvage matching hunks ONLY in the disposable workspace, not a
    # release candidate. Refuse compilation after even one rejected hunk.
    result=run(["git","apply","--reject","--ignore-space-change","--verbose",str(saved)])
    (out/"conflict.log").write_text(result.stdout)
    for reject in sorted(source.rglob("*.rej")):
        relative=reject.relative_to(source)
        target=source/str(relative)[:-4]
        text=reject.read_text(errors="replace")
        print("=== REJECT "+str(relative)+" ===\n"+text,flush=True)
        dst=out/"rejects"/relative
        dst.parent.mkdir(parents=True,exist_ok=True)
        dst.write_text(text)
        if target.is_file():
            context=target.read_text(errors="replace").splitlines()
            # Capture old hunk offsets and nearby code from the actual
            # target tree. Complete affected source is retained locally.
            for m in re.finditer(r"^@@ -(\d+)(?:,\d+)? \+\d+(?:,\d+)? @@.*$",text,re.M):
                n=int(m.group(1))
                lo=max(0,n-35)
                hi=min(len(context),n+35)
                print("=== TARGET "+str(target.relative_to(source))+" ===",flush=True)
                print("\n".join(f"{i+1}: {context[i]}" for i in range(lo,hi)),flush=True)
            snapshot=out/"targets"/target.relative_to(source)
            snapshot.parent.mkdir(parents=True,exist_ok=True)
            snapshot.write_bytes(target.read_bytes())
    raise SystemExit("ACK accounting patch requires manual semantic rebase; compilation blocked")
if list(source.rglob("*.rej")):raise SystemExit("Rejected hunks present")
print("Both ACK accounting patches applied in order; compile and config verification required.",flush=True)
