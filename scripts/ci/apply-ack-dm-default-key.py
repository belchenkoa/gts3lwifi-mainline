#!/usr/bin/env python3
"""Port the verified ACK dm-default-key patch; reject unreviewed conflicts."""
import hashlib
import pathlib
import re
import subprocess
import sys

source=pathlib.Path.cwd()
art=pathlib.Path(sys.argv[1]).resolve()
base=pathlib.Path.home()/"android/mainline"
if source.parent.parent != base/"kernel" or not (source/"Makefile").is_file():
    raise SystemExit("Not a disposable kernel build tree")
name="ANDROID-dm-add-dm-default-key-target-for-metadata-encryption.patch"
data=(base/"artifacts/fcm-audit-47792934308-1/ack-patches"/name).read_bytes()
if hashlib.sha256(data).hexdigest()!="4e1e36ebddfde0fa393e7c591336b92f4604d34b93d69db6cf5d42491a058fb9":
    raise SystemExit("Unexpected DM patch digest")
out=art/"ack-dm-default-key"
out.mkdir()
patch=out/name
patch.write_bytes(data)
raw=data.decode()
sections=re.split(r"(?=^diff --git )",raw,flags=re.M)
paths=[p.splitlines()[0] for p in sections if p.startswith("diff --git ")]
print("=== Original DM patch inventory ===\n"+"\n".join(paths),flush=True)
def run(args):
    p=subprocess.run(args,cwd=source,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=120)
    print(p.stdout,flush=True)
    return p
# Find the relocated fscrypt implementation by function definitions,
# not the obsolete filename. Require a unique target and preserve hunks.
oldpath="fs/crypto/inline_crypt.c"
if not (source/oldpath).exists():
    candidates=[]
    for p in (source/"fs/crypto").rglob("*.c"):
        t=p.read_text()
        if re.search(r"^void fscrypt_set_bio_crypt_ctx\(",t,re.M) and re.search(r"^bool fscrypt_mergeable_bio\(",t,re.M):
            candidates.append(p)
    if len(candidates)!=1:
        print("FScrypt implementation candidates: "+str(candidates),flush=True)
        for p in (source/"fs/crypto").rglob("*.c"):
            t=p.read_text()
            if "fscrypt_set_bio_crypt_ctx" in t or "fscrypt_mergeable_bio" in t:
                print("FScrypt relevant file: "+str(p.relative_to(source)),flush=True)
                for i,l in enumerate(t.splitlines()):
                    if "fscrypt_set_bio_crypt_ctx" in l or "fscrypt_mergeable_bio" in l:print(f"{i+1}: {l}",flush=True)
        raise SystemExit("FScrypt implementation split or changed; manual review required")
    newpath=str(candidates[0].relative_to(source))
    raw=raw.replace("a/"+oldpath,"a/"+newpath).replace("b/"+oldpath,"b/"+newpath)
    patch=out/"relocated-dm.patch"
    patch.write_text(raw)
    print("Relocated FScrypt patch to "+newpath,flush=True)
check=run(["git","apply","--check","--ignore-space-change","--verbose",str(patch)])
if check.returncode==0:
    if run(["git","apply","--ignore-space-change",str(patch)]).returncode:
        raise SystemExit("DM patch failed after successful check")
else:
    # Preserve matching hunks and resolve only pure additions to independent
    # Kconfig and Makefile entries, never change the cryptographic payload.
    result=run(["git","apply","--reject","--ignore-space-change","--verbose",str(patch)])
    (out/"conflict.log").write_text(result.stdout)
    rejects={str(p.relative_to(source)):p for p in source.rglob("*.rej")}
    unresolved=[]
    for rel,p in sorted(rejects.items()):
        text=p.read_text()
        print("=== REJECT "+rel+" ===\n"+text,flush=True)
        dst=out/"rejects"/rel
        dst.parent.mkdir(parents=True,exist_ok=True)
        dst.write_text(text)
        target=source/rel[:-4]
        if target.is_file():
            snapshot=out/"targets"/rel[:-4]
            snapshot.parent.mkdir(parents=True,exist_ok=True)
            snapshot.write_bytes(target.read_bytes())
        additions="\n".join(l[1:] for l in text.splitlines() if l.startswith("+") and not l.startswith("+++"))+"\n"
        deletes=[l for l in text.splitlines() if l.startswith("-") and not l.startswith("---")]
        # Known context-only conflicts from run 47818518048.
        if target.is_file():
            t=target.read_text()
            def insert(anchor,addition):
                if t.count(anchor)!=1:return None
                return t.replace(anchor,anchor+addition,1)
            changed=None
            if rel=="block/blk-crypto-fallback.c.rej" and not deletes and additions.strip()=="bio_clone_skip_dm_default_key(bio, bio_src);":
                changed=insert("\tbio_clone_blkg_association(bio, bio_src);\n","\tbio_clone_skip_dm_default_key(bio, bio_src);\n")
            elif rel=="include/linux/blk-crypto.h.rej" and not deletes and re.fullmatch(r"static inline void bio_clone_skip_dm_default_key\(struct bio \*dst,\s*const struct bio \*src\);\s*",additions):
                changed=insert("#endif /* CONFIG_BLK_INLINE_ENCRYPTION */\n", "\n"+additions)
            elif rel=="include/linux/fscrypt.h.rej" and not deletes and "return IS_ENCRYPTED(inode) && S_ISREG(inode->i_mode);" in additions and additions.strip().startswith("#if IS_ENABLED(CONFIG_FS_ENCRYPTION) && IS_ENABLED(CONFIG_DM_DEFAULT_KEY)"):
                changed=insert("#endif /* !CONFIG_FS_ENCRYPTION_INLINE_CRYPT */\n","\n"+additions)
            elif rel=="fs/crypto/block.c.rej":
                # Mainline now uses byte positions and unified block crypto.
                # Preserve the new encryption predicate, key and DUN logic.
                # Apply the original skip flag before early return and
                # compare it before merging any BIO.
                def edit_function(src,name,transform):
                    m=list(re.finditer(r"^(?:void|bool) "+name+r"\(",src,re.M))
                    if len(m)!=1:return None
                    start=m[0].start()
                    end=src.find("\n}",start)
                    if end<0:return None
                    body=src[start:end]
                    new=transform(body)
                    if new is None:return None
                    return src[:start]+new+src[end:]
                def set_ctx(body):
                    anchor="\tif (!fscrypt_needs_contents_encryption(inode))\n\t\treturn;"
                    if body.count(anchor)!=1:return None
                    return body.replace(anchor,"\tif (fscrypt_inode_should_skip_dm_default_key(inode))\n\t\tbio_set_skip_dm_default_key(bio);\n\n"+anchor,1)
                def merge_ctx(body):
                    anchor="\tif (!!bc != fscrypt_needs_contents_encryption(inode))\n\t\treturn false;"
                    if body.count(anchor)!=1:return None
                    return body.replace(anchor,anchor+"\n\tif (bio_should_skip_dm_default_key(bio) !=\n\t    fscrypt_inode_should_skip_dm_default_key(inode))\n\t\treturn false;",1)
                if deletes==["-\t\treturn !bio->bi_crypt_context;"] and text.count("\n@@ ")==4:
                    new=edit_function(t,"fscrypt_set_bio_crypt_ctx",set_ctx)
                    if new is not None:new=edit_function(new,"fscrypt_mergeable_bio",merge_ctx)
                    # The buffer-head helper may have moved separately.
                    # Never drop the non-file BIO merge constraint.
                    if new is not None:
                        for f in (source/"fs").rglob("*.c"):
                            u=new if f==target else f.read_text()
                            m=re.search(r"^(?:static )?bool fscrypt_mergeable_bio_bh\(",u,re.M)
                            if not m:continue
                            end=u.find("\n}",m.start())
                            body=u[m.start():end]
                            match=re.search(r"(\tif \(!bh_get_inode_and_lblk_num\([^\n]+\)\)\n\t\treturn )(!bio->bi_crypt_context|!bio_has_crypt_ctx\(bio\));",body)
                            if match:
                                body=body[:match.start()]+match[1]+match[2]+" &&\n\t\t       !bio_should_skip_dm_default_key(bio);"+body[match.end():]
                                u=u[:m.start()]+body+u[end:]
                                if f==target:new=u
                                else:f.write_text(u)
                                changed=new
                                break
                    if changed is None and new is not None:
                        # The former buffer-head helper may have been removed.
                        # Inventory every live reference, including renamed
                        # buffer-head conversion helpers, before allowing a port.
                        scan=run(["grep","-rnE","fscrypt_mergeable_bio_bh|bh_get_inode_and_lblk_num|fscrypt_set_bio_crypt_ctx_bh|fscrypt_mergeable_bio","fs","include/linux/fscrypt.h"])
                        (out/"fscrypt-callers.txt").write_text(scan.stdout)
                        # Run 47829553715 confirmed no live legacy helper
                        # references; ext4 and F2FS use the common merge API.
                        # Exclude reject files, inspect source/header references
                        # again, and require the observed ext4 callers.
                        live=[line for line in scan.stdout.splitlines()
                              if re.match(r"[^:]+\.(?:c|h):\d+:",line)]
                        legacy=[line for line in live if re.search(r"\b(?:fscrypt_mergeable_bio_bh|bh_get_inode_and_lblk_num|fscrypt_set_bio_crypt_ctx_bh)\b",line)]
                        if scan.returncode==0 and not legacy and all(
                            any(line.startswith(f+":") and "fscrypt_mergeable_bio(" in line for line in live)
                            for f in ("fs/ext4/page-io.c","fs/ext4/readpage.c","fs/f2fs/data.c")):
                            changed=new
                            (out/"removed-bh-helper-review.txt").write_text("Legacy helper absent from live source inventory; current ext4/F2FS callers use common merge function. Skip-key equality enforced there. Runtime tests mandatory.\n"+"\n".join(live)+"\n")
                            print("Legacy buffer-head helper absent; current common merge interface adapted",flush=True)
                    if changed is None:
                        print("FScrypt helpers inventory:",flush=True)
                        for f in (source/"fs/crypto").glob("*.c"):
                            u=f.read_text()
                            for m in re.finditer(r"^(?:void|bool) fscrypt_(?:set_bio_crypt_ctx|mergeable_bio)(?:_bh)?\(",u,re.M):
                                end=u.find("\n}",m.start())
                                print(str(f.relative_to(source))+"\n"+u[m.start():end+2],flush=True)
            elif rel=="fs/f2fs/data.c.rej":
                # Preserve raw ciphertext GC behavior, including the skip
                # flag equality check. Only substitute the actual folio field
                # if the source uses it in both original semantic anchors.
                for field in ("encrypted_page","encrypted_folio"):
                    first=f"\tif (!fio || !fio->{field})\n\t\tfscrypt_set_bio_crypt_ctx(bio, inode, first_idx, gfp_mask);"
                    second=f"\tif (fio && fio->{field})\n\t\treturn !bio_has_crypt_ctx(bio);"
                    if t.count(first)==1 and t.count(second)==1 and "fscrypt_inode_should_skip_dm_default_key(inode)" in additions and deletes==["-\t\treturn !bio_has_crypt_ctx(bio);"]:
                        changed=t.replace(first,first+"\n\telse if (fscrypt_inode_should_skip_dm_default_key(inode))\n\t\tbio_set_skip_dm_default_key(bio);",1).replace(second,f"\tif (fio && fio->{field})\n\t\treturn !bio_has_crypt_ctx(bio) &&\n\t\t\t(bio_should_skip_dm_default_key(bio) ==\n\t\t\t fscrypt_inode_should_skip_dm_default_key(inode));",1)
                        break
            if changed is None and rel=="fs/f2fs/data.c.rej":
                # The new API uses byte positions rather than block indices.
                # Preserve the actual call arguments verbatim.
                first=re.search(r"(\tif \(!fio \|\| !fio->(encrypted_page|encrypted_folio)\)\n\t\tfscrypt_set_bio_crypt_ctx\(bio, inode,\n\t+\(loff_t\)first_idx << inode->i_blkbits,\n\t+gfp_mask\);)",t)
                if first:
                    field=first[2]
                    second=re.search(r"\tif \(fio && fio->"+field+r"\)\n\t\treturn !bio_has_crypt_ctx\(bio\);",t)
                    if second and deletes==["-\t\treturn !bio_has_crypt_ctx(bio);"]:
                        changed=t[:second.start()]+second[0][:-1]+" &&\n\t\t\t(bio_should_skip_dm_default_key(bio) ==\n\t\t\t fscrypt_inode_should_skip_dm_default_key(inode));"+t[second.end():]
                        changed=changed.replace(first[0],first[0]+"\n\telse if (fscrypt_inode_should_skip_dm_default_key(inode))\n\t\tbio_set_skip_dm_default_key(bio);",1)
                if changed is None:
                    for m in re.finditer(r"^static (?:void|bool) f2fs_(?:set_bio_crypt_ctx|crypt_mergeable_bio)\(",t,re.M):
                        end=t.find("\n}",m.start())
                        print(t[m.start():end+2],flush=True)
            if changed is not None:
                target.write_text(changed)
                p.unlink()
                print("Resolved reviewed DM context: "+rel,flush=True)
                continue
        if deletes or not target.is_file():
            unresolved.append(rel)
            continue
        t=target.read_text()
        if rel=="drivers/md/Makefile.rej" and re.fullmatch(r"obj-\$\(CONFIG_DM_DEFAULT_KEY\)\s*\+=\s*dm-default-key\.o\n",additions) and "CONFIG_DM_DEFAULT_KEY" not in t:
            target.write_text(t.rstrip("\n")+"\n"+additions)
        elif rel=="drivers/md/Kconfig.rej" and additions.strip().startswith("config DM_DEFAULT_KEY\n") and len(re.findall(r"^(?:config|menuconfig|if|endif|menu|endmenu|choice|endchoice)\b",additions,re.M))==1 and not re.search(r"^config DM_DEFAULT_KEY\b",t,re.M):
            # Place the exact config block adjacent to DM_CRYPT in the
            # same Kconfig scope. No invented defaults or dependencies.
            marker=re.search(r"^config DM_CRYPT\s*$",t,re.M)
            if not marker:
                unresolved.append(rel)
                continue
            target.write_text(t[:marker.start()]+additions.strip("\n")+"\n\n"+t[marker.start():])
        else:
            unresolved.append(rel)
            continue
        p.unlink()
        print("Resolved pure integration addition: "+rel,flush=True)
    if unresolved or not rejects or list(source.rglob("*.rej")):
        for rel in unresolved:
            p=source/rel
            target=source/rel[:-4]
            if target.is_file():
                lines=target.read_text(errors="replace").splitlines()
                for m in re.finditer(r"^@@ -(\d+)(?:,\d+)? \+\d+(?:,\d+)? @@.*$",p.read_text(),re.M):
                    n=int(m[1])
                    print("=== TARGET "+rel[:-4]+" ===",flush=True)
                    print("\n".join(f"{i+1}: {lines[i]}" for i in range(max(0,n-35),min(len(lines),n+35))),flush=True)
        raise SystemExit("DM semantic rebase required; compilation blocked")
if not (source/"drivers/md/dm-default-key.c").is_file():
    raise SystemExit("Missing actual DM driver")
kc=(source/"drivers/md/Kconfig").read_text()
m=re.search(r"^config DM_DEFAULT_KEY\b.*?(?=^(?:config|menuconfig|endif|endmenu)\b|\Z)",kc,re.M|re.S)
if not m:raise SystemExit("Missing actual DM config")
(out/"kconfig.txt").write_text(m[0])
print("=== DM_DEFAULT_KEY Kconfig ===\n"+m[0],flush=True)
print("DM source integration complete; compile and crypto runtime tests still required.",flush=True)
