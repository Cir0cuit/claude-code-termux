#!/usr/bin/env python3
"""Tiny static HTTP server for a local Claude Code release mirror (stdlib only).

  python3 -I mirror_server.py --root DIR --outdir OUT [--host 0.0.0.0] [--port 0]

Serves DIR with the layout of https://downloads.claude.ai/claude-code-releases:
  latest, stable, <ver>/manifest.json, <ver>/<platform>/claude   (symlinks are followed)
Supports GET/HEAD and single "Range: bytes=a-b" requests (curl -C -).
Writes OUT/port once listening, logs every request to OUT/requests.log.
Special endpoint for tests: GET /__stats -> {"requests": N, "binary_gets": M, "binary_bytes": B}
("binary" = any path ending in /claude or /claude.zst). Not reachable as a file name.
"""
import argparse, json, os, posixpath, re, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--root", required=True)
ap.add_argument("--outdir", required=True)
ap.add_argument("--host", default="0.0.0.0")
ap.add_argument("--port", type=int, default=0)
A = ap.parse_args()
ROOT = os.path.abspath(A.root)
os.makedirs(A.outdir, exist_ok=True)
LOCK = threading.Lock()
STATS = {"requests": 0, "binary_gets": 0, "binary_bytes": 0}


def log(line):
    with LOCK, open(os.path.join(A.outdir, "requests.log"), "a") as f:
        f.write("%s %s\n" % (time.strftime("%H:%M:%S"), line))


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _resolve(self):
        p = urllib.parse.urlsplit(self.path).path
        p = posixpath.normpath(urllib.parse.unquote(p))
        parts = [x for x in p.split("/") if x not in ("", ".", "..")]
        return os.path.join(ROOT, *parts), p

    def _send(self, code, body=b"", ctype="text/plain"):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        with LOCK:
            STATS["requests"] += 1
        fs, p = self._resolve()
        if p == "/__stats":
            with LOCK:
                body = json.dumps(STATS).encode()
            return self._send(200, body, "application/json")
        if not os.path.isfile(fs):
            log("%s %s 404" % (self.command, p))
            return self._send(404, b"not found\n")
        size = os.path.getsize(fs)
        start, end = 0, size - 1
        rng = self.headers.get("Range")
        code = 200
        if rng:
            m = re.match(r"bytes=(\d*)-(\d*)$", rng.strip())
            if m and (m.group(1) or m.group(2)):
                if m.group(1):
                    start = int(m.group(1))
                    if m.group(2):
                        end = min(int(m.group(2)), size - 1)
                else:
                    start = max(0, size - int(m.group(2)))
                if start >= size:
                    self.send_response(416)
                    self.send_header("Content-Range", "bytes */%d" % size)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    log("%s %s 416" % (self.command, p))
                    return
                code = 206
        length = end - start + 1
        self.send_response(code)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(length))
        self.send_header("Accept-Ranges", "bytes")
        if code == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        self.end_headers()
        is_bin = p.endswith("/claude") or p.endswith("/claude.zst")
        log("%s %s %d bytes=%d%s" % (self.command, p, code, length, " range=" + rng if rng else ""))
        if self.command == "HEAD":
            return
        sent = 0
        try:
            with open(fs, "rb") as f:
                f.seek(start)
                left = length
                while left > 0:
                    buf = f.read(min(1 << 20, left))
                    if not buf:
                        break
                    self.wfile.write(buf)
                    sent += len(buf)
                    left -= len(buf)
        except (BrokenPipeError, ConnectionResetError):
            pass
        if is_bin:
            with LOCK:
                STATS["binary_gets"] += 1
                STATS["binary_bytes"] += sent


srv = ThreadingHTTPServer((A.host, A.port), H)
srv.daemon_threads = True
with open(os.path.join(A.outdir, "port"), "w") as f:
    f.write(str(srv.server_address[1]))
log("listening on %s:%d root=%s" % (A.host, srv.server_address[1], ROOT))
try:
    srv.serve_forever()
except KeyboardInterrupt:
    pass
