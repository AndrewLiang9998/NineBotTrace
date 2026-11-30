"""Publication-specific source contract tests; no compiler is invoked."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
class PublicationGuards(unittest.TestCase):
    def test_gatt_connection_rechecks_radio_owner_before_writes(self):
        code=(ROOT/'App/GATTObservationProbe.swift').read_text()
        entry=code.split('func connect(device: GATTDiscoveredDevice)',1)[1].split('guard writer.openSessionFile()',1)[0]
        self.assertIn('guard !BluetoothSurveyController.radioInUse',entry)
        self.assertIn('!stopping',entry)
    def test_legacy_live_entries_recheck_radio_owner(self):
        code=(ROOT/'App/TraceController.swift').read_text()
        for entry in ('func discover()', 'func start()'):
            self.assertIn('!BluetoothSurveyController.radioInUse',code.split(entry,1)[1].split('\n',3)[1])
    def test_unified_and_export_recheck_radio_owner(self):
        code=(ROOT/'App/UnifiedCaptureEngine.swift').read_text().split('private var gattIsBusy: Bool',1)[1].split('}',1)[0]
        self.assertIn('BluetoothSurveyController.radioInUse',code)
        code=(ROOT/'App/CaptureStudioView.swift').read_text().split('func exportSelection()',1)[1].split('let chosen',1)[0]
        self.assertIn('!BluetoothSurveyController.radioInUse',code)
if __name__=='__main__':unittest.main()
