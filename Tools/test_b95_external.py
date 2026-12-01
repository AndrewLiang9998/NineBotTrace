import hashlib
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
from unittest import TestCase

from analyze_b94_bms import analyze
from correlate_b95_speed_hci import FIELDS, correlate, clock_fit
from trace_ant_bms import SERVICE, PROFILE, StatusAssembler, decode_status, status_request, matches

VECTOR = bytes.fromhex((Path(__file__).parent/"fixtures/ant_bms_status.hex").read_text())


class External(TestCase):
    def test_published_ant_vector_and_every_split(self):
        fields=decode_status(VECTOR)
        self.assertEqual((fields["voltageV"],fields["currentA"],fields["socPercent"],len(fields["cellVoltagesV"])),(50.88,2.1,10,22))
        self.assertEqual(status_request().hex(),"7ea1010000be1855aa55")
        for split in range(len(VECTOR)+1):
            assembler=StatusAssembler()
            self.assertEqual(list(assembler.feed(VECTOR[:split]))+list(assembler.feed(VECTOR[split:])),[(VECTOR,fields)])
        bad=bytearray(VECTOR)
        bad[-3]^=1
        self.assertEqual(list(StatusAssembler().feed(bad+VECTOR+VECTOR)),[(VECTOR,fields)]*2)

    def test_selected_device_and_profile(self):
        d=SimpleNamespace(address="own-target")
        a=SimpleNamespace(local_name="ANT-BLE24C",service_uuids=[SERVICE])
        self.assertTrue(matches(d,a,"own-target"))
        self.assertFalse(matches(d,a,"unrelated"))
        a.local_name="Other"
        self.assertFalse(matches(d,a,"own-target"))

    def test_evidence_levels_and_bad_time_does_not_hide_samples(self):
        fields=decode_status(VECTOR)
        verified=dict(source="redacted-tag",timestampSec=5,sequence=1,requestSubmittedUptime=4.8,clockDomain="collector_monotonic",profile=PROFILE,
                      rawStatusHex=VECTOR.hex(),rawSHA256=hashlib.sha256(VECTOR).hexdigest(),**fields)
        rows=[dict(source="redacted-tag",timestampSec=999,voltageV=888),verified,
              dict(verified,temperatureC=1),dict(verified,socPercent=0),dict(source="redacted-tag",timestampSec=5,voltageV=50),
              dict(source="redacted-tag",timestampSec=5,socPercent=2)]
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"samples"
            p.write_text("\n".join(map(json.dumps,rows)))
            r=analyze(p)
        self.assertEqual(r["counts"]["rawMismatch"],2)
        self.assertEqual([s["rawCorroboratedFields"] for s in r["sources"]],[3,0])
        self.assertEqual(len(r["sources"][1]["fields"]),2)
        self.assertNotIn("redacted-tag",json.dumps(r))
        self.assertNotIn(VECTOR.hex(),json.dumps(r))

    def test_reused_battery_request_never_increases_evidence(self):
        row=dict(source="local",timestampSec=12,sequence=1,requestSubmittedUptime=11,clockDomain="collector_monotonic",
                 profile=PROFILE,rawStatusHex=VECTOR.hex(),rawSHA256=hashlib.sha256(VECTOR).hexdigest(),**decode_status(VECTOR))
        with tempfile.TemporaryDirectory() as d:
            path=Path(d)/"log"
            for rows in ([row,dict(row,timestampSec=13)],[dict(row,timestampSec=13),row]):
                path.write_text("\n".join(map(json.dumps,rows)))
                out=analyze(path)
                self.assertEqual(out["counts"]["conflictedRequestTimestamps"],2)
                self.assertEqual(out["sources"][0]["rawCorroboratedFields"],0)

    def test_hci_handle_reuse_direction_eatt_and_coverage(self):
        # No device address, payload or pairing material in this synthetic TShark export.
        rows=[
            [1,100,0,"","","","","",""],
            [2,101,0,2,1,0,4,"",18],
            [3,102,0,2,1,0,4,"",18],
            [4,103,0,2,1,1,64,39,27],
            [5,103,0,2,1,1,65,1,27],
            [6,104,0,2,1,"",64,39,27],
            [7,104,0,2,6,0,4,"",18],
            [8,105,0,3,1,1,4,"",27],
            [9,106,0,2,1,1,4,"",27],
        ]
        binding=dict(interface=0,handle=2,connectFrame=1,anchors=[[10,100],[16,106]],uncertaintySeconds=0,appLink="selected")
        g=dict(stageRunID="a",localLink="selected",windowStatus="verified",windowBoundsUptime=[12,15])
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"fields"
            p.write_text("\n".join("\t".join(map(str,row)) for row in [FIELDS]+rows))
            r=correlate([g,dict(g,localLink="other"),dict(g,windowBoundsUptime=[10,12]),dict(g,windowBoundsUptime=[8,11])],p,binding)
        self.assertEqual(r["windows"][0]["interiorObserved"],{"ATT/tx/0x12":1,"EATT/rx/0x1b":1})
        self.assertEqual([w["status"] for w in r["windows"]],["available","insufficient_capture_extent","outside_clock_anchors"])
        self.assertEqual(r["rows"]["unknownChannel"],1)

    def test_drift_and_invalid_anchors(self):
        _,_,_,ppm,_=clock_fit([[1,1000],[11,1010.001],[31,1030.003]],.001)
        self.assertAlmostEqual(ppm,100)
        for pairs in ([[0,0],[0,1]], [[0,0],[1,2]], [[0,0],[10,10.5],[20,20]]):
            with self.assertRaises(ValueError):
                clock_fit(pairs,.01)
