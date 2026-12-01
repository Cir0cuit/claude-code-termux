#!/usr/bin/env python3
"""Stateless mock of the Anthropic Messages API for driving the INTERACTIVE Claude Code TUI.

Unlike tests/lib/mock_anthropic.py (turn counter, one scenario per run) the answer depends only on the last
user message, so any number of sessions / versions can talk to one instance:

  last user message has a tool_result            -> text  "TOOLDONE-<n>"
  last user text contains  RUNBASH:<command>      -> tool_use Bash {command}
  anything else                                   -> text  "PONG-<n> (<user-agent version>)"
  request without the Bash tool (side requests)   -> text  "mock side reply"

  python3 -I mock_tui.py --outdir DIR [--port 0]
Used by T15 (lib/t15_tui.py). Never needs or accepts real credentials.
Writes DIR/port, DIR/requests.jsonl (path, user-agent, main, last user text), DIR/results.jsonl (tool results).
"""
import argparse, itertools, json, os, re, signal, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--outdir", required=True)
ap.add_argument("--host", default="0.0.0.0")
ap.add_argument("--port", type=int, default=0)
A = ap.parse_args()
os.makedirs(A.outdir, exist_ok=True)
LOCK = threading.Lock()
IDS = itertools.count(1)
PENDING = {}  # tool_use_id -> command


def P(n):
    return os.path.join(A.outdir, n)


def jlog(name, obj):
    with LOCK, open(P(name), "a") as f:
        f.write(json.dumps(obj, ensure_ascii=False) + "\n")


def texts(content):
    if isinstance(content, str):
        return [content]
    out = []
    for c in content or []:
        if isinstance(c, dict):
            if c.get("type") == "text":
                out.append(c.get("text", ""))
            elif c.get("type") == "tool_result":
                out.extend(texts(c.get("content")))
    return out


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def _json(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("request-id", "req_mock_%d" % next(IDS))
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        jlog("requests.jsonl", {"t": time.time(), "method": "GET", "path": self.path,
                                "ua": self.headers.get("user-agent")})
        p = self.path.split("?")[0]
        if p.startswith("/v1/models"):
            m = {"type": "model", "id": "claude-opus-5-5", "display_name": "claude-opus-5-5",
                 "created_at": "2026-01-01T00:00:00Z"}
            if p.rstrip("/") == "/v1/models":
                return self._json(200, {"data": [m], "has_more": False, "first_id": m["id"], "last_id": m["id"]})
            return self._json(200, m)
        if p.startswith("/api/hello") or p == "/health":
            return self._json(200, {"message": "hello"})
        return self._json(404, {"type": "error", "error": {"type": "not_found_error", "message": "mock: no " + p}})

    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            req = json.loads(raw) if raw else {}
        except Exception:
            req = {}
        if not isinstance(req, dict):
            req = {}
        ua = self.headers.get("user-agent") or ""
        p = self.path.split("?")[0]
        names = {t.get("name") for t in (req.get("tools") or []) if isinstance(t, dict)}
        main = p == "/v1/messages" and "Bash" in names
        last = {}
        for m in reversed(req.get("messages") or []):
            if m.get("role") == "user":
                last = m
                break
        ltxt = "\n".join(texts(last.get("content")))
        jlog("requests.jsonl", {"t": time.time(), "method": "POST", "path": self.path, "ua": ua, "main": main,
                                "model": req.get("model"), "ntools": len(names), "last_user": ltxt[-600:]})
        if p == "/v1/messages/count_tokens":
            return self._json(200, {"input_tokens": max(1, len(raw) // 4)})
        if p != "/v1/messages":
            return self._json(404, {"type": "error", "error": {"type": "not_found_error", "message": "mock: no " + p}})
        k = next(IDS)
        stop = "end_turn"
        if not main:
            blocks = [{"type": "text", "text": "mock side reply"}]
        else:
            results = [c for c in (last.get("content") if isinstance(last.get("content"), list) else [])
                       if isinstance(c, dict) and c.get("type") == "tool_result"]
            mm = None
            for t in texts(last.get("content")) if not results else []:
                for mm in re.finditer(r"RUNBASH:(.+)", t):
                    pass
                if mm:
                    break
            if results:
                for c in results:
                    jlog("results.jsonl", {"t": time.time(), "ua": ua, "tool_use_id": c.get("tool_use_id"),
                                           "command": PENDING.get(c.get("tool_use_id")),
                                           "is_error": bool(c.get("is_error")),
                                           "content": "\n".join(texts(c.get("content")))})
                blocks = [{"type": "text", "text": "TOOLDONE-%d" % k}]
            elif mm:
                tid = "toolu_mock_%04d" % k
                cmd = mm.group(1).strip()
                PENDING[tid] = cmd
                blocks = [{"type": "tool_use", "id": tid, "name": "Bash",
                           "input": {"command": cmd, "description": "mock command"}}]
                stop = "tool_use"
            else:
                v = re.search(r"claude-cli/([0-9.]+)", ua)
                blocks = [{"type": "text", "text": "PONG-%d (%s)" % (k, v.group(1) if v else "?")}]
        if not req.get("stream"):
            return self._json(200, {"id": "msg_mock_%d" % k, "type": "message", "role": "assistant",
                                    "model": req.get("model", "mock"), "content": blocks, "stop_reason": stop,
                                    "stop_sequence": None,
                                    "usage": {"input_tokens": 10, "output_tokens": 5,
                                              "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}})
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("cache-control", "no-cache")
        self.send_header("request-id", "req_mock_%d" % k)
        self.send_header("connection", "close")
        self.end_headers()

        def sse(ev, data):
            self.wfile.write(("event: %s\ndata: %s\n\n" % (ev, json.dumps(data))).encode())
            self.wfile.flush()

        sse("message_start", {"type": "message_start", "message": {
            "id": "msg_mock_%d" % k, "type": "message", "role": "assistant", "model": req.get("model", "mock"),
            "content": [], "stop_reason": None, "stop_sequence": None,
            "usage": {"input_tokens": 10, "output_tokens": 1, "cache_creation_input_tokens": 0,
                      "cache_read_input_tokens": 0}}})
        for i, b in enumerate(blocks):
            if b["type"] == "text":
                sse("content_block_start", {"type": "content_block_start", "index": i,
                                            "content_block": {"type": "text", "text": ""}})
                sse("content_block_delta", {"type": "content_block_delta", "index": i,
                                            "delta": {"type": "text_delta", "text": b["text"]}})
            else:
                sse("content_block_start", {"type": "content_block_start", "index": i, "content_block": {
                    "type": "tool_use", "id": b["id"], "name": b["name"], "input": {}}})
                sse("content_block_delta", {"type": "content_block_delta", "index": i,
                                            "delta": {"type": "input_json_delta",
                                                      "partial_json": json.dumps(b["input"])}})
            sse("content_block_stop", {"type": "content_block_stop", "index": i})
        sse("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None},
                              "usage": {"output_tokens": 5}})
        sse("message_stop", {"type": "message_stop"})
        self.close_connection = True


SRV = ThreadingHTTPServer((A.host, A.port), H)
SRV.daemon_threads = True
signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=SRV.shutdown, daemon=True).start())
signal.signal(signal.SIGINT, lambda *_: threading.Thread(target=SRV.shutdown, daemon=True).start())
open(P("pid"), "w").write(str(os.getpid()))
open(P("port") + ".tmp", "w").write(str(SRV.server_address[1]))
os.replace(P("port") + ".tmp", P("port"))
try:
    SRV.serve_forever()
finally:
    SRV.server_close()
