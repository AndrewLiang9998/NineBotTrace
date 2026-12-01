#!/usr/bin/env python3
"""Extract only local PacketLogger originals from a user-supplied sysdiagnose.
No tar.extract(), no original paths used as output names, no other data imported.
"""
import argparse, hashlib, json, os, pathlib, stat, tarfile, tempfile, shutil
from trace_file_identity import path_stat, fd_stat
MAX_ARCHIVE=2*1024**3; MAX_EXPANDED=8*1024**3; MAX_MEMBER=128*1024**2; MAX_FILES=16; MAX_COUNT=60000

def signature(st):return st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_ctime_ns

def extract(path,out):
    path=pathlib.Path(path);out=pathlib.Path(out)
    st=path_stat(path)
    if not stat.S_ISREG(st.st_mode) or st.st_size>MAX_ARCHIVE:raise ValueError('archive type/size rejected')
    if out.exists() or out.is_symlink():raise FileExistsError(out)
    out.parent.mkdir(parents=True,exist_ok=True)
    stage=pathlib.Path(tempfile.mkdtemp(prefix='.trace-import-',dir=out.parent)); rows=[];count=0;expanded=0
    try:
        with path.open('rb') as archive:
            if signature(fd_stat(archive.fileno()))!=signature(st):raise ValueError('archive replaced')
            with tarfile.open(fileobj=archive,mode='r|*') as tar:
                for m in tar:
                    count+=1;expanded+=max(0,m.size)
                    if count>MAX_COUNT or expanded>MAX_EXPANDED:raise ValueError('archive resource limit')
                    parts=pathlib.PurePosixPath(m.name).parts
                    if len(m.name.encode('utf-8'))>4096 or m.name.startswith('/') or '..' in parts or m.size<0:raise ValueError('unsafe archive member path/size')
                    if not m.isfile() or not m.name.lower().endswith('.pklg'):continue
                    if len(rows)>=MAX_FILES or m.size>MAX_MEMBER:raise ValueError('PacketLogger member limit')
                    name=f'capture-{len(rows)+1:02d}.pklg';h=hashlib.sha256();read=0
                    with tar.extractfile(m) as src,(stage/name).open('xb') as dst:
                        while b:=src.read(1024**2):
                            read+=len(b)
                            if read>m.size:raise ValueError('member size mismatch')
                            h.update(b);dst.write(b)
                    if read!=m.size:raise ValueError('truncated member')
                    rows.append(dict(file=name,originalMember=m.name,bytes=read,sha256=h.hexdigest()))
            if signature(fd_stat(archive.fileno()))!=signature(st) or signature(path_stat(path))!=signature(st):raise ValueError('archive changed')
        if not rows:raise ValueError('no PacketLogger files found')
        (stage/'import-index.json').write_text(json.dumps(dict(schema='NineBotTrace-PKLGImport-v1',members=rows,physicalBackConfirmed=False),indent=2,ensure_ascii=False)+'\n',encoding='utf-8')
        if out.exists() or out.is_symlink():raise FileExistsError(out)
        stage.rename(out)
        return rows
    except BaseException:
        shutil.rmtree(stage,ignore_errors=True);raise

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('archive',type=pathlib.Path);p.add_argument('--out',required=True,type=pathlib.Path);a=p.parse_args()
    try: print(f'Imported {len(extract(a.archive,a.out))} original PKLG files. No physical key inferred.')
    except (OSError,ValueError,tarfile.TarError,EOFError) as e:p.error(str(e))
if __name__=='__main__':main()
