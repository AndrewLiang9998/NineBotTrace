#!/usr/bin/env python3
"""Offline metadata only, for the user's own dashboard capture.
Requires local tshark (Wireshark). No packet payload, IP, hostname or capture path
in exported JSON. No automatic capture, transmission, upload or port probe.
"""
import argparse, collections, ipaddress, json, pathlib, subprocess
def main():
    p=argparse.ArgumentParser()
    p.add_argument("capture",type=pathlib.Path)
    p.add_argument("--vehicle-ip",required=True)
    p.add_argument("--start",type=float,default=0)
    p.add_argument("--duration",type=float,default=180)
    p.add_argument("--output",type=pathlib.Path,required=True)
    a=p.parse_args()
    ip=ipaddress.IPv4Address(a.vehicle_ip)
    if not any(ip in ipaddress.ip_network(n) for n in ("10.0.0.0/8","172.16.0.0/12","192.168.0.0/16")):
        raise SystemExit("Use your own dashboard's private IPv4 address.")
    if not (0<=a.start<86400 and 0<a.duration<=180): raise SystemExit("Invalid bounded time window")
    if a.capture.stat().st_size>512*1024*1024: raise SystemExit("Capture exceeds 512 MiB; crop locally first.")
    filt=f"ip.addr == {ip} && (udp.port == 5012 || udp.port == 5013) && frame.time_relative >= {a.start} && frame.time_relative < {a.start+a.duration}"
    fields=["frame.time_relative","ip.src","udp.srcport","udp.dstport","udp.length"]
    cmd=["tshark","-n","-r",str(a.capture),"-Y",filt,"-T","fields","-E","occurrence=f"]
    for f in fields: cmd.extend(["-e",f])
    summary=collections.defaultdict(lambda: [0,0])
    proc=subprocess.Popen(cmd,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
    try:
        for line in proc.stdout:
            try:
                t,src,sport,dport,n=line.rstrip("\n").split("\t")
                incoming=src==str(ip)
                port=int(sport if incoming else dport)
                if port not in (5012,5013): continue
                second=int(float(t)-a.start)
                if not 0<=second<180: continue
                key=(second,"fromDashboard" if incoming else "toDashboard",port)
                summary[key][0]+=1; summary[key][1]+=max(0,int(n)-8)
            except (ValueError,OverflowError): continue
        if proc.wait()!=0: raise SystemExit("tshark failed; no report produced")
    finally:
        if proc.poll() is None: proc.kill(); proc.wait()
    report={"schemaVersion":1,"source":"offline selected dashboard UDP metadata","rows":[
        {"second":s,"direction":d,"port":p,"datagrams":v[0],"udpPayloadByteCount":v[1]}
        for (s,d,p),v in sorted(summary.items())],
        "coverage":"Selected IPv4 address and UDP 5012/5013 only; no payload, identity, or proof of rendering."}
    with a.output.open("x",encoding="utf-8") as f: json.dump(report,f,indent=2,ensure_ascii=False)
    print("Saved sanitized metadata locally. Inspect before sharing.")
if __name__=="__main__": main()
