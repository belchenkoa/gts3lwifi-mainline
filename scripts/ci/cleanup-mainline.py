#!/usr/bin/env python3
"""Conservative cleanup of known completed CI scratch trees, never artifacts."""
import os
import pathlib
import re
import shutil
import subprocess
import sys

base = (pathlib.Path.home() / "android/mainline").resolve()
mode = sys.argv[1]
if mode not in ("prior", "current", "package-current"):
    raise SystemExit("usage: cleanup-mainline.py prior|current [workspace artifact]")
def verify(artifact):
    if artifact.is_symlink() or artifact.parent != base / "artifacts":
        raise RuntimeError("Unexpected artifact location")
    subprocess.run(["sha256sum", "--quiet", "-c", "SHA256SUMS"], cwd=artifact, check=True)
def remove(p):
    if p.is_symlink() or not p.is_dir() or p.resolve() != p:
        raise RuntimeError("Unexpected scratch directory: " + str(p))
    if p.stat().st_uid != os.getuid():
        raise RuntimeError("Wrong scratch owner: " + str(p))
    # Do not cross bind mounts or mounted filesystems.
    for line in pathlib.Path("/proc/self/mountinfo").read_text().splitlines():
        target = pathlib.Path(re.sub(r"\\([0-7]{3})",lambda m:chr(int(m.group(1),8)),line.split()[4]))
        if target == p or p in target.parents:
            raise RuntimeError("Mounted path within scratch: " + str(target))
    for proc in pathlib.Path("/proc").iterdir():
        if not proc.name.isdigit():continue
        try:
            cwd=pathlib.Path(os.readlink(proc/"cwd"))
            if cwd == p or p in cwd.parents:
                raise RuntimeError("Process still uses scratch: "+str(proc))
        except (FileNotFoundError,PermissionError,ProcessLookupError):pass
    print("Removing completed scratch:",p,flush=True)
    shutil.rmtree(p)
before=shutil.disk_usage(base).free
if mode == "prior":
    # Explicit completed runs only, each kernel/package workspace reproducible
    # from verified retained artifacts. Keep most recent kernel source for audit.
    for prefix, aid in [
        ("kernel/build-47086905950-2.", "kernel-47086905950-2"),
        ("kernel/build-47639420681-1.", "kernel-47639420681-1"),
        ("package-47363111983-1.", "package-47363111983-1"),
        ("standalone-47367949899-1.", "standalone-47367949899-1"),
        ("test-kit-47378496852-1.", "test-kit-47378496852-1"),
    ]:
        paths=list(base.glob(prefix+"*"))
        if not paths:continue
        verify(base/"artifacts"/aid)
        for p in paths:
            if re.fullmatch(re.escape(prefix)+r"[A-Za-z0-9]{6}",str(p.relative_to(base))):
                remove(p)
    # Reclaim older successful kernel workspaces in future runs too.
    # Preserve the newest verified source workspace for source-level review.
    candidates=[]
    for p in (base/"kernel").glob("build-*"):
        m=re.fullmatch(r"build-(\d+-\d+)\.[A-Za-z0-9]{6}",p.name)
        if not m or p.is_symlink() or not p.is_dir():continue
        aid=m.group(1)
        artifact=base/"artifacts"/("kernel-"+aid)
        log=base/"logs"/("kernel-"+aid+".log")
        if not (artifact/"SHA256SUMS").is_file() or not log.is_file():continue
        if not re.search(r"^Build exit: 0; workspace: "+re.escape(str(p))+r"$",log.read_text(errors="replace"),re.M):continue
        candidates.append((tuple(map(int,aid.split("-"))),p,artifact))
    for _,p,artifact in sorted(candidates,reverse=True)[1:]:
        # Vendor21/22 FCM reproduction requires this exact source tree.
        if artifact.name == "kernel-47892877596-1":
            continue
        verify(artifact)
        remove(p)
    # FCM audit scratch is reproducible and logs/matrices retained. Only
    # known completed runs, not arbitrary failed or active directories.
    for id in ("47630253681-1","47636973500-1"):
        art=base/"artifacts"/("fcm-audit-"+id)
        if not (art/"strict-vintf.log").is_file() or not (art/"matrix-inventory.txt").is_file():continue
        if id=="47636973500-1":
            verify(art)
        for p in base.glob("final-validation-"+id+".*"):
            if re.fullmatch(r"final-validation-"+re.escape(id)+r"\.[A-Za-z0-9]{6}",p.name):
                remove(p)
elif mode == "package-current":
    p,artifact=map(pathlib.Path,sys.argv[2:])
    if p.parent != base or not re.fullmatch(r"package-\d+-\d+\.[A-Za-z0-9]{6}",p.name):
        raise RuntimeError("Not a CI package scratch path")
    if artifact.name != p.name.rsplit(".",1)[0]:
        raise RuntimeError("Workspace/artifact mismatch")
    verify(artifact)
    remove(p)
elif mode == "current":
    p,artifact=map(pathlib.Path,sys.argv[2:])
    if p.parent != base/"kernel" or not re.fullmatch(r"build-\d+-\d+\.[A-Za-z0-9]{6}",p.name):
        raise RuntimeError("Not a CI kernel scratch path")
    if artifact.name != "kernel-"+p.name.removeprefix("build-").rsplit(".",1)[0]:
        raise RuntimeError("Workspace/artifact mismatch")
    verify(artifact)
    remove(p)
after=shutil.disk_usage(base).free
print("Guest free before/after GiB: %.2f / %.2f; released %.2f GiB"%(before/2**30,after/2**30,(after-before)/2**30))
