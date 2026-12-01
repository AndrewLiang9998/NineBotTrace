#!/usr/bin/env python3
"""Verify registered files and manual time markers in a local capture folder.
No network, extraction, packet interpretation, or output of file contents.
"""
import argparse
import datetime
import hashlib
import json
import math
import os
from pathlib import Path
from verify_export_manifest import (MAX_FILE, ORIGINAL, SHA, regular, fingerprint,
                                    unique_object, invalid_constant, fd_stat)

LIMITS = {'authentication': 240, 'startup': 240, 'keepalive': 600}
ACTIONS = frozenset(('baseline','connectRequested','connected','connectionFailed','alreadyConnected',
                     'startRequested','pictureVisible','pictureMissing','holdStarted','holdCompleted','pictureLost',
                     'stopRequested','stopped','stopFailed','completed','interrupted','timedOut','clockChanged'))
TERMINAL = frozenset(('completed','interrupted','timedOut','clockChanged'))


def _snapshot(path):
    before = regular(path)
    if not 0 < before.st_size < 1_000_000:
        raise ValueError('manifest_size')
    with path.open('rb') as source:
        if fingerprint(fd_stat(source.fileno())) != fingerprint(before):
            raise ValueError('manifest_changed')
        raw = source.read(1_000_000)
        if fingerprint(fd_stat(source.fileno())) != fingerprint(before):
            raise ValueError('manifest_changed')
    if len(raw) != before.st_size or fingerprint(regular(path)) != fingerprint(before):
        raise ValueError('manifest_changed')
    try:
        value = json.loads(raw, object_pairs_hook=unique_object, parse_constant=invalid_constant)
    except RecursionError as exc:
        raise ValueError('manifest_nesting') from exc
    return value, (fingerprint(before), hashlib.sha256(raw).hexdigest())


def _validate(session):
    if not isinstance(session, dict) or type(session.get('schemaVersion')) is not int or session['schemaVersion'] != 1:
        raise ValueError('unsupported_schema')
    kind = session.get('kind')
    marks, receipts = session.get('marks'), session.get('rawFiles')
    if (not isinstance(kind,str) or kind not in LIMITS or type(session.get('clockValid')) is not bool
            or type(session.get('ended')) is not bool or not isinstance(marks,list) or not 1 <= len(marks) < 100
            or not isinstance(receipts,list) or len(receipts) > 100):
        raise ValueError('session_metadata_invalid')
    previous = -1
    previous_action = None
    start_wall = marks[0].get('unixSeconds') if isinstance(marks[0], dict) else None
    for i, mark in enumerate(marks):
        if not isinstance(mark,dict): raise ValueError('mark_invalid')
        action, elapsed, wall = mark.get('action'), mark.get('elapsedMs'), mark.get('unixSeconds')
        if (not isinstance(action,str) or action not in ACTIONS or type(elapsed) is not int
                or not 0 <= elapsed <= LIMITS[kind]*1000 or elapsed < previous
                or type(wall) not in (int,float) or not -62135596800 <= wall <= 253402300799
                or not math.isfinite(wall) or (i == 0 and (action != 'baseline' or elapsed != 0))
                or (i != 0 and action == 'baseline') or (i < len(marks)-1 and action in TERMINAL)):
            raise ValueError('mark_invalid')
        if i:
            seconds = elapsed / 1000
            if action == 'timedOut':
                allowed = elapsed == LIMITS[kind]*1000 and wall == start_wall + LIMITS[kind]
            elif action == 'clockChanged':
                allowed = elapsed == previous
            elif action == 'interrupted':
                allowed = seconds < LIMITS[kind]
            else:
                if previous_action == 'baseline':
                    choices = {'authentication': {'connectRequested', 'alreadyConnected'}, 'startup': {'startRequested'}, 'keepalive': {'holdStarted'}}[kind] if seconds >= 10 else ({'alreadyConnected'} if kind == 'authentication' else set())
                elif previous_action == 'holdStarted':
                    choices = {'pictureLost', 'holdCompleted'} if elapsed - previous >= 300000 else {'pictureLost'}
                else:
                    choices = {'connectRequested': {'connected','connectionFailed'}, 'startRequested': {'pictureVisible','pictureMissing'}, 'pictureVisible': {'stopRequested','completed'}, 'holdCompleted': {'stopRequested','completed'}, 'pictureLost': {'stopRequested','completed'}, 'stopRequested': {'stopped','stopFailed'}, 'connected': {'completed'}, 'connectionFailed': {'completed'}, 'alreadyConnected': {'completed'}, 'pictureMissing': {'completed'}, 'stopped': {'completed'}, 'stopFailed': {'completed'}}.get(previous_action, set())
                allowed = seconds < LIMITS[kind] and action in choices
            if not allowed or (action != 'clockChanged' and abs((wall - start_wall) - seconds) > 3.002):
                raise ValueError('invalid_action_sequence')
        previous, previous_action = elapsed, action
    if 'startedUnix' in session and (type(session['startedUnix']) not in (int,float) or session['startedUnix'] != start_wall):
        raise ValueError('baseline_timestamp_mismatch')
    if session['ended'] != (marks[-1]['action'] in TERMINAL) or session['clockValid'] != (marks[-1]['action'] != 'clockChanged'):
        raise ValueError('terminal_state_invalid')
    seen = set()
    for entry in receipts:
        if not isinstance(entry,dict): raise ValueError('receipt_invalid')
        name, size, digest = entry.get('filename'),entry.get('bytes'),entry.get('sha256')
        if (not isinstance(name,str) or not ORIGINAL.fullmatch(name) or name.casefold() in seen
                or type(size) is not int or not 0 < size <= MAX_FILE or not isinstance(digest,str) or not SHA.fullmatch(digest)):
            raise ValueError('receipt_invalid')
        seen.add(name.casefold())


def inspect(folder):
    folder = Path(folder).resolve(strict=True)
    manifest = folder / 'capture-local.json'
    session, snapshot = _snapshot(manifest)
    _validate(session)
    results, verified = [], {}
    for receipt in session['rawFiles']:
        name = receipt['filename']
        path = folder / name
        before = regular(path)
        if before.st_size != receipt['bytes']:
            raise ValueError('original_size_mismatch')
        digest = hashlib.sha256()
        count = 0
        with path.open('rb') as stream:
            if fingerprint(fd_stat(stream.fileno())) != fingerprint(before):
                raise ValueError('original_changed')
            for chunk in iter(lambda: stream.read(1024*1024), b''):
                count += len(chunk)
                if count > receipt['bytes']: raise ValueError('original_size_mismatch')
                digest.update(chunk)
            if fingerprint(fd_stat(stream.fileno())) != fingerprint(before):
                raise ValueError('original_changed')
        if (count != receipt['bytes'] or digest.hexdigest() != receipt['sha256']
                or fingerprint(regular(path)) != fingerprint(before)):
            raise ValueError('original_integrity_mismatch')
        verified[name] = fingerprint(before)
        results.append({'file': name, 'bytes': count, 'sha256': digest.hexdigest()})
    for name, original_snapshot in verified.items():
        if fingerprint(regular(folder / name)) != original_snapshot:
            raise ValueError('original_changed_after_read')
    if _snapshot(manifest)[1] != snapshot:
        raise ValueError('manifest_changed_after_read')
    return session, results


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('folder', type=Path, help='Exported UUID folder containing capture-local.json')
    args = p.parse_args()
    try:
        session, files = inspect(args.folder)
        # Validate/render dates before emitting a success message.
        lines = [(datetime.datetime.fromtimestamp(mark['unixSeconds'], datetime.timezone.utc).isoformat(), mark) for mark in session['marks']]
    except (OSError, ValueError, UnicodeError, OverflowError):
        print('Verification failed: invalid, missing, changed, or unreadable local files/metadata.')
        return 1
    print('Kind:', session['kind'], '| time correlation:', 'VALID' if session['clockValid'] else 'INVALID')
    print('Registered originals verified:', len(files), '(zero means timeline only)')
    for when, mark in lines:
        print(f"{mark['elapsedMs']/1000:8.3f}s  {when}  {mark['action']}")
    print('Manual times are not decoded protocol acknowledgements. Other files are not verified. Keep this folder local.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
