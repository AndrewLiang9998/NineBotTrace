"""Behavioral regressions for the offline ReturnKeyLab evidence boundary."""
import contextlib
import copy
import io
import json
import struct
import tempfile
import unittest
from pathlib import Path

from analyze_return_key import (DESCRIPTOR, analyze_lab, archive_files, decode,
                                main, read_json, scan, window_list, _legacy_event_fields)


def sample_lab():
    return {
        'schema': 'ReturnKeyLab-v2', 'id': 'session', 'build': 'test',
        'createdEpoch': 1000, 'clockAnchor': {'epochSeconds': 1000, 'uptime': 50},
        'status': 'closed', 'events': [], 'totalEvents': 0, 'droppedEvents': 0,
        'coverage': [{'startEpoch': 1000, 'endEpoch': 1020, 'startUptime': 50,
                      'endUptime': 70, 'active': True, 'reason': 'foreground'}],
        'projectionMarkers': [],
        'groups': [{'id': 'g1', 'key': 'escape', 'status': 'confirmed', 'valid': True,
                    'mode': 'music', 'surface': 'webkit', 'priorityCommands': False,
                    'scope': 'foregroundWindow', 'pressPattern': 'short',
                    'projection': 'notStarted', 'mediaRequested': False,
                    'windows': [{'attempt': n, 'startEpoch': 998 + n * 3, 'endEpoch': 1000 + n * 3,
                                 'startUptime': 48 + n * 3, 'endUptime': 50 + n * 3,
                                 'captureState': 'foregroundObserved', 'valid': True} for n in (1, 2, 3)]}],
    }


def sample_legacy_b66_lab():
    # Exact B66 Candidate Codable names: uptimeSeconds, optional Int code,
    # groupId and omittedEvents. The original export has no v2 clock/coverage.
    return {
        'schema': 'ReturnKeyLab-v1', 'tool': 'NineBotTrace-ReturnKeyLab-0.9.38-B66',
        'groups': [{'id': 'g', 'key': '返回', 'instrumentMode': '未投屏',
                    'priorityCommands': False, 'status': 'confirmed',
                    'windows': [{'attempt': n, 'startEpoch': 1700000000 + (n - 1) * 5,
                                 'endEpoch': 1700000002.5 + (n - 1) * 5} for n in range(1, 4)]}],
        'events': [{'id': 1, 'epochSeconds': 1700000001, 'uptimeSeconds': 12345,
                    'channel': 'uiKey', 'phase': 'began', 'code': 41, 'groupId': 'g'},
                   {'id': 2, 'epochSeconds': 1700000001.5, 'uptimeSeconds': 12345.5,
                    'channel': 'uiFocus', 'phase': 'gained', 'groupId': 'g'}],
        'omittedEvents': 3,
    }


class ReturnLabB66LegacyCompatibilityTests(unittest.TestCase):
    def test_actual_codable_integer_missing_and_null_codes_and_group_alias(self):
        lab = sample_legacy_b66_lab()
        self.assertEqual(_legacy_event_fields(lab['events'][0]), (12345.0, 'legacyCode:41', 'g'))
        self.assertEqual(_legacy_event_fields(lab['events'][1]), (12345.5, 'legacyUnspecified', 'g'))
        lab['events'][1]['code'] = None
        result = analyze_lab(lab)
        self.assertEqual((result['retainedEvents'], result['totalEvents'], result['droppedEvents']), (2, 5, 3))
        self.assertEqual(result['sourceCounts'], {'legacyUnknown': 2})
        self.assertEqual(result['channelCounts'], {'uiKey': 1, 'uiFocus': 1})
        self.assertEqual(result['windows'][0]['eventCount'], 2)
        self.assertEqual(result['windows'][0]['timeBasisCounts'], {'legacyUnverified': 2})
        self.assertFalse(result['captureComplete'])
        self.assertFalse(result['physicalBackConfirmed'])
        for row in result['windows']:
            self.assertEqual(row['scope'], 'legacyUnknown')
            self.assertEqual(row['captureState'], 'legacyUnknown')
            self.assertEqual(row['observedInputCount'], 0)
            self.assertEqual(row['candidateObservationCount'], 0)
            self.assertFalse(row['foregroundCoverageComplete'])

    def test_v1_cannot_gain_provenance_from_injected_v2_fields(self):
        lab = sample_legacy_b66_lab()
        lab['coverage'] = [{'startEpoch': 1700000000, 'endEpoch': 1700000020, 'active': True}]
        lab['events'][0].update(source='observedInput', details={'isTrusted': 'true', 'timeBasis': 'nativeTimestamp'})
        for window in lab['groups'][0]['windows']:
            window.update(captureState='foregroundObserved', valid=True)
        result = analyze_lab(lab)
        self.assertEqual(result['sourceCounts'], {'legacyUnknown': 2})
        self.assertTrue(all(not row['foregroundCoverageComplete'] and row['candidateObservationCount'] == 0
                            for row in result['windows']))
        self.assertFalse(result['physicalBackConfirmed'])

    def test_legacy_bad_known_types_and_conflicting_omission_accounting_fail(self):
        for code in (True, 41.5, {}, []):
            lab = sample_legacy_b66_lab(); lab['events'][0]['code'] = code
            with self.subTest(code=code), self.assertRaises(ValueError):
                analyze_lab(lab)
        for field, value in [('omittedEvents', True), ('omittedEvents', -1),
                             ('totalEvents', 2), ('droppedEvents', 0)]:
            lab = sample_legacy_b66_lab(); lab[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                analyze_lab(lab)

    def test_v2_still_requires_its_own_uptime_and_string_code(self):
        for mutation in ('integerCode', 'nullCode', 'legacyUptimeOnly'):
            lab = sample_lab(); event = add_event(lab)
            if mutation == 'integerCode':
                event['code'] = 41
            elif mutation == 'nullCode':
                event['code'] = None
            else:
                event['uptimeSeconds'] = event.pop('uptime')
            with self.subTest(mutation=mutation), self.assertRaises(ValueError):
                analyze_lab(lab)

    def test_real_v1_shape_works_through_cli_without_other_files(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'return-v1.json'
            raw = json.dumps(sample_legacy_b66_lab(), ensure_ascii=False)
            path.write_text(raw, encoding='utf-8')
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(main(['--lab', str(path)]), 0)
            result = json.loads(output.getvalue())
            self.assertEqual(result['lab']['totalEvents'], 5)
            self.assertEqual(result['lab']['sourceCounts'], {'legacyUnknown': 2})
            self.assertFalse(result['physicalBackConfirmed'])
            self.assertEqual(path.read_text(encoding='utf-8'), raw)


def add_event(lab, code='Escape', epoch=1002, channel='window', phase='began',
              source='observedInput', details=None, dispatch=None):
    event = {'id': len(lab['events']) + 1, 'epochSeconds': epoch, 'uptime': epoch - 950,
             'channel': channel, 'phase': phase, 'code': code, 'source': source,
             'groupID': 'g1', 'attempt': 1, 'details': details or {}}
    if dispatch is not None:
        event['dispatchID'] = dispatch
    lab['events'].append(event)
    lab['totalEvents'] += 1
    return event


def acl(cid, body, handle=0x40):
    return struct.pack('<HHHH', handle | 0x2000, len(body) + 4, len(body), cid) + body


def record(kind, body=b'', seconds=100, endian='>'):
    return struct.pack(endian + 'IIIB', len(body) + 9, seconds, 0, kind) + body


def setup(seconds=99, handle=0x40, endian='>'):
    return (record(2, acl(1, bytes.fromhex('0201040013004000'), handle), seconds, endian) +
            record(3, acl(1, bytes.fromhex('030108004100400000000000'), handle), seconds, endian))


def wire_windows():
    return [{'session': 'lab', 'group': 'g1', 'key': 'escape', 'attempt': 1,
             'startEpoch': 100, 'endEpoch': 110}]


class ReturnLabWindowsTests(unittest.TestCase):
    def test_metadata_preserved(self):
        rows = window_list(lab=sample_lab())
        self.assertEqual(len(rows), 3)
        for row in rows:
            self.assertEqual((row['mode'], row['surface'], row['scope'], row['pressPattern']),
                             ('music', 'webkit', 'foregroundWindow', 'short'))
            self.assertFalse(row['priorityCommands'])
            self.assertEqual(row['projection'], 'notStarted')

    def test_partial_duplicate_and_overlap_confirmations_fail(self):
        mutations = [
            lambda g: g['windows'].pop(),
            lambda g: g['windows'][1].update(attempt=1),
            lambda g: g['windows'][1].update(startEpoch=1002, startUptime=52),
            lambda g: g['windows'][1].update(valid=False),
            lambda g: g['windows'][1].update(captureState='interrupted'),
            lambda g: g['windows'][1].update(startUptime=5),
        ]
        for mutate in mutations:
            with self.subTest(mutation=mutate):
                lab = sample_lab(); mutate(lab['groups'][0])
                with self.assertRaises(ValueError):
                    window_list(lab=lab)

    def test_unconfirmed_or_invalid_groups_do_not_become_windows(self):
        for field, value in [('status', 'interrupted'), ('status', 'awaitingConfirmation'), ('valid', False)]:
            lab = sample_lab(); lab['groups'][0][field] = value
            self.assertEqual(window_list(lab=lab, allow_empty=True), [])

    def test_external_plan_retains_scope_without_foreground_claim(self):
        lab = sample_lab(); group = lab['groups'][0]
        group.update(scope='externalTimeline', projection='userSaysVisible', pressPattern='hold')
        for w in group['windows']:
            w['captureState'] = 'externalPlanned'
        add_event(lab)
        result = analyze_lab(lab)
        self.assertEqual(result['windows'][0]['observedInputCount'], 0)
        self.assertFalse(result['windows'][0]['foregroundCoverageComplete'])
        self.assertEqual(result['windows'][0]['projection'], 'userSaysVisible')

    def test_three_legacy_windows_still_align_without_provenance_claim(self):
        lab = sample_lab(); lab['schema'] = 'ReturnKeyLab-v1'
        lab['groups'][0]['instrumentMode'] = 'menu'
        add_event(lab)
        result = analyze_lab(lab)
        self.assertEqual(result['windows'][0]['mode'], 'menu')
        self.assertEqual(result['windows'][0]['scope'], 'legacyUnknown')
        self.assertFalse(result['physicalBackConfirmed'])

    def test_wizard_clock_shift_rejected(self):
        report = {'timeline': [{'epochSeconds': 1000, 'elapsedSeconds': 0},
                              {'epochSeconds': 1100, 'elapsedSeconds': 50}],
                  'operationEvidence': {'guidedKeys': {'groups': []}}}
        with self.assertRaises(ValueError):
            window_list(report, allow_empty=True)

    def test_gatt_requires_matched_complete_attempts(self):
        records = [{'type': 'session_start', 'epochSeconds': 1000}]
        for n in (1, 2, 3):
            records += [{'type': 'window_open', 'windowId': n, 'groupId': 'g', 'keyTag': '返回',
                         'attempt': n, 'elapsedSeconds': n * 4},
                        {'type': 'window_close', 'windowId': n, 'groupId': 'g', 'keyTag': '返回',
                         'attempt': n, 'elapsedSeconds': n * 4 + 2}]
        records.append({'type': 'group_confirmed', 'groupId': 'g', 'keyTag': '返回'})
        self.assertEqual(len(window_list(gatt=records)), 3)
        invalid = copy.deepcopy(records); invalid.pop(-2)
        with self.assertRaises(ValueError): window_list(gatt=invalid)
        invalid = copy.deepcopy(records); invalid[-1]['keyTag'] = '左'
        with self.assertRaises(ValueError): window_list(gatt=invalid)


class ReturnLabEventsTests(unittest.TestCase):
    def test_manual_context_self_test_and_untrusted_never_candidates(self):
        lab = sample_lab()
        for source in ('manual', 'context', 'softwareSelfTest', 'synthetic'):
            add_event(lab, source=source)
        add_event(lab, channel='webkit', phase='keydown', details={'isTrusted': 'false'})
        add_event(lab, channel='webkit', phase='keydown')
        add_event(lab, channel='webkit', phase='popstate', details={'isTrusted': 'true'})
        add_event(lab, channel='webkit', phase='navigation', details={'isTrusted': 'true'})
        add_event(lab, phase='ended')
        result = analyze_lab(lab)['windows'][0]
        self.assertEqual(result['candidateObservationCount'], 0)
        self.assertFalse(result['physicalBackConfirmed'])

    def test_dispatch_and_responder_callbacks_are_one_association(self):
        lab = sample_lab()
        add_event(lab, channel='window', dispatch='dispatch1')
        add_event(lab, epoch=1002.01, channel='responder', dispatch='dispatch1')
        add_event(lab, epoch=1002.02, channel='webkit', phase='keydown', details={'isTrusted': 'true'})
        result = analyze_lab(lab)['windows'][0]
        self.assertEqual(result['candidateObservationCount'], 3)
        self.assertEqual(len(result['candidateAssociationClusters']), 1)
        self.assertEqual(len(result['candidateAssociationClusters'][0]['eventIDs']), 3)
        self.assertFalse(result['physicalBackConfirmed'])

    def test_double_press_on_same_channel_is_not_time_deduplicated(self):
        lab = sample_lab()
        add_event(lab, dispatch='d1')
        add_event(lab, epoch=1002.06, dispatch='d2')
        self.assertEqual(len(analyze_lab(lab)['windows'][0]['candidateAssociationClusters']), 2)

    def test_half_open_windows_do_not_count_end_boundary(self):
        lab = sample_lab(); add_event(lab, epoch=1003)
        self.assertEqual(analyze_lab(lab)['windows'][0]['eventCount'], 0)

    def test_background_pause_excludes_events_and_marks_coverage_incomplete(self):
        lab = sample_lab()
        lab['coverage'].append({'startEpoch': 1001.5, 'endEpoch': 1002.5,
                                'startUptime': 51.5, 'endUptime': 52.5, 'active': False})
        add_event(lab)
        row = analyze_lab(lab)['windows'][0]
        self.assertEqual(row['observedInputCount'], 0)
        self.assertFalse(row['foregroundCoverageComplete'])

    def test_group_or_attempt_mismatch_not_attributed(self):
        lab = sample_lab(); add_event(lab)['groupID'] = 'unrelated'
        add_event(lab)['attempt'] = 3
        self.assertEqual(analyze_lab(lab)['windows'][0]['observedInputCount'], 0)

    def test_trusted_auxiliary_button_is_candidate_not_physical_key_proof(self):
        lab = sample_lab()
        add_event(lab, code='pointer', channel='webkit.pointer', phase='pointerdown',
                  details={'isTrusted': 'true', 'button': '3'})
        row = analyze_lab(lab)['windows'][0]
        self.assertEqual(row['candidateObservationCount'], 1)
        self.assertEqual(row['candidateAssociationClusters'][0]['semantic'], 'auxiliary-back-button-candidate')
        self.assertFalse(row['physicalBackConfirmed'])

    def test_dom_shortcut_and_context_menu_keep_distinct_semantics(self):
        lab = sample_lab()
        add_event(lab, 'CommandBracketLeft', channel='webkit', phase='keydown', details={'isTrusted': 'true'})
        add_event(lab, 'ContextMenu', channel='webkit', phase='keydown', details={'isTrusted': 'true'})
        add_event(lab, 'ArrowLeft', channel='webkit', phase='keydown', details={'isTrusted': 'true', 'meta': '1'})
        row = analyze_lab(lab)['windows'][0]
        self.assertEqual({c['semantic'] for c in row['candidateAssociationClusters']},
                         {'navigation-shortcut-candidate', 'menu-or-cancel-candidate'})

    def test_event_clock_change_and_duplicate_ids_rejected(self):
        lab = sample_lab(); add_event(lab)['uptime'] = 1
        with self.assertRaises(ValueError): analyze_lab(lab)
        lab = sample_lab(); add_event(lab); add_event(lab)['id'] = 1
        with self.assertRaises(ValueError): analyze_lab(lab)

    def test_dropped_events_are_explicit_and_accounted(self):
        lab = sample_lab(); add_event(lab); lab['totalEvents'] = 6; lab['droppedEvents'] = 5
        result = analyze_lab(lab)
        self.assertEqual((result['retainedEvents'], result['droppedEvents']), (1, 5))
        self.assertFalse(result['captureComplete'])
        lab['totalEvents'] = 5
        with self.assertRaises(ValueError): analyze_lab(lab)

    def test_lost_coverage_markers_and_clock_integrity_not_hidden(self):
        for field in ('droppedCoverage', 'droppedMarkers', 'clockDiscontinuities'):
            lab = sample_lab(); lab[field] = 1
            result = analyze_lab(lab)
            self.assertEqual(result[field], 1)
            self.assertFalse(result['captureComplete'])

    def test_projection_provenance_remains_separate(self):
        lab = sample_lab()
        lab['projectionMarkers'] = [
            {'epochSeconds': 1002, 'uptime': 52, 'state': 'visible', 'source': 'manual', 'details': {}},
            {'epochSeconds': 1002, 'uptime': 52, 'state': 'screenCaptured', 'source': 'system', 'details': {}}]
        result = analyze_lab(lab)
        self.assertEqual(result['projectionMarkers'][0]['source'], 'manual')
        self.assertEqual(result['windows'][0]['candidateObservationCount'], 0)

    def test_media_positive_controls_do_not_become_back_events(self):
        lab = sample_lab(); lab['groups'][0]['key'] = 'up'
        add_event(lab, 'volume', channel='media', phase='callback', details={'before': '0.4', 'after': '0.5'})
        add_event(lab, 'volume', channel='media', phase='callback', details={'before': '0.5', 'after': '0.4'})
        add_event(lab, 'next', channel='media', phase='callback')
        row = analyze_lab(lab)['windows'][0]
        self.assertEqual(row['expectedControlObservationCount'], 1)
        self.assertEqual(row['candidateObservationCount'], 0)
        self.assertEqual(row['observationsByCode'], {'volume': 2, 'next': 1})

    def test_callback_arrival_is_not_native_timing_evidence(self):
        lab = sample_lab()
        add_event(lab, 'Escape', channel='webkit', phase='keydown',
                  details={'isTrusted': 'true', 'timeBasis': 'callbackArrival'})
        add_event(lab, 'Escape', channel='webkit', phase='keydown',
                  details={'isTrusted': 'true', 'timeBasis': 'DOMEventEpochCalibrated'})
        row = analyze_lab(lab)['windows'][0]
        self.assertEqual(row['observedInputCount'], 1)
        self.assertEqual(row['candidateObservationCount'], 1)
        self.assertEqual(row['timeBasisCounts'], {'callbackArrival': 1, 'DOMEventEpochCalibrated': 1})

    def test_partial_coverage_and_clock_fault_keep_observations_not_candidates(self):
        lab=sample_lab(); add_event(lab)
        lab['coverage'][0].update(endEpoch=1002.5,endUptime=52.5)
        row=analyze_lab(lab)['windows'][0]
        self.assertFalse(row['foregroundCoverageComplete'])
        self.assertEqual(row['observedInputCount'],1)
        self.assertEqual(row['candidateObservationCount'],0)
        lab=sample_lab(); add_event(lab); lab['clockDiscontinuities']=1
        self.assertEqual(analyze_lab(lab)['windows'][0]['candidateObservationCount'],0)

    def test_missing_or_wrong_group_attempt_never_becomes_candidate(self):
        for fields in ({'groupID':None},{'attempt':None},{'attempt':True},{'attempt':2}):
            lab=sample_lab(); add_event(lab).update(**fields)
            self.assertEqual(analyze_lab(lab)['windows'][0]['candidateObservationCount'],0)

    def test_event_id_must_be_positive_ordered_and_within_total(self):
        for ids in ((0,), (5,), (2,1)):
            lab=sample_lab()
            for i in ids: add_event(lab)['id']=i
            with self.assertRaises(ValueError): analyze_lab(lab)

    def test_stylus_auxiliary_not_mouse_back(self):
        lab=sample_lab();add_event(lab,code='mouse.button.3',channel='webkit',phase='pointerdown',details={'isTrusted':'true','button':'3','pointerType':'pen'})
        self.assertEqual(analyze_lab(lab)['windows'][0]['candidateObservationCount'],0)


class ReturnLabWireTests(unittest.TestCase):
    def test_known_layout_bits_are_candidates(self):
        for mask, usage in [(1, 0xcd), (2, 0x183), (4, 0xb5), (8, 0xb6), (16, 0xea), (32, 0xe9), (64, 0x225), (128, 0x224)]:
            self.assertEqual(decode(bytes([0xa1, 1, mask]))['candidateUsages'], [usage])
        self.assertEqual(decode(bytes.fromhex('a10100'))['candidateUsages'], [])
        self.assertEqual(decode(bytes.fromhex('a1038001ff027f'))['axes'], [1, -1, 2, 127])
        for raw in ('a10380', 'a1018000', 'a20180'):
            self.assertIsNone(decode(bytes.fromhex(raw)))

    def test_confirmed_channel_does_not_confirm_layout_or_key(self):
        blob = setup() + record(3, acl(0x40, bytes.fromhex('a10180')), 100)
        result = scan([('first', blob)], wire_windows(), 0)
        row = result['windows'][0]
        self.assertEqual((row['confirmedHID'], row['layoutCandidateBackBitHits']), (1, 1))
        self.assertFalse(row['physicalBackConfirmed'])
        self.assertEqual(result['descriptorAssociation'], 'unverified')

    def test_rotation_and_overlap_deduplication_are_independent(self):
        payload = record(3, acl(0x40, bytes.fromhex('a10180')), 100) + record(3, acl(0x40, bytes.fromhex('a10100')), 101)
        first = setup() + payload
        rotated = scan([('rotation', payload)], wire_windows(), 0)
        self.assertEqual((rotated['windows'][0]['confirmedHID'], rotated['windows'][0]['unconfirmedHID']), (0, 2))
        result = scan([('rotation', payload), ('first', first)], wire_windows(), 0)
        self.assertEqual((result['windows'][0]['confirmedHID'], result['overlapDuplicates']), (2, 2))
        selected = scan([('rotation', payload), ('first', first)], wire_windows(), 0,
                        'file1.handle0040.epoch0.gen0')
        self.assertEqual((selected['windows'][0]['confirmedHID'], selected['windows'][0]['unconfirmedHID']), (0, 2))

    def test_reset_and_connection_generation_never_inherit_confirmation(self):
        blob = setup() + record(3, acl(0x40, bytes.fromhex('a10180')), 100)
        blob += record(1, bytes.fromhex('0e0401030c00'), 101)
        blob += record(3, acl(0x40, bytes.fromhex('a10180')), 102)
        result = scan([('one', blob)], wire_windows(), 0)
        self.assertEqual(len(result['sources']), 2)
        self.assertEqual(result['sources']['file1.handle0040.epoch1.gen0']['confirmedChannelReports'], 0)
        self.assertEqual(result['windows'][0]['unconfirmedHID'], 1)

    def test_two_devices_remain_separate_and_source_selection_filters(self):
        blob = setup() + setup(handle=0x42)
        blob += record(3, acl(0x40, bytes.fromhex('a10120')), 100)
        blob += record(3, acl(0x40, bytes.fromhex('a10180'), handle=0x42), 101)
        result = scan([('one', blob)], wire_windows(), 0, 'file1.handle0040.epoch0.gen0')
        self.assertEqual(len(result['sources']), 2)
        self.assertEqual(result['windows'][0]['layoutCandidateBackBitHits'], 0)
        with self.assertRaises(ValueError): scan([('one', blob)], wire_windows(), 0, 'made-up')

    def test_little_endian_and_explicit_offset(self):
        blob = setup(endian='<') + record(3, acl(0x40, bytes.fromhex('a10180')), 100, '<')
        windows = wire_windows(); windows[0].update(startEpoch=110, endEpoch=120)
        result = scan([('one', blob)], windows, 10)
        self.assertEqual(result['files'][0]['endian'], 'little')
        self.assertEqual(result['windows'][0]['layoutCandidateBackBitHits'], 1)

    def test_empty_and_truncated_logs_never_claim_capture(self):
        result = scan([], wire_windows(), 0)
        self.assertEqual(result['windows'][0]['frames'], 0)
        self.assertFalse(result['physicalBackConfirmed'])
        with self.assertRaises(ValueError): scan([('bad', b'123')], wire_windows(), 0)
        with self.assertRaises(ValueError): scan([], wire_windows(), float('nan'))


class ReturnLabCLITests(unittest.TestCase):
    def test_lab_only_needs_no_report_pklg_or_offset(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'lab.json'; path.write_text(json.dumps(sample_lab()))
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(main(['--lab', str(path)]), 0)
            result = json.loads(output.getvalue())
        self.assertEqual(result['schema'], 'ReturnKeyAnalysis-v2')
        self.assertEqual(len(result['lab']['windows']), 3)
        self.assertNotIn('packetLogger', result)

    def test_empty_lab_event_export_is_analyzable(self):
        lab = sample_lab(); lab['groups'] = []
        self.assertEqual(analyze_lab(lab)['windows'], [])

    def test_json_duplicate_properties_and_nonfinite_values_fail_closed(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'lab.json'
            for text in ('{"schema":"one","schema":"two"}', '{"value":NaN}'):
                path.write_text(text)
                with self.assertRaises(ValueError): read_json(path)

    def test_malformed_cli_inputs_exit_without_partial_success_json(self):
        bad = [[], {'schema': 'unknown'}, dict(sample_lab(), status='unknown'),
               dict(sample_lab(), events=['bad']), dict(sample_lab(), groups=[False])]
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'bad.json'
            for value in bad:
                path.write_text(json.dumps(value))
                output, errors = io.StringIO(), io.StringIO()
                with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
                    with self.assertRaises(SystemExit) as raised:
                        main(['--lab', str(path)])
                self.assertEqual(raised.exception.code, 2)
                self.assertEqual(output.getvalue(), '')
                self.assertNotIn('Traceback', errors.getvalue())

    def test_descriptor_presence_does_not_associate_a_device(self):
        import tarfile
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'sample.tar.gz'
            with tarfile.open(path, 'w:gz') as tar:
                text = ('"ReportDescriptor" = <' + DESCRIPTOR.hex() + '>').encode()
                info = tarfile.TarInfo('capture/ioreg/IOService.txt'); info.size = len(text)
                tar.addfile(info, io.BytesIO(text))
            logs, present = archive_files(path)
        self.assertTrue(present)
        self.assertEqual(logs, [])


if __name__ == '__main__':
    unittest.main()
