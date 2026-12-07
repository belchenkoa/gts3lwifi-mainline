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
    if name.startswith("ANDROID-uid_sys_stats-"):
        # Run 47794240977 confirmed the only rejects were unrelated
        # context in Kconfig and Makefile; the actual C file applied cleanly.
        # Apply the original C payload, then relocate precisely the original
        # Kconfig and Kbuild additions without modifying any other driver.
        raw=data.decode()
        sections=re.split(r"(?=^diff --git )",raw,flags=re.M)
        def section(path):
            found=[p for p in sections if p.startswith("diff --git a/"+path+" b/"+path+"\n")]
            if len(found)!=1:raise SystemExit("Unexpected ACK section: "+path)
            return found[0]
        def additions(path):
            return "\n".join(l[1:] for l in section(path).splitlines() if l.startswith("+") and not l.startswith("+++"))+"\n"
        kadd=additions("drivers/misc/Kconfig")
        madd=additions("drivers/misc/Makefile")
        if not kadd.startswith("config UID_SYS_STATS\n") or "depends on PROFILING && TASK_IO_ACCOUNTING" not in kadd or re.search(r"^(?:config|menuconfig) (?!UID_SYS_STATS\b)",kadd,re.M):
            raise SystemExit("Unexpected Kconfig additions")
        if not re.fullmatch(r"obj-\$\(CONFIG_UID_SYS_STATS\)\s*\+=\s*uid_sys_stats\.o\n",madd):
            raise SystemExit("Unexpected Makefile additions")
        for path in ("drivers/misc/Kconfig","drivers/misc/Makefile"):
            if re.search(r"^-(?!--)",section(path),re.M):raise SystemExit("Unexpected deletion: "+path)
        kc=source/"drivers/misc/Kconfig"
        mk=source/"drivers/misc/Makefile"
        ktext=kc.read_text()
        mtext=mk.read_text()
        if "UID_SYS_STATS" in ktext or "UID_SYS_STATS" in mtext or (source/"drivers/misc/uid_sys_stats.c").exists():
            raise SystemExit("UID statistics already present")
        # A standalone top-level config before the final endmenu, within
        # the same misc-driver menu; preserve all surrounding definitions.
        markers=list(re.finditer(r"^endmenu\s*$",ktext,re.M))
        if not markers or ktext[markers[-1].end():].strip():
            raise SystemExit("Unexpected misc Kconfig menu layout")
        pos=markers[-1].start()
        payload=out/"uid_sys_stats-source.patch"
        payload.write_text(section("drivers/misc/uid_sys_stats.c"))
        if run(["git","apply","--check",str(payload)]).returncode:raise SystemExit("UID C payload check failed")
        if run(["git","apply",str(payload)]).returncode:raise SystemExit("UID C payload failed")
        kc.write_text(ktext[:pos]+"\n"+kadd+"\n"+ktext[pos:])
        mk.write_text(mtext.rstrip("\n")+"\n"+madd)
        (out/"uid-integration-rebase.txt").write_text(kadd+"\n"+madd)
        print("UID_SYS_STATS: original C implementation applied; exact Kconfig/Kbuild additions relocated",flush=True)
        continue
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
    if name.startswith("ANDROID-cpufreq-track-"):
        # Exact rejects observed in run 47797414025. Resolve only the
        # reviewed additions; do not silently accept new conflicts.
        expected={
            "fs/proc/base.c.rej":["#ifdef CONFIG_CPU_FREQ_TIMES",'\tONE("time_in_state", 0444, proc_time_in_state_show),',"#endif"],
            "kernel/fork.c.rej":["#include <linux/cpufreq_times.h>","\tcpufreq_task_times_exit(tsk);"],
            "kernel/sched/cputime.c.rej":["#include <linux/cpufreq_times.h>"],
        }
        rejects={str(p.relative_to(source)):p for p in source.rglob("*.rej")}
        if set(rejects)==set(expected) and all(
            [l[1:] for l in p.read_text().splitlines() if l.startswith("+") and not l.startswith("+++")]==expected[k]
            and not any(l.startswith("-") and not l.startswith("---") for l in p.read_text().splitlines())
            for k,p in rejects.items()):
            def insert_once(text,anchor,addition):
                if text.count(anchor)!=1:raise SystemExit("Ambiguous rebase anchor: "+anchor)
                return text.replace(anchor,addition+anchor,1)
            proc=source/"fs/proc/base.c"
            fork=source/"kernel/fork.c"
            cpu=source/"kernel/sched/cputime.c"
            pt,ft,ct=(p.read_text() for p in (proc,fork,cpu))
            marker="static const struct pid_entry tgid_base_stuff[] = {"
            if pt.count(marker)!=1:raise SystemExit("Unexpected TGID table")
            start=pt.index(marker)
            end=pt.index("\n};",start)
            if 'ONE("time_in_state"' in pt[start:end]:raise SystemExit("Duplicate TGID time_in_state")
            pt=pt[:end]+"\n"+"\n".join(expected["fs/proc/base.c.rej"])+pt[end:]
            ft=insert_once(ft,"#include <linux/tick.h>\n","#include <linux/cpufreq_times.h>\n")
            marker="void free_task(struct task_struct *tsk)\n{"
            if ft.count(marker)!=1:raise SystemExit("Unexpected free_task layout")
            start=ft.index(marker)
            end=ft.index("\n}",start)
            body=ft[start:end]
            if "cpufreq_task_times_exit(tsk)" in body:raise SystemExit("Duplicate cleanup")
            body=insert_once(body,"\trelease_user_cpus_ptr(tsk);\n","\tcpufreq_task_times_exit(tsk);\n")
            ft=ft[:start]+body+ft[end:]
            ct=insert_once(ct,"#include <linux/sched/clock.h>\n","#include <linux/cpufreq_times.h>\n")
            for p,t in ((proc,pt),(fork,ft),(cpu,ct)):p.write_text(t)
            for k,p in rejects.items():
                dst=out/"resolved-rejects"/k
                dst.parent.mkdir(parents=True,exist_ok=True)
                dst.write_bytes(p.read_bytes())
                p.unlink()
            (out/"cpufreq-context-rebase.txt").write_text("TGID proc entry, fork header and free_task cleanup, cputime header relocated; original accounting hooks retained.\n")
            print("CPU_FREQ_TIMES: four reviewed context rejects resolved",flush=True)
            continue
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
