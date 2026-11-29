"""B69 behavior checks across evidence and desktop export. Fixtures are synthetic."""
import copy
import unittest
from pathlib import Path
from analyze_return_key import analyze_lab
from test_return_key_lab import sample_lab, add_event
from desktop_diagnostics_companion import sanitize_operation_evidence, sanitize_public_input_event
import test_b28_operation
from test_b53_guided import guide
import test_b67_media

class FinalB69Tests(unittest.TestCase):
    def test_unrelated_pointer_and_unknown_channels_never_back(self):
        lab=sample_lab()
        for button in ('0','1','2','4','5'):
            add_event(lab,code='mouse.button.'+button,channel='webkit',phase='mousedown',details={'button':button,'isTrusted':'true','pointerType':'mouse'})
        add_event(lab,code='mouse.button.3',channel='webkit',phase='pointermove',details={'button':'3','isTrusted':'true','pointerType':'mouse'})
        add_event(lab,code='mouse.button.3',channel='webkit',phase='pointerdown',details={'button':'3','isTrusted':'true','pointerType':'touch'})
        add_event(lab,code='Escape',channel='unknown')
        add_event(lab,code='Escape',channel='window',details={'timeBasis':'callbackArrival'})
        self.assertEqual(analyze_lab(lab)['windows'][0]['candidateObservationCount'],0)
        add_event(lab,code='mouse.button.3',channel='webkit',phase='pointerdown',details={'button':'3','isTrusted':'true','pointerType':'mouse'})
        self.assertEqual(analyze_lab(lab)['windows'][0]['candidateObservationCount'],1)
    def test_navigation_shortcut_keeps_provenance(self):
        lab=sample_lab();add_event(lab,code='ArrowLeft',channel='webkit',phase='keydown',details={'key':'ArrowLeft','alt':'true','isTrusted':'true'})
        self.assertEqual(analyze_lab(lab)['windows'][0]['candidateObservationCount'],1)
        self.assertFalse(analyze_lab(lab)['physicalBackConfirmed'])
    def test_seven_extended_media_commands_survive_full_report_validation(self):
        for kind in ('like','dislike','bookmark','changeRepeatMode','changeShuffleMode','changePlaybackRate','changePlaybackPosition'):
            op=test_b28_operation.OperationB28Tests().sample();op['guidedKeys']=guide();op['guidedKeys']['groups'][0]['attempts'][0]['media']=1
            op['mediaCapture']=test_b67_media.MediaB67Tests.capture([kind])
            result,errors=sanitize_operation_evidence({'operationEvidence':op})
            self.assertEqual(errors,0,kind);self.assertEqual(result['mediaCapture']['counts'][kind],1)
    def test_audio_cue_never_validates_remote_count(self):
        op=test_b28_operation.OperationB28Tests().sample();op['guidedKeys']=guide();op['guidedKeys']['groups'][0]['attempts'][0]['media']=1
        op['mediaCapture']=test_b67_media.MediaB67Tests.capture(['secondaryAudioSilenced'])
        self.assertEqual(sanitize_operation_evidence({'operationEvidence':op}),(None,1))
    def test_mouse_motion_roundtrip_is_not_button(self):
        event={'sequence':1,'sourceID':1,'elapsedSeconds':1,'processedElapsedSeconds':1.1,'phase':'move','channel':'gcMouse','element':'mouse.move','value':124.5}
        self.assertEqual(sanitize_public_input_event(event),event)
        for k,v in [('phase','down'),('channel','gcKeyboard'),('value',-1),('value',None),('element','mouse.left')]:
            with self.assertRaises(ValueError):sanitize_public_input_event({**event,k:v})
