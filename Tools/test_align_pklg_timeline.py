import json
import struct
import tempfile
import unittest
from pathlib import Path

from align_pklg_timeline import (
    align_report_with_pklg,
    format_markdown,
    parse_pklg_metadata,
)


def _make_pklg_record(ts_sec: int, ts_usec: int, pkt_type: int, payload: bytes, endian: str = ">") -> bytes:
    rec_len = 9 + len(payload)
    return struct.pack(endian + "IIIB", rec_len, ts_sec, ts_usec, pkt_type) + payload


def _make_att_acl_payload(opcode: int, handle: int = 0x0040) -> bytes:
    # ACL: handle(2B, PB=0b00) + acl_len(2B) | L2CAP: l2cap_len(2B) + cid(0x0004) | ATT: opcode(1B) + 2B dummy
    att = bytes([opcode, 0x01, 0x00])
    l2cap = struct.pack("<HH", len(att), 0x0004) + att
    return struct.pack("<HH", handle & 0x0FFF, len(l2cap)) + l2cap


class AlignPKLGTimelineTests(unittest.TestCase):
    def test_big_endian_alignment_and_att_delta(self):
        report = {
            "tool": "NineBotTrace-OneButtonWizard-0.9.17-B45",
            "clockValid": True,
            "outcome": "visible",
            "vehicleProfile": {
                "series": "MMAX",
                "dashboardSize": "5inch",
                "modelNote": "MMAX2 110P",
                "firmwareNote": "5.2",
                "supportsProjection": True,
            },
            "before": {
                "interfaces": {
                    "wifiEn0Present": True,
                    "wifiEn0Prefix": "192.168.1.x",
                    "hotspotBridgePresent": False,
                    "activeIPv4Interfaces": ["en0"],
                }
            },
            "after": {
                "interfaces": {
                    "wifiEn0Present": True,
                    "wifiEn0Prefix": "192.168.1.x",
                    "hotspotBridgePresent": True,
                    "hotspotBridgePrefix": "172.20.10.x",
                    "activeIPv4Interfaces": ["bridge100", "en0"],
                }
            },
            "timeline": [
                {"stage": "baselineStart", "epochSeconds": 1000.0, "elapsedSeconds": 0.0},
                {"stage": "baselineDone", "epochSeconds": 1008.0, "elapsedSeconds": 8.0},
                {"stage": "userVisible", "epochSeconds": 1040.0, "elapsedSeconds": 40.0},
                {"stage": "observationDone", "epochSeconds": 1048.0, "elapsedSeconds": 48.0},
            ],
        }
        with tempfile.TemporaryDirectory() as td:
            pklg = Path(td) / "sample.pklg"
            blob = b"".join([
                _make_pklg_record(1004, 0, 0x01, b"\x3e\x02\x00"),  # baseline HCI_EVT
                _make_pklg_record(1020, 0, 0x02, _make_att_acl_payload(0x12)),  # operation ATT_WRITE_REQ
                _make_pklg_record(1021, 500000, 0x03, _make_att_acl_payload(0x1B)),  # operation ATT_NOTIFICATION
                _make_pklg_record(1045, 0, 0x01, b"\x0e\x01\x00"),  # after HCI_EVT
            ])
            pklg.write_bytes(blob)

            meta = parse_pklg_metadata(pklg)
            self.assertEqual(meta["endian"], "big")
            self.assertEqual(meta["record_count"], 4)
            self.assertFalse(meta["truncated"])

            aligned = align_report_with_pklg(report, meta, pad_seconds=0.0)
            by_key = {w["key"]: w for w in aligned["windows"]}
            self.assertEqual(by_key["baseline"]["total_records"], 1)
            self.assertEqual(by_key["operation"]["total_records"], 2)
            self.assertEqual(by_key["operation"]["att_opcodes"]["ATT_WRITE_REQ"], 1)
            self.assertEqual(by_key["operation"]["att_opcodes"]["ATT_NOTIFICATION"], 1)
            self.assertEqual(aligned["operation_vs_baseline_delta"]["att_delta"], 2)

            md = format_markdown(aligned)
            self.assertIn("MMAX2 110P", md)
            self.assertIn("172.20.10.x", md)
            self.assertIn("ATT_WRITE_REQ:1", md)

    def test_hid_channel_confirmation_background_and_offset(self):
        from align_pklg_timeline import ClassicHIDObserver, hid_timeline
        def acl(cid, body, flags=0x2040):
            return struct.pack('<HHHH', flags,len(body)+4,len(body),cid)+bytes(body)
        obs=ClassicHIDObserver()
        report={'clockValid':True,'timeline':[{'stage':s,'epochSeconds':t} for t,s in [(100,'baselineStart'),(108,'baselineDone'),(110,'leftForeground'),(120,'returnedForeground'),(130,'observationDone')]]}
        sample=acl(0x40,[0xa1,1,0])
        self.assertEqual(obs.observe(3,sample),'candidate')
        obs.observe(2,acl(1,[2,1,4,0,0x13,0,0x40,0]))
        obs.observe(3,acl(1,[3,1,8,0,0x41,0,0x40,0,0,0,0,0]))
        self.assertEqual(obs.observe(3,sample),'confirmed')
        self.assertIsNone(obs.observe(3,acl(0x40,[0xa1,1,0],0x1040)))
        records=[(111+28800,'confirmed'),(120+28800,'confirmed'),(130+28800,'confirmed')]
        aligned=hid_timeline(report,records,28800)
        self.assertEqual(aligned['confirmed'],2)
        self.assertEqual(aligned['by_lifecycle'],{'foreground':1,'background':1,'unknown':0})
        obs.observe(1,bytes([5,4,0,0x40,0,0x13]))
        self.assertEqual(obs.observe(3,sample),'candidate')
        report['clockValid']=False
        self.assertFalse(hid_timeline(report,records,28800)['alignment_valid'])

    def test_little_endian_and_truncation_handled(self):
        with tempfile.TemporaryDirectory() as td:
            pklg = Path(td) / "le.pklg"
            blob = _make_pklg_record(2000, 100, 0x00, b"\x01\x02", endian="<") + b"\x00\x01"
            pklg.write_bytes(blob)
            meta = parse_pklg_metadata(pklg)
            self.assertEqual(meta["endian"], "little")
            self.assertEqual(meta["record_count"], 1)
            self.assertTrue(meta["truncated"])

    def test_rejects_too_small_file(self):
        with tempfile.TemporaryDirectory() as td:
            pklg = Path(td) / "tiny.pklg"
            pklg.write_bytes(b"short")
            with self.assertRaises(ValueError):
                parse_pklg_metadata(pklg)

    def test_interrupted_baseline_and_overlap_warning(self):
        report = {
            "clockValid": True,
            "outcome": "visible",
            "timeline": [
                {"stage": "baselineStart", "epochSeconds": 900.0, "elapsedSeconds": 0.0},
                {"stage": "interrupted", "epochSeconds": 902.0, "elapsedSeconds": 2.0},
                {"stage": "baselineStart", "epochSeconds": 1000.0, "elapsedSeconds": 100.0},
                {"stage": "baselineDone", "epochSeconds": 1008.0, "elapsedSeconds": 108.0},
                {"stage": "userVisible", "epochSeconds": 1040.0, "elapsedSeconds": 140.0},
                {"stage": "observationDone", "epochSeconds": 1048.0, "elapsedSeconds": 148.0},
            ],
        }
        with tempfile.TemporaryDirectory() as td:
            pklg = Path(td) / "far.pklg"
            # Put record far away from timeline to trigger overlap_warning
            pklg.write_bytes(_make_pklg_record(5000, 0, 0x01, b"\x0e\x01"))
            meta = parse_pklg_metadata(pklg)
            aligned = align_report_with_pklg(report, meta, pad_seconds=0.0)
            by_key = {w["key"]: w for w in aligned["windows"]}
            self.assertEqual(by_key["baseline"]["start_unix"], 1000.0)
            self.assertIsNotNone(aligned["overlap_warning"])

    def test_rejects_fragmented_acl_and_invalid_usec(self):
        with tempfile.TemporaryDirectory() as td:
            pklg = Path(td) / "frag.pklg"
            # Fragmented ACL (PB=0b01 -> 0x1040) should not be counted as ATT
            att = bytes([0x12, 0x01, 0x00])
            l2cap = struct.pack("<HH", len(att), 0x0004) + att
            frag_acl = struct.pack("<HH", 0x1040, len(l2cap)) + l2cap
            bad_usec = _make_pklg_record(1020, 1_500_000, 0x01, b"\x01")
            pklg.write_bytes(_make_pklg_record(1020, 0, 0x02, frag_acl) + bad_usec)
            meta = parse_pklg_metadata(pklg)
            self.assertEqual(meta["record_count"], 1)
            self.assertTrue(meta["truncated"])
            self.assertIsNone(meta["records"][0][2])


if __name__ == "__main__":
    unittest.main()
