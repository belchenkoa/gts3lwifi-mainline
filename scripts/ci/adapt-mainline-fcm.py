#!/usr/bin/env python3
"""Separate, explicitly non-certified mainline policy candidate."""
import copy
import pathlib
import re
import hashlib
import sys
import xml.etree.ElementTree as ET

src, dest, config, report = map(pathlib.Path,sys.argv[1:5])
if len(sys.argv) not in (5,7):raise SystemExit('Expected optional source and evidence paths')
modern = len(sys.argv)==7
cfg=dict(line.split("=",1) for line in config.read_text().splitlines() if line.startswith("CONFIG_") and "=" in line)
for key in ("CONFIG_MEMFD_CREATE","CONFIG_MEMFD_ASHMEM_SHIM","CONFIG_SHMEM","CONFIG_NF_CONNTRACK","CONFIG_SCHEDSTATS"):
    if cfg.get(key)!="y":raise SystemExit("Required replacement evidence missing: "+key)
if modern:
    source,evidence=map(pathlib.Path,sys.argv[5:])
    for key in ("CONFIG_ARM64_SW_TTBR0_PAN","CONFIG_CFI"):
        if cfg.get(key)!="y":raise SystemExit("Required modern protection missing: "+key)
    if cfg.get("CONFIG_CFI_PERMISSIVE")=="y":
        raise SystemExit("Permissive CFI is not acceptable")
    checks={
        "arch/arm64/kernel/cpufeature.c":[r"\.capability\s*=\s*ARM64_HAS_PAN\s*,[\s\S]{0,500}?\.cpu_enable\s*=\s*cpu_enable_pan",r"static void cpu_enable_pan\([^)]*\)\s*\{[^}]*set_pstate_pan\(1\)"],
        "arch/arm64/include/asm/cpufeature.h":[r"system_uses_hw_pan\(void\)\s*\{\s*return alternative_has_cap_unlikely\(ARM64_HAS_PAN\);",r"system_uses_ttbr0_pan\(void\)\s*\{\s*return IS_ENABLED\(CONFIG_ARM64_SW_TTBR0_PAN\)\s*&&\s*!system_uses_hw_pan\(\);"],
        "arch/arm64/include/asm/uaccess.h":[r'SET_PSTATE_PAN\(0\),\s*ARM64_HAS_PAN',r'SET_PSTATE_PAN\(1\),\s*ARM64_HAS_PAN',r'if\s*\(uaccess_ttbr0_disable\(\)\)\s*return;\s*__uaccess_enable_hw_pan\(\);',r'if\s*\(uaccess_ttbr0_enable\(\)\)\s*return;\s*__uaccess_disable_hw_pan\(\);'],
        "arch/Kconfig":[r"(?m)^config CFI\n[\s\S]{0,500}?default CFI_CLANG[\s\S]{0,500}?depends on ARCH_SUPPORTS_CFI",r"(?m)^config CFI_CLANG\n\s*bool\s*\n\s*transitional"],
        "Makefile":[r"(?m)^ifdef CONFIG_CFI\nCC_FLAGS_CFI\s*:?=\s*-fsanitize=kcfi"],
    }
    rows=[]
    for path,patterns in checks.items():
        data=(source/path).read_bytes()
        content=data.decode()
        rows.append(path+" sha256="+hashlib.sha256(data).hexdigest())
        if re.search(r"(?m)^\s*#\s*(?:if|ifdef|ifndef|elif)\b[^\n]*\bCONFIG_ARM64_PAN\b",content):
            raise SystemExit("Legacy PAN guard still present: "+path)
        for pattern in patterns:
            m=re.search(pattern,content)
            if not m:raise SystemExit("Unverified PAN/CFI source pattern: "+path+" "+pattern)
            rows.append(m[0])
    if not cfg.get("CONFIG_ARM64_PAN"):
        for path in (source/"arch/arm64").rglob("Kconfig*"):
            if path.is_file() and re.search(r"(?m)^\s*(?:menuconfig|config)\s+ARM64_PAN\s*$",path.read_text(errors="replace")):
                raise SystemExit("ARM64_PAN still exists: "+str(path))
    evidence.write_text("\n\n".join(rows)+"\n")
    print(evidence.read_text(),flush=True)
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
        elif modern and name=="CONFIG_CFI_CLANG":
            replacement=copy.deepcopy(c)
            replacement.find("key").text="CONFIG_CFI"
            k.remove(c)
            k.append(replacement)
            changes.append("CFI_CLANG -> CFI (verified transitional rename and kCFI compiler flag)")
        elif modern and name=="CONFIG_ARM64_PAN":
            if cfg.get("CONFIG_ARM64_PAN")!="y":
                if c.findtext("value")!="y":
                    raise SystemExit("Unexpected ARM64_PAN requirement")
                k.remove(c)
                changes.append("ARM64_PAN: verified capability code and enabled TTBR0 fallback; physical PAN test required")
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
