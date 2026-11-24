#!/usr/bin/env python3
"""Verify a local NineBotTrace capture folder and print its manual timeline.
No network, no extraction, no payload or vehicle identity output.
"""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import re

def inspect(folder):
    folder = Path(folder).resolve(strict=True)
    manifest = folder / 'capture-local.json'
    if manifest.is_symlink() or manifest.stat().st_size > 1_000_000:
        raise ValueError('Invalid manifest')
    session = json.loads(manifest.read_text(encoding='utf-8'))
    if session['schemaVersion'] != 1:
        raise ValueError('Unsupported schema')
    receipts = session['rawFiles']
    if len(receipts) > 100:
        raise ValueError('Too many receipts')
    results = []
    for receipt in receipts:
        name = receipt['filename']
        if not re.fullmatch(r'original-[0-9A-Fa-f-]{36}\.(pklg|tar|tar\.gz|zip|logarchive)', name):
            raise ValueError('Invalid local filename')
        path = folder / name
        if path.is_symlink() or path.resolve(strict=True).parent != folder or not path.is_file():
            raise ValueError('Original is not a local regular file')
        digest = hashlib.sha256()
        count = 0
        with path.open('rb') as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                count += len(chunk)
                digest.update(chunk)
        if count != receipt['bytes'] or digest.hexdigest() != receipt['sha256']:
            raise ValueError('Original size or SHA-256 mismatch: ' + name)
        results.append({'file': name, 'bytes': count, 'sha256': digest.hexdigest()})
    return session, results

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('folder', type=Path, help='Exported UUID folder containing capture-local.json')
    args = p.parse_args()
    session, files = inspect(args.folder)
    print('Kind:', session['kind'], '| time correlation:', 'VALID' if session['clockValid'] else 'INVALID')
    print('Originals verified:', len(files), '(zero means timeline only)')
    for mark in session['marks']:
        when = datetime.datetime.fromtimestamp(mark['unixSeconds'], datetime.timezone.utc).isoformat()
        print(f"{mark['elapsedMs']/1000:8.3f}s  {when}  {mark['action']}")
    print('Manual times are not decoded protocol acknowledgements. Keep this folder local.')

if __name__ == '__main__':
    main()
