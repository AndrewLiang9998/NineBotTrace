"""B67 media data compatibility and shipped finite audio resources."""
import copy
from pathlib import Path
import unittest
import wave

from b50_media import correlate_marks, sanitize_media_capture

ROOT = Path(__file__).resolve().parents[1]


class MediaB67Tests(unittest.TestCase):
    @staticmethod
    def capture(kinds):
        events = [dict(sequence=i + 1, elapsedSeconds=float(i + 1), kind=kind)
                  for i, kind in enumerate(kinds)]
        return dict(total=len(events), omitted=0,
                    counts={kind: kinds.count(kind) for kind in set(kinds)},
                    events=events, last=events[-1])

    def test_secondary_audio_begin_end_remain_distinct_after_export(self):
        capture = self.capture(['secondaryAudioSilenced', 'secondaryAudioResumed'])
        cleaned = sanitize_media_capture(capture)
        self.assertEqual(cleaned, capture)
        nearby = correlate_marks([dict(elapsedSeconds=1.5, expected='escape')], cleaned, None, 0)
        self.assertEqual([row['kind'] for row in nearby['marks'][0]['nearbyLive']],
                         ['secondaryAudioSilenced', 'secondaryAudioResumed'])
        self.assertTrue(nearby['associationOnly'])

    def test_legacy_hint_is_not_rewritten_as_a_direction(self):
        legacy = self.capture(['secondaryAudioSilenced'])
        self.assertEqual(sanitize_media_capture(legacy), legacy)

    def test_resume_hint_cannot_smuggle_key_or_volume_fields(self):
        capture = self.capture(['secondaryAudioResumed'])
        for field, value in [('before', 0.1), ('after', 0.5), ('skipSeconds', 2), ('seekPhase', 'begin')]:
            bad = copy.deepcopy(capture)
            bad['events'][0][field] = value
            bad['last'][field] = value
            with self.assertRaises(ValueError):
                sanitize_media_capture(bad)

    def test_packaged_tones_cover_full_explicit_sixty_second_lease(self):
        for index in (0, 1):
            with wave.open(str(ROOT / 'App' / 'Resources' / f'DiagnosticTone{index}.wav')) as tone:
                self.assertGreater(tone.getframerate(), 0)
                self.assertGreaterEqual(tone.getnframes() / tone.getframerate(), 60)
                self.assertLessEqual(tone.getnframes() / tone.getframerate(), 61)


if __name__ == '__main__':
    unittest.main()
