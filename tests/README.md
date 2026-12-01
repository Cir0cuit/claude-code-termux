# Test suite

Docker-based integration tests for claude-code-termux (SPEC sections 9 and 11). They run the real installer and
the real Claude Code binary inside the official Termux Docker image (`termux/termux-docker`, bionic userland, no
proot), on any x86_64 Linux host with Docker.

```sh
tests/run.sh                    # all default tests (T01-T12, T14) on x86_64 (~3 min on a 4-core VM + ~1 min one-time base build)
tests/run.sh T01 T05            # selected tests (also: t1, 5, T5)
tests/run.sh T13                # aarch64 smoke under qemu (T01 + T02 on the arm64 image), slow
tests/run.sh --arch aarch64 T04 # any test on the arm64 image (needs qemu binfmt on the host)
tests/run.sh --list             # list tests
tests/run.sh --keep T07         # keep containers + the installed snapshot image for inspection
tests/run.sh --rebuild-base     # rebuild the cached base snapshot
```

Output: one `PASS/FAIL/SKIP` line per test and a summary; exit status 0 only if every selected test passed
(1 = a test failed, 2 = harness/usage error). Per-test logs and artefacts are in `tests/.out/<run-id>/`
(`tests/.out/latest` points at the last run): `<test>.log` is the full transcript (every assertion is a
`  ok   - ...` or `  FAIL - ...` line), `<test>/<container>/` holds each container's captured command output
(`*.log`, with stdout/stderr/rc), the e2e mock API transcripts, etc. `tests/.out/` and `tests/.cache/` are
git-ignored.

Host requirements: bash, Docker, Python 3 (stdlib only: the mock Anthropic API and the release mirror run on the
host), curl, sha256sum, flock. Inside Termux the tests use only bash and the bootstrap tools (plus `git` and
`strace`, installed into the base snapshot for the git-hook and daemon-spawn checks). The suite does not use real
Anthropic credentials: Claude talks to a local mock API with a fake key.

## Configuration (environment)

| variable | default | meaning |
|---|---|---|
| `CCT_TEST_IMAGE_BASE` | `termux/termux-docker` | image repository; tags `:x86_64` / `:aarch64`. Docker Hub is rate-limited, e.g. use `mirror.gcr.io/termux/termux-docker` |
| `CCT_TEST_CA_BUNDLE` | unset | CA bundle file for TLS-intercepting CI sandboxes: mounted over Termux's `$PREFIX/etc/tls/cert.pem` and at `/ca-bundle.crt`, exported as `NODE_EXTRA_CA_CERTS`/`SSL_CERT_FILE` in the containers, used by host-side downloads. Real phones do not need this. |
| `CCT_TEST_CACHE` | unset | directory with pre-downloaded releases, either flat (`claude-<ver>-linux-<x64\|arm64>`, `manifest-<ver>.json`) or in mirror layout (`<ver>/manifest.json`, `<ver>/<platform>/claude`). Missing files are downloaded from `downloads.claude.ai` into `tests/.cache/downloads/` (checksum-verified) and reused by later runs. |
| `CCT_TEST_VERSIONS` | discovered | `"OLD NEW"` pair for install/update tests. Default: `NEW` = upstream `latest`, `OLD` = upstream `stable` if it is older than `latest`, else `2.1.330`; if upstream cannot be reached, `2.1.330 2.1.333`. `NEW` should be the real upstream latest because Claude's own commands talk to the real release server: `claude update` (T02) and the `claude install` that ends a bare `install.sh` (T01), which downloads the real latest when the mirror's `latest` is older. The harness warns when they differ. |
| `CCT_TEST_PHONE_FS` | `1` | phone filesystem fixture: `/bin -> /system/bin` (Android >= 9) and a fake `/system/bin/getprop` (time zone `Europe/Berlin`, SDK 34), created as root before the container drops to uid 1000 |
| `CCT_TEST_PHONE_ENV` | `1` | export what the Termux app exports: `TERMUX_VERSION=0.118.3` and `LD_PRELOAD=$PREFIX/lib/libtermux-exec-ld-preload.so` (bionic termux-exec) |
| `CCT_TEST_SECCOMP` | `tests/seccomp/android14-arm64eq-nolink.json` | seccomp profile for T12 |
| `CCT_TEST_INSTALLED_IMAGE` | unset | use this image instead of building the per-run "installed" snapshot (debugging, or a prototype) |
| `CCT_TEST_NONTERMUX_IMAGE` | `public.ecr.aws/docker/library/debian:stable-slim` | non-Termux image for the T10 refusal |
| `CCT_TEST_CACHE_DIR` | `tests/.cache` | where downloads and locks live |
| `CCT_TEST_GATEWAY` | docker bridge gateway | address under which containers reach the host's mirror and mock API |
| `CCT_TEST_UPSTREAM` | `https://downloads.claude.ai/claude-code-releases` | release server for discovery/downloads |
| `CCT_T01_RERUN_MAX` | `60` | seconds allowed for the second (idempotent) install in T01 |

Example for a TLS-intercepting sandbox with a local cache:

```sh
CCT_TEST_IMAGE_BASE=mirror.gcr.io/termux/termux-docker CCT_TEST_CA_BUNDLE=/path/ca-bundle.crt \
CCT_TEST_CACHE=/path/cache tests/run.sh
```

## How it works

- **Local release mirror.** `lib/mirror_server.py` serves a directory with the layout of
  `downloads.claude.ai/claude-code-releases` (`latest` = NEW, `stable` = OLD, `<ver>/manifest.json`,
  `<ver>/<platform>/claude` symlinked into the cache, plus `install.sh` for curl|bash and self-update tests). The
  installer is pointed at it with `CLAUDE_TERMUX_DOWNLOAD_BASE`, so tests do not download 400 MB per install. It
  supports HTTP ranges and exposes `GET /__stats` (download counter) so tests can prove that a re-run downloads
  nothing. Claude's *own* updater cannot be redirected: T02/T03 download from the real release server.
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
- **Probes.** `container/js/*.js` are Bun preload scripts (`BUN_OPTIONS=--preload`, honoured by the standalone
  binary) that print the environment the launcher handed to Claude, spawn children the way Claude does, or hold a
  Claude process alive (in-use protection).

## Tests

| id | what it proves |
|---|---|
| T01 | From a pristine image, `install.sh` (no arguments = latest) installs the deps, the payload, stubs and glue exactly as SPEC section 3 says; the pristine binary is byte-identical to the release; `.selected`/mtime rules; `claude --version`; `claude doctor` says "Running: native" from `versions/termux/<v>`; the launcher exports the dual-libc `LD_PRELOAD` (literal `$LIB`), `TERMUX_VERSION`, `USER`, `TMPDIR`, epoll flag, `TZ` from getprop, `~/.local/bin` in PATH; `claude-termux status/doctor/version` work; a second run downloads nothing, changes nothing and is fast. |
| T02 | `claude update` (Claude's own updater) from OLD reports success; the stubs stay (externally managed launcher, U6); the next launch adopts the new version; old pristine and old runnable copy are pruned; second update says "up to date"; doctor native. |
| T03 | `install.sh NEW` over OLD, then `claude install OLD` (downgrade through Claude): the next launch runs OLD and keeps running it; NEW is pruned. |
| T04 | Default-arguments end-to-end run (no `--tools`) against the mock API in phone env: Bash snapshot defines `grep`/`find`/`rg` as functions that re-exec the binary (`exec -a ugrep/bfs/rg`), all three work; `#!/usr/bin/env` and `#!/bin/sh` scripts, `/usr/bin/env`, `sh -c`; git pre-commit hook; PreToolUse hook (env-shebang script); nested `claude --version` sees the dual preload and `~/.local/bin` in PATH. Second run with `--tools Bash,Read,Write,Edit,Grep,Glob`: Grep/Glob/Read/Edit tools and `rg`. |
| T05 | Start-up gate: three fake newer versions (non-ELF script exiting 139, truncated ELF, real binary under a wrong version name) are each marked `.bad` once with one warning; the current version keeps running; `.bad` mtime = pristine mtime; bad pristine files are kept; the next launch takes the fast path (`bash -x` trace shows no `adopt`); `claude-termux status` lists them; `claude-termux retry` re-tests; a changed bad file is re-tested; stale markers are pruned. |
| T06 | A new version appears and 3 launches start at once: all exit 0 with a valid version, at most one in-flight copy at any time, one runnable copy, no temp files or lock left, next launch runs the new version and the old copy is pruned. |
| T07 | Self-heal: `~/.local/bin/claude` replaced by a symlink (official-installer layout) or deleted is rewritten as our stub; a foreign regular file there is left alone; removed `$PREFIX/glibc/etc/resolv.conf` restored by the launcher, removed `$PREFIX/glibc/bin/sh` restored by `claude-termux repair`; a dangling bionic preload link is repaired; with the termux-exec libraries gone the launcher drops `LD_PRELOAD` and warns, and bionic children still start (G9); a missing glibc loader gives an actionable error. |
| T08 | A long-running OLD process (held by a preload probe) keeps `versions/termux/OLD` through adoption of NEW and an explicit `claude-termux prune`; after it exits the copy is pruned. |
| T09 | Manifest of `$PREFIX` and `$HOME` before install vs. after `claude-termux uninstall` (only `versions/` and empty dirs may remain) and after `uninstall --purge` (nothing of ours); `~/.claude` and `~/.claude.json` user data untouched; glibc stays installed; reinstall reuses the pristine file, reinstall after purge downloads again. |
| T10 | Refusals with explanations and nothing installed: uid 0, `TERMUX_VERSION=googleplay*`, a `termux.net` apt source, `arm`/`i686` (faked `dpkg --print-architecture`), and a non-Termux Debian container (points to `claude.ai/install.sh`). |
| T11 | `claude --bg` against the mock API: the on-demand daemon is exec'ed through `~/.local/bin/claude` (strace), runs the runnable copy with the dual preload, `claude daemon status` = running, `claude daemon stop --any` stops it. |
| T12 | Under the emulated Android 14 app seccomp filter (arm64-equivalent syscall allowlist on x86_64, default SIGSYS, hard links EACCES): install from the base snapshot, `--version`, doctor, multicall `rg`, status; then the T04 default-arguments e2e. |
| T13 | aarch64 (qemu-user) smoke: T01 and T02 on the arm64 Termux image. Separate target (not in the default set); SKIP if the host cannot run arm64 containers. |
| T14 | `tools/build.sh --check` passes on the host; `install.sh` passes `bash -n`; `cat install.sh \| bash -s -- --version/--help`; `curl -fsSL <mirror>/install.sh \| bash -s -- OLD` installs and prints its summary; `claude-termux self-update` from the mirror works. |

## Files

```
run.sh                 entry point (argument parsing, fixtures, per-test logs, summary)
lib/host.sh            host helpers: versions, mirror, mock API, docker runner, snapshots, cleanup
lib/mirror_server.py   local release mirror (stdlib)
lib/mock_anthropic.py  scriptable mock of the Anthropic Messages API (stdlib)
lib/check.py           asserts a mock API run
cases/tNN-*.sh         host side of each test (register + test_TNN)
container/lib.sh       in-container env + assertion helpers (sourced by every container script)
container/tNN-*.sh     in-container part of each test
container/phone-root.sh, base-setup.sh, install-snapshot.sh, e2e.sh   fixtures
container/js/*.js      Bun preload probes (env, spawn, hold)
scenarios/*.json       mock API scenarios (default-search, tools-search, bg-text)
seccomp/*.json         Android 14 app seccomp filter, arm64-equivalent, for Docker (+ variant with link/linkat EACCES)
```

The seccomp profiles were generated from AOSP bionic `android14-release` (`SYSCALLS.TXT` + `SECCOMP_*` lists) by
the project's research harness: the arm64 app allowlist mapped onto x86_64 syscall names, default action
`SCMP_ACT_TRAP`; runc needs `setuid/setgid/setgroups/openat2/faccessat2` after the filter is loaded, so those are
allowed too (see `t5_meta` in the JSON). Syscalls above libseccomp 2.5.5's table return ENOSYS instead of SIGSYS.

## Known limits (container vs. phone)

Everything here runs on an x86_64 Linux kernel (or qemu-user for aarch64), not on Android:

- No SELinux, no real Android seccomp: T12 emulates the app seccomp list and the hard-link denial only; the arm64
  kernel filter and Bun's arm64 SIGSYS handler are never exercised (qemu-user refuses guest seccomp, so T13 runs
  unfiltered). x86_64 Android devices are stricter (Termux glibc dies on `access`); not tested.
- aarch64 runs under qemu-user: qemu loads the ELF itself, so the PT_INTERP rewrite is verified on a real kernel only
  for x86_64; signals, `/proc` and timing differ. T13 takes ~4 min (+ ~10 min one-time arm64 base build).
- The phone environment is simulated: `TERMUX_VERSION`/`LD_PRELOAD` exported by `container/lib.sh`, `/bin` and
  `getprop` by `container/phone-root.sh`. The bionic linker is the image's Android 9 linker. `/proc` is fully
  readable, hidepid/netlink restrictions are absent, uid is 1000 ("system") instead of `u0_aNNN`.
- The Termux bootstrap second stage is run explicitly (`bash -l -c true`); the app does that on first start.
- The sandbox CA bundle (`CCT_TEST_CA_BUNDLE`) is a CI artefact; phones use Bun's bundled roots.
- T02/T03/T13 need network access to the real release server (Claude's updater cannot be pointed at the mirror);
  T11 relies on the daemon/background feature of the Claude version under test.
- No interactive TUI, OAuth login, phantom-process killer, low-memory killer or 16 KB pages.
- Containers run `/repo/install.sh` from the live working tree: do not rebuild `install.sh` while a run is in
  progress, or one run tests two different installers. (A rebuild no longer breaks an installer that is already
  running: `tools/build.sh` replaces the file by rename, and the installer ends with an explicit `exit`, so bash
  never continues in a file that was replaced in place.)
