"""Source contracts: supplements actual Swift controller tests, not iOS compilation."""
from pathlib import Path
import unittest
R=Path(__file__).resolve().parents[1]
def read(n):return (R/n).read_text()
class PublicCandidate(unittest.TestCase):
 def test_public_upload_defaults_off(self):
  s=read('Core/TraceCore.swift');self.assertIn('#if TRACE_PRIVATE_REPORT_UPLOAD\n        return true\n        #else\n        return false',s)
  self.assertIn('guard UploadPolicy.maintainerUploadEnabled else { throw Failure.identity }',read('App/GitHubUploader.swift'))
  self.assertNotIn('TRACE_PRIVATE_REPORT_UPLOAD',read('NineBotTrace.xcodeproj/project.pbxproj'))
  self.assertIn('capture.publicSummary',read('App/CaptureGuide.swift'))
 def test_owner_intent_before_set(self):
  s=read('App/SpeedVehicleConnection.swift');self.assertIn('switch pairingRecovery.nextStep(',s);self.assertIn('pairingRecovery.didPersistCandidate()',s)
  self.assertIn('handshake == .pair && pairingRecovery.ownerRequestedSetup && pairingRecovery.candidatePrepared',s)
  self.assertIn('pairingRecovery.cancel(); stopRequested = true',s)
  self.assertIn('Self.automaticEntryStatus == .available else',s)
 def test_profile_catalog_active(self):
  self.assertIn('SpeedVehicleProfileCatalog.activeProfile(',read('App/SpeedVehicleConnection.swift'))
 def test_license_present(self):
  self.assertTrue(read('LICENSE').startswith('GNU AFFERO GENERAL PUBLIC LICENSE'))
  self.assertIn('AGPL-3.0',read('Documentation/OPEN_SOURCE_RELEASE.md'))
 def test_historical_builds_retained(self):
  for f in ['Core/WizardEvidence.swift','Tools/desktop_diagnostics_companion.py']:
   self.assertIn('"0.9.73-B101","0.9.74-B102"',read(f))
if __name__=='__main__':unittest.main()
