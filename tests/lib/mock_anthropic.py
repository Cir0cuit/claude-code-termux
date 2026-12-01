#!/usr/bin/env python3
"""Scriptable mock of the Anthropic Messages API for driving Claude Code offline.

Dependency-free (Python >= 3.8 stdlib only). Runs on the host or inside Termux (python pkg).

  python3 -I mock_anthropic.py --scenario S.json --outdir DIR [--host 0.0.0.0] [--port 0]

Writes into DIR:
  port          the bound port (written once listening; use --port 0 for a free port)
  server.log    human-readable log of every request / decision
  requests.jsonl  every HTTP request (method, path, headers subset, parsed JSON body)
  results.jsonl   every tool_result the client sent back, joined with the tool_use it answers
                  and the scenario's expectations (+ pass/fail)
  connect.jsonl   CONNECT requests (when the client is pointed at this server as HTTPS proxy)
  done            written when the scenario's final turn has been served

Shutdown: SIGTERM / SIGINT -> clean exit (pidfile DIR/pid removed). POST /__shutdown also works.

Scenario format: see README.md in this directory.
"""
import argparse, itertools, json, os, re, signal, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--scenario", required=True)
ap.add_argument("--outdir", required=True)
ap.add_argument("--host", default="0.0.0.0")
ap.add_argument("--port", type=int, default=0)
ap.add_argument("--connect", choices=["reject", "tunnel"], default="reject",
                help="what to do with CONNECT (proxy) requests: log+403 (default) or log+tunnel")
A = ap.parse_args()
os.makedirs(A.outdir, exist_ok=True)
SC = json.load(open(A.scenario))
TURNS = SC["turns"]
LOCK = threading.Lock()
IDS = itertools.count(1)
STATE = {"main_served": 0, "tool_use_index": {}}  # tool_use_id -> (turn_no, block)


def P(name):
    return os.path.join(A.outdir, name)


def jlog(name, obj):
    with LOCK, open(P(name), "a") as f:
        f.write(json.dumps(obj, ensure_ascii=False) + "\n")


def slog(msg):
    line = "%s %s" % (time.strftime("%H:%M:%S"), msg)
    with LOCK, open(P("server.log"), "a") as f:
        f.write(line + "\n")


def text_of(content):
    if isinstance(content, str):
        return content
    out = []
    for c in content or []:
        if isinstance(c, dict):
            if c.get("type") == "text":
                out.append(c.get("text", ""))
            elif "content" in c:
                out.append(text_of(c["content"]))
    return "\n".join(out)


def check(expect, result_text, is_error):
    """Return list of failure strings for one tool_result."""
    fails = []
    if not expect:
        return fails
    for s in expect.get("contains", []):
        if s not in result_text:
            fails.append("missing substring %r" % s)
    for s in expect.get("not_contains", []):
        if s in result_text:
            fails.append("unexpected substring %r" % s)
    for r in expect.get("regex", []):
        if not re.search(r, result_text, re.S | re.M):
            fails.append("regex not matched %r" % r)
    if "is_error" in expect and bool(is_error) != bool(expect["is_error"]):
        fails.append("is_error=%s expected %s" % (bool(is_error), expect["is_error"]))
    return fails


def is_main(req):
    """Main agent-loop request: has a tools list containing the scenario's marker tool (default Bash)."""
    names = {t.get("name") for t in (req.get("tools") or []) if isinstance(t, dict)}
    marker = SC.get("main_marker_tool", "Bash")
    return marker in names, names


def build_turn(turn, req, names):
    """Return list of content blocks and stop_reason for a scripted turn."""
    blocks = []
    if turn.get("text_before"):
        blocks.append({"type": "text", "text": turn["text_before"]})
    tus = turn.get("tool_use") or []
    if isinstance(tus, dict):
        tus = [tus]
    for tu in tus:
        name = tu["name"]
        if name not in names and not SC.get("allow_unknown_tools"):
            blocks.append({"type": "text",
                           "text": "MOCK: tool %s not offered by client; offered=%s" % (name, sorted(names))})
            slog("WARNING tool %s not in offered tools %s" % (name, sorted(names)))
            continue
        tid = "toolu_mock_%03d" % next(IDS)
        blocks.append({"type": "tool_use", "id": tid, "name": name, "input": tu.get("input", {})})
        STATE["tool_use_index"][tid] = {"turn": STATE["main_served"], "name": name,
                                        "input": tu.get("input", {}), "expect": tu.get("expect"),
                                        "label": tu.get("label")}
    has_tool = any(b["type"] == "tool_use" for b in blocks)
    if not has_tool:
        if "text" in turn:
            blocks.append({"type": "text", "text": turn["text"]})
        elif not blocks:
            blocks.append({"type": "text", "text": "MOCK-DONE"})
    return blocks, ("tool_use" if has_tool else "end_turn")


def record_results(req):
    msgs = req.get("messages") or []
    # tool_results live in the last user message
    for m in reversed(msgs):
        if m.get("role") == "user":
            last = m
            break
    else:
        return
    if not isinstance(last.get("content"), list):
        return
    for c in last["content"]:
        if not (isinstance(c, dict) and c.get("type") == "tool_result"):
            continue
        tid = c.get("tool_use_id")
        info = STATE["tool_use_index"].get(tid)
        if info is None or info.get("recorded"):
            continue
        info["recorded"] = True
        txt = text_of(c.get("content"))
        fails = check(info.get("expect"), txt, c.get("is_error"))
        rec = {"tool_use_id": tid, "turn": info["turn"], "label": info.get("label"), "name": info["name"],
               "input": info["input"], "is_error": bool(c.get("is_error")), "content": txt,
               "expect": info.get("expect"), "pass": (not fails) if info.get("expect") else None,
               "failures": fails}
        jlog("results.jsonl", rec)
        slog("RESULT %s %s is_error=%s pass=%s %s :: %s" % (tid, info["name"], rec["is_error"], rec["pass"],
                                                       fails, txt[:300].replace("\n", "\\n")))


class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def parse_request(self):
        ok = super().parse_request()
        # absolute-form request line (client sent plain-http request through us as HTTP proxy)
        if ok and self.command != "CONNECT" and "://" in self.path.split("?")[0]:
            from urllib.parse import urlsplit
            u = urlsplit(self.path)
            self.proxied_target = u.netloc
            self.path = u.path + ("?" + u.query if u.query else "")
        return ok

    def log_message(self, *a):
        pass

    def _hdrs(self):
        keep = ("user-agent", "x-app", "anthropic-beta", "anthropic-version", "content-type", "accept",
                "x-stainless-retry-count", "x-stainless-timeout", "host")
        h = {k: v for k, v in self.headers.items() if k.lower() in keep}
        for k, v in self.headers.items():  # note presence (not value) of credentials
            if k.lower() in ("x-api-key", "authorization"):
                h[k] = "<present len=%d>" % len(v)
        return h

    def _json(self, code, obj):
        b = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("request-id", "req_mock_%d" % next(IDS))
        self.send_header("content-length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def _body(self):
        n = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            return json.loads(raw) if raw else None
        except Exception:
            return {"_raw": raw[:2000].decode("latin-1")}

    def do_CONNECT(self):
        jlog("connect.jsonl", {"t": time.time(), "target": self.path, "headers": self._hdrs()})
        slog("CONNECT %s (%s)" % (self.path, A.connect))
        if A.connect == "reject":
            self.send_response(403)
            self.send_header("content-length", "0")
            self.end_headers()
            return
        import socket, select
        host, port = self.path.rsplit(":", 1)
        try:
            up = socket.create_connection((host, int(port)), timeout=15)
        except Exception as e:
            self.send_response(502); self.send_header("content-length", "0"); self.end_headers(); return
        self.send_response(200, "Connection established"); self.end_headers()
        socks = [self.connection, up]
        try:
            while True:
                r, _, x = select.select(socks, [], socks, 60)
                if x or not r:
                    break
                for s in r:
                    d = s.recv(65536)
                    if not d:
                        raise EOFError
                    (up if s is self.connection else self.connection).sendall(d)
        except Exception:
            pass
        up.close()
        self.close_connection = True

    def do_GET(self):
        jlog("requests.jsonl", {"t": time.time(), "method": "GET", "path": self.path, "headers": self._hdrs()})
        slog("GET %s" % self.path)
        p = self.path.split("?")[0]
        if p.startswith("/v1/models"):
            model = SC.get("model", "claude-opus-5-5")
            m = {"type": "model", "id": model, "display_name": model, "created_at": "2026-01-01T00:00:00Z"}
            if p.rstrip("/") == "/v1/models":
                return self._json(200, {"data": [m], "has_more": False, "first_id": model, "last_id": model})
            return self._json(200, m)
        if p.startswith("/api/hello") or p == "/health":
            return self._json(200, {"message": "hello"})
        return self._json(404, {"type": "error", "error": {"type": "not_found_error", "message": "mock: no " + p}})

    def do_POST(self):
        req = self._body()
        req_d = req if isinstance(req, dict) else {}
        p = self.path.split("?")[0]
        main, names = (is_main(req_d) if p == "/v1/messages" else (False, set()))
        jlog("requests.jsonl", {"t": time.time(), "method": "POST", "path": self.path, "headers": self._hdrs(),
                                "main": main, "tools": sorted(names), "body": req})
        if p == "/__shutdown":
            self._json(200, {"ok": True})
            threading.Thread(target=SRV.shutdown, daemon=True).start()
            return
        if p == "/v1/messages/count_tokens":
            n = len(json.dumps(req_d)) // 4
            slog("POST count_tokens -> %d" % n)
            return self._json(200, {"input_tokens": n})
        if p != "/v1/messages":
            slog("POST %s -> 404" % self.path)
            return self._json(404, {"type": "error", "error": {"type": "not_found_error", "message": "mock: no " + p}})
        with LOCK_TURN:
            if main:
                record_results(req_d)
                lastu = text_of((req_d.get("messages") or [{}])[-1].get("content"))
                if "<task-notification>" in lastu and lastu not in STATE.setdefault("notes", set()):
                    STATE["notes"].add(lastu)
                    jlog("notifications.jsonl", {"t": time.time(), "turn": STATE["main_served"],
                                                 "text": lastu[lastu.find("<task-notification>"):]})
                k = STATE["main_served"]
                if k < len(TURNS):
                    turn = TURNS[k]
                else:
                    # extra main turns happen e.g. when a background task finishes after the last scripted
                    # turn (claude injects a <task-notification> user message and resumes the loop).
                    # Default: repeat the final text so final_contains stays stable; logged as OVERFLOW.
                    dflt = TURNS[-1].get("text", "MOCK-OVERFLOW: scenario exhausted") if TURNS else "MOCK-DONE"
                    turn = {"text": SC.get("overflow_text", dflt)}
                    last = text_of((req_d.get("messages") or [{}])[-1].get("content"))
                    slog("OVERFLOW main request beyond scenario; last user content: %s" % last[:300].replace("\n", "\\n"))
                blocks, stop = build_turn(turn, req_d, names)  # tool_use_index records turn k (0-based)
                STATE["main_served"] += 1
                slog("MAIN turn %d/%d model=%s stream=%s tools=%d -> %s %s" % (
                    k + 1, len(TURNS), req_d.get("model"), req_d.get("stream"), len(names), stop,
                    json.dumps(blocks)[:300]))
                if k + 1 == len(TURNS):
                    open(P("done"), "w").write("served final turn\n")
            else:
                blocks = [{"type": "text", "text": SC.get("side_reply", "mock side reply")}]
                stop = "end_turn"
                last = text_of((req_d.get("messages") or [{}])[-1].get("content"))
                slog("SIDE request model=%s stream=%s tools=%s :: %s" % (
                    req_d.get("model"), req_d.get("stream"), sorted(names), last[:200].replace("\n", "\\n")))
        if req_d.get("stream"):
            self._stream(req_d, blocks, stop)
        else:
            self._json(200, {"id": "msg_mock_%d" % next(IDS), "type": "message", "role": "assistant",
                             "model": req_d.get("model", "mock"), "content": blocks, "stop_reason": stop,
                             "stop_sequence": None, "usage": {"input_tokens": 10, "output_tokens": 5,
                                                              "cache_creation_input_tokens": 0,
                                                              "cache_read_input_tokens": 0}})

    def _sse(self, ev, data):
        self.wfile.write(("event: %s\ndata: %s\n\n" % (ev, json.dumps(data))).encode())
        self.wfile.flush()

    def _stream(self, req, blocks, stop):
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("cache-control", "no-cache")
        self.send_header("request-id", "req_mock_%d" % next(IDS))
        self.send_header("connection", "close")
        self.end_headers()
        self._sse("message_start", {"type": "message_start", "message": {
            "id": "msg_mock_%d" % next(IDS), "type": "message", "role": "assistant",
            "model": req.get("model", "mock"), "content": [], "stop_reason": None, "stop_sequence": None,
            "usage": {"input_tokens": 10, "output_tokens": 1, "cache_creation_input_tokens": 0,
                      "cache_read_input_tokens": 0}}})
        self._sse("ping", {"type": "ping"})
        for i, b in enumerate(blocks):
            if b["type"] == "text":
                self._sse("content_block_start", {"type": "content_block_start", "index": i,
                                                  "content_block": {"type": "text", "text": ""}})
                t = b["text"]
                for j in range(0, max(len(t), 1), 40):
                    self._sse("content_block_delta", {"type": "content_block_delta", "index": i,
                                                      "delta": {"type": "text_delta", "text": t[j:j + 40]}})
            else:
                self._sse("content_block_start", {"type": "content_block_start", "index": i, "content_block": {
                    "type": "tool_use", "id": b["id"], "name": b["name"], "input": {}}})
                js = json.dumps(b["input"])
                for j in range(0, max(len(js), 1), 40):
                    self._sse("content_block_delta", {"type": "content_block_delta", "index": i,
                                                      "delta": {"type": "input_json_delta",
                                                                "partial_json": js[j:j + 40]}})
            self._sse("content_block_stop", {"type": "content_block_stop", "index": i})
        self._sse("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None},
                                    "usage": {"output_tokens": 5}})
        self._sse("message_stop", {"type": "message_stop"})
        self.close_connection = True


LOCK_TURN = threading.Lock()
SRV = ThreadingHTTPServer((A.host, A.port), H)
SRV.daemon_threads = True


def _stop(*_):
    threading.Thread(target=SRV.shutdown, daemon=True).start()


signal.signal(signal.SIGTERM, _stop)
signal.signal(signal.SIGINT, _stop)
open(P("pid"), "w").write(str(os.getpid()))
open(P("port") + ".tmp", "w").write(str(SRV.server_address[1]))
os.replace(P("port") + ".tmp", P("port"))
slog("listening on %s:%d scenario=%s turns=%d" % (A.host, SRV.server_address[1], A.scenario, len(TURNS)))
try:
    SRV.serve_forever()
finally:
    SRV.server_close()
    slog("shutdown")
    try:
        os.remove(P("pid"))
    except OSError:
        pass
