"""B49 protocol regressions: real parser entrypoints, bounded reconstruction and C ZIP reader."""
import ctypes
import io
import json
import os
import shutil
import struct
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import align_pklg_timeline as align

ROOT=Path(__file__).resolve().parents[1]

def acl(cid,body,handle=0x40):
    return struct.pack('<HHHH',handle|0x2000,len(body)+4,len(body),cid)+bytes(body)

def fragments(cid,body,handle=0x40,cut=5):
    data=struct.pack('<HH',len(body),cid)+bytes(body)
    return [struct.pack('<HH',handle|0x2000,cut)+data[:cut],struct.pack('<HH',handle|0x1000,len(data)-cut)+data[cut:]]

def record(typ,payload=b'',time=100):
    return struct.pack('>IIIB',len(payload)+9,time,0,typ)+payload

def setup(observer,psm=0x13):
    observer.observe(2,acl(1,struct.pack('<BBHHH',2,1,4,psm,0x40)))
    observer.observe(3,acl(1,bytes.fromhex('030108004100400000000000')))

def report():
    return {'clockValid':True,'omittedEvents':0,'timeline':[
        {'stage':s,'epochSeconds':t,'elapsedSeconds':t-1000} for t,s in [(1000,'baselineStart'),(1010,'baselineDone'),(1040,'observationDone')]]}

class B49ParserTests(unittest.TestCase):
    def test_short_att_and_fragmented_att_are_counted(self):
        payload=record(3,acl(4,b'\x1e'))+record(3,acl(4,b'\x13'))
        payload+=b''.join(record(3,p) for p in fragments(4,bytes.fromhex('1b010055')))
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/'log.pklg';path.write_bytes(payload);result=align.parse_pklg_metadata(path)
        self.assertEqual([x[2] for x in result['records']],["ATT_CONFIRMATION","ATT_WRITE_RSP",None,"ATT_NOTIFICATION"])
        self.assertEqual(result['protocol_evidence']['acl']['reassembled'],1)

    def test_fragmented_setup_and_hid(self):
        observer=align.ClassicHIDObserver()
        for p in fragments(1,bytes.fromhex('0201040013004000'),cut=6):self.assertIsNone(observer.observe(2,p))
        observer.observe(3,acl(1,bytes.fromhex('030108004100400000000000')))
        first,last=fragments(0x40,bytes.fromhex('a10120'))
        self.assertIsNone(observer.observe(3,first));self.assertEqual(observer.observe(3,last),'confirmed')
        self.assertEqual(observer.protocol_evidence()['acl']['reassembled'],2)

    def test_orphan_is_context_loss_and_direction_does_not_mix(self):
        observer=align.ClassicHIDObserver();first,last=fragments(0x40,bytes.fromhex('a10120'))
        observer.observe(3,first)
        self.assertIsNone(observer.observe(2,last))
        self.assertEqual(observer.protocol_evidence()['acl']['discarded'],1)
        self.assertEqual(observer.protocol_evidence()['acl']['malformed'],0)
        self.assertEqual(observer.observe(3,last),'candidate')

    def test_fragment_budget_and_reset(self):
        observer=align.ClassicHIDObserver()
        for handle in range(1,66):observer.observe(3,fragments(0x40,bytes.fromhex('a10120'),handle=handle)[0])
        self.assertEqual(observer.protocol_evidence()['acl']['pending'],64)
        self.assertEqual(observer.protocol_evidence()['acl']['limitDrops'],1)
        observer.observe(1,bytes.fromhex('0e0401030c00'))
        self.assertEqual(observer.protocol_evidence()['acl']['pending'],0)
        self.assertEqual(observer.protocol_evidence()['acl']['discarded'],64)

    def test_oversized_continuation_drops_only_its_stream(self):
        observer=align.ClassicHIDObserver();first,last=fragments(0x40,bytes.fromhex('a10120'))
        observer.observe(3,first)
        oversized=struct.pack('<HH',0x1040,len(last)-3)+last[4:]+b'X'
        self.assertIsNone(observer.observe(3,oversized))
        diag=observer.protocol_evidence()['acl'];self.assertEqual(diag['malformed'],1);self.assertEqual(diag['discarded'],1);self.assertEqual(diag['pending'],0)

    def test_reset_le_reuse_and_distinct_source_alias(self):
        observer=align.ClassicHIDObserver();setup(observer);sample=acl(0x40,bytes.fromhex('a10120'))
        self.assertEqual(observer.observe(3,sample),'confirmed')
        observer.observe(1,bytes.fromhex('0e0401030c00'))
        le=bytes.fromhex('010040000001010203040506180000002a0000')
        observer.observe(1,bytes([0x3e,len(le)])+le)
        self.assertEqual(observer.observe(3,sample),'candidate')
        self.assertEqual([x['sourceAlias'] for x in observer.evidence['hidSamples']],[1,2])

    def test_other_psm_reusing_cid_and_invalid_disconnect(self):
        observer=align.ClassicHIDObserver();setup(observer);sample=acl(0x40,bytes.fromhex('a10120'))
        observer.observe(2,acl(1,bytes.fromhex('0609040041004200')))
        self.assertEqual(observer.observe(3,sample),'confirmed')
        setup(observer,0x17)
        # Known AVCTP is not an unknown HID candidate even if bytes resemble HID.
        self.assertIsNone(observer.observe(3,sample))
        self.assertEqual([x['channelAlias'] for x in observer.evidence['hidSamples']],[1])
        self.assertEqual(observer.media_wire['counts']['in.other'],1)

    def test_rotated_file_does_not_inherit_channel_identity(self):
        previous=align.ClassicHIDObserver();setup(previous)
        current=align.ClassicHIDObserver()
        self.assertEqual(current.observe(3,acl(0x40,bytes.fromhex('a10120'))),'candidate')

    def test_simulated_long_and_inconsistent_clock_not_eligible(self):
        for mutate in (
            lambda r:r.update(operationEvidence={'simulated':True}),
            lambda r:r['timeline'][-1].update(epochSeconds=5000,elapsedSeconds=4000),
            lambda r:r['timeline'][-1].update(elapsedSeconds=20),
            lambda r:r['timeline'][0].update(elapsedSeconds=-1),
            lambda r:r.update(omittedEvents=False),
        ):
            r=report();mutate(r)
            self.assertFalse(align.hid_timeline(r,[(1025,'confirmed')],0)['alignment_valid'])

    def test_listener_coverage_and_manual_marks_never_guess_key(self):
        r=report();r['operationEvidence']={'simulated':False,'inputProbe':{'marks':[{'elapsedSeconds':25,'expected':'up'}]},
            'inputCapture':{'schemaVersion':1,'omittedIntervals':0,'intervals':[
                {'startSeconds':0,'endSeconds':20,'state':'paused','reason':'baseline'},
                {'startSeconds':20,'endSeconds':30,'state':'listening','reason':'active'},
                {'startSeconds':30,'endSeconds':40,'state':'paused','reason':'inactive'}]}}
        observer=align.ClassicHIDObserver();setup(observer)
        observer.observe(3,acl(0x40,bytes.fromhex('a10120')),1025)
        meta={'protocol_evidence':observer.protocol_evidence(),'hid_sample_epochs':observer.sample_epochs,'hid_details':observer.hid_details}
        projected=align.project_protocol_evidence(r,meta,0)
        self.assertEqual(projected['hidSamples'][0]['windows'][0]['captureState'],'listening')
        self.assertEqual(projected['markChecks'][0]['matchedReports'],1)
        self.assertNotIn('expected',json.dumps(projected));self.assertNotIn('a10120',json.dumps(projected))
        self.assertEqual(align.hid_timeline(r,[(1015,'confirmed'),(1025,'confirmed'),(1035,'confirmed')],0)['by_capture'],{'listening':1,'paused':2,'unknown':0})
        r['operationEvidence']['inputCapture']['omittedIntervals']=1
        self.assertEqual(align.hid_timeline(r,[(1025,'confirmed')],0)['by_capture']['unknown'],1)

    def test_sample_limit_keeps_total_and_pattern(self):
        observer=align.ClassicHIDObserver();setup(observer)
        for n in range(513):observer.observe(3,acl(0x40,bytes.fromhex('a10120')),n)
        evidence=observer.protocol_evidence()
        self.assertEqual(len(evidence['hidSamples']),512);self.assertEqual(evidence['omittedHIDSamples'],1)
        self.assertEqual(evidence['patternCount'],1);self.assertFalse(evidence['hidSamples'][-1]['changed'])

    def test_partial_source_has_no_manual_mark_projection(self):
        r=report();r['operationEvidence']={'inputProbe':{'marks':[{'elapsedSeconds':25,'expected':'up'}]}}
        observer=align.ClassicHIDObserver();observer.observe(3,acl(0x40,bytes.fromhex('a10120')),1025)
        meta={'protocol_evidence':observer.protocol_evidence(),'hid_sample_epochs':observer.sample_epochs,'hid_details':observer.hid_details,'truncated':True}
        result=align.project_protocol_evidence(r,meta,0)
        self.assertNotIn('markChecks',result);self.assertNotIn('windows',result['hidSamples'][0])

    def test_growing_file_is_unverified_not_silently_complete(self):
        with tempfile.TemporaryDirectory() as td:
            path=Path(td)/'changing.pklg';path.write_bytes(record(1));original=Path.open
            class ChangingFile:
                def __init__(self,file):self.file=file;self.changed=False
                def __enter__(self):return self
                def __exit__(self,*args):self.file.close()
                def tell(self):return self.file.tell()
                def read(self,n):
                    data=self.file.read(n)
                    if not self.changed:
                        self.changed=True
                        with open(path,'ab') as output:output.write(record(1))
                    return data
            with patch.object(Path,'open',lambda p,*a,**kw:ChangingFile(original(p,*a,**kw))):result=align.parse_pklg_metadata(path)
        self.assertEqual(result['integrity_status'],'source_changed');self.assertTrue(result['truncated'])

class B49ZIPStreamingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        compiler=shutil.which('cc') or shutil.which('gcc') or shutil.which('clang')
        if not compiler:raise unittest.SkipTest('C compiler unavailable')
        cls.temp=tempfile.TemporaryDirectory();library=Path(cls.temp.name)/'archive.so'
        subprocess.run([compiler,'-std=c11','-Wall','-Wextra','-Werror','-fPIC','-shared',str(ROOT/'ArchiveReader/ArchiveReader.c'),'-I'+str(ROOT/'ArchiveReader/include'),'-lz','-o',str(library)],check=True,capture_output=True)
        cls.library=ctypes.CDLL(str(library));cls.callback_type=ctypes.CFUNCTYPE(ctypes.c_int,ctypes.c_int,ctypes.POINTER(ctypes.c_uint8),ctypes.c_size_t,ctypes.c_void_p)
        cls.library.nbt_stream_zip_pklg.argtypes=[ctypes.c_char_p,cls.callback_type,ctypes.c_void_p];cls.library.nbt_stream_zip_pklg.restype=ctypes.c_int
    @classmethod
    def tearDownClass(cls):
        # Windows locks a loaded DLL until the native handle is released.
        if os.name == 'nt':
            import _ctypes
            _ctypes.FreeLibrary(cls.library._handle)
            del cls.library
        cls.temp.cleanup()
    def inspect(self,data):
        path=Path(self.temp.name)/'input.zip';path.write_bytes(data);members=[];current=[]
        @self.callback_type
        def receive(phase,pointer,count,_):
            if phase==0:current.clear()
            elif phase==1:current.append(ctypes.string_at(pointer,count))
            elif phase==2:members.append(b''.join(current))
            return 0
        status=self.library.nbt_stream_zip_pklg(str(path).encode(),receive,None)
        return status,members
    def test_stored_and_deflated_exact_bytes_without_extraction(self):
        for method in (zipfile.ZIP_STORED,zipfile.ZIP_DEFLATED):
            out=io.BytesIO();payload=record(1)
            with zipfile.ZipFile(out,'w',compression=method) as archive:
                archive.writestr('nested/actual.PKLG',payload);archive.writestr('unrelated.txt',b'ignored')
            status,members=self.inspect(out.getvalue())
            self.assertEqual(status,0);self.assertEqual(members,[payload])
    def test_symlink_is_not_a_log_member(self):
        out=io.BytesIO();link=zipfile.ZipInfo('link.pklg');link.create_system=3;link.external_attr=0o120777<<16
        with zipfile.ZipFile(out,'w') as archive:
            archive.writestr(link,b'target.pklg');archive.writestr('real.pklg',record(1))
        status,members=self.inspect(out.getvalue());self.assertEqual(status,0);self.assertEqual(members,[record(1)])
    def test_crc_corruption_rejects_entire_provisional_result(self):
        out=io.BytesIO()
        with zipfile.ZipFile(out,'w') as archive:archive.writestr('log.pklg',record(1))
        data=bytearray(out.getvalue());name,extra=struct.unpack_from('<HH',data,26);data[30+name+extra]^=1
        status,_=self.inspect(data);self.assertNotEqual(status,0)
    def test_unsupported_compression_and_zip64_not_claimed_valid(self):
        out=io.BytesIO()
        with zipfile.ZipFile(out,'w',compression=zipfile.ZIP_BZIP2) as archive:archive.writestr('log.pklg',record(1))
        self.assertNotEqual(self.inspect(out.getvalue())[0],0)
        out=io.BytesIO()
        with zipfile.ZipFile(out,'w') as archive:
            with archive.open('log.pklg','w',force_zip64=True) as member:member.write(record(1))
        self.assertNotEqual(self.inspect(out.getvalue())[0],0)
    def test_data_descriptor_deflate(self):
        class StreamingOutput(io.BytesIO):
            def seekable(self):return False
            def seek(self,*args):raise io.UnsupportedOperation('stream')
        out=StreamingOutput()
        with zipfile.ZipFile(out,'w',compression=zipfile.ZIP_DEFLATED) as archive:archive.writestr('log.pklg',record(1))
        status,members=self.inspect(out.getvalue());self.assertEqual(status,0);self.assertEqual(members,[record(1)])
    def test_cancel_during_unselected_member_is_prompt(self):
        out=io.BytesIO()
        with zipfile.ZipFile(out,'w') as archive:
            archive.writestr('large-unrelated.bin',b'x'*(1024*1024));archive.writestr('later.pklg',record(1))
        path=Path(self.temp.name)/'cancel.zip';path.write_bytes(out.getvalue())
        cancel_type=ctypes.CFUNCTYPE(ctypes.c_int,ctypes.c_void_p);calls=[];phases=[]
        @cancel_type
        def cancel(_):calls.append(1);return int(len(calls)>=4)
        @self.callback_type
        def receive(phase,pointer,count,_):phases.append(phase);return 0
        function=self.library.nbt_stream_zip_pklg_cancel
        function.argtypes=[ctypes.c_char_p,self.callback_type,ctypes.c_void_p,cancel_type,ctypes.c_void_p];function.restype=ctypes.c_int
        self.assertEqual(function(str(path).encode(),receive,None,cancel,None),-4)
        self.assertEqual(phases,[]);self.assertEqual(len(calls),4)

if __name__=='__main__':unittest.main()
