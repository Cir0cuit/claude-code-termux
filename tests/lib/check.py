#!/usr/bin/env python3
"""Summarise and assert an e2e run directory.  usage: check.py OUTDIR [--quiet]
Exit 0 if: every scripted tool_use got a tool_result, all expectations pass, final turn was served,
claude exited 0, and scenario.final_contains (optional) appears in the stream-json result."""
import json, os, sys

d = sys.argv[1]
quiet = "--quiet" in sys.argv
sc = json.load(open(os.path.join(d, "scenario.json")))


def rl(n):
    p = os.path.join(d, n)
    return [json.loads(l) for l in open(p)] if os.path.exists(p) else []


res = rl("results.jsonl")
reqs = rl("requests.jsonl")
conn = rl("connect.jsonl")
fails = []
expected_tools = []
for i, t in enumerate(sc["turns"]):
    tus = t.get("tool_use") or []
    tus = [tus] if isinstance(tus, dict) else tus
    for tu in tus:
        expected_tools.append((i, tu.get("label") or tu["name"]))
got = {(r["turn"], r.get("label") or r["name"]) for r in res}
for k in expected_tools:
    if k not in got:
        fails.append("no tool_result for turn %d %s" % k)
for r in res:
    tag = "%s#%d" % (r.get("label") or r["name"], r["turn"])
    status = {True: "PASS", False: "FAIL", None: "----"}[r["pass"]]
    if r["pass"] is False:
        fails.append("%s: %s" % (tag, "; ".join(r["failures"])))
    if not quiet:
        c = r["content"]
        print("[%s] %-18s is_error=%-5s %s" % (status, tag, r["is_error"], json.dumps(r["input"])[:120]))
        print("       -> " + (c[:600] + ("..." if len(c) > 600 else "")).replace("\n", "\n          "))
if not os.path.exists(os.path.join(d, "done")):
    fails.append("final scripted turn never served")
rc = open(os.path.join(d, "claude.rc")).read().strip() if os.path.exists(os.path.join(d, "claude.rc")) else "?"
if rc != str(sc.get("expect_rc", 0)):
    fails.append("claude rc=%s" % rc)
final = None
p = os.path.join(d, "claude.stdout")
if os.path.exists(p):
    for l in open(p, errors="replace"):
        try:
            o = json.loads(l)
        except Exception:
            continue
        if o.get("type") == "result":
            final = o
if sc.get("final_contains") and (not final or sc["final_contains"] not in str(final.get("result"))):
    fails.append("final result lacks %r" % sc["final_contains"])
if not quiet:
    eps = {}
    for q in reqs:
        k = "%s %s%s" % (q["method"], q["path"].split("?")[0], " (main)" if q.get("main") else "")
        eps[k] = eps.get(k, 0) + 1
    print("endpoints:", json.dumps(eps))
    for n in rl("notifications.jsonl"):
        print("task-notification before main turn %d: %s" % (n["turn"], " ".join(n["text"].split())[:300]))
    if conn:
        print("CONNECT targets:", sorted({c["target"] for c in conn}))
    if final:
        print("final result: is_error=%s num_turns=%s result=%r" % (final.get("is_error"), final.get("num_turns"),
                                                                    str(final.get("result"))[:200]))
    print("claude rc=%s  out=%s" % (rc, d))
print("OVERALL:", "PASS" if not fails else "FAIL")
for f in fails:
    print("  -", f)
sys.exit(0 if not fails else 1)
