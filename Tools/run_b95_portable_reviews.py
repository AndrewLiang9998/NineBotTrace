#!/usr/bin/env python3
"""Repeat portable project, UI, crypto and controller verification in independent processes."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log_directory",type=Path)
    parser.add_argument("--with-bumble",action="store_true")
    args=parser.parse_args()
    out=args.log_directory.resolve()
    out.mkdir(parents=True,exist_ok=True)
    commands=[
        ("project",[sys.executable,"Tools/verify_xcode_project.py"]),
        ("scope",[sys.executable,"Tools/verify_scope.py"]),
        ("python",[sys.executable,"-m","unittest","discover","-s","Tools","-p","test_*.py"]),
        ("multi",[sys.executable,"-m","unittest","discover","-s","MultiEndpoint/tests","-p","test_*.py"]),
        ("web",["node","Tools/test_return_web.js"]),
        ("swift-parse",["swiftc","-frontend","-parse",*[str(p.relative_to(ROOT)) for directory in ["Core","App"] for p in sorted((ROOT/directory).glob("*.swift"))]]),
        ("module",[sys.executable,"Tools/check_b89_same_module.py"]),
        ("controller",[sys.executable,"Tools/check_b88_ble_host_types.py","--strict","--run"]),
        ("crypto",[sys.executable,"Tools/check_b92_encrypted_sessions.py"]),
    ]
    if args.with_bumble:
        commands.append(("bumble",[sys.executable,"Tools/check_b95_bumble.py"]))
    count=0
    for i in range(1,6):
        with (out/f"portable-review-{i}.log").open("w") as log:
            for name,cmd in commands:
                print(f"\n--- {name} ---",file=log,flush=True)
                t=time.monotonic()
                result=subprocess.run(cmd,cwd=ROOT,stdout=log,stderr=subprocess.STDOUT,env=dict(os.environ,PYTHONDONTWRITEBYTECODE="1"))
                print(json.dumps(dict(review=i,suite=name,exit=result.returncode,seconds=round(time.monotonic()-t,2))),flush=True)
                count+=int(result.returncode!=0)
    return int(count!=0)


if __name__=="__main__":
    sys.exit(main())
