# Test suite

Docker-based integration tests for claude-code-termux (see also [docs/DESIGN.md](../docs/DESIGN.md#tests)). They
run the real installer and the real Claude Code binary inside the official Termux Docker image
(`termux/termux-docker`, bionic userland, no proot), on any x86_64 Linux host with Docker.

```sh
tests/run.sh                    # all default tests (T01-T12, T14, T16-T22) on x86_64 (~6 min on a 4-core VM + one-time base build)
tests/run.sh --offline          # the default set without the "network" tests (T02, T03, T22)
tests/run.sh T01 T05            # selected tests (also: t1, 5, T5)
tests/run.sh T13                # aarch64 smoke under qemu (T01 + T02 on the arm64 image), slow
tests/run.sh --arch aarch64     # the default set on the arm64 image (needs qemu binfmt on the host)
tests/run.sh T15                # opt-in: interactive TUI background auto-update (needs pyte + the real server)
tests/run.sh --list             # list tests (id, set, tags, description)
tests/run.sh --keep T07         # keep containers + the installed snapshot image for inspection
tests/run.sh --rebuild-base     # rebuild the cached base snapshot
```

Output: one `PASS/FAIL/SKIP` line per test and a summary; exit status 0 only if no selected test failed
(1 = a test failed, 2 = harness/usage error; a skipped test does not fail the run). A sub-check that cannot run in
the current environment (qemu, no cross compiler, no zstd...) prints `  SKIP - <what>: <why>`; `run.sh` counts them
per test and lists all of them after the summary, so nothing is skipped silently. Per-test logs and artefacts are in `tests/.out/<run-id>/`
(`tests/.out/latest` points at the last run): `<test>.log` is the full transcript (every assertion is a
`  ok   - ...` or `  FAIL - ...` line), `<test>/<container>/` holds each container's captured command output
(`*.log`, with stdout/stderr/rc), the e2e mock API transcripts, etc. `tests/.out/` and `tests/.cache/` are
git-ignored.

CI (`.github/workflows/ci.yml`): every push and pull request runs the lint job only (a pinned shellcheck,
`tools/build.sh --check`, `bash -n install.sh`). This suite is not part of CI and has not been run on GitHub's
runners: run it locally.

Host requirements: bash, Docker, Python 3 (stdlib only: the mock Anthropic API and the release mirror run on the
host), curl, sha256sum, flock, and a C compiler for the fake version binaries (`gcc` for x86_64,
`aarch64-linux-gnu-gcc` for `--arch aarch64`; without one the sub-checks that need fakes SKIP visibly).
Optional: `zstd` (the mirror's `claude.zst` files are then compressed locally; without it they are downloaded once
from upstream, ~150 MB per version and platform); the Python module `pyte` for T15 only (`pip install pyte`; not
vendored, T15 SKIPs without it). Inside Termux the tests use only bash and the bootstrap tools (plus `git` and
`strace`, installed into the base snapshot for the git-hook and daemon-spawn checks). The suite does not use real
Anthropic credentials: Claude talks to a local mock API with a fake key.

## Configuration (environment)

| variable | default | meaning |
|---|---|---|
| `CCT_TEST_IMAGE_BASE` | `termux/termux-docker` | image repository; tags `:x86_64` / `:aarch64`. Docker Hub is rate-limited, e.g. use `mirror.gcr.io/termux/termux-docker` |
| `CCT_TEST_CA_BUNDLE` | unset | CA bundle file for TLS-intercepting CI sandboxes: mounted over Termux's `$PREFIX/etc/tls/cert.pem` and at `/ca-bundle.crt`, exported as `NODE_EXTRA_CA_CERTS`/`SSL_CERT_FILE` in the containers, used by host-side downloads. Real phones do not need this. |
| `CCT_TEST_CACHE` | unset | directory with pre-downloaded releases, either flat (`claude-<ver>-linux-<x64\|arm64>`, `manifest-<ver>.json`) or in mirror layout (`<ver>/manifest.json`, `<ver>/<platform>/claude`). Missing files are downloaded from `downloads.claude.ai` into `tests/.cache/downloads/` (checksum-verified) and reused by later runs. |
| `CCT_TEST_VERSIONS` | discovered | `"OLD NEW"` pair for install/update tests. Default: `NEW` = upstream `latest`, `OLD` = upstream `stable` if it is older than `latest`, else `2.1.330`; if upstream cannot be reached, `2.1.330 2.1.333`. `NEW` should be the real upstream latest because Claude's own commands talk to the real release server: `claude update` (T02) and the `claude install` that ends a bare `install.sh` (T01), which downloads the real latest when the mirror's `latest` is older. The harness warns when they differ. |
| `CCT_TEST_PHONE_FS` | `1` | phone filesystem fixture: `/bin -> /system/bin` (Android >= 9) and a fake `/system/bin/getprop` (time zone `Europe/Berlin`, SDK 34, 64-bit ABI list; inside a container `CCT_FAKE_ABILIST64=` empties the list and `CCT_FAKE_TZ=GMT+03:00` changes the reported time zone), created as root before the container drops to uid 1000 |
| `CCT_TEST_PHONE_ENV` | `1` | export what the Termux app exports: `TERMUX_VERSION=0.118.3` and `LD_PRELOAD=$PREFIX/lib/libtermux-exec-ld-preload.so` (bionic termux-exec) |
| `CCT_TEST_SECCOMP` | `tests/seccomp/android14-arm64eq-nolink.json` | seccomp profile for T12 |
| `CCT_TEST_INSTALLED_IMAGE` | unset | use this image instead of building the per-run "installed" snapshot (debugging, or a prototype) |
| `CCT_TEST_NONTERMUX_IMAGE` | `public.ecr.aws/docker/library/debian:stable-slim` | non-Termux image for the T10 refusal |
| `CCT_TEST_CACHE_DIR` | `tests/.cache` | where downloads and locks live |
| `CCT_TEST_GATEWAY` | docker bridge gateway | address under which containers reach the host's mirror and mock API |
| `CCT_TEST_UPSTREAM` | `https://downloads.claude.ai/claude-code-releases` | release server for discovery/downloads |
| `CCT_T01_RERUN_MAX` | `60` | seconds allowed for the second (idempotent) install in T01 |
| `CCT_TEST_ZST` | `1` | `0`: the mirror serves no `claude.zst`/`manifest.zst.json` (compressed-path checks SKIP) |
| `CCT_TEST_CC_X86_64` / `CCT_TEST_CC_AARCH64` | `gcc` / `aarch64-linux-gnu-gcc` | compilers for `fixtures/fake.c` |
| `CCT_TEST_PYTHON` | `python3` | interpreter for the T15 TUI driver (must be able to `import pyte`) |

Example for a TLS-intercepting sandbox with a local cache:

```sh
CCT_TEST_IMAGE_BASE=mirror.gcr.io/termux/termux-docker CCT_TEST_CA_BUNDLE=/path/ca-bundle.crt \
CCT_TEST_CACHE=/path/cache tests/run.sh
```

## How it works

- **Local release mirror.** `lib/mirror_server.py` serves a directory with the layout of
  `downloads.claude.ai/claude-code-releases` (`latest` = NEW, `stable` = OLD, `<ver>/manifest.json`,
  `<ver>/<platform>/claude` symlinked into the cache, `<ver>/manifest.zst.json` + `<ver>/<platform>/claude.zst` in
  the upstream shape, plus `install.sh` for curl|bash and self-update tests). The installer is pointed at it with
  `CLAUDE_TERMUX_DOWNLOAD_BASE`, so tests do not download 400 MB per install, and installs take the compressed path
  like phones do (zstd is in the Termux bootstrap). It supports HTTP ranges and exposes `GET /__stats` (download
  counters: all binaries, `claude.zst`, plain `claude`, resumed range requests) and `GET /__fault?match=SUFFIX&mode=
  drop|flip|slow|status&arg=N[&count=C]` (an interrupted connection, a flipped byte, a throttled transfer, an HTTP
  error; `?clear=1` removes them) for the download tests. The mirror tree lives in
  `tests/.cache/mirror-<run>` (removed at the end), never under `tests/.out`, so log uploads contain no binaries.
  Claude's *own* updater cannot be redirected: T02/T03/T15 download from the real release server.
- **Fake version binaries.** `fixtures/fake.c` is compiled on the host (cached in `tests/.cache/fakes/`) into tiny
  glibc ELFs that behave like a good release (`good-<ver>`) or fail one specific gate step (SIGSYS in the embedded
  rg, crash in `--init-only`, crash only when a hook makes it start a child process, hang, SIGKILL of itself; `good-99.0.6`
  is a good build of the version the hanging fake claims). They are
  mounted at `/fakes`; the adopt step rewrites their interpreter like the real binary's. They make gate, pin and
  launcher tests run in milliseconds. With `CCT_FAKE_LOG=FILE` in its environment a fake appends
  `version|cwd|args` to FILE on every start; with `CCT_FAKE_INSTALL_SLEEP=N` a good fake's `install` takes N
  seconds. One good fake is also served by the mirror as release `90.0.4`
  (`CCT_FAKE_RELEASE` in the containers), so a test can run the complete installer, including its final
  `claude install`, against it.
- **Tags.** `network`: needs the real release server (SKIP when it cannot be reached or its `latest` is not NEW);
  `upstream`: the test's `claude install` talks to the real server without downloading (SKIP when upstream `latest`
  is known and is not NEW). `--offline` leaves out the `network` tests.
- **Snapshots.** `tests-cct-base:<arch>` = pristine image + Termux second-stage bootstrap + `glibc-repo`, `glibc`,
  `termux-exec-glibc` (+ git, strace). Built once and cached across runs (rebuilt when the pristine image or the
  setup scripts change). `tests-cct-installed:<arch>-<run>` = base + `install.sh OLD` from the mirror, built once per
  run and removed at the end. T01 always starts from the truly pristine image (the installer runs apt itself).
- **Containers.** termux-docker's entrypoint re-execs through `su ... env -i`, so `docker run -e` does not reach the
  test; the host writes `/out/env.sh` per container instead (sourced by `container/lib.sh`). Mounts: `/repo` (repo,
  read-only), `/t` (this directory, read-only), `/out` (per-container output dir). Tests run as uid 1000 like the
  Termux app user (pkg/apt and `--dangerously-skip-permissions` refuse root).
- **Mock Anthropic API.** `lib/mock_anthropic.py` replays scripted tool calls (`scenarios/*.json`) and records
  every tool result; `lib/check.py` asserts them. With the four "disable" variables Claude makes no other request.
- **Probes.** `container/probes/*.sh` run as a `SessionStart` hook of `claude --init-only` (`run_hook` in
  `container/lib.sh`). They read the environment the launcher handed to Claude from `/proc/<pid>/environ`, start
  children with what Claude hands down, or hold a Claude process alive (in-use protection). They replace Bun preload
  scripts, which Claude Code ignores since 2.1.339.

## Tests

| id | what it proves |
|---|---|
| T01 | From a pristine image, `install.sh` (no arguments, no channel in Claude's settings = latest) installs the deps, the payload, stubs and glue exactly as the on-disk layout in docs/DESIGN.md says, taking the compressed download (`claude.zst` fetched, plain file not); the pristine binary is byte-identical to the release; the installer announces the release check (`Checking the Claude Code release (latest)...`) and records `CCT_PRELOAD_MODE='dual'`; `.selected`/mtime rules; `claude --version`; `claude doctor` says "Running: native" from `versions/termux/<v>`; the launcher exports the dual-libc `LD_PRELOAD` (literal `$LIB`), `TERMUX_VERSION`, `USER`, `TMPDIR`, `PREFIX`, epoll flag, `TZ` from getprop, `~/.local/bin` in PATH - also when all of them are removed from the environment first - and keeps inherited values; `claude-termux status/doctor/version` work (doctor: the Android linker loads the dual preload, Claude can start child processes); a second run downloads nothing, changes nothing and is fast. Tag `upstream`. |
| T02 | (tag `network`) `claude update` (Claude's own updater) from OLD reports success; the stubs stay (externally managed launcher, U6); the next launch adopts the new version; old pristine and old runnable copy are pruned; second update says "up to date"; doctor native. |
| T03 | (tag `network`) `install.sh NEW` over OLD, then `claude install OLD` (downgrade through Claude): the next launch runs OLD and keeps running it; NEW is pruned. |
| T04 | Default-arguments end-to-end run (no `--tools`) against the mock API in phone env: Bash snapshot defines `grep`/`find`/`rg` as functions that re-exec the binary (`exec -a ugrep/bfs/rg`), all three work; `#!/usr/bin/env` and `#!/bin/sh` scripts, `/usr/bin/env`, `sh -c`; git pre-commit hook; PreToolUse hook (env-shebang script); nested `claude --version` sees the dual preload and `~/.local/bin` in PATH. Second run with `--tools Bash,Read,Write,Edit,Grep,Glob`: Grep/Glob/Read/Edit tools and `rg`. |
| T05 | Start-up gate: three fake newer versions (non-ELF script exiting 139, truncated ELF, real binary under a wrong version name) are each marked `.bad` once with one warning; the current version keeps running; `.bad` mtime = pristine mtime; bad pristine files are kept; the next launch takes the fast path (`bash -x` trace shows no `adopt`); `claude-termux status` lists them; `claude-termux retry` re-tests; a changed bad file is re-tested; stale markers are pruned. Fake binaries that pass `--version` but die later are each marked bad with the reason of the failing step, one warning, selection unchanged, next start silent: SIGSYS in the embedded rg (step b), SIGSEGV in `--init-only` (c), a crash only when `--init-only` has to start a child process (c, `process spawn (hook)`), a hang (timeout); a version killed by SIGKILL before the timeout, twice, is NOT marked bad ("killed by the system ... will run again at the next start"). Ctrl-C (SIGINT to the start's process group) during a hanging check: exit 130 at once, nothing on stderr, no marker, temp copy, lock, gate directory or process left. A pristine file that is replaced while its predecessor is being checked gets its own check (the marker carries the mtime of the tested copy, LAU-5). `claude-termux doctor` fails with `Claude Code can start child processes: the test crashed` for a selected version that cannot spawn. |
| T06 | A new version appears and 3 launches start at once: all exit 0 with a valid version, at most one in-flight copy at any time, one runnable copy, no temp files or lock left, next launch runs the new version and the old copy is pruned. strace: `.selected` is written by renaming `.selected.tmp.<pid>`, never opened for writing (SKIP under qemu). |
| T07 | Self-heal: `~/.local/bin/claude` replaced by a symlink (official-installer layout) or deleted is rewritten as our stub; a foreign regular file there is left alone; removed `$PREFIX/glibc/etc/resolv.conf` restored by the launcher, removed `$PREFIX/glibc/bin/sh` restored by `claude-termux repair`; a dangling bionic preload link is repaired; with the termux-exec libraries gone the launcher drops `LD_PRELOAD` and warns, and bionic children still start (G9); a missing glibc loader gives an actionable error. A dual preload the Android linker cannot load (simulated with a glibc library in place of the bionic one): doctor FAILs with the linker's message, the start-up check runs without the preload and marks nothing bad, `repair` and the installer warn and write `CCT_PRELOAD_MODE='off'`, status says `preload: OFF`, the launcher exports no `LD_PRELOAD`; once the library is back, doctor says so and `repair` switches to `dual` again. |
| T08 | A long-running OLD process (held by a preload probe) keeps `versions/termux/OLD` through adoption of NEW and an explicit `claude-termux prune`; after it exits the copy is pruned. Under qemu the in-use checks SKIP (`/proc/<pid>/exe` is the qemu binary there). |
| T09 | Manifest of `$PREFIX` and `$HOME` before install vs. after `claude-termux uninstall` (only `versions/` and empty dirs may remain) and after `uninstall --purge` (nothing of ours); `~/.claude` and `~/.claude.json` user data untouched; glibc stays installed; reinstall reuses the pristine file, reinstall after purge downloads again; the leftovers of killed runs are removed by uninstall (installer stage directories, the private directory of a start-up check whose adopt is gone and of the doctor, a self-update download in `$PREFIX/tmp`; a stolen download lock; a download lock whose recorded pid now belongs to another process; partial downloads in the naming of release 0.1.0, `claude-<ver>-<platform>.<pid>[.zst]`, whose process is gone), while look-alike directories that are not ours, the directory of a live process and other files in `~/.claude/downloads` (also a 0.1.0-style file of a live process) stay; the lock of a running installer (pid + start time) is left alone with a message; a foreign npm-style `$PREFIX/bin/claude` symlink and a foreign regular `~/.local/bin/claude` are moved to `*.pre-claude-code-termux` (not written through) and restored by uninstall. |
| T10 | Refusals with explanations and nothing installed: uid 0, `TERMUX_VERSION=googleplay*`, a `termux.net` apt source, `arm`/`i686` (faked `dpkg --print-architecture`; 64-bit Android -> "install the 64-bit Termux app", a 32-bit-only Android with an empty `ro.product.cpu.abilist64` -> "cannot run here"), and a non-Termux Debian container (points to `claude.ai/install.sh`). |
| T11 | `claude --bg` against the mock API: the on-demand daemon is exec'ed through `~/.local/bin/claude` (strace), runs the runnable copy with the dual preload, `claude daemon status` = running, `claude daemon stop --any` stops it (status: not running). Under qemu: no strace, no `/proc/<pid>/exe` checks (SKIP), asserted through `claude daemon status`. |
| T12 | Under the emulated Android 14 app seccomp filter (arm64-equivalent syscall allowlist on x86_64, default SIGSYS, hard links EACCES): install from the base snapshot, `--version`, doctor, multicall `rg`, status; then the T04 default-arguments e2e. |
| T13 | (tag `network`) aarch64 (qemu-user) smoke: T01 and T02 on the arm64 Termux image. Separate target (not in the default set); SKIP if the host cannot run arm64 containers. |
| T14 | `tools/build.sh --check` passes on the host; `install.sh` passes `bash -n`; `cat install.sh \| bash -s -- --version/--help`; `sh install.sh` and `cat install.sh \| sh` exit 1 with the "needs bash" hint; an `install.sh` with one embedded file changed refuses (`installer is damaged`) and installs nothing; `curl -fsSL <mirror>/install.sh \| bash -s -- OLD` installs and prints its summary; `claude-termux self-update` from the mirror works; a download cut before its last line is refused, and an installer that exits 0 without installing the announced version is reported (`the update did not take effect`). |
| T15 | (opt-in, tag `network`, needs `pyte`) Interactive TUI driven through a pty (`lib/t15_tui.py`, `lib/tui_driver.py`, stateless mock `lib/mock_tui.py`): session A (OLD) gets its answer, its background auto-updater downloads NEW from the real server by itself and shows "Update installed"; the stub stays ours, the selection stays OLD while A runs, A's Bash rg/grep/find work; a second session B adopts NEW (pristine OLD pruned, runnable OLD kept for A) and works; A keeps working; after both exit the next start prunes OLD; a fresh session C shows no update notice. ~2 min + the download. |
| T16 | Pinning (fake binaries): `claude-termux use OLD` with NEW waiting pins OLD (`.pinned`, message), both pristine files stay, starts run OLD on the fast path, `status` shows `(pinned)` and `waiting`, `doctor` a note; a third version arrives: still OLD, the middle one pruned, the newest kept; `claude update`/`claude install X` print the pin note; `use 9.9.9` -> exit 1 + install hint; `unpin` adopts the newest waiting version (`not pinned` the second time); UPD-2: `use` of a version that only exists as an in-use runnable copy keeps NEW's pristine file, and so does a selection without a pin (`adopt --select`); the pinned version's own file written again does not cost the waiting version; a damaged pin marker (empty, or garbage with an escape sequence) fails closed: one warning, the selected version stays pinned, the marker is rewritten, its content is never printed; 8 concurrent starts x 25 rounds while pinned and new versions keep arriving print nothing on stderr (no `cannot take the lock`, no shell error); with a marker that is a directory `use` writes a real marker and `unpin` removes it (a dangling symlink as well); `install.sh --force` without a version (release directory given as a `file://` base, channel head = a fake) with an emptied marker keeps the pin: warning, marker rewritten, the downloaded version waits; `install.sh VERSION` removes the pin. |
| T17 | Installer downloads (base image, mirror faults): HOME on a 200 MB tmpfs with Termux's real `df` -> "not enough free storage", nothing installed; corrupt `claude.zst` -> warning + uncompressed fallback, correct sha, no leftovers; uncompressed file with a wrong checksum -> `does not match the checksum`, nothing left; a live installer lock -> refusal naming it; in one run a dropped connection, a curl error outside curl's network list (92) and a killed curl (137; a stand-in `curl`, `container/curl-shim.sh`) are each resumed (no fallback), and the same for a killed curl on the uncompressed file (fake release); a stalled connection (400 B/s, `CLAUDE_TERMUX_STALL_TIMEOUT=4`) is cut and resumed; five dropped attempts end with `the download was interrupted. Run the installer again to resume it.`, the partial file is kept and the next run prints `resuming at N MiB`; SIGHUP (twice, as when a session is closed) to the installer's process group during the download and during the manifest request: exit 129, lock and stage directory removed, partial file kept, no curl left (several trials: the old behaviour was a race); the same while the installer runs `claude install` (fake release whose `install` takes 120 s): the installer and that command end at once; SIGTERM to the installer alone leaves no curl behind; a SIGKILLed installer leaves `cct-<v>-<platform>.zst.part` and a curl that is still writing it: the next run ends that curl, then resumes; stale partials/stage dirs are removed, uninstall removes `cct-*`; a bare install with `autoUpdatesChannel: stable` installs and names stable; a temp copy orphaned by a killed adopt does not count against the free-space check (LAU-7, on the small tmpfs). Second container, pristine image (`t17-apt.sh`): an apt that cannot get the package lock (a stand-in `apt-get` printing apt's own lock errors: the real one waits 5 minutes) -> `another pkg/apt process is running`, nothing installed; a dead mirror in `sources.list` (`apt-get update` exits 0 all the same) -> the installer lets `pkg update` pick a live mirror and installs the runtime; mirror rotation (INS-5) with stand-ins `apt-get` and `pkg` that log their calls and print apt's real "Mirror sync in progress?" messages: a main mirror in the middle of a sync -> two `pkg --check-mirror update` picks announced `(1/3)`, `(2/3)`, runtime installed, exact call sequence; three bad picks -> exactly three `--check-mirror` calls, the final message with its `termux-change-repo` hint, exit 1, nothing installed; a failing third-party source -> no `--check-mirror` call; a lock reported by `apt-get update` -> no pkg call and no install attempt, the lock message; a pkg that answers `Unknown command` to `--check-mirror` -> one such call, no more; a pkg that may not choose (the failed mirror is the single mirror, or the only one of a group, chosen with `termux-change-repo`; `TERMUX_PKG_NO_MIRROR_SELECT`) -> no `--check-mirror` call, no announced pick, the final message; a single mirror (or group of one) A chosen while `sources.list` names another, syncing mirror B -> exactly one `--check-mirror` call, announced `(1/3)` naming B, pkg moves to A (which fails too), no second call, the final message, nothing installed. Mirror groups are symlinks to a group directory, as `termux-change-repo` makes them; the group of one also holds `.dpkg-old`, `.dpkg-new` and `~` leftovers; every plan except the mid-sync one (which needs the real update at its end) ends with failing actions, so an unforeseen extra call fails in place. |
| T18 | Security: a hostile project (`.claude/settings.json` with Setup + SessionStart hooks; a control run proves they fire) as cwd of `claude --version` with a pending update, of `claude-termux retry` and `repair`, and of a re-installation with `install.sh`: adoption works, no hook runs; the installer's own `claude install` step is started in `$HOME` (logged by the fake release). `uninstall --purge` with `XDG_STATE_HOME=$HOME` keeps a user's `~/claude`; relative `XDG_STATE_HOME`/`XDG_CACHE_HOME` are skipped with a message. |
| T19 | Launcher robustness (fake binaries): a selection dated 3 days in the future does not block an update (note once, later starts fast); adopt SIGKILLed during the gate -> the same start still runs the selection (rc 0); a `BASH_ENV` that prints does not reach stdout (fast and slow path) but is passed on to Claude; exported `BASHOPTS=failglob` and `POSIXLY_CORRECT=1` do not break adoption; a stray `RT/<ver>.bak` keeps the fast path fork-free (strace); `persist.sys.timezone` = `GMT+03:00` becomes `TZ=Etc/GMT-3` (inverted sign), `GMT+05:30` leaves TZ unset (DEV-3). |
| T20 | Phone features with the real Claude (stand-ins log the `termux-*` calls): all off by default; `notify on` without the Termux:API package or app explains and changes nothing; switched on, the plugin is in Claude's settings next to the user's own; a real prompt against the mock API takes and releases the wake lock and is notified with the project's name; `phone-hook` alone: two sessions share one lock, a dead or recycled pid does not keep it, JSON text is decoded and never executed, garbage and 200 kB on stdin are silent; `keys on` twice leaves one block, `off` restores the file byte for byte, a symlink is not touched; `off` and `uninstall` leave nothing in Claude's settings. |
| T21 | `rollback` without a record, with a pruned version (nobody to ask: exit 1), and of a version on the device; `use --yes` asks Claude's updater from `$HOME` and reports its failure; the question on a terminal; `prune` and `status` sizes; `dns`, `dns set`, `auto`, `reset` against a local name server (`lib/dns_server.py`); `self-update --check` with the same, a newer, an older and no release; `report` without the home directory. |
| T22 | (tag `network`) `use NEW --yes`, then `rollback --yes`: both download through `claude install` from the real release server and pin; a version that does not exist changes nothing. |

## Files

```
run.sh                 entry point (argument parsing, fixtures, per-test logs, summary)
lib/host.sh            host helpers: versions, mirror, mock API, docker runner, snapshots, cleanup
lib/mirror_server.py   local release mirror (stdlib)
lib/mock_anthropic.py  scriptable mock of the Anthropic Messages API (stdlib)
lib/check.py           asserts a mock API run
lib/mock_tui.py        stateless mock API for the interactive TUI (T15)
lib/tui_driver.py, lib/t15_tui.py   pty + pyte driver and the T15 scenario (host side)
fixtures/fake.c        fake "Claude" binaries (modes: good, crash in a given gate step, hang, self-kill)
cases/tNN-*.sh         host side of each test (register + test_TNN)
container/lib.sh       in-container env + assertion helpers (sourced by every container script)
container/tNN-*.sh     in-container part of each test
container/phone-root.sh, base-setup.sh, install-snapshot.sh, e2e.sh   fixtures
container/probes/*.sh  SessionStart hook probes (env, spawn, hold)
lib/dns_server.py      a UDP name server for T21
container/t15-tui.sh   container side of T15 (hold, prep, run, have, snap, cmd)
container/t17-apt.sh   second container of T17 (pristine image): the installer's package step
container/curl-shim.sh a stand-in for curl that fails the n-th download of the release file on purpose (T17)
scenarios/*.json       mock API scenarios (default-search, tools-search, bg-text)
seccomp/*.json         Android 14 app seccomp filter, arm64-equivalent, for Docker (+ variant with link/linkat EACCES)
```

The seccomp profiles were generated from AOSP bionic `android14-release` (`SYSCALLS.TXT` + `SECCOMP_*` lists) by
a script that is not part of this repository: the arm64 app allowlist mapped onto x86_64 syscall names, default action
`SCMP_ACT_TRAP`; runc needs `setuid/setgid/setgroups/openat2/faccessat2` after the filter is loaded, so those are
allowed too (see `t5_meta` in the JSON). Syscalls above libseccomp 2.5.5's table return ENOSYS instead of SIGSYS.

## Known limits of the container setup

The tests run on an x86_64 Linux kernel (or qemu-user for aarch64):

- No SELinux. T12 applies the Android 14 app seccomp list (arm64 allowlist mapped onto x86_64) and the hard-link
  denial; qemu-user refuses guest seccomp, so T13 runs unfiltered.
- aarch64 runs under qemu-user: qemu loads the ELF itself; signals, `/proc` and timing differ. `/proc/<pid>/exe` is the qemu binary and ptrace is missing, so the
  in-use (T08), daemon exe (T11) and strace checks (T06, T11, T19) SKIP there, listed in the summary.
  T13 takes ~4 min (+ ~10 min one-time arm64 base build).
- The phone environment is simulated: `TERMUX_VERSION`/`LD_PRELOAD` exported by `container/lib.sh`, `/bin` and
  `getprop` by `container/phone-root.sh`. The bionic linker is the image's Android 9 linker. `/proc` is fully
  readable, hidepid/netlink restrictions are absent, uid is 1000 ("system") instead of `u0_aNNN`.
- The Termux bootstrap second stage is run explicitly (`bash -l -c true`); the app does that on first start.
- The sandbox CA bundle (`CCT_TEST_CA_BUNDLE`) is a CI artefact; phones use Bun's bundled roots.
- T02/T03/T13/T15/T22 need network access to the real release server (Claude's updater cannot be pointed at the mirror);
  T11 relies on the daemon/background feature of the Claude version under test. T01 and the package step of T17
  install Termux packages with apt from Termux's own mirrors (T17 also lets `pkg update` choose one), also with
  `--offline`.
- Not covered by a test: the launcher's second `exec` after a prune race (LAU-1, needs a race), the 30 s limit of
  the small release requests, apt really waiting for a held package lock (T17 plays the failure with a stand-in),
  a real mirror in the middle of a sync and a real `pkg --check-mirror` pick after it (T17 plays both with
  stand-ins and apt's real messages; the "pick" of the successful case goes back to the image's own mirror),
  and Claude's updater replacing files with a wrong device clock other than through staged files (T19).
- Checks of races that the product used to lose only sometimes are repeated instead of forced: SIGHUP during the
  download (T17: 6 + 2 trials, 2 + 1 under qemu; the old installer left its lock behind in roughly every second
  trial) and concurrent starts while pinned (T16: 25 rounds of 8, 6 rounds under qemu). A regression there can pass
  a single run by luck (a few percent). Docker sometimes starts a container with SIGHUP ignored; the SIGHUP check
  starts the installer through `env --default-signal=HUP` for that reason and SKIPs where that is not available.
- The interactive TUI is covered only by the opt-in T15 (pty + mock API). No OAuth login, phantom-process killer,
  low-memory killer (T05/T19 simulate SIGKILLs) or 16 KB pages.
- Containers run `/repo/install.sh` from the live working tree: do not rebuild `install.sh` while a run is in
  progress, or one run tests two different installers. (A rebuild no longer breaks an installer that is already
  running: `tools/build.sh` replaces the file by rename, and the installer ends with an explicit `exit`, so bash
  never continues in a file that was replaced in place.)
