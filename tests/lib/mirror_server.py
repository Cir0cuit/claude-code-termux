#!/usr/bin/env python3
"""Tiny static HTTP server for a local Claude Code release mirror (stdlib only).

  python3 -I mirror_server.py --root DIR --outdir OUT [--host 0.0.0.0] [--port 0]

Serves DIR with the layout of https://downloads.claude.ai/claude-code-releases:
  latest, stable, <ver>/manifest.json, <ver>/<platform>/claude   (symlinks are followed)
Supports GET/HEAD and single "Range: bytes=a-b" requests (curl -C -).
Writes OUT/port once listening, logs every request to OUT/requests.log.
Special endpoints for tests (not reachable as file names):
  GET /__stats -> {"requests": N, "binary_gets": M, "binary_bytes": B, "zst_gets": Z, "plain_gets": P,
                   "range_gets": R, "faults_fired": F}
     ("binary" = any path ending in /claude or /claude.zst; zst/plain count GETs of each kind, range_gets those
     with a "Range: bytes=N-" header, N > 0, i.e. resumed downloads)
  GET /__fault?match=SUFFIX&mode=MODE&arg=N[&count=C]  arm a fault for GETs whose path ends with SUFFIX:
     drop   close the connection after N bytes of the body (an interrupted download)
     flip   XOR the byte at body offset N with 0xff (a corrupted file; the size stays the same)
     slow   send at most N bytes per second
     status answer with HTTP status N and no body
     count = how many requests it applies to (default 1, -1 = until cleared)
  GET /__fault?clear=1   remove every armed fault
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
STATS = {"requests": 0, "binary_gets": 0, "binary_bytes": 0, "zst_gets": 0, "plain_gets": 0, "range_gets": 0,
         "faults_fired": 0}
FAULTS = []  # dicts: match, mode, arg, count


def take_fault(path):
    """The first armed fault matching path (its count is consumed), or None."""
    with LOCK:
        for f in FAULTS:
            if path.endswith(f["match"]) and f["count"] != 0:
                if f["count"] > 0:
                    f["count"] -= 1
                STATS["faults_fired"] += 1
                return dict(f)
    return None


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
        if p == "/__fault":
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
            one = lambda k, d=None: q.get(k, [d])[0]
            with LOCK:
                if one("clear"):
                    FAULTS.clear()
                else:
                    try:
                        f = {"match": one("match"), "mode": one("mode"), "arg": int(one("arg", "0")),
                             "count": int(one("count", "1"))}
                    except ValueError:
                        f = {}
                    if not f.get("match") or f.get("mode") not in ("drop", "flip", "slow", "status"):
                        log("GET /__fault bad request %s" % self.path)
                        return self._send(400, b"bad fault\n")
                    FAULTS.append(f)
                body = json.dumps(FAULTS).encode()
            log("GET /__fault %s" % self.path)
            return self._send(200, body, "application/json")
        fault = take_fault(p) if self.command == "GET" else None
        if fault and fault["mode"] == "status":
            log("%s %s %d (fault)" % (self.command, p, fault["arg"]))
            return self._send(fault["arg"], b"fault\n")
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
        log("%s %s %d bytes=%d%s%s" % (self.command, p, code, length, " range=" + rng if rng else "",
                                       " fault=%s:%d" % (fault["mode"], fault["arg"]) if fault else ""))
        if self.command == "HEAD":
            return
        if is_bin:
            with LOCK:
                STATS["zst_gets" if p.endswith(".zst") else "plain_gets"] += 1
                if start > 0:
                    STATS["range_gets"] += 1
        sent = 0
        chunk = 1 << 20
        if fault and fault["mode"] == "slow":
            chunk = max(1, fault["arg"] // 4)
        try:
            with open(fs, "rb") as f:
                f.seek(start)
                left = length
                pos = start
                while left > 0:
                    n = min(chunk, left)
                    if fault and fault["mode"] == "drop":
                        n = min(n, max(0, fault["arg"] - sent))
                        if n == 0:
                            log("%s %s dropped after %d bytes (fault)" % (self.command, p, sent))
                            self.close_connection = True
                            self.connection.shutdown(2)
                            break
                    buf = f.read(n)
                    if not buf:
                        break
                    if fault and fault["mode"] == "flip" and pos <= fault["arg"] < pos + len(buf):
                        b = bytearray(buf)
                        b[fault["arg"] - pos] ^= 0xFF
                        buf = bytes(b)
                    self.wfile.write(buf)
                    sent += len(buf)
                    left -= len(buf)
                    pos += len(buf)
                    if fault and fault["mode"] == "slow":
                        time.sleep(0.25)
        except (BrokenPipeError, ConnectionResetError, OSError):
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
