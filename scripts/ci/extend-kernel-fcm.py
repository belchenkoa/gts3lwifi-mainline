#!/usr/bin/env python3
"""Experimental downstream FCM extension; preserve every inherited clause."""
import copy
import hashlib
import pathlib
import sys
import xml.etree.ElementTree as ET

src, dest, release, report = map(pathlib.Path, sys.argv[1:])
version = release.read_text().strip()
if not version.startswith("7.3."):
    raise SystemExit("Unexpected kernel release: " + version)
tree = ET.parse(src)
root = tree.getroot()
if root.tag != "compatibility-matrix" or root.get("level") != "202404":
    raise SystemExit("Unexpected source matrix")
if any(k.get("version", "").startswith("7.3.") for k in root.findall("kernel")):
    raise SystemExit("Existing 7.3 entry: refusing duplicate extension")
original = [k for k in root.findall("kernel") if k.get("version") == "6.6.0" and k.get("level") == "202404"]
if not original or not any(k.find("conditions") is None for k in original):
    raise SystemExit("Missing baseline 6.6 clauses")
for k in original:
    clone = copy.deepcopy(k)
    clone.set("version", "7.3.0")
    root.append(clone)
dest.parent.mkdir(parents=True, exist_ok=True)
tree.write(dest, encoding="utf-8", xml_declaration=True)
# Round-trip verify original entries and every inherited config/condition.
after = ET.parse(dest).getroot()
old = ET.parse(src).getroot()
def canon(e):
    return ET.tostring(e, encoding="unicode")
assert [canon(e) for e in after if e.tag != "kernel" or e.get("version") != "7.3.0"] == [canon(e) for e in old]
new = [k for k in after.findall("kernel") if k.get("version") == "7.3.0"]
assert len(new) == len(original)
for a,b in zip(original,new):
    b.set("version", "6.6.0")
    assert canon(a) == canon(b)
report.write_text("Experimental downstream policy, not official Android certification\n"
    + "Actual kernel: " + version + "\n"
    + "Inherited clauses: " + str(len(original)) + "\n"
    + "Original SHA256: " + hashlib.sha256(src.read_bytes()).hexdigest() + "\n"
    + "Extended SHA256: " + hashlib.sha256(dest.read_bytes()).hexdigest() + "\n")
print(report.read_text())
