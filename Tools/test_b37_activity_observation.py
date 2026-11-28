"""Synthetic report and project integration checks, never live radio capture."""
from pathlib import Path
import unittest, plistlib
import desktop_diagnostics_companion as comp
import test_b28_operation as old
ROOT = Path(__file__).resolve().parents[1]
class B37Tests(unittest.TestCase):
    def sample(self):
        raw = old.OperationB28Tests().sample()
        raw['activityObservation'] = {'confirmedScanStarts': 1, 'deliveredCallbacks': 1, 'unrelated': 'NOT_EXPORTABLE'}
        return raw
    def test_activity_counts_are_anonymous_subset(self):
        raw = self.sample()
        result, errors = comp.sanitize_operation_evidence({'operationEvidence': raw})
        self.assertEqual(errors, 0)
        self.assertEqual(result['activityObservation'], {'confirmedScanStarts': 1, 'deliveredCallbacks': 1})
        self.assertLessEqual(result['activityObservation']['deliveredCallbacks'], result['backgroundCallbacks'])
    def test_missing_optional_field_remains_compatible(self):
        raw = self.sample(); del raw['activityObservation']
        result, errors = comp.sanitize_operation_evidence({'operationEvidence': raw})
        self.assertEqual(errors, 0); self.assertNotIn('activityObservation', result)
    def test_invalid_subset_and_types(self):
        for changes in ({'confirmedScanStarts': 0}, {'deliveredCallbacks': True}, {'deliveredCallbacks': 1000001}, {'confirmedScanStarts': -1}, {'deliveredCallbacks': 1000000}):
            raw = self.sample(); raw['activityObservation'].update(changes)
            self.assertEqual(comp.sanitize_operation_evidence({'operationEvidence': raw}), (None, 1))
    def test_wiring_uses_permission_session_and_deadline_and_fallback(self):
        coordinator = (ROOT/'App/CaptureLiveActivityCoordinator.swift').read_text()
        engine = (ROOT/'App/UnifiedCaptureEngine.swift').read_text()
        widget = (ROOT/'LiveActivity/CaptureActivityWidget.swift').read_text()
        for item in ('#available(iOS 26.0, *)','current.attributes.sessionID == sessionID','current.activityState == .active','current.attributes.deadline > now','ActivityAuthorizationInfo().areActivitiesEnabled','activityEnablementUpdates','authorizationTask?.cancel()','onAvailabilityChanged?()'):
            self.assertIn(item, coordinator)
        for item in ('WizardAdvertisementMode.resolve','requestedMode == mode','activityEligible()','mode.requiresStandardServiceFilter','mode.allowsDuplicateCallbacks','requestedMode == self.desiredMode()','onAvailabilityChanged = nil'):
            self.assertIn(item, engine)
        self.assertNotIn('CoreBluetooth', widget)
        self.assertEqual(plistlib.loads((ROOT/'App/NineBotTrace.entitlements').read_bytes()), {})
        self.assertNotIn('NSSupportsFrequentLiveActivityUpdates', plistlib.loads((ROOT/'App/Info.plist').read_bytes()))
if __name__ == '__main__': unittest.main()
