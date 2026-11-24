#!/usr/bin/env python3
"""Local extraction of one explicitly selected PacketLogger member.
No network, no archive extraction to arbitrary paths, no raw output to stdout.
The resulting file is sensitive: do not upload or share it.
"""
import argparse
import pathlib
import tarfile
MAX = 32 * 1024 * 1024
def main():
    p=argparse.ArgumentParser()
    p.add_argument("archive",type=pathlib.Path)
    p.add_argument("--member",type=int)
    p.add_argument("--output",type=pathlib.Path)
    a=p.parse_args()
    with tarfile.open(a.archive,"r:*") as t:
        members=[]
        for i,m in enumerate(t):
            if i>=100000: raise SystemExit("Too many members")
            if m.isfile() and m.name.lower().endswith(".pklg") and 0<m.size<=MAX:
                members.append(m)
        if a.member is None:
            for i,m in enumerate(members):
                # Only an ordinal and size; do not print device paths.
                print(f"{i}: PacketLogger candidate, {m.size} bytes")
            return
        if a.output is None or not 0<=a.member<len(members):
            raise SystemExit("Choose an existing member ordinal and a new local output path.")
        m=members[a.member]
        f=t.extractfile(m)
        if f is None: raise SystemExit("Not a regular file")
        with f, a.output.open("xb") as out:
            remaining=m.size
            while remaining:
                chunk=f.read(min(65536,remaining))
                if not chunk: raise SystemExit("Truncated member")
                out.write(chunk); remaining-=len(chunk)
        print("Saved locally. Import into NineBotTrace; never upload the raw file.")
if __name__=="__main__": main()
