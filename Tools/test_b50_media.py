import unittest,copy
from b50_media import classify_avrcp,wire_summary,observe_wire,sanitize_media_capture,sanitize_media_wire,correlate_marks
from align_pklg_timeline import ClassicHIDObserver
from desktop_diagnostics_companion import sanitize_operation_evidence

def pass_frame(header=0,op=0x44,ctype=0):
    return bytes([header,0x11,0x0e,ctype,0x48,0x7c,op,0])
def vendor(header,ctype,pdu,args=()):
    return bytes([header,0x11,0x0e,ctype,0x48,0,0,0x19,0x58,pdu,0,0,len(args),*args])
def acl(cid,payload):
    import struct
    return struct.pack('<HHHH',0x2040,len(payload)+4,len(payload),cid)+payload

class MediaB50Tests(unittest.TestCase):
    def test_edges(self):
        self.assertEqual(classify_avrcp(pass_frame()),('passPress',0x44))
        self.assertEqual(classify_avrcp(pass_frame(op=0xc4)),('passRelease',0x44))
        self.assertEqual(classify_avrcp(pass_frame(header=2,ctype=9)),('passResponse',None))
        self.assertEqual(classify_avrcp(pass_frame(header=4)),('unparsed',None))
        self.assertEqual(classify_avrcp(pass_frame(ctype=1)),('unparsed',None))
    def test_telemetry(self):
        self.assertEqual(classify_avrcp(vendor(0,1,0x30)),('playStatusQuery',None))
        self.assertEqual(classify_avrcp(vendor(2,12,0x30,[0]*9)),('playStatusResponse',None))
        self.assertEqual(classify_avrcp(vendor(0,0,0x50,[64])),('volumeSet',None))
        self.assertEqual(classify_avrcp(vendor(2,9,0x50,[64])),('volumeResponse',None))
        self.assertEqual(classify_avrcp(vendor(0,3,0x31,[13,0,0,0,0])),('volumeRegistration',None))
        self.assertEqual(classify_avrcp(vendor(2,13,0x31,[13,64])),('volumeChanged',None))
        self.assertEqual(classify_avrcp(vendor(2,15,0x31,[13,64])),('notificationOther',None))
    def test_fuzz(self):
        for i in range(256):
            for n in range(65): classify_avrcp(bytes([i])*n)
    def test_wire_bound(self):
        w=wire_summary()
        for i in range(100):observe_wire(w,i+1,True,pass_frame())
        self.assertEqual(w['omitted'],84)
        self.assertEqual(sanitize_media_wire(w,100),w)
        bad=copy.deepcopy(w);bad['samples'][0]['operation']=200
        with self.assertRaises(ValueError):sanitize_media_wire(bad,100)
    def test_live_validation(self):
        event={'sequence':1,'elapsedSeconds':3,'kind':'volume','before':.2,'after':.3}
        m={'total':1,'omitted':0,'counts':{'volume':1},'events':[event],'last':event}
        self.assertEqual(sanitize_media_capture(m),m)
        bad=copy.deepcopy(m);bad['events'][0]['after']=.2
        with self.assertRaises(ValueError):sanitize_media_capture(bad)
        bad=copy.deepcopy(m);bad['counts']['volume']=True
        with self.assertRaises(ValueError):sanitize_media_capture(bad)
    def test_nearby_only(self):
        m={'events':[{'sequence':1,'elapsedSeconds':3,'kind':'next'}],'omitted':0}
        w={'samples':[{'recordIndex':1,'incoming':True,'kind':'passPress','positions':[{'offsetSeconds':0,'elapsedSeconds':4}]}],'omitted':0}
        a=correlate_marks([{'elapsedSeconds':3,'expected':'right'}],m,w,0)
        self.assertTrue(a['associationOnly'])
        self.assertEqual(len(a['marks'][0]['nearbyLive']),1)
        self.assertEqual(len(a['marks'][0]['nearbyWire']),1)
    def test_negotiated_channel(self):
        o=ClassicHIDObserver()
        o.observe(3,acl(0x40,pass_frame()))
        self.assertEqual(o.media_wire['total'],0)
        o.observe(2,acl(1,bytes([2,1,4,0,0x17,0,0x40,0])))
        o.observe(3,acl(1,bytes([3,1,8,0,0x41,0,0x40,0,0,0,0,0])))
        o.observe(3,acl(0x40,pass_frame()))
        self.assertEqual(o.media_wire['counts']['in.passPress'],1)
        self.assertIsNone(o.observe(3,acl(0x40,bytes([0xa1,0x01]))))
        o.observe(0,bytes([3,12,0]))
        o.observe(1,bytes([14,4,1,3,12,0]))
        o.observe(3,acl(0x40,pass_frame()))
        self.assertEqual(o.media_wire['total'],2)
    def test_mobile_merge(self):
        keys={k:0 for k in ('up','down','left','right','enter','escape','space')}
        event={'sequence':1,'elapsedSeconds':3,'kind':'volume','before':.2,'after':.3}
        m={'total':1,'omitted':0,'counts':{'volume':1},'events':[event],'last':event}
        e=dict(foregroundCallbacks=0,backgroundCallbacks=0,foregroundScanStarts=0,backgroundScanStarts=0,radioUnavailableEvents=0,pathUpdates=0,wifiPathUpdates=0,resumedSegments=0,limitReached=False,controllerAvailability='observing',controllerInputs=keys,focusedInputs=keys,simulated=False,inputEvents=[],omittedInputEvents=0,mediaCapture=m)
        result,errors=sanitize_operation_evidence({'operationEvidence':e})
        self.assertEqual(errors,0);self.assertEqual(result['mediaCapture'],m)
        e['simulated']=True
        self.assertEqual(sanitize_operation_evidence({'operationEvidence':e})[1],1)
