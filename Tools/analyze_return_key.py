#!/usr/bin/env python3
"""Analyze ReturnKeyLab exports and optional, explicitly supplied PacketLogger logs.

This is an offline evidence tool. App callbacks are observations, not proof of a
particular physical key. A confirmed Classic HID channel is not a verified HID
report layout. All fixed-layout bit interpretations below remain candidates.
"""
from __future__ import annotations

import argparse
import bisect
import collections
import hashlib
import json
import math
import re
import struct
import tarfile
from pathlib import Path

from align_pklg_timeline import ClassicHIDObserver, _generation_boundary

LIMIT = 128 * 1024 * 1024
TOTAL_LOG_LIMIT = 256 * 1024 * 1024
JSON_LIMIT = 16 * 1024 * 1024
RECORD_LIMIT = 300_000
TOTAL_RECORD_LIMIT = 600_000
MAX_FILES = 16
CLOCK_TOLERANCE = 2.0
# A known MMAX descriptor, not a universal Ninebot descriptor. Its mere presence
# in IORegistry does not associate it with any individual PacketLogger source.
DESCRIPTOR = bytes.fromhex('050c0901a1018501150025017501950109cd81060a8301810609b5810609b6810609ea810609e981060a250281060a24028106c005010902a10185030901a1000509190129081500250195087501810205010930093109381581257f750895038106050c0a3802750895011581257f8106c0c0')
USAGES = {0x01: 0xcd, 0x02: 0x183, 0x04: 0xb5, 0x08: 0xb6,
          0x10: 0xea, 0x20: 0xe9, 0x40: 0x225, 0x80: 0x224}
EXPECTED = {'up': 0x20, 'down': 0x10, 'left': 0x08, 'right': 0x04,
            'enter': 0x01, 'escape': 0x80, 'back': 0x80,
            '上': 0x20, '下': 0x10, '左': 0x08, '右': 0x04,
            '确认': 0x01, '返回': 0x80}
INPUT_SOURCES = {'observedInput', 'context', 'manual', 'softwareSelfTest', 'synthetic'}
WARNINGS = [
    'Physical Back is never confirmed from App callbacks, manual confirmations, or fixed-layout bit candidates alone.',
    'Foreground-window coverage applies only to the experiment window. External timelines do not monitor another App.',
    'Zero observations do not prove that the vehicle did not transmit a signal.',
]


def number(value, label='number'):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise ValueError('invalid ' + label)
    return float(value)


def integer(value, label='integer', minimum=0, maximum=1_000_000_000):
    if type(value) is not int or not minimum <= value <= maximum:
        raise ValueError('invalid ' + label)
    return value


def string(value, label='string', limit=256):
    if not isinstance(value, str) or not value or len(value) > limit:
        raise ValueError('invalid ' + label)
    return value


def array(value, label='array', limit=4096):
    if not isinstance(value, list) or len(value) > limit:
        raise ValueError('invalid ' + label)
    return value


def object_value(value, label='object'):
    if not isinstance(value, dict):
        raise ValueError('invalid ' + label)
    return value


def _pairs(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError('duplicate JSON property')
        obj[key] = value
    return obj


def read_json(path, lines=False):
    if path.stat().st_size > JSON_LIMIT:
        raise ValueError('JSON size limit exceeded')
    blob = path.read_bytes()
    if len(blob) > JSON_LIMIT:
        raise ValueError('JSON size limit exceeded')
    def parse(text):
        return json.loads(text, object_pairs_hook=_pairs,
                          parse_constant=lambda _: (_ for _ in ()).throw(ValueError('non-finite JSON number')))
    if lines:
        texts = blob.decode('utf-8').splitlines()
        if len(texts) > 50_000:
            raise ValueError('JSONL record limit exceeded')
        return [parse(text) for text in texts if text.strip()]
    return parse(blob)


def decode(payload):
    """Decode only this known byte layout; callers MUST retain candidate status."""
    if len(payload) == 3 and payload[:2] == b'\xa1\x01':
        mask = payload[2]
        return {'reportID': 1, 'mask': mask, 'candidateUsages': [u for b, u in USAGES.items() if mask & b]}
    if len(payload) == 7 and payload[:2] == b'\xa1\x03':
        return {'reportID': 3, 'buttons': payload[2], 'axes': list(struct.unpack('4b', payload[3:]))}
    return None


def _three_windows(rows):
    if len(rows) != 3 or sorted(w['attempt'] for w in rows) != [1, 2, 3]:
        raise ValueError('confirmed group requires exactly three distinct attempts')
    rows.sort(key=lambda w: w['attempt'])
    if any(a['endEpoch'] > b['startEpoch'] for a, b in zip(rows, rows[1:])):
        raise ValueError('overlapping or reordered attempts')
    return rows


def window_list(report=None, gatt=None, lab=None, allow_empty=False):
    """Return only structurally complete, confirmed test windows.

    Confirmation means the operator says the procedure was completed. It does
    not mean an input event or a physical Back key was observed.
    """
    windows = []
    def row(kind, group, key, attempt, lo, hi, **extra):
        if key not in EXPECTED:
            raise ValueError('unknown test key')
        attempt = integer(attempt, 'attempt', 1, 3)
        lo, hi = number(lo, 'window start'), number(hi, 'window end')
        if not 0 < hi - lo <= 30:
            raise ValueError('invalid window duration')
        return dict(session=kind, group=string(str(group), 'group'), key=key,
                    attempt=attempt, startEpoch=lo, endEpoch=hi, **extra)
    if report is not None:
        object_value(report, 'wizard report')
        if report.get('clockValid') is False or report.get('operationEvidence', {}).get('simulated') is True:
            raise ValueError('wizard report has invalid clock or simulated input')
        timeline = array(report.get('timeline'), 'wizard timeline', 4096)
        if not timeline:
            raise ValueError('missing wizard clock')
        origins = [number(t.get('epochSeconds')) - number(t.get('elapsedSeconds')) for t in timeline]
        if max(origins) - min(origins) > CLOCK_TOLERANCE:
            raise ValueError('wizard clock changed; cannot align windows')
        origin = origins[0]
        groups = array(report.get('operationEvidence', {}).get('guidedKeys', {}).get('groups', []), 'wizard groups', 128)
        seen = set()
        for g in groups:
            if g.get('phase') != 'confirmed':
                continue
            gid = str(g.get('id'))
            if gid in seen:
                raise ValueError('duplicate wizard group')
            seen.add(gid)
            rows = [row('wizard', gid, g.get('expected'), a.get('number'), origin + number(a.get('startSeconds')),
                        origin + number(a.get('endSeconds')), mediaTestAtStart=g.get('mediaTestAtStart'))
                    for a in array(g.get('attempts'), 'wizard attempts', 3)]
            windows.extend(_three_windows(rows))
    if gatt is not None:
        array(gatt, 'GATT records', 50_000)
        if not gatt or gatt[0].get('type') != 'session_start':
            raise ValueError('invalid GATT session')
        start = number(gatt[0].get('epochSeconds'))
        groups, opens, closes = {}, {}, {}
        for record in gatt[1:]:
            kind = record.get('type')
            if kind == 'session_start':
                raise ValueError('multiple GATT sessions in one input')
            if kind == 'group_confirmed':
                gid = string(record.get('groupId'), 'GATT group')
                if gid in groups:
                    raise ValueError('duplicate GATT confirmation')
                groups[gid] = record
            elif kind in ('window_open', 'window_close'):
                wid = record.get('windowId')
                if type(wid) not in (str, int):
                    raise ValueError('invalid GATT window identifier')
                target = opens if kind == 'window_open' else closes
                if wid in target:
                    raise ValueError('duplicate GATT window')
                target[wid] = record
        for gid, group in groups.items():
            rows = []
            for wid, a in opens.items():
                if a.get('groupId') != gid:
                    continue
                b = closes.get(wid)
                if not b or any(a.get(k) != b.get(k) for k in ('keyTag', 'groupId', 'attempt')):
                    raise ValueError('mismatched GATT window')
                if a.get('keyTag') != group.get('keyTag'):
                    raise ValueError('GATT confirmation key mismatch')
                rows.append(row('gatt', gid, a.get('keyTag'), a.get('attempt'), start + number(a.get('elapsedSeconds')),
                                start + number(b.get('elapsedSeconds')), exportIntegrity='not_independently_verified'))
            windows.extend(_three_windows(rows))
    if lab is not None:
        object_value(lab, 'lab report')
        version = lab.get('schema')
        if version not in ('ReturnKeyLab-v1', 'ReturnKeyLab-v2'):
            raise ValueError('unknown lab schema')
        lab_anchor = None
        if version == 'ReturnKeyLab-v2':
            anchor = object_value(lab.get('clockAnchor'), 'clock anchor')
            lab_anchor = (number(anchor.get('epochSeconds')), number(anchor.get('uptime')))
        seen = set()
        all_rows = []
        for g in array(lab.get('groups', []), 'lab groups', 48):
            gid = string(g.get('id'), 'lab group')
            if gid in seen:
                raise ValueError('duplicate lab group')
            seen.add(gid)
            if g.get('status') != 'confirmed':
                continue
            if version == 'ReturnKeyLab-v2' and g.get('valid') is not True:
                continue
            meta = {k: g.get(k) for k in ('mode', 'surface', 'priorityCommands', 'scope', 'pressPattern', 'projection', 'mediaRequested')}
            if version == 'ReturnKeyLab-v1':
                meta['mode'] = g.get('instrumentMode')
                meta['scope'] = 'legacyUnknown'
            if version == 'ReturnKeyLab-v2':
                if meta['scope'] not in ('foregroundWindow', 'externalTimeline') or meta['surface'] not in ('uikit', 'webkit'):
                    raise ValueError('unknown lab scope or surface')
                if meta['pressPattern'] not in ('short', 'hold', 'double') or type(meta['priorityCommands']) is not bool:
                    raise ValueError('invalid lab test metadata')
            rows = []
            for w in array(g.get('windows'), 'lab windows', 3):
                state = 'legacyUnknown' if version == 'ReturnKeyLab-v1' else w.get('captureState', 'legacyUnknown')
                if version == 'ReturnKeyLab-v2':
                    expected_state = 'externalPlanned' if meta['scope'] == 'externalTimeline' else 'foregroundObserved'
                    if w.get('valid') is not True or state != expected_state:
                        raise ValueError('confirmed lab group contains invalid capture window')
                    elapsed = number(w.get('endUptime')) - number(w.get('startUptime'))
                    epoch_duration = number(w.get('endEpoch')) - number(w.get('startEpoch'))
                    if elapsed <= 0 or abs(elapsed - epoch_duration) > CLOCK_TOLERANCE:
                        raise ValueError('lab window clock mismatch')
                    if any(abs((w[edge + 'Epoch'] - lab_anchor[0]) - (w[edge + 'Uptime'] - lab_anchor[1])) > CLOCK_TOLERANCE
                           for edge in ('start', 'end')):
                        raise ValueError('lab window anchor mismatch')
                rows.append(row('lab', gid, g.get('key'), w.get('attempt'), w.get('startEpoch'), w.get('endEpoch'),
                                captureState=state, **meta))
            all_rows.extend(_three_windows(rows))
        ordered = sorted(all_rows, key=lambda w: w['startEpoch'])
        if any(a['endEpoch'] > b['startEpoch'] for a, b in zip(ordered, ordered[1:])):
            raise ValueError('overlapping lab groups')
        windows.extend(all_rows)
    if len(windows) > 1000:
        raise ValueError('too many test windows')
    if not windows and not allow_empty:
        raise ValueError('no complete confirmed test windows')
    return windows


def _details(event):
    details = object_value(event.get('details', {}), 'event details')
    if len(details) > 48 or any(not isinstance(k, str) or len(k) > 64 or not isinstance(v, str) or len(v) > 256
                               for k, v in details.items()):
        raise ValueError('invalid or oversized event details')
    return details


def _semantic(event):
    """Conservative categories, deliberately excluding navigation side effects."""
    phase = event['phase'].lower()
    if phase not in ('began', 'down', 'command', 'keydown', 'mousedown', 'pointerdown', 'auxclick'):
        return None
    channel = event['channel'].lower()
    if channel not in ('window', 'windowdispatch', 'responder', 'keycommand', 'gckeyboard', 'gamecontroller', 'webkit') and not channel.startswith(('web.', 'webkit.')):
        return None
    detail = event['details']
    if detail.get('timeBasis') == 'callbackArrival':
        return None
    if detail.get('isTrusted') == 'false':
        return None
    if event['channel'].lower().startswith(('webkit', 'web.')) and detail.get('isTrusted') != 'true':
        return None
    code = event['code'].lower()
    values = {code, detail.get('key', '').lower(), detail.get('code', '').lower()}
    if event['channel'].lower().startswith(('webkit', 'web.')) and phase in ('mousedown', 'pointerdown', 'auxclick') and detail.get('button') == '3' and detail.get('pointerType') not in ('touch', 'pen'):
        return 'auxiliary-back-button-candidate'
    if values & {'browserback', 'goback', 'browser.back'}:
        return 'browser-back-key-candidate'
    if values & {'escape', 'esc', 'keyboard.escape', '0x29', '41'}:
        return 'escape-key-candidate'
    if values & {'menu', 'application', 'contextmenu', 'cancel', 'keyboard.menu', 'keyboard.application',
                 'keyboard.cancel', 'press.menu', 'controller.menu'}:
        return 'menu-or-cancel-candidate'
    if values & {'command+[', 'cmd+[', 'commandbracketleft', 'command+left', 'cmd+left', 'alt+left', 'keycommand.escape'}:
        return 'navigation-shortcut-candidate'
    if 'arrowleft' in values and (detail.get('meta') in ('true', '1') or detail.get('alt') in ('true', '1')):
        return 'navigation-shortcut-candidate'
    return None


def _expected_control(event, key):
    """A positive-control API callback, still not physical-key identity proof."""
    aliases = {'上': 'up', '下': 'down', '左': 'left', '右': 'right', '确认': 'enter', '返回': 'escape', 'back': 'escape'}
    key = aliases.get(key, key)
    if key == 'escape':
        return _semantic(event) is not None
    code = event['code'].lower()
    if event['phase'].lower() in ('down', 'began', 'keydown', 'command'):
        names = {'up': {'arrowup', 'keyboard.up', 'controller.up'},
                 'down': {'arrowdown', 'keyboard.down', 'controller.down'},
                 'left': {'arrowleft', 'keyboard.left', 'controller.left'},
                 'right': {'arrowright', 'keyboard.right', 'controller.right'},
                 'enter': {'enter', 'select', 'playpause', 'keyboard.enter', 'keyboard.keypadenter'}}
        if code in names.get(key, set()):
            return True
    if event['channel'] == 'media' and event['phase'] == 'callback':
        if code in {'left': {'previous', 'skipbackward', 'seekbackward'},
                    'right': {'next', 'skipforward', 'seekforward'},
                    'enter': {'play', 'pause', 'toggle'}}.get(key, set()):
            return True
        if code == 'volume' and key in ('up', 'down'):
            try:
                before, after = (float(event['details'][k]) for k in ('before', 'after'))
                return math.isfinite(before) and math.isfinite(after) and (after > before if key == 'up' else after < before)
            except (KeyError, ValueError, OverflowError):
                return False
    return False


def _active_at(intervals, epoch):
    # Intervals are half-open; a simultaneous pause takes precedence over active.
    active = [c['active'] for c in intervals if c['startEpoch'] <= epoch < c['endEpoch']]
    return bool(active) and all(active)


def _covered(intervals, lo, hi):
    points = sorted({lo, hi} | {max(lo, min(hi, c[k])) for c in intervals for k in ('startEpoch', 'endEpoch')})
    return all(_active_at(intervals, (a + b) / 2) for a, b in zip(points, points[1:]) if a < b)


def _legacy_event_fields(event):
    """B66 Candidate v1 Codable names; codes remain uninterpreted legacy values.

    Accept the former v1 spelling too, without granting v2 provenance. In
    particular, integer 41 must not be upgraded into a verified Escape event.
    """
    uptime = number(event.get('uptimeSeconds', event.get('uptime')), 'legacy event uptime')
    raw_code = event.get('code')
    if raw_code is None:
        code = 'legacyUnspecified'
    elif type(raw_code) is int:
        code = 'legacyCode:' + str(integer(raw_code, 'legacy event code', -(2**63), 2**63 - 1))
    else:
        code = string(raw_code, 'legacy event code')
    group = event.get('groupId', event.get('groupID', event.get('group')))
    if group is not None:
        string(group, 'legacy event group')
    return uptime, code, group


def _live_kind(e):
    """Keep indirect state and browser navigation separate from direct input."""
    source, channel, phase, code = (e[k] for k in ('source','channel','phase','code'))
    details = e['details']
    if source == 'observedInput':
        if details.get('isTrusted') == 'false' or details.get('timeBasis') == 'callbackArrival':
            return None
        if (channel == 'media' and code == 'volume') or phase in ('move','scroll','stationary','changed','cancelled','pointermove','pointercancel'):
            return 'indirect'
        return 'input'
    if source == 'context':
        if channel == 'gcMouse' and phase in ('move','scroll'):
            return 'indirect'
        if channel == 'webkit' and code in ('popstate','hashchange') and details.get('isTrusted') == 'true':
            return 'navigation'
        if code == 'accessibilityPerformEscape':
            return 'navigation'
    return None


def _free_ranges(events, coverage, lab_status, clock_discontinuities, dropped):
    """Manual markers delimit observation ranges, not confirmed physical presses."""
    if not coverage or clock_discontinuities:
        return []
    start = min(c['startEpoch'] for c in coverage)
    end = max(c['endEpoch'] for c in coverage)
    markers = sorted((e for e in events if e['source'] == 'manual' and e['phase'] == 'marker'
                      and e['details'].get('scope') == 'freeCapture' and start <= e['epochSeconds'] <= end),
                     key=lambda e: (e['epochSeconds'], e['id']))
    if len(markers) > 256:
        raise ValueError('free-capture marker limit')
    rows = []
    for i, m in enumerate(markers):
        lo = m['epochSeconds']
        hi = markers[i+1]['epochSeconds'] if i+1 < len(markers) else end
        if hi <= lo or m['code'] not in ('baseline','knownKey','physicalBack'):
            continue
        hits = [e for e in events if lo <= e['epochSeconds'] < hi and _active_at(coverage,e['epochSeconds'])]
        observed, seen = [], set()
        for e in sorted(hits,key=lambda x:(x['uptime'],x['id'])):
            kind = _live_kind(e)
            if not kind:
                continue
            dispatch = e.get('dispatchID')
            if dispatch and dispatch in seen:
                continue
            if dispatch:
                seen.add(dispatch)
            observed.append((e,kind))
        reactions = [e['code'] for e in events if e['source'] == 'manual' and e['phase'] == 'dashboardReaction' and lo <= e['epochSeconds'] < hi and e['details'].get('markerID') == str(m['id']) and e['details'].get('dashboardMode') == m['details'].get('dashboardMode', 'unknown') and e['details'].get('meaning') == 'operatorReportedDashboardState']
        rows.append(dict(session='freeMarker', group='marker-' + str(m['id']), attempt=None,
                         dashboardMode=m['details'].get('dashboardMode', 'unknown'), operatorReportedDashboardReactions=reactions,
                         key='escape' if m['code'] == 'physicalBack' else None, marker=m['code'],
                         startEpoch=lo,endEpoch=hi,scope='operatorMarkerOnly',
                         foregroundCoverageComplete=_covered(coverage,lo,hi),
                         reportClosed=lab_status == 'closed', evidenceLossReported=bool(dropped),
                         markerIsPhysicalInputProof=False, physicalBackConfirmed=False,
                         signalCounts=dict(collections.Counter(kind for _,kind in observed)),
                         channelCounts=dict(collections.Counter(e['channel'] for e,_ in observed)),
                         observationsByCode=dict(collections.Counter(e['code'] for e,_ in observed))))
    return rows


def analyze_lab(lab, windows=None):
    """Analyze local event provenance without converting a UI event into HID proof."""
    object_value(lab, 'lab report')
    if lab.get('schema') not in ('ReturnKeyLab-v1', 'ReturnKeyLab-v2'):
        raise ValueError('unknown lab schema')
    legacy = lab['schema'] == 'ReturnKeyLab-v1'
    if not legacy and lab.get('status') not in ('recording', 'closed', 'recoveredInterrupted'):
        raise ValueError('unknown lab session status')
    windows = window_list(lab=lab, allow_empty=True) if windows is None else [w for w in windows if w['session'] == 'lab']
    # v1 never recorded coverage or source provenance. Extra v2-looking fields
    # in a v1 file cannot manufacture those missing observations.
    coverage = [] if legacy else array(lab.get('coverage', []), 'coverage intervals', 256)
    for c in coverage:
        if type(c.get('active')) is not bool or number(c.get('endEpoch')) < number(c.get('startEpoch')):
            raise ValueError('invalid coverage interval')
    anchor = None if legacy else object_value(lab.get('clockAnchor'), 'clock anchor')
    if anchor:
        anchor_epoch, anchor_uptime = number(anchor.get('epochSeconds')), number(anchor.get('uptime'))
        for c in coverage:
            start_time, end_time = number(c.get('startUptime')), number(c.get('endUptime'))
            if end_time < start_time or any(abs((c[edge + 'Epoch'] - anchor_epoch) - (value - anchor_uptime)) > CLOCK_TOLERANCE
                                           for edge, value in (('start', start_time), ('end', end_time))):
                raise ValueError('coverage clock mismatch')
    events = array(lab.get('events', []), 'lab events', 4096)
    normalized, seen = [], set()
    for e in events:
        object_value(e, 'lab event')
        ident = e.get('id')
        if not legacy:
            integer(ident, 'event id', minimum=1)
            if ident in seen or (normalized and ident <= normalized[-1]['id']):
                raise ValueError('duplicate or out-of-order lab event id')
            seen.add(ident)
        epoch = number(e.get('epochSeconds', e.get('epoch')), 'event epoch')
        if legacy:
            uptime, code, group = _legacy_event_fields(e)
        else:
            uptime = number(e.get('uptime'), 'event uptime')
            code = string(e.get('code'), 'event code')
            group = e.get('groupID', e.get('group'))
        if anchor and abs((epoch - anchor_epoch) - (uptime - anchor_uptime)) > CLOCK_TOLERANCE:
            raise ValueError('lab event clock changed; cannot align input')
        channel, phase = (string(e.get(k), 'event ' + k) for k in ('channel', 'phase'))
        source = 'legacyUnknown' if legacy else e.get('source', 'legacyUnknown')
        if not legacy and source not in INPUT_SOURCES:
            raise ValueError('unknown event provenance')
        details = {'timeBasis': 'legacyUnverified'} if legacy else _details(e)
        native = None if legacy else e.get('nativeTimestamp')
        if native is not None:
            number(native, 'native event timestamp')
        dispatch = None if legacy else e.get('dispatchID')
        if dispatch is not None:
            string(dispatch, 'dispatch identifier', 128)
        normalized.append(dict(id=ident, epochSeconds=epoch, uptime=uptime, channel=channel,
                               phase=phase, code=code, source=source, details=details,
                               groupID=group, attempt=e.get('attempt'), dispatchID=dispatch,
                               nativeTimestamp=native))
    dropped = integer(lab.get('omittedEvents', lab.get('droppedEvents', 0)) if legacy else lab.get('droppedEvents', 0), 'dropped events')
    total = integer(lab.get('totalEvents', len(events) + dropped if legacy else len(events)), 'total events')
    if legacy and 'omittedEvents' in lab and (total != len(events) + dropped or
            ('droppedEvents' in lab and integer(lab['droppedEvents'], 'legacy dropped events') != dropped)):
        raise ValueError('legacy event accounting mismatch')
    dropped_coverage = integer(lab.get('droppedCoverage', 0), 'dropped coverage intervals')
    dropped_markers = integer(lab.get('droppedMarkers', 0), 'dropped projection markers')
    clock_discontinuities = integer(lab.get('clockDiscontinuities', 0), 'clock discontinuities')
    if total < len(events) or (not legacy and (total != len(events) + dropped or (normalized and normalized[-1]['id'] > total))):
        raise ValueError('event accounting mismatch')
    rows = []
    for w in windows:
        hits = [e for e in normalized if w['startEpoch'] <= e['epochSeconds'] < w['endEpoch']]
        external = w.get('scope') == 'externalTimeline'
        complete_coverage = not legacy and not external and _covered(coverage, w['startEpoch'], w['endEpoch'])
        observed = [e for e in hits if e['source'] == 'observedInput' and not external and not legacy
                    and _active_at(coverage, e['epochSeconds'])
                    and e['groupID'] == w['group'] and type(e['attempt']) is int and e['attempt'] == w['attempt']
                    and e['details'].get('isTrusted') != 'false'
                    and e['details'].get('timeBasis') != 'callbackArrival']
        candidates = [(e, _semantic(e)) for e in observed if _semantic(e)] if complete_coverage and clock_discontinuities == 0 else []
        clusters = []
        for e, semantic in sorted(candidates, key=lambda item: (item[0]['uptime'], item[0]['id'] or 0)):
            # Same dispatch ID is strongest. Very close cross-channel observations
            # may be duplicates; this is an association heuristic, not a press count.
            match = next((c for c in reversed(clusters) if c['semantic'] == semantic and
                          ((e['dispatchID'] and e['dispatchID'] in c['dispatchIDs']) or
                           (0 <= e['uptime'] - c['firstUptime'] <= 0.080 and e['channel'] not in c['channels']))), None)
            if match is None:
                match = dict(semantic=semantic, firstUptime=e['uptime'], eventIDs=[], channels=[], dispatchIDs=[])
                clusters.append(match)
            match['eventIDs'].append(e['id'])
            if e['channel'] not in match['channels']:
                match['channels'].append(e['channel'])
            if e['dispatchID'] and e['dispatchID'] not in match['dispatchIDs']:
                match['dispatchIDs'].append(e['dispatchID'])
        rows.append(dict(w, eventCount=len(hits), observedInputCount=len(observed),
                         sourceCounts=dict(collections.Counter(e['source'] for e in hits)),
                         timeBasisCounts=dict(collections.Counter(e['details'].get('timeBasis', 'unspecified') for e in hits)),
                         channelCounts=dict(collections.Counter(e['channel'] for e in observed)),
                         observationsByCode=dict(collections.Counter(e['code'] for e in observed)),
                         expectedControlObservationCount=sum(_expected_control(e, w['key']) for e in observed),
                         candidateObservationCount=len(candidates), candidateAssociationClusters=clusters,
                         foregroundCoverageComplete=complete_coverage,
                         physicalBackConfirmed=False))
    markers = [] if legacy else array(lab.get('projectionMarkers', []), 'projection markers', 512)
    for m in markers:
        number(m.get('epochSeconds')); number(m.get('uptime'))
        if anchor and abs((m['epochSeconds'] - anchor_epoch) - (m['uptime'] - anchor_uptime)) > CLOCK_TOLERANCE:
            raise ValueError('projection marker clock mismatch')
        if m.get('source') not in ('manual', 'system'):
            raise ValueError('invalid projection provenance')
        string(m.get('state'), 'projection state'); _details(m)
    free_ranges = [] if legacy else _free_ranges(normalized, coverage, lab.get('status'), clock_discontinuities, dropped + dropped_coverage + dropped_markers)
    return dict(schema=lab['schema'], retainedEvents=len(events), totalEvents=total, droppedEvents=dropped,
                freeCaptureRanges=free_ranges,
                droppedCoverage=dropped_coverage, droppedMarkers=dropped_markers,
                clockDiscontinuities=clock_discontinuities,
                captureComplete=(not legacy and dropped == dropped_coverage == dropped_markers == clock_discontinuities == 0
                                 and lab.get('status') == 'closed'),
                sourceCounts=dict(collections.Counter(e['source'] for e in normalized)),
                channelCounts=dict(collections.Counter(e['channel'] for e in normalized)),
                windows=rows, projectionMarkers=markers,
                groupStatuses=dict(collections.Counter(g.get('status', 'unknown') for g in lab.get('groups', []))),
                physicalBackConfirmed=False,
                interpretation='Association clusters are not a count of physical button presses; projection markers retain manual/system provenance.',
                warnings=WARNINGS + (['Legacy export has no verified event provenance or coverage.'] if legacy else []))


def archive_files(path):
    logs, descriptor, expanded, entries, log_bytes = [], False, 0, 0, 0
    with tarfile.open(path, 'r|*') as tar:
        for member in tar:
            entries += 1
            expanded += max(0, member.size)
            if entries > 50_000 or expanded > 4 * 1024 ** 3:
                raise ValueError('sysdiagnose archive traversal limit')
            if not member.isfile():
                continue
            name = Path(member.name).name
            if name.endswith('.pklg') and '/logs/Bluetooth/' in member.name:
                log_bytes += member.size
                if member.size > LIMIT or log_bytes > TOTAL_LOG_LIMIT or len(logs) >= MAX_FILES:
                    raise ValueError('PacketLogger size/count limit')
                stream = tar.extractfile(member)
                blob = stream.read(LIMIT + 1)
                if len(blob) != member.size:
                    raise ValueError('truncated PacketLogger member')
                logs.append((name, blob))
            elif member.name.endswith('/ioreg/IOService.txt') and member.size <= JSON_LIMIT:
                text = tar.extractfile(member).read(JSON_LIMIT + 1).decode('utf-8', 'replace')
                descriptor |= bool(re.search(r'"ReportDescriptor"\s*=\s*<' + DESCRIPTOR.hex() + r'>', text, re.I))
    return logs, descriptor


def scan(logs, windows, offset, selected_source=None):
    """Separate channel handshake evidence, source generations and layout guesses."""
    offset = number(offset, 'clock offset')
    if abs(offset) > 86400:
        raise ValueError('clock offset exceeds one day')
    if len(logs) > MAX_FILES or sum(len(b) for _, b in logs) > TOTAL_LOG_LIMIT:
        raise ValueError('PacketLogger aggregate limit')
    if not windows:
        raise ValueError('PacketLogger alignment needs confirmed test windows')
    lo = min(number(w['startEpoch']) for w in windows) - 10
    hi = max(number(w['endEpoch']) for w in windows) + 10
    records, duplicates, files, sources, aggregate = [], 0, [], {}, 0
    seen, seen_hci, retained_hci_repeats = set(), set(), 0
    for file_index, (_, blob) in enumerate(logs, 1):
        if len(blob) > LIMIT:
            raise ValueError('PacketLogger size limit')
        obs = ClassicHIDObserver()
        cursor, count, first, last, reset = 0, 0, None, None, 0
        first_acl, last_acl = None, None
        generations, local = collections.Counter(), collections.Counter()
        invalidations = collections.Counter()
        endian = '>'
        if len(blob) >= 13:
            def plausible(order):
                n, _, micro, _ = struct.unpack_from(order + 'IIIB', blob)
                return 9 <= n <= len(blob) - 4 and micro < 1_000_000
            if not plausible('>') and plausible('<'):
                endian = '<'
        while cursor < len(blob):
            if cursor + 13 > len(blob):
                raise ValueError('truncated PacketLogger header')
            n, seconds, micros, typ = struct.unpack_from(endian + 'IIIB', blob, cursor)
            if n < 9 or cursor + 4 + n > len(blob) or micros >= 1_000_000:
                raise ValueError('invalid PacketLogger record')
            data = blob[cursor + 13:cursor + 4 + n]
            cursor += 4 + n
            count += 1
            aggregate += 1
            if count > RECORD_LIMIT or aggregate > TOTAL_RECORD_LIMIT:
                raise ValueError('PacketLogger record limit')
            epoch = seconds + micros / 1e6 + offset
            first = epoch if first is None else min(first, epoch)
            last = epoch if last is None else max(last, epoch)
            if typ in (2, 3):
                first_acl = epoch if first_acl is None else min(first_acl, epoch)
                last_acl = epoch if last_acl is None else max(last_acl, epoch)
            boundary = _generation_boundary(typ, data)
            # A sent reset can be the last recorded controller event. Likewise,
            # an invalid HCI event may have concealed a connection boundary.
            # Neither permits an earlier channel setup to confirm later data.
            if typ == 0 and data == b'\x03\x0c\x00':
                boundary = 'all'
                invalidations['resetCommand'] += 1
            elif typ == 1 and (len(data) < 2 or data[1] != len(data) - 2):
                boundary = 'all'
                invalidations['malformedHCIEvent'] += 1
            if boundary == 'all':
                reset += 1
                generations.clear()
                obs = ClassicHIDObserver()
            elif boundary is not None:
                generations[boundary] += 1
            kind = obs.observe(typ, data, epoch)
            sdu = obs.last_sdu
            if not lo <= epoch <= hi:
                continue
            decoded, source = None, None
            if sdu and kind in ('confirmed', 'candidate'):
                handle = sdu[0]
                source = f'file{file_index}.handle{handle:04x}.epoch{reset}.gen{generations[handle]}'
                decoded = decode(sdu[3])
                summary = sources.setdefault(source, dict(fileIndex=file_index, handle=f'{handle:04x}',
                    resetGeneration=reset, connectionGeneration=generations[handle], confirmedChannelReports=0,
                    unconfirmedChannelReports=0, knownLayoutCandidateReports=0, identityVerified=False,
                    descriptorAssociation='unverified'))
                summary['confirmedChannelReports' if kind == 'confirmed' else 'unconfirmedChannelReports'] += 1
                summary['knownLayoutCandidateReports'] += int(decoded is not None)
            sig = hashlib.sha256(struct.pack('>IIB', seconds, micros, typ) + data).digest()
            if typ in (0, 1, 2, 3):
                retained_hci_repeats += int(sig in seen_hci)
                seen_hci.add(sig)
            local[sig] += 1
            key = (sig, local[sig])
            incoming = dict(epoch=epoch, kind=kind, decoded=decoded, source=source)
            if key in seen:
                duplicates += 1
            seen.add(key)
            # Equal timestamps and bytes do not establish a shared recording
            # session or one physical transmission. Preserve every observation
            # with the independent file/generation classification it received.
            records.append(incoming)
        files.append(dict(fileIndex=file_index, records=count, firstEpoch=first, lastEpoch=last,
                          aclFirstEpoch=first_acl, aclLastEpoch=last_acl,
                          channelStateInvalidations=dict(invalidations),
                          endian='big' if endian == '>' else 'little'))
    if selected_source is not None and selected_source not in sources:
        raise ValueError('selected source was not observed in the test span')
    rows = []
    for observation in records:
        if selected_source is not None and observation['source'] != selected_source:
            # Frame coverage does not become proof of target-link coverage.
            rows.append(dict(epoch=observation['epoch'], kind=None, decoded=None, source=None))
            continue
        rows.append(observation)
    def summarize(hits, key=None):
        counts = collections.Counter(o['decoded']['mask'] for o in hits if o['decoded'] and o['decoded']['reportID'] == 1)
        known = [o for o in hits if o['decoded']]
        result = dict(frames=len(hits), confirmedHID=sum(o['kind'] == 'confirmed' for o in hits),
            unconfirmedHID=sum(o['kind'] == 'candidate' for o in hits),
            knownLayoutCandidateReports=len(known),
            layoutCandidateReport1Masks={f'{m:02x}': n for m, n in sorted(counts.items())},
            layoutCandidateBackBitHits=sum(n for m, n in counts.items() if m & 0x80),
            layoutCandidateMouseReports=sum(o['decoded']['reportID'] == 3 for o in known),
            physicalBackConfirmed=False)
        if key is not None:
            result['layoutCandidateExpectedBitHits'] = sum(n for m, n in counts.items() if m & EXPECTED[key])
        return result
    ordered = sorted(rows, key=lambda o: o['epoch'])
    epochs = [o['epoch'] for o in ordered]
    # File ACL extent is not continuous radio coverage. Outside every extent
    # a zero packet count is particularly inconclusive.
    extents = sorted((f['aclFirstEpoch'],f['aclLastEpoch']) for f in files if f['aclFirstEpoch'] is not None)
    merged = []
    for a,b in extents:
        if merged and a <= merged[-1][1]:
            merged[-1] = (merged[-1][0],max(b,merged[-1][1]))
        else:
            merged.append((a,b))
    def extent(w):
        a,b = w['startEpoch'],w['endEpoch']
        overlap = sum(max(0,min(b,y)-max(a,x)) for x,y in merged)
        return dict(aclExtentOverlapSeconds=round(overlap,6),
                    aclExtentStatus='outsideObservedACLExtent' if overlap == 0 else 'insideObservedACLExtent' if overlap >= b-a-1e-6 else 'partialObservedACLExtent',
                    continuousCaptureProven=False)
    result_windows = [dict(w, **summarize(ordered[bisect.bisect_left(epochs,w['startEpoch']):
                                                 bisect.bisect_left(epochs,w['endEpoch'])],w.get('key')),
                           **extent(w)) for w in windows]
    return dict(clockOffsetSecondsAdded=offset, files=files, overlapDuplicates=duplicates,
                identicalCrossFileObservations=duplicates, identicalHCIRecordsRetained=retained_hci_repeats,
                recordCountingPolicy='retain_all_observations; equal timestamps and bytes do not prove one transmission or a shared session',
                automaticDeviceOrSessionAssociation=False,
                selectedSource=selected_source, sources=sources, totalsInTestSpan=summarize(rows), windows=result_windows,
                descriptorAssociation='unverified', physicalBackConfirmed=False,
                warnings=[
                    'Verify timestamp offset with several positive controls; this tool does not infer a time zone.',
                    'confirmedHID means a matched Classic HID channel setup only, not device identity or report layout.',
                    'Fixed-layout candidate counts may include unrelated devices unless an independently identified source is selected.',
                    'Files and handle generations are independent. Equal-time equal-byte records are retained; overlapDuplicates is only a diagnostic count.',
                    'Frames from other protocols are not proof of continuous target-device coverage.',
                ] + WARNINGS)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report', type=Path, help='Optional main wizard JSON report')
    parser.add_argument('--gatt', type=Path, help='Optional existing GATT JSONL; never modified')
    parser.add_argument('--lab', type=Path, help='ReturnKeyLab-v2 or legacy v1 JSON; can be analyzed without other files')
    source = parser.add_mutually_exclusive_group()
    source.add_argument('--sysdiagnose', type=Path)
    source.add_argument('--pklg', type=Path, action='append')
    parser.add_argument('--clock-offset', type=float, help='Seconds ADDED to PacketLogger time; required only with logs')
    parser.add_argument('--source', help='Optional exact source alias from a preceding analysis; does not verify identity')
    args = parser.parse_args(argv)
    try:
        if not any((args.report, args.gatt, args.lab)):
            raise ValueError('provide at least one --lab, --report, or --gatt')
        has_logs = bool(args.sysdiagnose or args.pklg)
        if has_logs and args.clock_offset is None:
            raise ValueError('--clock-offset is required with PacketLogger logs')
        if not has_logs and (args.clock_offset is not None or args.source):
            raise ValueError('--clock-offset/--source require PacketLogger logs')
        report = read_json(args.report) if args.report else None
        gatt = read_json(args.gatt, lines=True) if args.gatt else None
        lab = read_json(args.lab) if args.lab else None
        windows = window_list(report, gatt, lab, allow_empty=not has_logs or lab is not None)
        result = dict(schema='ReturnKeyAnalysis-v2', windows=windows, physicalBackConfirmed=False, warnings=WARNINGS)
        if lab is not None:
            result['lab'] = analyze_lab(lab, windows)
        packet_windows = windows + result.get('lab', {}).get('freeCaptureRanges', [])
        if has_logs and not packet_windows:
            raise ValueError('no confirmed windows or usable free-capture markers for alignment')
        if has_logs:
            descriptor = None
            if args.sysdiagnose:
                logs, descriptor = archive_files(args.sysdiagnose)
            else:
                if len(args.pklg) > MAX_FILES or any(p.stat().st_size > LIMIT for p in args.pklg):
                    raise ValueError('PacketLogger file limit')
                if sum(p.stat().st_size for p in args.pklg) > TOTAL_LOG_LIMIT:
                    raise ValueError('PacketLogger aggregate limit')
                logs = [(p.name, p.read_bytes()) for p in args.pklg]
            if not logs:
                raise ValueError('no PacketLogger files found')
            result['packetLogger'] = scan(logs, packet_windows, args.clock_offset, args.source)
            result['packetLogger']['exactDescriptorFoundInIORegistry'] = descriptor
        print(json.dumps(result, ensure_ascii=False, indent=2, allow_nan=False))
        return 0
    except (ValueError, KeyError, TypeError, AttributeError, OverflowError, OSError, UnicodeError, RecursionError, tarfile.TarError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
