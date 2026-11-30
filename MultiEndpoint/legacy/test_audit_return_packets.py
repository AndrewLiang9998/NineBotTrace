import struct, tempfile, pathlib, unittest
from audit_return_packets import records, acl_packets

def rec(t,k,data): return struct.pack('>IIIB',9+len(data),t,0,k)+data

def conn(t,addr,handle=1): return (t,1,bytes([3,11,0])+struct.pack('<H',handle)+bytes.fromhex(addr)[::-1]+b'\x01\x00')
def disc(t,h=1): return (t,1,b'\x05\x04\x00'+struct.pack('<H',h)+b'\x16')
def pdu(t,k,cid,payload,h=1):
    data=struct.pack('<HH',len(payload),cid)+payload
    return (t,k,struct.pack('<HH',h|0x2000,len(data))+data)
def signal(t,k,code,ident,body):return pdu(t,k,1,struct.pack('<BBH',code,ident,len(body))+body)
def open_psm(t,psm,local=0x40,remote=0x41):
    return [signal(t,2,2,1,struct.pack('<HH',psm,local)),signal(t+0.01,3,3,1,struct.pack('<HHHH',remote,local,0,0))]

class AuditTest(unittest.TestCase):
    def test_hid_only_after_channel_open(self):
        rs=[conn(1,'112233445566')]+open_psm(2,0x13)+[pdu(3,3,0x40,b'\xa1\x01\x80')]
        p,t,e=acl_packets(rs);self.assertEqual(p[-1][5],0x13);self.assertEqual(p[-1][6],b'\xa1\x01\x80');self.assertEqual(e['unfinished_fragments'],0)
    def test_avctp_not_hid(self):
        rs=[conn(1,'112233445566')]+open_psm(2,0x17)+[pdu(3,3,0x40,b'\xa1\x01\x80')]
        p,_,_=acl_packets(rs);self.assertEqual(p[-1][5],0x17)
    def test_pending_connection_is_not_open(self):
        rs=[conn(1,'112233445566'),signal(2,2,2,1,struct.pack('<HH',0x13,0x40)),pdu(3,3,0x40,b'\xa1\x01\x80')]
        p,_,_=acl_packets(rs);self.assertIsNone(p[-1][5])
    def test_handle_reuse_drops_mapping(self):
        rs=[conn(1,'112233445566')]+open_psm(2,0x13)+[disc(3),conn(4,'334455667788'),pdu(5,3,0x40,b'\xa1\x01\x80')]
        p,_,_=acl_packets(rs);self.assertIsNone(p[-1][5]);self.assertEqual(p[-1][3][1],'33:44:55:66:77:88')
    def test_fragment_reassembly(self):
        data=struct.pack('<HH',3,0x40)+b'\xa1\x01\x80';a,b=data[:5],data[5:]
        rs=[conn(1,'112233445566')]+open_psm(2,0x13)+[(3,3,struct.pack('<HH',0x2001,len(a))+a),(3.1,3,struct.pack('<HH',0x1001,len(b))+b)]
        p,_,e=acl_packets(rs);self.assertEqual(p[-1][6],b'\xa1\x01\x80');self.assertEqual(p[-1][0],3);self.assertEqual(e['unfinished_fragments'],0)
    def test_pkgl_truncation_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            f=pathlib.Path(d)/'bad.pklg';f.write_bytes(rec(1,253,b'ab')[:-1]);self.assertRaises(ValueError,records,[f])
    def test_duplicate_accounting(self):
        with tempfile.TemporaryDirectory() as d:
            f=pathlib.Path(d)/'a.pklg';g=pathlib.Path(d)/'b.pklg';f.write_bytes(rec(1,253,b'a')*2);g.write_bytes(rec(1,253,b'a'))
            rows,stats,dup=records([f,g]);self.assertEqual(len(rows),1);self.assertEqual(dup,{'total':2,'within_files':1,'cross_files':1})
if __name__=='__main__': unittest.main()
