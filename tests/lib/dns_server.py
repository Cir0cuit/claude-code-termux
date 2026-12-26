#!/usr/bin/env python3
"""A UDP name server for T21: answers every A query with 192.0.2.1. usage: dns_server.py OUTDIR (writes OUTDIR/port)."""
import os
import socket
import sys

s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("0.0.0.0", 0))
tmp = os.path.join(sys.argv[1], "port.tmp")
with open(tmp, "w") as f:
    f.write(str(s.getsockname()[1]))
os.rename(tmp, os.path.join(sys.argv[1], "port"))
while True:
    q, addr = s.recvfrom(1500)
    print(addr, q[:2].hex(), q[12:].hex(), flush=True)
    if len(q) < 17:
        continue
    header = q[:2] + b"\x81\x80" + b"\x00\x01\x00\x01\x00\x00\x00\x00"
    answer = b"\xc0\x0c\x00\x01\x00\x01\x00\x00\x00\x3c\x00\x04" + bytes([192, 0, 2, 1])
    s.sendto(header + q[12:] + answer, addr)
