#!/usr/bin/env python3
"""Compatibility entry point for the B94 analyzer (supports B93 files)."""
from analyze_b94_speed import analyze
if __name__=='__main__':
    import runpy
    runpy.run_module('analyze_b94_speed',run_name='__main__')
