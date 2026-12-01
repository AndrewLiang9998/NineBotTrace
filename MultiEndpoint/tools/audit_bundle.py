#!/usr/bin/env python3
"""Validate an app-generated EvidenceBundle-v1 ZIP, then audit supported originals.
Local only. No network, arbitrary extraction, device commands, or inferred identities.
"""
from __future__ import annotations
import argparse, collections, hashlib, json, os, pathlib, re, stat, tempfile, zipfile, shutil, unicodedata
from trace_file_identity import path_stat, fd_stat
import trace_fusion as fusion
from hid_service_audit import file_audit
from att_inventory import audit_file
MAX_TOTAL=4*1024**3; MAX_ENTRY=2*1024**3; MAX_MANIFEST=8*1024**2; MAX_ENTRIES=4097
MAX_ANALYZE=24; MAX_ANALYZE_BYTES=512*1024**2
HASH=re.compile(r'[0-9a-f]{64}\Z')

def bad(msg): raise ValueError(msg)
def safe_path(name):
    if not isinstance(name,str) or not name or len(name.encode('utf8'))>4096 or any(ord(c)<32 or ord(c)==127 for c in name) or '\\' in name or ':' in name: bad('unsafe ZIP path')
    p=pathlib.PurePosixPath(name)
    if p.is_absolute() or any(x in ('','.','..') for x in name.split('/')) or p.as_posix()!=name: bad('unsafe ZIP path')
    return name

def signature(st):return st.st_dev,st.st_ino,st.st_size,st.st_mtime_ns,st.st_ctime_ns

def classify(p):
    n=p.name.lower()
    if n.endswith('.pklg'):return 'pklg','Mac'
    if n.endswith('.pcapng'):return 'pcapng','Mac'
    if n.endswith('.pcap'):return 'pcap','Mac'
    if n.endswith('.jsonl') or n.endswith('.jsonl.tmp'):
        with p.open('rb') as f:head=f.readline(fusion.MAX_RECORD+1)
        if len(head)>fusion.MAX_RECORD:return None
        try:d=fusion.jload(head.decode('utf-8-sig'))
        except (ValueError,UnicodeError):return None
        if isinstance(d,dict) and d.get('type') in ('session_start','session_resume'):return 'gatt_jsonl','NoRoot'
        return None
    if n.endswith(('.json','.txt')) and p.stat().st_size<=16*1024**2:
        try:d=fusion.jload(p.read_text(encoding='utf-8-sig'))
        except (ValueError,UnicodeError):return None
        if isinstance(d,dict) and d.get('schema')=='ReturnKeyLab-v2':return 'return_lab','NoRoot'
        if isinstance(d,dict) and isinstance(d.get('events'),list) and d.get('schema')==2 and isinstance(d.get('scope'),list) and 'currentRun' in d:return 'play_json','NoRoot'
    return None

def inspect_bundle(archive, out, analyze=True):
    archive=pathlib.Path(archive);out=pathlib.Path(out)
    if out.exists() or out.is_symlink():raise FileExistsError(out)
    st=path_stat(archive)
    if not stat.S_ISREG(st.st_mode) or not 22<=st.st_size<=MAX_TOTAL+MAX_MANIFEST+16*1024**2:bad('archive not a regular bounded file')
    out.parent.mkdir(parents=True,exist_ok=True)
    stage=pathlib.Path(tempfile.mkdtemp(prefix='.nbtrace-audit-',dir=out.parent));work=stage/'temporary';work.mkdir()
    try:
        with archive.open('rb') as af:
            if signature(fd_stat(af.fileno()))!=signature(st):bad('archive replaced')
            with zipfile.ZipFile(af) as z:
                infos=z.infolist()
                if not 2<=len(infos)<=MAX_ENTRIES:bad('ZIP member count limit')
                index={};aliases=set();total=0
                for x in infos:
                    name=safe_path(x.filename);alias=unicodedata.normalize('NFC',name).casefold()
                    mode=(x.external_attr>>16)&0xffff
                    if name!=x.orig_filename or alias in aliases or x.is_dir() or stat.S_IFMT(mode) not in (0,stat.S_IFREG) or x.flag_bits&1 or x.compress_type not in (zipfile.ZIP_STORED,zipfile.ZIP_DEFLATED):bad('unsupported, duplicate or unsafe ZIP member')
                    if not 0<=x.file_size<=MAX_ENTRY:bad('ZIP member size limit')
                    total+=x.file_size
                    if total>MAX_TOTAL+MAX_MANIFEST:bad('expanded ZIP limit')
                    aliases.add(alias);index[name]=x
                for alias in aliases:
                    if any(parent.as_posix() in aliases for parent in pathlib.PurePosixPath(alias).parents if parent.as_posix()!='.'):
                        bad('ZIP file/directory path conflict')
                mi=index.get('evidence-manifest.json')
                if mi is None or not 0<mi.file_size<=MAX_MANIFEST:bad('missing or oversized evidence manifest')
                with z.open(mi) as f:manifest=fusion.jload(f.read(MAX_MANIFEST+1).decode('utf8'))
                if not isinstance(manifest,dict) or manifest.get('schema')!='EvidenceBundle-v1' or not isinstance(manifest.get('entries'),list):bad('unsupported manifest schema')
                entries={}
                for e in manifest['entries']:
                    if not isinstance(e,dict):bad('invalid manifest entry')
                    name=safe_path(e.get('relativePath'));original=safe_path(e.get('originalRelativePath'))
                    if name!='evidence/'+original or name in entries or name not in index:bad('manifest path mismatch')
                    n=e.get('bytes');h=e.get('sha256')
                    if type(n) is not int or n<0 or n!=index[name].file_size or not isinstance(h,str) or not HASH.fullmatch(h):bad('manifest length or hash invalid')
                    entries[name]=e
                if not entries or set(index)!=set(entries)|{'evidence-manifest.json'}:bad('unindexed or missing members')
                # Verify every original before running any analysis. Stage only bounded
                # candidates, never use external paths or unpack nested archives.
                rows=[];staged={};used=0
                for i,(name,e) in enumerate(entries.items(),1):
                    h=hashlib.sha256();read=0;target=None;dest=None
                    if analyze and len(staged)<MAX_ANALYZE and e['bytes']<=fusion.MAX_FILE and used+e['bytes']<=MAX_ANALYZE_BYTES and name.lower().endswith(('.pklg','.pcap','.pcapng','.json','.jsonl','.jsonl.tmp','.txt')):
                        # Keep relative paths only under a newly created private stage.
                        dest=work/pathlib.PurePosixPath(name);dest.parent.mkdir(parents=True,exist_ok=True);target=dest.open('xb')
                    try:
                        with z.open(index[name]) as f:
                            while chunk:=f.read(1024**2):
                                read+=len(chunk)
                                if read>e['bytes']:bad('member expanded beyond manifest')
                                h.update(chunk)
                                if target:target.write(chunk)
                    finally:
                        if target:target.close()
                    if read!=e['bytes'] or h.hexdigest()!=e['sha256']:bad('original SHA-256 mismatch: '+name)
                    row={'path':name,'bytes':read,'sha256':h.hexdigest(),'integrity':'verified','analysis':'originalOnly'};rows.append(row)
                    if dest is not None:staged[name]=dest;used+=read
                if signature(fd_stat(af.fileno()))!=signature(st) or signature(path_stat(archive))!=signature(st):bad('archive changed during verification')
        # Analysis is independent for every original. A failed optional parser
        # never changes the integrity result or implies zero packets.
        for i,row in enumerate(rows,1):
            p=staged.get(row['path'])
            if p is None:continue
            try:
                fmt=classify(p)
                if not fmt:continue
                source=fusion.load_source(dict(id=f'source-{i}',endpoint=fmt[1],format=fmt[0],path=str(p),clock=dict(offsetSecondsAdded=0,verified=False,basis='unverified'),targetScope='unverified'),work)
                row['analysis']='parsedIndependentSource';row['format']=fmt[0];row['records']=len(source.events);row['counts']=dict(collections.Counter(x.kind for x in source.events));row['loss']=source.loss;row['warnings']=source.warnings
                if fmt[0]=='pklg':
                    row['hidAudit']=file_audit(p);row['attInventory']=audit_file(p)
            except Exception as e:
                # Optional decoders must not discard the independently verified
                # archive inventory when a malformed record exposes a parser bug.
                # KeyboardInterrupt/SystemExit still propagate normally.
                row['analysis']='parseIncomplete';row['analysisErrorType']=type(e).__name__
                row['analysisMessage']=str(e)[:240] if isinstance(e,ValueError) else 'Optional parser failed; the verified original remains in the source ZIP.'
        result=dict(schema='NineBotTrace-VerifiedBundle-v1',archiveBytes=st.st_size,verifiedOriginals=len(rows),verifiedOriginalBytes=sum(x['bytes'] for x in rows),integrity='verifiedAgainstEmbeddedManifest',physicalBackConfirmed=False,automaticVehicleAssociation=False,clockVerified=False,entries=rows,limitations=['Embedded hashes verify consistency, not authenticity or signature.','Sources parsed independently. No automatic clock or vehicle association.','Unsupported formats, larger originals and nested archives are retained as verified originals, not zero-event sources.','Local report may contain file names; review before sharing.'])
        shutil.rmtree(work)
        (stage/'bundle-audit.json').write_text(json.dumps(result,ensure_ascii=False,indent=2,allow_nan=False)+'\n',encoding='utf8')
        if out.exists() or out.is_symlink():raise FileExistsError(out)
        stage.rename(out);return result
    finally:
        if stage.exists():shutil.rmtree(stage,ignore_errors=True)

def main():
    ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('archive',type=pathlib.Path);ap.add_argument('--out',required=True,type=pathlib.Path);ap.add_argument('--verify-only',action='store_true');a=ap.parse_args()
    try:
        r=inspect_bundle(a.archive,a.out,not a.verify_only);print(f"Verified {r['verifiedOriginals']} original files. Report: {a.out/'bundle-audit.json'}")
    except (OSError,ValueError,zipfile.BadZipFile,RuntimeError,UnicodeError) as e:ap.exit(2,str(e)+'\n')
if __name__=='__main__':main()
