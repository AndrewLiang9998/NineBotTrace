#!/usr/bin/env python3
"""Linux test-only cross-implementation vectors; production Swift V2 cipher,
frame codec and transport reassembler with OpenSSL primitives. Synthetic keys,
not actual vehicle material. No radio, Security/Keychain or iOS SDK here."""
from pathlib import Path
import hashlib, json, subprocess, tempfile
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
ROOT=Path(__file__).resolve().parents[1]
SEED=bytes.fromhex('97cfb802844143de56002b3b34780a5d')
SN=b'SYNTH000000001'; KEY=bytes(range(32,64))
def frame(src,dst,command,index=0,payload=b''):
    return bytes([0x5a,0xa5,len(payload),src,dst,command,index])+payload
def aes(key,block):
    e=Cipher(algorithms.AES(key),modes.ECB()).encryptor();return e.update(block)+e.finalize()
def xor(a,b):return bytes(x^y for x,y in zip(a,b))
def reference(plain,key1,key2,auth,counter):
    # Independent byte-oriented reference for the published V2 framing.
    key=hashlib.sha1(key1[:16].ljust(16,b'\0')+key2[:16].ljust(16,b'\0')).digest()[:16]
    h,b=plain[:3],plain[3:]
    if counter==0:
        pad=aes(key,SEED); enc=bytes(v^pad[i%16] for i,v in enumerate(b))
        return h+enc+b'\0\0'+((~sum(b))&65535).to_bytes(2,'little')+b'\0\0'
    n=counter.to_bytes(4,'big')+auth[:8]
    state=aes(key,b'\x59'+n+b'\0\0'+bytes([len(b)]));state=aes(key,xor(state,h.ljust(16,b'\0')))
    enc=b''
    for i in range(0,len(b),16):
        part=b[i:i+16];state=aes(key,xor(state,part.ljust(16,b'\0')))
        enc+=xor(part,aes(key,b'\x01'+n+b'\0\0'+bytes([i//16+1])))
    tag=xor(state[:4],aes(key,b'\x01'+n+b'\0\0\0')[:4]);return h+enc+tag+(counter&65535).to_bytes(2,'big')
rounds=[]
for i in range(3):
    auth=bytes((x+31*i)%256 for x in range(16)); entries=[]
    def add(direction,plain,counter,kind):
        first,second=(SN,SEED) if kind=='pre' else ((SN,auth) if kind=='pair' else (KEY,auth))
        entries.append(dict(direction=direction,plain=plain.hex(),wire=reference(plain,first,second,auth,counter).hex(),kind=kind))
    add('tx',frame(0x3e,4,0x5b),0,'pre');add('rx',frame(4,0x3e,0x5b,0 if i==0 else 1,auth+SN),0,'pre')
    counter=2
    if i==0:
        add('tx',frame(0x3e,4,0x5c,0,KEY),counter,'pair');counter+=1
        add('rx',frame(4,0x3e,0x5c,0),counter,'pair');counter+=1
        add('rx',frame(4,0x3e,0x5c,1),counter,'pair');counter+=1
    for _ in range(3 if i==2 else 1):
        add('tx',frame(0x3e,4,0x5d,0,SN),counter,'auth');counter+=1
    add('rx',frame(4,0x3e,0x5d,1),counter,'auth');counter+=1
    for speed in (0,268,0):
        add('tx',frame(0x3e,1,1,0x26,b'\2'),counter,'auth');counter+=1
        add('rx',frame(1,0x3e,4,0x26,speed.to_bytes(2,'little')),counter,'auth');counter+=1
    rounds.append(dict(auth=auth.hex(),entries=entries))
with tempfile.TemporaryDirectory(prefix='trace-b92-crypto-') as tmp:
    p=Path(tmp); (p/'vectors.json').write_text(json.dumps(rounds))
    (p/'shim.h').write_text('''#include <stdint.h>\n#include <stddef.h>\n#include <openssl/sha.h>\n#include <openssl/evp.h>\ntypedef uint32_t CC_LONG; typedef uint32_t CCOperation; typedef uint32_t CCAlgorithm; typedef uint32_t CCOptions;\n#define CC_SHA1_DIGEST_LENGTH 20\n#define kCCEncrypt 0\n#define kCCAlgorithmAES 0\n#define kCCOptionECBMode 2\n#define kCCSuccess 0\nstatic inline unsigned char *CC_SHA1(const void *p,CC_LONG n,unsigned char *out){return SHA1(p,n,out);}\nstatic inline int32_t CCCrypt(CCOperation op, CCAlgorithm alg, CCOptions opts,const void *key,size_t kn,const void *iv,const void *in,size_t n,void *out,size_t cap,size_t *written){\n if(op!=0||alg!=0||opts!=2||kn!=16||n!=16||cap<16)return -1; EVP_CIPHER_CTX *ctx=EVP_CIPHER_CTX_new(); if(!ctx)return -1; int a=0,b=0; int ok=EVP_EncryptInit_ex(ctx,EVP_aes_128_ecb(),0,key,0)&&EVP_CIPHER_CTX_set_padding(ctx,0)&&EVP_EncryptUpdate(ctx,out,&a,in,(int)n)&&EVP_EncryptFinal_ex(ctx,(unsigned char*)out+a,&b); EVP_CIPHER_CTX_free(ctx);*written=(size_t)(a+b);return ok?0:-1; }\n''')
    (p/'module.modulemap').write_text('module CommonCrypto [system] { header "shim.h" link "crypto" export * }\n')
    s=(ROOT/'App/SpeedVehicleProtocol.swift').read_text();s=s[:s.index('// Original: NinebotWakeAdvertisement.swift')].replace('import Security\n','')
    (p/'ProductionProtocol.swift').write_text(s)
    s=(ROOT/'Core/SpeedBLEEvidenceV2.swift').read_text();s=s[s.index('struct SpeedBLEPacketEvidence:'):s.index('// Used by the production controller and deterministic host replay.')]
    (p/'ProductionAssembler.swift').write_text('import Foundation\n'+s)
    (p/'main.swift').write_text(r'''import Foundation
struct Vector:Decodable {let direction:String;let plain:String;let wire:String;let kind:String}
struct Round:Decodable {let auth:String;let entries:[Vector]}
func h(_ s:String)->Data{let a=Array(s.utf8);return Data(stride(from:0,to:a.count,by:2).map{UInt8(String(decoding:a[$0..<$0+2],as:UTF8.self),radix:16)!})}
let sn=Data("SYNTH000000001".utf8),key=Data(32..<64)
let rounds=try JSONDecoder().decode([Round].self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
var checked=0, splits=0
for (i,round) in rounds.enumerated(){
 let client=V2Crypto();try client.setKey(sn,nil); var kind="pre"
 for v in round.entries {
  if v.kind != kind { if kind=="pre" {try client.setAuthParam(h(round.auth));client.startSerial()};try client.setKey(v.kind=="pair" ? sn:key,h(round.auth));kind=v.kind }
  let wire=h(v.wire), plain=h(v.plain)
  if v.direction=="tx" {let actual=try client.encrypt(plain);precondition(actual==wire);checked+=1}
  else {
   // Every possible notification split through the real transport reassembler.
   for split in 1..<wire.count {var a=SpeedWireAssembler();precondition(a.append(wire.prefix(split),received:10).isEmpty);let got=a.append(wire.dropFirst(split),received:11);precondition(got.count==1 && Data(got[0].bytes)==wire && got[0].firstReceipt==10 && got[0].lastReceipt==11);splits+=1}
   if kind != "pre" {var bad=wire;bad[bad.count-3]^=1;do{_ = try client.decrypt(bad);fatalError("bad MAC accepted")}catch V2CryptoError.authenticationFailed {checked+=1}}
   let got=try client.decrypt(wire);precondition(got==plain);checked+=1
   if kind != "pre" {do{_ = try client.decrypt(wire);fatalError("replay accepted")}catch V2CryptoError.staleSerial{checked+=1}}
   let decoded=try VehicleBLEFrame.decode(got);precondition(try! decoded.encode()==plain)
  }
 }
 print("PASS encrypted session \(i+1): \(i==0 ? "pair once" : "same long-term key, fresh challenge, no SET_PWD"), three speed responses")
}
print("PASS production encrypted wire checks=\(checked), notification splits=\(splits); independent Python AES vectors, OpenSSL primitive shim")
''')
    subprocess.run(['swiftc','-O','-swift-version','5','-I',str(p),str(p/'ProductionProtocol.swift'),str(p/'ProductionAssembler.swift'),str(p/'main.swift'),'-o',str(p/'probe')],check=True)
    subprocess.run([str(p/'probe'),str(p/'vectors.json')],check=True)
