#!/usr/bin/env python3
"""Smoke test: load dashboard .so via ctypes, start it, expect HTTP 200."""
import ctypes
import json
import os
import sys
import tempfile
import time
import urllib.request

so_path = os.path.abspath(sys.argv[1])
workdir = tempfile.mkdtemp(prefix="dashboard-so-smoke-")
os.makedirs(os.path.join(workdir, "data"))
with open(os.path.join(workdir, "data", "config.yaml"), "w") as f:
    f.write("listen_port: 18099\nlanguage: zh_CN\n")

lib = ctypes.CDLL(so_path)
start = lib.StartNezhaDashboard
start.argtypes = [ctypes.c_char_p]
start.restype = ctypes.c_int

payload = json.dumps({"workdir": workdir, "memlimit_mb": 128, "gomaxprocs": 2})
code = start(payload.encode())
print(f"StartNezhaDashboard returned {code}, workdir={workdir}", flush=True)
assert code == 0

deadline = time.time() + 90
last = None
while time.time() < deadline:
    try:
        with urllib.request.urlopen("http://127.0.0.1:18099/", timeout=5) as r:
            body = r.read()
            print(f"HTTP {r.status}, {len(body)} bytes", flush=True)
            assert r.status == 200 and len(body) > 100
            print("SMOKE_OK", flush=True)
            os._exit(0)
    except Exception as e:  # dashboard still starting
        last = e
        time.sleep(2)
print(f"SMOKE_FAIL: {last}", flush=True)
os._exit(1)
