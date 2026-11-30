#!/usr/bin/env python3
"""Copy an exact NineBotTrace R2 source tree and apply R14 locally. No network."""
from __future__ import annotations
import argparse, hashlib, json, os, re, shutil, stat, sys, tempfile
from pathlib import Path, PurePosixPath
SPEC=Path(__file__).with_name('patch_spec.json')
MANIFEST='SOURCE_SHA256SUMS.txt'
RECEIPT='.ninebottrace-local-build.json'
MAX_SOURCE_BYTES=512*1024**2
MAX_SOURCE_FILES=15000
EXCLUDED_DIRS={'.git','.build','build','DerivedData','__pycache__','.swiftpm','xcuserdata'}
EXCLUDED_FILES={'.DS_Store'}

def digest(data): return hashlib.sha256(data).hexdigest()

def relpath(value):
    if not isinstance(value,str) or not value or '\\' in value or '\x00' in value or '\n' in value or '\r' in value:
        raise ValueError('unsafe relative path')
    p=PurePosixPath(value)
    if p.is_absolute() or any(x in ('.','..','') for x in p.parts) or p.as_posix()!=value:
        raise ValueError('unsafe relative path: '+value)
    return Path(*p.parts)

def file_bytes(root,name):
    p=root/relpath(name)
    # Never follow links out of the source tree, including parent directories.
    for parent in [p,*p.parents]:
        if parent==root:break
        if parent.is_symlink():raise ValueError('symlink in source: '+name)
    st=p.lstat()
    if not stat.S_ISREG(st.st_mode) or st.st_size>MAX_SOURCE_BYTES:raise ValueError('invalid source file: '+name)
    return p.read_bytes()

def read_manifest(root):
    rows={}; aliases=set()
    for line in file_bytes(root,MANIFEST).decode('utf-8').splitlines():
        if not line:continue
        m=re.fullmatch(r'([0-9a-f]{64})  (.+)',line)
        if not m:raise ValueError('invalid source SHA-256 manifest')
        h,name=m.groups();relpath(name)
        if name==MANIFEST or name in rows or name.casefold() in aliases:raise ValueError('duplicate/recursive source manifest entry')
        rows[name]=h;aliases.add(name.casefold())
    if not rows:raise ValueError('empty source manifest')
    return rows

def patch_bytes(data,entry,name):
    if digest(data)!=entry['base_sha256']:
        raise ValueError('R2 source hash mismatch: '+name+'; use an unmodified MultiEndpoint R2 BuildFix source tree')
    text=data.decode('utf-8')
    for i,edit in enumerate(entry['changes'],1):
        new=edit['new']
        if 'old' in edit:
            old=edit['old']
            if not old or text.count(old)!=1:raise ValueError(f'patch anchor not unique: {name} #{i}')
            text=text.replace(old,new,1)
        else:
            # Only exact SHA-pinned source can reach here. Both region anchors
            # must be unique, ordered and nonoverlapping. Keep the end anchor.
            start,end=edit['start'],edit['end']
            if not start or not end or text.count(start)!=1 or text.count(end)!=1:
                raise ValueError(f'patch region anchor not unique: {name} #{i}')
            lo,hi=text.index(start),text.index(end)
            if lo+len(start)>hi:raise ValueError(f'patch region reversed or overlapping: {name} #{i}')
            text=text[:lo]+new+text[hi:]
    return text.encode('utf-8')

def scan_tree(root):
    paths=[]; size=0; seen=set()
    for parent,dirs,files in os.walk(root,followlinks=False):
        for d in list(dirs):
            p=Path(parent)/d
            if d in EXCLUDED_DIRS:dirs.remove(d);continue
            if p.is_symlink():raise ValueError('symlink directory in source: '+str(p.relative_to(root)))
        for n in files:
            if n in EXCLUDED_FILES:continue
            p=Path(parent)/n; name=p.relative_to(root).as_posix();relpath(name)
            st=p.lstat()
            if not stat.S_ISREG(st.st_mode):raise ValueError('non-regular source file: '+name)
            if name.casefold() in seen:raise ValueError('case-colliding source path: '+name)
            seen.add(name.casefold());size+=st.st_size;paths.append(name)
            if len(paths)>MAX_SOURCE_FILES or size>MAX_SOURCE_BYTES:raise ValueError('source tree resource limit')
    return sorted(paths)

def apply(source,out,spec=None):
    source=Path(source).resolve(strict=True);out=Path(out).absolute()
    if not source.is_dir():raise ValueError('provide the unpacked Xcode source folder')
    if out.exists() or out.is_symlink():raise FileExistsError('output must be a new folder: '+str(out))
    out=out.resolve()
    if source==out or source in out.parents or out in source.parents:raise ValueError('output must be outside the original source directory')
    if not (source/'NineBotTrace.xcodeproj/project.pbxproj').is_file():raise ValueError('not the NineBotTrace Xcode project root; the desktop tools ZIP is not the App source')
    spec=json.loads(SPEC.read_text(encoding='utf-8')) if spec is None else spec
    manifest=read_manifest(source);tree=scan_tree(source)
    if RECEIPT in tree:raise ValueError('source is already a patched copy; use --verify-generated or the original R2 source')
    missing=set(manifest)-set(tree)
    if missing:raise ValueError('manifest files missing: '+', '.join(sorted(missing)[:5]))
    # Verify all original manifested files, not just modified ones.
    for name,expected in manifest.items():
        if digest(file_bytes(source,name))!=expected:raise ValueError('source manifest mismatch: '+name)
    replacements={}
    for name,entry in spec['files'].items():
        if name not in manifest:raise ValueError('patch file absent from manifest: '+name)
        replacements[name]=patch_bytes(file_bytes(source,name),entry,name)
    if not out.parent.is_dir():raise ValueError('output parent directory must already exist')
    stage=Path(tempfile.mkdtemp(prefix='.nbtrace-r14-',dir=out.parent))
    try:
        for name in tree:
            dst=stage/relpath(name);dst.parent.mkdir(parents=True,exist_ok=True)
            data=file_bytes(source,name)
            if name in manifest and digest(data)!=manifest[name]:raise ValueError('source changed during copy: '+name)
            dst.write_bytes(replacements.get(name,data))
            shutil.copymode(source/relpath(name),dst,follow_symlinks=False)
        updated={name:digest(file_bytes(stage,name)) for name in sorted(manifest)}
        # All files in the existing manifest remain covered. Extra user files are not newly vouched for.
        (stage/MANIFEST).write_text(''.join(f'{h}  {name}\n' for name,h in updated.items()),encoding='utf-8')
        for name,h in read_manifest(stage).items():
            if digest(file_bytes(stage,name))!=h:raise ValueError('post-copy verification mismatch: '+name)
        # Store an exact receipt covering the output manifest and all copied
        # source files. This permits a retry without changing the source tree.
        receipt={'schema':'NineBotTrace-local-build-v1','revision':spec['revision'],'specSHA256':digest(json.dumps(spec,sort_keys=True,ensure_ascii=False,separators=(',',':')).encode()),'files':{name:digest(file_bytes(stage,name)) for name in tree}}
        (stage/RECEIPT).write_text(json.dumps(receipt,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
        if out.exists() or out.is_symlink():raise FileExistsError('output already exists')
        stage.rename(out)
        return {'revision':spec['revision'],'modifiedFiles':len(replacements),'changes':sum(len(e['changes']) for e in spec['files'].values()),'verifiedManifestEntries':len(updated),'appleSDKBuild':'notRun','output':str(out)}
    finally:
        if stage.exists():shutil.rmtree(stage)

def verify_generated(root,spec=None):
    root=Path(root).resolve(strict=True)
    spec=json.loads(SPEC.read_text(encoding='utf-8')) if spec is None else spec
    receipt=json.loads(file_bytes(root,RECEIPT).decode('utf8'))
    expected=digest(json.dumps(spec,sort_keys=True,ensure_ascii=False,separators=(',',':')).encode())
    if receipt.get('schema')!='NineBotTrace-local-build-v1' or receipt.get('revision')!=spec['revision'] or receipt.get('specSHA256')!=expected:
        raise ValueError('generated copy does not match this patch revision')
    files=receipt.get('files')
    if not isinstance(files,dict) or not files or len(files)>MAX_SOURCE_FILES or MANIFEST not in files or not set(spec['files']).issubset(files):
        raise ValueError('incomplete build receipt')
    for name,h in files.items():
        if digest(file_bytes(root,name))!=h:raise ValueError('generated file changed: '+name+'; create a new patched copy')
    manifest=read_manifest(root)
    for name,h in manifest.items():
        if digest(file_bytes(root,name))!=h:raise ValueError('generated source hash mismatch: '+name)
    for folder in ('App','Core','Tests','UITests','LiveActivity','Tools','NineBotTrace.xcodeproj'):
        if not (root/folder).exists():continue
        for name in scan_tree(root/folder):
            if folder+'/'+name not in files:raise ValueError('unexpected new source/project file: '+folder+'/'+name)
    return {'revision':spec['revision'],'verifiedCopiedFiles':len(files),'appleSDKBuild':'notRun','output':str(root)}

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('source',type=Path,nargs='?');p.add_argument('--out',type=Path);p.add_argument('--verify-generated',type=Path);a=p.parse_args()
    try:
        if a.verify_generated is not None and a.source is None and a.out is None:result=verify_generated(a.verify_generated)
        elif a.verify_generated is None and a.source is not None and a.out is not None:result=apply(a.source,a.out)
        else:p.error('use source --out new-copy, or --verify-generated existing-copy')
        print(json.dumps(result,ensure_ascii=False,indent=2))
    except (OSError,ValueError,KeyError,TypeError) as e:p.exit(2,str(e)+'\n')
if __name__=='__main__':main()
