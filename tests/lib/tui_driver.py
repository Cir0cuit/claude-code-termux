#!/usr/bin/env python3
"""Host-side pty driver for Claude Code's interactive TUI inside a Termux test container (T15).

  Session(name, container, outdir, argv)   one `docker exec -it` in its own pseudo-terminal (100x40), the output
                                           fed into a pyte screen; raw bytes in OUT/<name>.typescript
    .wait(regex, timeout)   -> match or None   (searches the current screen and the scrolled-off history)
    .send(text) / .say(line)                   type into the TUI / type a prompt and submit it
    .screen() / .text()     -> current screen / history + screen, as text;  .dump(label) -> OUT/<name>.<label>.screen.txt
    .alive() / .close()
  docker_sh(container, *args)  -> merged output of `bash /t/container/t15-tui.sh ARGS` run as the Termux user

Needs python3 and the module pyte (not vendored: pip install pyte). Ported from the review's driver; gotchas kept:
never use `(.|\\n)*` with re.S in wait() patterns (catastrophic backtracking starves the pty reader).
"""
import fcntl, os, pty, re, select, signal, struct, subprocess, termios, threading, time

import pyte

SCRIPT = "/t/container/t15-tui.sh"


def docker_sh(container, *args, timeout=600):
    r = subprocess.run(["docker", "exec", container, "/entrypoint.sh", "bash", SCRIPT, *args],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    return r.stdout.decode("utf-8", "replace")


def docker_rc(container, *args, timeout=60):
    return subprocess.run(["docker", "exec", container, "/entrypoint.sh", "bash", SCRIPT, *args],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=timeout).returncode


class Session:
    def __init__(self, name, container, outdir, argv, rows=40, cols=100):
        self.name, self.out = name, outdir
        self.scr = pyte.HistoryScreen(cols, rows, history=5000)
        self.stream = pyte.ByteStream(self.scr)
        self.raw = open("%s/%s.typescript" % (outdir, name), "wb")
        self.lock = threading.Lock()
        self.eof = False
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.execvp("docker", ["docker", "exec", "-it", "-e", "TERM=xterm-256color", container,
                                 "/entrypoint.sh", "bash", SCRIPT, *argv])
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        os.kill(self.pid, signal.SIGWINCH)
        self.t = threading.Thread(target=self._pump, daemon=True)
        self.t.start()

    def _pump(self):
        while True:
            try:
                r, _, _ = select.select([self.fd], [], [], 1.0)
                if not r:
                    continue
                d = os.read(self.fd, 65536)
            except OSError:
                d = b""
            if not d:
                self.eof = True
                return
            self.raw.write(d)
            self.raw.flush()
            with self.lock:
                self.stream.feed(d)

    def screen(self):
        with self.lock:
            return "\n".join(l.rstrip() for l in self.scr.display).rstrip() + "\n"

    def history(self):
        with self.lock:
            rows = []
            for line in self.scr.history.top:
                rows.append("".join(line[x].data for x in range(self.scr.columns)).rstrip())
            return "\n".join(rows) + "\n"

    def text(self):
        return self.history() + self.screen()

    def wait(self, regex, timeout=30, poll=0.25):
        rx = re.compile(regex)
        end = time.time() + timeout
        while True:
            m = rx.search(self.text())
            if m:
                return m
            if time.time() > end or self.eof:
                return rx.search(self.text())
            time.sleep(poll)

    def send(self, s):
        os.write(self.fd, s.encode() if isinstance(s, str) else s)

    def say(self, line, settle=0.4):
        self.send(line)
        time.sleep(settle)
        self.send("\r")

    def dump(self, label):
        p = "%s/%s.%s.screen.txt" % (self.out, self.name, label)
        open(p, "w").write(self.screen())
        return p

    def alive(self):
        if self.eof:
            return False
        try:
            pid, _ = os.waitpid(self.pid, os.WNOHANG)
            return pid == 0
        except ChildProcessError:
            return False

    def close(self, how="\x03\x03", wait=15):
        """ask the TUI to quit (Ctrl-C twice), then make sure the docker exec is gone"""
        try:
            for ch in how:
                self.send(ch)
                time.sleep(0.6)
        except OSError:
            pass
        end = time.time() + wait
        while time.time() < end and not self.eof:
            time.sleep(0.2)
        clean = self.eof
        if not self.eof:
            try:
                os.kill(self.pid, signal.SIGKILL)
            except OSError:
                pass
        try:
            os.waitpid(self.pid, 0)
        except OSError:
            pass
        return clean
