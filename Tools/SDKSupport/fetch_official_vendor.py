#!/usr/bin/env python3
"""Fetch missing public upstream SDK files, checking pinned hashes before installation."""
import gzip
import hashlib
import json
from pathlib import Path
import sys
import urllib.request
from verify_vendor import COMMIT, verify

def fetch(root):
    root = Path(root)
    manifest = json.loads((root/'provenance.json').read_text())
    if manifest.get('commit') != COMMIT or len(manifest.get('files', [])) != 20:
        raise ValueError('unexpected pinned SDK manifest')
    for item in manifest['files']:
        relative = Path(item['path'])
        if relative.is_absolute() or '..' in relative.parts:
            raise ValueError('invalid upstream path')
        target = root/relative
        if target.exists():
            continue
        url = 'https://raw.githubusercontent.com/NinebotMobileTeam/NBIoTBleKit-iOS/'+COMMIT+'/'+relative.as_posix()
        request = urllib.request.Request(url, headers={'Accept-Encoding': 'identity', 'User-Agent': 'NineBotTrace-pinned-SDK-build'})
        with urllib.request.urlopen(request, timeout=45) as response:
            data = response.read(4*1024*1024+1)
            if len(data) > 4*1024*1024:
                raise ValueError('unexpected SDK response size')
            if response.headers.get('Content-Encoding') == 'gzip':
                data = gzip.decompress(data)
        if len(data) != item['bytes'] or hashlib.sha256(data).hexdigest() != item['sha256']:
            raise ValueError('upstream SDK hash mismatch: '+relative.as_posix())
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open('xb') as out:
            out.write(data)
    return verify(root)

if __name__ == '__main__':
    try:
        print(json.dumps(fetch(Path(__file__).resolve().parent/'vendor'), sort_keys=True))
    except (OSError, ValueError, KeyError) as exc:
        print('FAIL: '+str(exc), file=sys.stderr); sys.exit(2)
