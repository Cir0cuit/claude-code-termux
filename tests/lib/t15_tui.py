#!/usr/bin/env python3
"""T15: the interactive TUI's background auto-update, end to end (UPD-5). Ported from the review's main1.py.

  python3 t15_tui.py --container NAME --outdir DIR --old OLD --new NEW --gw GATEWAY

The container (installed snapshot, OLD selected) is already running `t15-tui.sh hold`; DIR is its /out.
Steps (each check prints "  ok   - ..." or "  FAIL - ..."; exit status 0 = no FAIL):
  1  session A (OLD) reaches the prompt and gets an answer from the mock API
  2  A's background auto-updater downloads versions/NEW from the REAL release server by itself (no input)
  3  A shows "Update installed"; ~/.local/bin/claude is still our stub; the selection is unchanged while A runs;
     A's Bash tool rg/grep/find work through versions/termux/OLD
  4  session B (second terminal, A still open): the launcher adopts NEW, prunes pristine OLD, keeps the runnable
     copy OLD that A executes; B answers and its rg/grep/find work through versions/termux/NEW
  5  A (old) still answers and its rg/grep/find still work
  6  both closed: the next start prunes the runnable OLD; session C (NEW) answers and shows no update notice
Gotchas (from the review): wait for the update notice BEFORE any tool prompt (auto mode's classifier dialog blocks
the updater with a mock API); dismiss "Make auto mode your default" (Down, Enter); no `(.|\\n)*` in wait().
"""
import argparse, json, os, re, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tui_driver import Session, docker_rc, docker_sh  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument("--container", required=True)
ap.add_argument("--outdir", required=True)
ap.add_argument("--old", required=True)
ap.add_argument("--new", required=True)
ap.add_argument("--gw", required=True)
ap.add_argument("--update-timeout", type=int, default=900)
A = ap.parse_args()
C, OUT, OLD, NEW = A.container, A.outdir, A.old, A.new
FAILS = 0
BASHCMD = ("RUNBASH:type rg | head -4; echo ---; rg -n needle-alpha . ; echo rg=$?; grep -rn needle-alpha . ; "
           "echo grep=$?; find . -name hay.txt; echo find=$?")
HERE = os.path.dirname(os.path.abspath(__file__))


def log(msg):
    print("  .... %s %s" % (time.strftime("%H:%M:%S"), msg), flush=True)


def check(ok, what, detail=""):
    global FAILS
    if not ok:
        FAILS += 1
    print("  %s - %s%s" % ("ok  " if ok else "FAIL", what, (" :: " + detail) if detail else ""), flush=True)
    return ok


def snap(label):
    s = docker_sh(C, "snap")
    open("%s/snap-%s.txt" % (OUT, label), "w").write(s)
    st = {"sel": "", "pristine": set(), "runnable": set(), "stub": "", "procs": []}
    for line in s.splitlines():
        if line.startswith("sel="):
            st["sel"] = line[4:]
        elif line.startswith("pristine "):
            st["pristine"].add(line.split()[1])
        elif line.startswith("runnable "):
            st["runnable"].add(line.split()[1])
        elif line.startswith("stub "):
            st["stub"] = line.split()[1]
        elif line.startswith("proc "):
            st["procs"].append(line.split(None, 2)[2])
    return st


def results():
    try:
        return [json.loads(l) for l in open(OUT + "/results.jsonl")]
    except OSError:
        return []


def dialogs(sess, label):
    """answer the dialogs a mock API run can show; True if one was handled"""
    scr = sess.screen()
    if re.search(r"Make auto mode your default", scr):
        sess.dump(label + "-automode-default")
        sess.send("\x1b[B")
        time.sleep(0.4)
        sess.send("\r")
        time.sleep(1)
        return True
    if re.search(r"Auto mode can't check actions", scr):
        sess.dump(label + "-automode-dialog")
        sess.send("\x1b[Z")  # shift+Tab: leave auto mode (the mock has no server-side classifier)
        time.sleep(1.5)
        return "resend"
    if re.search(r"Do you want to proceed|❯ 1\. Yes", scr):
        sess.dump(label + "-permission")
        sess.send("\r")
        time.sleep(1)
        return True
    return False


def run_tool(sess, label):
    """send the RUNBASH prompt, answer dialogs, return the tool result text"""
    n = len(results())
    sess.say(BASHCMD)
    end = time.time() + 90
    while time.time() < end and len(results()) <= n:
        if dialogs(sess, label) == "resend":
            sess.say(BASHCMD)
        time.sleep(0.3)
    sess.wait(r"TOOLDONE-\d+", 30)
    time.sleep(0.5)
    sess.dump(label)
    r = results()
    return r[-1]["content"] if len(r) > n else None


def pong(sess, n_before, version, timeout=60):
    end = time.time() + timeout
    rx = r"PONG-\d+ \(%s\)" % re.escape(version)
    while time.time() < end:
        dialogs(sess, "pong")
        if len(re.findall(rx, sess.text())) > n_before:
            return True
        time.sleep(0.3)
    return False


def tool_ok(res, version):
    return bool(res) and "rg=0" in res and "grep=0" in res and "find=0" in res and "versions/termux/" + version in res


def start(tag, version, timeout=60):
    s = Session(tag, C, OUT, ["run", tag])
    ok = s.wait(r"Claude Code v%s" % re.escape(version), timeout)
    check(ok, "%s: TUI header shows v%s" % (tag, version), "" if ok else s.text()[-500:])
    s.wait(r"❯", 30)
    dialogs(s, "start")
    s.dump("1-start")
    return s


mock = subprocess.Popen([sys.executable, "-I", HERE + "/mock_tui.py", "--outdir", OUT],
                        stdout=subprocess.DEVNULL, stderr=open(OUT + "/mock.stderr", "w"))
sessions = []
try:
    for _ in range(100):
        if os.path.exists(OUT + "/port"):
            break
        time.sleep(0.1)
    port = open(OUT + "/port").read().strip()
    open(OUT + "/mock_url", "w").write("http://%s:%s\n" % (A.gw, port))
    log("mock API on port %s; container %s; OLD=%s NEW=%s" % (port, C, OLD, NEW))
    open(OUT + "/prep.log", "w").write(docker_sh(C, "prep"))
    s0 = snap("0-before")
    check(s0["sel"] == OLD and NEW not in s0["pristine"], "start state: %s selected, no %s on disk" % (OLD, NEW),
          repr(s0))

    # 1
    t0 = time.time()
    a = start("A", OLD)
    sessions.append(a)
    a.say("ping one")
    check(pong(a, 0, OLD), "A: prompt answered by the mock as client %s" % OLD)

    # 2
    seen = None
    while time.time() - t0 < A.update_timeout:
        if docker_rc(C, "have", NEW) == 0:
            seen = time.time() - t0
            break
        dialogs(a, "waiting")
        time.sleep(2)
    check(seen is not None, "A: the background auto-updater downloaded versions/%s by itself" % NEW,
          "%.0f s after the TUI started" % seen if seen else "not within %d s" % A.update_timeout)
    # 3
    m = a.wait(r"Update installed[^\n]*", 120)
    check(m, "A: the screen shows the update notice", m.group(0).strip() if m else a.screen()[-400:])
    a.dump("3-update-installed")
    s1 = snap("1-after-download")
    check(s1["sel"] == OLD, "selection still %s while A runs (the switch happens at the next start)" % OLD, s1["sel"])
    check(s1["stub"] == "ours", "~/.local/bin/claude is still our stub (regular file)", s1["stub"])
    ra = run_tool(a, "2-tool")
    check(tool_ok(ra, OLD), "A (update downloaded, not restarted): Bash rg/grep/find work via versions/termux/%s" % OLD,
          repr(ra)[:300])

    # 4
    b = start("B", NEW, 240)
    sessions.append(b)
    s2 = snap("2-B-started-A-alive")
    check(s2["sel"] == NEW, "selection switched to %s" % NEW, s2["sel"])
    check(OLD not in s2["pristine"], "pristine %s pruned" % OLD)
    check(OLD in s2["runnable"], "runnable copy %s kept while session A executes it" % OLD)
    b.say("ping two")
    check(pong(b, 0, NEW), "B: prompt answered by the mock as client %s" % NEW)
    rb = run_tool(b, "2-tool")
    check(tool_ok(rb, NEW), "B: Bash rg/grep/find work via versions/termux/%s" % NEW, repr(rb)[:300])

    # 5
    n_old = len(re.findall(r"PONG-\d+ \(%s\)" % re.escape(OLD), a.text()))
    a.say("ping three")
    check(pong(a, n_old, OLD), "A (old session, after B switched): still answers a prompt")
    ra2 = run_tool(a, "5-tool-after-switch")
    check(tool_ok(ra2, OLD), "A (old session, after B switched): rg/grep/find still work via versions/termux/%s" % OLD,
          repr(ra2)[:300])
    a.dump("6-final")
    b.dump("6-final")

    # 6
    check(b.close(), "B closes on Ctrl-C Ctrl-C")
    check(a.close(), "A closes on Ctrl-C Ctrl-C")
    snap("3-both-closed")
    out = docker_sh(C, "cmd", "claude", "--version")
    check(NEW + " (Claude Code)" in out, "claude --version -> %s" % NEW, out.strip()[-200:])
    s4 = snap("4-after-next-start")
    check(OLD not in s4["runnable"], "runnable copy %s pruned at the first start after A exited" % OLD)
    check(OLD not in s4["pristine"], "no pristine %s left" % OLD)
    c = start("C", NEW)
    sessions.append(c)
    c.say("ping four")
    check(pong(c, 0, NEW), "C: prompt answered as client %s" % NEW)
    time.sleep(22)  # C's own update check runs ~10 s after the start
    c.dump("2-after-update-check")
    check(not re.search(r"Update installed|Auto-update failed|update available", c.screen(), re.I),
          "C: no update notice or failure after its own update check")
    check(c.close(), "C closes")
    snap("5-end")
except Exception as e:  # a driver error is a failure, never a pass
    check(False, "driver error: %s: %s" % (type(e).__name__, e))
finally:
    for s in sessions:
        if s.alive():
            s.close()
    mock.terminate()
print("# T15 driver: %d failed" % FAILS, flush=True)
sys.exit(1 if FAILS else 0)
