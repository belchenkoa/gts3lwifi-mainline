#!/usr/bin/env python3
"""Offline ext4 overlay writer. Never opens an original build image for write."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys

image, stage, work = map(lambda p: Path(p).resolve(), sys.argv[1:4])
# debugfs's command language does not safely support arbitrary filenames.
safe = re.compile(r"[A-Za-z0-9_./+@,:=-]+")
def token(value):
    value = str(value)
    if not safe.fullmatch(value):
        raise RuntimeError(f"Unsupported debugfs pathname: {value!r}")
    return value

def run_debug(command):
    return subprocess.check_output(["debugfs", "-R", command, str(image)],
                                   stderr=subprocess.STDOUT, text=True)
def exists(p):
    return bool(re.search(r"^Inode:\s+\d+", run_debug("stat " + token(p)), re.M))
def image_path(p):
    return "/" + str(p.relative_to(stage))

# All new objects are generic vendor files unless the AOSP policy explicitly
# declares a more specific firmware type. The caller supplies the chosen label.
firmware_context = sys.argv[4]
contexts = {}
for context in ("u:object_r:vendor_file:s0", firmware_context):
    label = work / ("context-" + context.split(":")[2])
    label.write_bytes(context.encode() + b"\0")
    contexts[context] = label
def label_for(path):
    return firmware_context if path == "/firmware" or path.startswith("/firmware/") else "u:object_r:vendor_file:s0"

entries = sorted(stage.rglob("*"), key=lambda p: (len(p.relative_to(stage).parts), str(p)))
commands = []
created = []
for p in entries:
    dest = image_path(p)
    d = token(dest)
    if p.is_dir() and not p.is_symlink():
        if exists(dest):
            if "Type: directory" not in run_debug("stat " + d):
                raise RuntimeError("Not a directory: " + dest)
            continue
        commands.append("mkdir " + d)
        mode = "040755"
    elif p.is_symlink():
        commands.append("symlink " + d + " " + token(os.readlink(p)))
        mode = "0120777"
    elif p.is_file():
        commands.append("write " + token(p) + " " + d)
        mode = "0100755" if dest.startswith("/bin/") else "0100644"
    else:
        raise RuntimeError("Unsupported staging entry: " + str(p))
    commands.extend([
        "set_inode_field " + d + " uid 0",
        "set_inode_field " + d + " gid " + ("2000" if dest.startswith("/bin/") else "0"),
        "set_inode_field " + d + " mode " + mode,
        "ea_set -f " + token(contexts[label_for(dest)]) + " " + d + " security.selinux",
    ])
    created.append((p, dest, mode))

# Explicitly reject existing non-directory destinations before writing.
# This protects pre-existing AOSP content and labels.
for p, dest, mode in created:
    if not p.is_dir() or p.is_symlink():
        if exists(dest):
            raise RuntimeError("Refusing to overwrite original vendor entry: " + dest)

def batch(name, lines, writable=False):
    script = work / (name + ".commands")
    script.write_text("\n".join(lines) + "\n")
    args = ["debugfs"] + (["-w"] if writable else []) + ["-f", str(script), str(image)]
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, check=True)
    (work / (name + ".log")).write_text(result.stdout)
    # debugfs may return 0 even when individual operations fail.
    bad = [line for line in result.stdout.splitlines()
           if not line.startswith("debugfs: ") and re.search(
               r"File not found|File exists|not found by|No space|Could not|Error|Usage:|Invalid|not supported|while (opening|writing|reading|setting|creating|allocating)",
               line, re.I)]
    # Command failures themselves often start with the operation name.
    if bad:
        raise RuntimeError("debugfs failures: " + "; ".join(bad[:10]))
    return result.stdout

batch("overlay-write", commands, True)
# Verify actual regular-file bytes, symbolic link targets and directory
# structure by reading the filesystem back into a new host directory.
verify = work / "readback"
verify.mkdir()
roots = ["/firmware", "/lib/modules", "/etc/modprobe.d"]
for root in roots:
    if not (stage / root.lstrip("/")).exists():
        continue
    target = verify / root.lstrip("/")
    target.parent.mkdir(parents=True, exist_ok=True)
    output = run_debug("rdump " + token(root) + " " + token(target.parent))
    print(output, end="")
for name in ("busybox", "gts3-bdaddr", "gsi-login"):
    target = verify / "bin" / name
    target.parent.mkdir(exist_ok=True)
    print(run_debug("dump /bin/" + name + " " + token(target)), end="")
def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()
for p in entries:
    rel = p.relative_to(stage)
    if str(rel) in ("lib", "etc", "bin"):
        continue
    q = verify / rel
    if p.is_symlink():
        assert q.is_symlink() and os.readlink(q) == os.readlink(p), rel
    elif p.is_dir():
        assert q.is_dir(), rel
    else:
        assert q.is_file() and digest(p) == digest(q), rel
# Verify inode metadata and labels individually for all newly added objects.
# Batch read is much faster than invoking a new debugfs process per inode.
metadata = []
for _, dest, _ in created:
    metadata += ["stat " + token(dest), "ea_list " + token(dest)]
result = batch("overlay-metadata", metadata)
parts = re.split(r"^debugfs: (?:stat|ea_list) ", result, flags=re.M)
records = {}
for part in parts[1:]:
    name, _, body = part.partition("\n")
    records.setdefault(name.strip(), []).append(body)
for _, dest, mode in created:
    bodies = records.get(dest, [])
    combined = "\n".join(bodies)
    if not re.search(r"Inode:\s+\d+", combined):
        raise RuntimeError("Missing inode verification: " + dest)
    if not re.search(r"User:\s+0\s+Group:\s+" + ("2000" if dest.startswith("/bin/") else "0") + r"\b", combined):
        raise RuntimeError("Wrong inode owner: " + dest)
    # debugfs prints permission bits as four octal digits, separately from Type.
    if not re.search(r"Mode:\s+0?" + mode[-3:] + r"\b", combined):
        raise RuntimeError("Wrong inode mode: " + dest)
    if "security.selinux" not in combined or label_for(dest) not in combined:
        raise RuntimeError("Missing/wrong SELinux xattr: " + dest)
print(f"Verified {len(created)} new ext4 objects, file bytes and firmware links")
