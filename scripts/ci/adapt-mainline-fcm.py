#!/usr/bin/env python3
"""Separate, explicitly non-certified mainline policy candidate."""
import copy
import pathlib
import sys
import xml.etree.ElementTree as ET

src, dest, config, report = map(pathlib.Path,sys.argv[1:])
cfg=dict(line.split("=",1) for line in config.read_text().splitlines() if line.startswith("CONFIG_") and "=" in line)
for key in ("CONFIG_MEMFD_CREATE","CONFIG_MEMFD_ASHMEM_SHIM","CONFIG_SHMEM","CONFIG_NF_CONNTRACK","CONFIG_SCHEDSTATS"):
    if cfg.get(key)!="y":raise SystemExit("Required replacement evidence missing: "+key)
tree=ET.parse(src)
root=tree.getroot()
if root.tag!="compatibility-matrix" or root.get("level")!="202404":
    raise SystemExit("Unexpected matrix")
original=copy.deepcopy(root)
changes=[]
# Only these explicitly scoped differences are evaluated. Preserve the
# unchanged inherited policy in a separate check, including its failure.
obsolete={"CONFIG_NF_CT_PROTO_DCCP","CONFIG_NF_CT_PROTO_UDPLITE","CONFIG_SCHED_DEBUG"}
for k in root.findall("kernel"):
    if k.get("version")!="7.3.0":continue
    for c in list(k.findall("config")):
        name=c.findtext("key")
        if name=="CONFIG_ASHMEM":
            replacement=copy.deepcopy(c)
            replacement.find("key").text="CONFIG_MEMFD_ASHMEM_SHIM"
            k.remove(c)
            k.append(replacement)
            changes.append("ASHMEM -> MEMFD_ASHMEM_SHIM (partial ABI; device test required)")
        elif name in obsolete:
            k.remove(c)
            changes.append(name+" omitted in experimental 7.3 policy only; not equivalent to upstream certification")
if not changes:raise SystemExit("No applicable policy changes")
# Ensure every non-7.3 entry is byte-equivalent at element serialization level.
assert [ET.tostring(x) for x in root if x.tag!="kernel" or x.get("version")!="7.3.0"]==[ET.tostring(x) for x in original if x.tag!="kernel" or x.get("version")!="7.3.0"]
dest.parent.mkdir(parents=True,exist_ok=True)
tree.write(dest,encoding="utf-8",xml_declaration=True)
report.write_text("EXPERIMENTAL ONLY; upstream and inherited verdicts remain authoritative for their policies.\n"+"\n".join(changes)+"\n")
print(report.read_text())
