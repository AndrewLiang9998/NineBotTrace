import pathlib,sys,tempfile,unittest,struct
ROOT=pathlib.Path(__file__).resolve().parents[1]
sys.path[:0]=[str(ROOT/'tools'),str(ROOT/'legacy')]
from hid_service_audit import element,hid_fields,sdp_descriptor,request,response,file_audit
from test_audit_return_packets import conn,disc,pdu,open_psm

DESCRIPTOR=bytes.fromhex('05 0c 09 01 a1 01 85 01 15 00 25 01 75 01 95 01 09 cd 81 06 0a 83 01 81 06 09 b5 81 06 09 b6 81 06 09 ea 81 06 09 e9 81 06 0a 25 02 81 06 0a 24 02 81 06 c0')
def seq(*items):
    b=b''.join(items);return b'\x36'+len(b).to_bytes(2,'big')+b
def uint(n):return b'\x09'+n.to_bytes(2,'big')
def string(b):return b'\x25'+bytes([len(b)])+b
ATTR=seq(uint(1),seq(b'\x19\x11\x24'),uint(0x100),string(b'ninebot HID'),uint(0x206),seq(seq(b'\x08\x22',string(DESCRIPTOR))))
def sdp(typ,tx,b):return struct.pack('>BHH',typ,tx,len(b))+b
def req(tx,token=b''):return sdp(4,tx,b'\x00\x01\x00\x07\x01\x00'+seq(b'\x0a\x00\x00\xff\xff')+bytes([len(token)])+token)
def rsp(tx,part,token=b''):return sdp(5,tx,len(part).to_bytes(2,'big')+part+bytes([len(token)])+token)
def rec(t,k,d):
    sec=int(t);us=round((t-sec)*1e6);return struct.pack('>IIIB',len(d)+9,sec,us,k)+d

def setup():
    return [conn(1,'112233445566')]+open_psm(2,1,0x40,0x41)+[pdu(3,2,0x41,req(1)),pdu(3.1,3,0x40,rsp(1,ATTR[:20],b'AB')),pdu(3.2,2,0x41,req(2,b'AB')),pdu(3.3,3,0x40,rsp(2,ATTR[20:]))]+open_psm(4,0x13,0x42,0x43)

class HIDAudit(unittest.TestCase):
    def audit(self,rows):
        with tempfile.TemporaryDirectory() as t:
            f=pathlib.Path(t)/'sample.pklg';f.write_bytes(b''.join(rec(*row) for row in rows));return file_audit(f)
    def test_descriptor_real_relative_bits(self):
        fields,bits=hid_fields(DESCRIPTOR);self.assertEqual(bits,{1:8});self.assertEqual([x['usage'] for x in fields],[0xcd,0x183,0xb5,0xb6,0xea,0xe9,0x225,0x224]);self.assertTrue(all(x['relative'] for x in fields))
    def test_sdp_continuation_and_hid_association(self):
        report=self.audit(setup()+[pdu(5,3,0x42,b'\xa1\x01\x80'),pdu(6,3,0x42,b'\xa1\x01\x00')]);s=report['services'][0];self.assertEqual(s['service'],'ninebot HID');self.assertEqual(s['mappedHIDInputReports'],2);self.assertEqual(s['reportFields'][-1]['reportBitSetCount'],1);self.assertFalse(report['physicalBackConfirmed'])
    def test_descriptor_never_crosses_connections(self):
        r=self.audit(setup()+[disc(5),conn(6,'334455667788')]+open_psm(7,0x13,0x42,0x43)+[pdu(8,3,0x42,b'\xa1\x01\x80')]);self.assertEqual(r['services'][0]['mappedHIDInputReports'],0)
    def test_wrong_continuation_cannot_make_descriptor(self):
        rows=setup();rows[5]=pdu(3.2,2,0x41,req(2,b'ZZ'));r=self.audit(rows);self.assertEqual(r['services'],[]);self.assertEqual(r['sdpIssues']['missingContinuation'],1)
    def test_other_psm_not_hid(self):
        r=self.audit(setup()+open_psm(5,0x17,0x44,0x45)+[pdu(6,3,0x44,b'\xa1\x01\x80')]);self.assertEqual(r['services'][0]['mappedHIDInputReports'],0)
    def test_rotation_not_inherited(self):
        r=self.audit([pdu(1,3,0x42,b'\xa1\x01\x80')]);self.assertEqual(r['services'],[]);self.assertEqual(r['unassociatedHIDShapedBytes'],{'a1 01 80':1});self.assertFalse(r['physicalBackConfirmed'])
    def test_bad_descriptor(self):
        for bad in (b'\x85',b'\xb4',b'\xa4',b'\x85\x00'):
            with self.subTest(bad=bad):self.assertRaises(ValueError,hid_fields,bad)
    def test_wrong_report_size_not_counted(self):
        s=self.audit(setup()+[pdu(5,3,0x42,b'\xa1\x01\x80\x00')])['services'][0];self.assertEqual(s['descriptorLengthMismatchReports'],1);self.assertEqual(s['reportFields'][-1]['reportBitSetCount'],0)
    def test_corrupt_sdp_bounds(self):
        self.assertRaises(ValueError,element,b'\x36\x00\x05\x00');self.assertRaises(ValueError,response,b'\x00\x01A\x02B');self.assertRaises(ValueError,request,b'\x00'*6)
    def test_duplicate_attribute_rejected(self):
        self.assertRaises(ValueError,sdp_descriptor,seq(uint(1),seq(b'\x19\x11\x24'),uint(1),seq(b'\x19\x11\x24')))
if __name__=='__main__':unittest.main()
