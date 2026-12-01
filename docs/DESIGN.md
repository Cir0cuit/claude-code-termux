# Design

Maintainer documentation for claude-code-termux: what it does, how, and why. User documentation is in the
[README](../README.md); failure modes are in [TROUBLESHOOTING.md](TROUBLESHOOTING.md).

## Goal and non-goals

Goal: install the **official, unmodified Claude Code native binary** in Termux (Android, bionic userland, no proot)
so that it behaves as on a normal Linux machine, **including Claude's own updater** (`claude update`, background
auto-update, release channels, `claude install <version>`).

Non-goals: our own update transport, redistributing Claude Code, patching Claude Code's JavaScript, supporting the
Google Play build of Termux or 32-bit devices.

## Evidence base

Every decision below cites fact ids from the project's research synthesis (written before the implementation, in a
Termux Docker harness). Labels:

- **V**: verified hands-on in a Termux container on a real x86_64 Linux kernel.
- **V-qemu**: verified in the aarch64 Termux container under qemu-user (real arm64 userland, but qemu loads the ELF
  and emulates signals, seccomp and `/proc`).
- **V-emu**: verified against an emulation of an Android restriction (Android app seccomp allowlist generated from
  AOSP, `link`/`linkat` denied, masked procfs, `/bin -> /system/bin`, empty `/etc/resolv.conf`).
- **V-src**: verified by reading authoritative source (AOSP, the extracted Claude Code JS bundle), not executed.

**Nothing has been verified on a physical Android device yet.** Research was done with Claude Code 2.1.330 (stable)
and 2.1.333 (latest) on 2026-12-01.

### Facts the design rests on

The binary:

| Id | Fact | How verified |
|---|---|---|
| F1 | Claude Code is a Bun standalone ELF (~380-414 MB); the JS is in the `.bun` ELF section. | V |
| F2 | The binary is multicall: argv[0] (or `ARGV0`) `rg`, `ugrep`, `bfs` selects an embedded tool. | V, V-qemu |
| F3 | Grep/Glob and the shell search functions exec `process.execPath` (= `readlink /proc/self/exe`) with argv0 `rg`. | V |
| F4 | In the default mode (no `--tools`), the Bash tool's shell snapshot defines `grep`, `find`, `rg` as functions that `exec -a ugrep\|bfs\|rg <process.execPath>`. | V, V-src |
| F5 | Run as `ld.so ./claude` (or `grun`), `process.execPath` is the loader: search tools silently find nothing, self-spawns run the bare loader. | V |
| F6 | Non-pinned self-spawns (e.g. `claude --bg` starting its daemon) exec `~/.local/bin/claude`. Observed with strace. | V |
| F8 | Temp files follow `TMPDIR`; embedded `.node` addons are extracted to `$TMPDIR` and dlopen'ed; the audio addon needs `libasound.so.2` (voice cannot work). | V |
| F9 | Without `TERMUX_VERSION` the cross-session socket directory falls back to `/tmp` and fails; with it, sockets go under `$PREFIX/tmp`. | V |
| F12 | The user name comes from `$USER`, the time zone from `TZ` (unset = UTC). | V |
| F14 | Bun in 2.1.330/2.1.333 contains a SIGSYS handler that turns seccomp traps into `-ENOSYS`. | V (x64), V-src (arm64) |

The updater:

| Id | Fact | How verified |
|---|---|---|
| U1 | Official layout: `~/.local/bin/claude` -> symlink to `~/.local/share/claude/versions/<ver>`; staging in `~/.cache/claude`, locks in `~/.local/state/claude`. | V |
| U2 | An update downloads, copies to `versions/<ver>.tmp.*`, renames, swaps the symlink. The new binary is never executed by the updater. | V (strace) |
| U4 | After a stock update the symlink target has the stock interpreter: `required file not found`, rc 127. | V |
| U5 | Loader invocation makes Claude classify itself as a dpkg-managed install and `claude update` refuses. | V |
| U6 | **Externally managed launcher:** if `~/.local/bin/claude` is a regular executable file, updates still install into `versions/`, the launcher is left alone, the update reports success, doctor/update print one note, built-in cleanup of old versions is disabled. | V, V-qemu (`claude update` and TUI auto-update) |
| U7 | A copy at `versions/termux/<ver>` is treated as a normal native install ("Running: native"). Subdirectories of `versions/` are ignored by cleanup; extra executables directly in `versions/` count as versions. | V, V-qemu |
| U8 | A version file is hashed against the signed manifest only when a different-version process (or `--force`) targets it; a mismatch means re-download. | V |
| U9 | With a wrapper launcher, `claude install <version already on disk>` changes nothing on disk. | V |
| U10 | No hard links are needed (the only `linkat` has a fallback). | V-emu |
| U11 | Auto-update runs only in the interactive TUI (10 s after start, then every 30 min). | V |
| U12 | `installMethod: native` is written by the first update check, even a no-op one. | V |
| U13 | Doctor's PATH warning disappears when `~/.local/bin` is in the PATH of the claude process. | V, V-qemu |
| U15 | Doctor reports an npm leftover only if `<npm prefix>/bin/claude` and `.../node_modules/@anthropic-ai/claude-code` both exist. | V-src |

The glibc runtime:

| Id | Fact | How verified |
|---|---|---|
| G1 | `glibc-repo` + `apt-get install --no-install-recommends glibc termux-exec-glibc` installs 3 packages (+68 MB). | V, V-qemu |
| G3 | A PT_INTERP-only rewrite in pure bash (append the new path at EOF) takes 0.07 s and ~6 MB RSS, is idempotent, and the `.bun` payload is still found. Bionic `patchelf` needs ~812 MB RSS; `patchelf-glibc --set-rpath` / `grun -c` produce a segfaulting binary. | V (x64 kernel), V-qemu |
| G4 | Termux glibc reads `$PREFIX/glibc/etc/{resolv.conf,hosts}`; when missing, every lookup fails; links to `$PREFIX/etc/...` fix it. | V |
| G5 | termux-exec-glibc rewrites `/bin/X`, `/usr/bin/X` to `$PREFIX/glibc/bin/X`; with links `$PREFIX/glibc/bin/{sh,bash,env}` -> bionic binaries, `/bin/sh`, `#!/bin/sh`, `#!/usr/bin/env` work. Other absolute `/bin`, `/usr/bin` paths spawned directly by the glibc process fail. | V |
| G6 | A bionic termux-exec in `LD_PRELOAD` is fatal for any glibc start (`invalid ELF header`, rc 127); a glibc library in `LD_PRELOAD` kills every bionic child. | V, V-qemu |
| G7 | **Dual-libc preload:** `LD_PRELOAD='<D>/$LIB/libtermux-exec.so'` with a directory literally named `$LIB` (bionic) and `<D>/lib/` (glibc). glibc expands `$LIB`, bionic does not. All 18 spawn cases pass. | V, V-qemu |
| G8 | `LD_LIBRARY_PATH=$PREFIX/glibc/lib` kills bionic programs. | V |
| G9 | A dangling `LD_PRELOAD` entry is fatal for every bionic program; for glibc only a warning. | V |
| K8 | bionic's `LD_PRELOAD` parser (Android 10 and 16) splits on space/colon only; `$LIB` expansion exists only for `DT_RUNPATH`. | V-src |

Android restrictions (emulated):

| Id | Fact | How verified |
|---|---|---|
| K2 | Under the arm64-equivalent app seccomp policy of Android 8 to 16, Claude Code behaves as unfiltered; only `epoll_pwait2` (Android <= 14) and `pidfd_open` (Android <= 10) are trapped and recovered by Bun. `BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1` removes the first. | V-emu |
| K4 | The full architecture (launcher, bash, dash, git, multicall, hooks) passes the default-arguments scenario under the Android 14 and Android 8 arm64-equivalent filters with hard links and netlink denied. | V-emu |
| K5 | Under the x86_64-native Android policy, Termux's x86_64 glibc dies in `ld.so` on the legacy `access` syscall (exit 159) before Bun's handler exists. | V-emu |
| K6 | With masked procfs, no hard links, no netlink, commands still work; `os.networkInterfaces()` throws. | V-emu |

Termux environment:

| Id | Fact | How verified |
|---|---|---|
| E1 | The fresh bootstrap has bash, dash, curl, coreutils, tar, gzip, xz, zstd, dpkg, apt; it lacks jq, patchelf, git, which, getconf. | V |
| E2 | Robust apt: `DEBIAN_FRONTEND=noninteractive`, `--force-confdef/--force-confold`, `DPkg::Lock::Timeout`, `</dev/null`; apt refuses root. | V |
| E4 | `PATH` is `$PREFIX/bin` only; the Termux `login` script exports `LD_PRELOAD`. | V (container) |
| E6 | The Google Play repository (termux.net) has no `glibc` or `glibc-repo`. | V (index fetched) |
| E7 | `dpkg -S` finds no owner for `versions/termux/<v>` or an unpackaged `$PREFIX/bin/claude`. | V |
| E8 | `curl \| bash`: anything reading stdin eats the script; `main(){...}; main "$@"` plus `</dev/null` fixes it. | V |

## Architecture

1. **Runtime** = Claude Code's official **glibc** build + Termux's `glibc` and `termux-exec-glibc` packages from
   `glibc-repo` (G1).
2. **Direct exec with a rewritten interpreter.** Only the `PT_INTERP` program header of a *copy* is rewritten to
   Termux's loader (`$PREFIX/glibc/lib/ld-linux-aarch64.so.1` or `ld-linux-x86-64.so.2`); the copy is exec'ed
   directly, so `process.execPath` is a real multicall ELF inside `versions/` (F3, F4, U7; G3).
3. **Claude's updater is the only update transport.** It writes pristine binaries to `versions/<ver>`; we keep them
   byte-identical (U8) and keep a runnable copy at `versions/termux/<ver>` (U7).
4. **`~/.local/bin/claude` is our regular file** (a stub), so Claude treats the launcher as externally managed (U6):
   updates still land in `versions/`, the launcher is left alone, built-in cleanup is off (pruning is ours).
   `$PREFIX/bin/claude` is a second identical stub, because only `$PREFIX/bin` is on Termux's PATH (E4).
5. **One environment for both libcs:** the dual `$LIB` preload (G7) plus glue links in `$PREFIX/glibc` (G4, G5).
6. **Adoption on next start:** when Claude's updater has installed a new version, the next launch copies it,
   rewrites the interpreter, runs a start-up check (gate) and switches atomically. If the gate fails, the previous
   version keeps running (rollback by not switching).

### Process tree

```
$PREFIX/bin/claude  (stub, #!$PREFIX/bin/sh)
  -> $PREFIX/libexec/claude-code-termux/launcher   (bash; selects version, sets env)
       [-> adopt --launch, only when something changed]
     exec ~/.local/share/claude/versions/termux/<ver>  (glibc; PT_INTERP = Termux ld.so)
          LD_PRELOAD=<libexec>/preload/$LIB/libtermux-exec.so   (glibc loads preload/lib/ -> termux-exec-glibc)
          |-- $PREFIX/bin/bash (Bash tool; bionic; loads preload/$LIB/ -> bionic termux-exec)
          |     |-- grep/find/rg functions: exec -a ugrep|bfs|rg <versions/termux/<ver>>  (glibc again)
          |     `-- #!/usr/bin/env scripts, git hooks ...  (bionic termux-exec rewrites the shebang)
          |-- /bin/sh -c <hook>  (termux-exec-glibc -> $PREFIX/glibc/bin/sh -> $PREFIX/bin/sh)
          `-- ~/.local/bin/claude daemon run ...   (self-spawn, F6: back through the launcher)
```

## Repository layout

```
install.sh                 GENERATED by tools/build.sh from src/; single self-contained file, committed
src/installer.sh           installer body (template for install.sh)
src/libexec/launcher       hot path
src/libexec/adopt          adoption: copy + set-interp + gate + select + prune, plus --heal
src/libexec/set-interp     PT_INTERP rewrite
src/libexec/common.sh      shared helpers (runtime glue, stubs, package queries, messages)
src/bin/claude-termux      management command
tools/build.sh             assembles install.sh; --check fails if install.sh is stale (CI)
tests/                     Docker-based test suite (tests/README.md)
```

`install.sh` embeds the payload files as quoted heredocs (plain text, auditable). `tools/build.sh` picks a heredoc
delimiter that does not occur in any payload and embeds each file's sha256; the installer verifies it after
writing. Installed files carry a `@TERMUX_PREFIX@` placeholder that the installer replaces with the absolute prefix.
The whole installer is `main() { ... }; main "$@"` and every child gets `</dev/null`, so `curl | bash` works (E8).
Only bootstrap tools are used (E1): no jq, patchelf, python, which, getconf.

After editing anything under `src/`, run `tools/build.sh` and commit the regenerated `install.sh`; CI runs
`tools/build.sh --check`.

## On-disk layout (installed)

```
$PREFIX/libexec/claude-code-termux/{launcher,adopt,set-interp,common.sh,claude-termux,VERSION,config}
$PREFIX/libexec/claude-code-termux/preload/$LIB/libtermux-exec.so -> $PREFIX/lib/libtermux-exec-ld-preload.so
                                                                     (or $PREFIX/lib/libtermux-exec.so on termux-exec 1.x)
$PREFIX/libexec/claude-code-termux/preload/lib/libtermux-exec.so  -> $PREFIX/glibc/lib/libtermux-exec.so
$PREFIX/libexec/claude-code-termux/preload/lib64                  -> lib   (covers a multilib $LIB)
$PREFIX/bin/claude              stub (regular file, 0755)
$PREFIX/bin/claude-termux       symlink -> ../libexec/claude-code-termux/claude-termux
$HOME/.local/bin/claude         stub (regular file, 0755)
$PREFIX/glibc/etc/resolv.conf   -> $PREFIX/etc/resolv.conf                       (only if missing)
$PREFIX/glibc/etc/hosts         -> $PREFIX/etc/hosts (else /system/etc/hosts)    (only if missing)
$PREFIX/glibc/bin/<i>           -> $PREFIX/bin/<i>  for sh bash env dash zsh fish python python3 node perl ruby,
                                   only where the bionic target exists and the glibc name does not
VERS=${XDG_DATA_HOME:-$HOME/.local/share}/claude/versions
$VERS/<ver>                     pristine official binary (written by Claude's updater or by the installer)
RT=$VERS/termux
$RT/<ver>                       runnable copy (PT_INTERP rewritten); exists only after passing the gate
$RT/.selected                   one line: the selected version; mtime = the pristine file's mtime
$RT/<ver>.bad                   gate-failure marker (reason, status, date, wrapper version); mtime = pristine's
$RT/.lock/                      adoption lock (mkdir lock, file `pid` inside)
$RT/.<ver>.tmp.<pid>            in-flight copy
```

`config` is a sourceable file of single-quoted assignments written by the installer: `CCT_PREFIX`, `CCT_ARCH`
(`aarch64`/`x86_64`, from `dpkg --print-architecture`), `CCT_PLATFORM` (`linux-arm64`/`linux-x64`), `CCT_LDSO`,
`CCT_USER`, `CCT_VERSION`. The launcher reads it instead of forking.

The stubs are:

```sh
#!<PREFIX>/bin/sh
# claude-code-termux launcher stub (managed by claude-termux; do not edit)
exec "<PREFIX>/libexec/claude-code-termux/launcher" "$@"
```

The marker line identifies our stubs; a regular file without it is never overwritten.

Why this layout (constraints DC2-DC5 of the research): the runnable ELF must live where no dpkg package owns it
(U5, E7), inside `<data>/claude/versions/` in a subdirectory with the bare version as file name (U7: native
install, version lock, not counted or cleaned by Claude). `versions/<ver>` itself must stay a non-empty executable
regular file, so it stays pristine (U7, U8). `~/.local/bin/claude` must be runnable at every moment because Claude
execs that path for its own daemon and relaunch spawns (F6), and must be our regular file because Claude's updater
would otherwise point it at an unrunnable pristine binary (U4, U6).

## Launcher algorithm (`libexec/launcher`)

The launcher runs on every `claude` start, including Claude's self-spawns (F6), so the fast path does not fork
(except `getprop` when `TZ` is unset). It has no `set -e`: a failed check degrades instead of aborting.

```
. config
VERS=${XDG_DATA_HOME:-$HOME/.local/share}/claude/versions ; RT=$VERS/termux
sel = first line of $RT/.selected
slow = 0
if sel is not a valid runnable copy: slow = 1
else for each candidate-named regular, non-empty, executable $VERS/<v> (skip *.tmp.*):
       if newer than $RT/.selected:
         if $RT/<v>.bad exists and the file is not newer than it: continue   # known bad, unchanged
         slow = 1; break
     if more than one runnable copy exists in $RT: slow = 1                  # something to prune
if slow: sel = $(adopt --launch)      # prints the version to run; on failure: error + hint, exit 127
self-heal (cheap stats; repairs via adopt --heal):
  - $CCT_LDSO executable, else fatal "Termux glibc is missing - run: claude-termux repair"
  - preload link targets and $PREFIX/glibc/etc/resolv.conf exist, else repair; if the preload is still
    invalid: do not export it (unset LD_PRELOAD) and warn once                                (DC8, G9)
  - ~/.local/bin/claude missing or a symlink: rewrite our stub (temp + mv); a foreign regular file is left alone
environment (only if unset, except LD_PRELOAD and PATH):
  PREFIX, TERMUX_VERSION (F9), TMPDIR=$PREFIX/tmp, USER (F12), TZ from getprop persist.sys.timezone (F12),
  BROWSER=termux-open-url (if present), BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1 (K2),
  PATH += ~/.local/bin if absent (U13),
  LD_PRELOAD=<libexec>/preload/$LIB/libtermux-exec.so  (always replaces the inherited value; G6, G7)
  CLAUDE_TERMUX_PRELOAD=off unsets LD_PRELOAD instead.
  Never touched: LD_LIBRARY_PATH (G8), HOME, SHELL, TERM, proxy and CA variables.
exec "$RT/$sel" "$@"
```

The selection rule: `.selected`'s mtime equals the mtime of the pristine file it was adopted from, so "a pristine
file newer than `.selected`" means "Claude's updater installed something since". This gives the same semantics as
Claude's own symlink: the most recently installed version wins, whether it came from `claude update`, auto-update,
a channel switch or `claude install X.Y.Z` (downgrade).

## Adoption algorithm (`libexec/adopt`)

Modes: `--launch` (from the launcher), `--select <ver> [--force]` (`claude-termux use`), `--prune`, `--heal`,
`--retry` (delete all `.bad` markers, then as `--launch`). stdout carries only the selected version; everything
else goes to stderr. Progress lines only when stderr is a TTY; warnings and errors always.

`--launch`:

1. **Lock.** `mkdir "$RT/.lock"` + pid file. If a live process holds it and the current selection is runnable,
   print the selection and exit 0 immediately (never block a start on someone else's adoption); otherwise poll
   (0.2 s, up to 600 s). A lock of a dead pid is stolen. Released by a trap on EXIT/INT/TERM, which also removes
   our temp file.
2. **Candidates** = regular, non-empty, executable `$VERS/<name>` with `name` matching
   `^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.+_-]+)?$` (never `*.tmp.*`), newest mtime first, skipping names with a
   current `.bad` marker (marker not older than the pristine file).
3. **Newest candidate `c`:** if it is already selected and runnable, refresh `.selected`'s mtime and stop. If
   `$RT/c` exists from an earlier adoption, select it. Otherwise check free space (size + 32 MiB on `$RT`'s
   filesystem; on shortage fall back to the current selection with a clear error), `cp` to `$RT/.c.tmp.$$`,
   `set-interp` to `$CCT_LDSO`, chmod 755, check that it is ELF64 with the right `e_machine` (183 aarch64,
   62 x86_64), then gate.
4. **Gate** (skipped with `CLAUDE_TERMUX_SKIP_GATE=1`). Clean environment (`env -i`) with only `PATH`, `PREFIX`,
   `TMPDIR`, `TERMUX_VERSION`, `LANG`, `TERM=dumb`, the dual preload (if valid), the epoll flag, a fresh temporary
   `HOME` and `CLAUDE_CONFIG_DIR`, `DISABLE_AUTOUPDATER=1`, `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`,
   `DISABLE_TELEMETRY=1`, `DISABLE_ERROR_REPORTING=1`, and `NODE_EXTRA_CA_CERTS`/`SSL_CERT_FILE` if set; stdin
   `/dev/null`; timeout `T` = 120 s (`CLAUDE_TERMUX_GATE_TIMEOUT`), killed with SIGKILL.
   - a. `<tmp> --version` must exit 0 and print `c`.
   - b. `exec -a rg <tmp> --version` from a bionic bash with the dual preload (the multicall self-exec the Bash
     tool's search functions do, F2-F4): a crash-like result fails.
   - c. `<tmp> --init-only` (starts the event loop and the runtime; exits 0 in ~0.3 s for 2.1.333, offline too):
     a crash-like result fails; a normal non-zero exit does not (the flag may disappear upstream).

   "Crash-like" = exit status >= 126 (126/127 exec failure; 128+N signal: 159 SIGSYS, 139 SEGV, 132 ILL, 134 ABRT,
   137 timeout kill) or output containing a crash banner (`Bun has crashed`, `panic(`, `Bad system call`,
   `Segmentation fault`, `Illegal instruction`). The gate must never fail for reasons unrelated to the binary
   (offline, unwritable `HOME` elsewhere): a false failure blocks updates. This implements DC16 (go beyond
   `--version`, treat 159 as a seccomp trap) and the rollback idea taken from prior-art projects.
5. **FAIL:** delete the temp file, write `$RT/c.bad` (reason, status, date, wrapper version) with
   `touch -r "$VERS/c"`, and always print
   `claude: Claude Code c failed the Termux start-up check (<reason>); staying on <current>. Details: claude-termux status`.
   Try the next candidate; when none is left, use the current selection, else the newest runnable copy, else exit 1
   with a diagnostic (159: seccomp / unsupported device; 126/127: exec restrictions such as the Play build). The
   marker's mtime keeps the launcher on the fast path until the pristine file changes.
6. **PASS / select:** `mv -f` the temp file to `$RT/c` (atomic, same directory), write `.selected` (temp + mv),
   `touch -r "$VERS/c" "$RT/.selected"`, remove `$RT/c.bad`, prune, print `c`.

`--select <ver>`: the version must have a pristine file or a runnable copy; it is adopted if needed (gate applies
unless `--force`). `.selected` gets the **newest** mtime among all candidate pristine files, so no file on disk
looks newer and the manual choice sticks until Claude's updater installs something new.

### Prune

Built-in cleanup is disabled under an externally managed launcher (U6), so pruning is ours (DC11). With `sel` = the
selection:

- **Pristine files:** delete every candidate-named regular file in `$VERS` that is not `sel` and is **not newer**
  than `.selected`. Files newer than `.selected` are pending or bad candidates and are kept: deleting a bad
  pristine file would make Claude download it again at every update check.
- **Runnable copies:** delete `$RT/<v>` (`v != sel`) unless a live process executes it, found with one
  `readlink /proc/[0-9]*/exe` call (match the path or the path + ` (deleted)`). A copy in use is never deleted:
  live sessions bake `process.execPath` into their shell snapshot functions (F4), and a bash launcher cannot preserve
  argv0 for a fallback (research item C12).
- **Debris:** `.bad` markers whose pristine file is gone; `$RT/.*.tmp.<pid>` of dead pids; `$VERS/*.tmp.*` older
  than one day.
- Pruning never touches anything outside `$VERS` and never follows symlinks out of it.

### Concurrency and crash safety

Every file someone may execute is written as a temp file plus `mv` in the same directory (DC10). The lock
serializes adoption; a second launcher that finds the lock held runs the current selection instead of waiting. An
interrupted copy leaves only a `.tmp.<pid>` file, which pruning removes once the pid is dead. No hard links are used
(U10). Nothing is written under `/tmp`, `/etc`, `/usr` or `/sdcard` (DC12).

## `set-interp FILE NEW_INTERP`

ELF64 little-endian only. Finds the `PT_INTERP` program header (`p_type` 3), appends `NEW_INTERP\0` at the end of
the file, and rewrites only that header's `p_offset` and `p_filesz`. Idempotent: if the tail slot is already ours it
is reused or truncated. Validates before writing and runs only on the temp copy. Uses only `od`, `dd`, `stat`,
`truncate`, `printf` (G3: 0.07 s and ~6 MB RSS, vs. ~812 MB RSS for bionic `patchelf`, which a phone may not have
to spare). Verified: the rewritten file starts through Termux's loader and Bun still finds its `.bun` payload
(x86_64 kernel; arm64 only under qemu, which loads the ELF itself).

## Installer

`install.sh [stable|latest|X.Y.Z] [--no-deps] [--wrapper-only] [--force] [--uninstall [--purge]]`.
Environment: `CLAUDE_TERMUX_ALLOW_ROOT=1`, `CLAUDE_TERMUX_DOWNLOAD_BASE` (default
`https://downloads.claude.ai/claude-code-releases`, used by tests to point at a local mirror).

1. **Preflight** (each refusal explains what to do instead): Termux detection (`uname -o` = Android and dpkg in
   `$PREFIX`; otherwise point to the official installer); refuse uid 0 (E2); refuse the Google Play build
   (`TERMUX_VERSION=googleplay*` or a `termux.net` apt source; E6); architecture from `dpkg --print-architecture`
   (E3): aarch64 -> `linux-arm64`, x86_64 -> `linux-x64` with a warning (decided by the loader test), arm/i686
   refused; pacman bootstrap: no package installation, require `glibc` + `termux-exec-glibc`; free space ~1.1 GiB
   unless `--force`; a foreign `$PREFIX/bin/claude` is renamed to `claude.pre-claude-code-termux` (never written
   through: it may be a symlink into npm's tree) and the `npm uninstall -g @anthropic-ai/claude-code` hint printed
   (U15).
2. **Dependencies** (unless `--no-deps`) with the hardened apt invocation (E2): `update` (fallback `pkg update`),
   `glibc-repo` if `glibc` is not yet installable, `update`, `install --no-install-recommends glibc
   termux-exec-glibc`, plus `termux-exec` and `curl` if missing. Installed packages are skipped (`dpkg -s`), so a
   re-run is fast and works offline.
3. **Runtime glue** (shared with `claude-termux repair`): the links of the layout above, idempotent, never
   overwriting a non-symlink file in `$PREFIX/glibc`.
4. **Loader test:** `"$CCT_LDSO" --version` must run. It is a static-pie ELF, so this proves that the kernel and
   SELinux allow exec of app-data ELF files and that Termux glibc starts under this device's seccomp filter. Exit
   159 -> seccomp explanation (K5); 126/127 -> exec-restriction explanation.
5. **Our files:** payload (sha256-verified), `config`, `VERSION`, stubs, `claude-termux` link; all atomic. All
   `.bad` markers are removed (a new wrapper may fix what failed).
6. **Claude binary** (unless `--wrapper-only`): resolve the version (explicit, or `GET $BASE/<channel>`, default
   `latest`). With no target given and a runnable selection present, skip. Skip the download if `$VERS/<ver>`
   already has the right sha256. Otherwise read checksum and size for the platform from `$BASE/<ver>/manifest.json`
   with pure bash; download (prefer `claude.zst` when `zstd` exists and the zst manifest has a checksum, verifying
   compressed and decompressed sha256) to `~/.claude/downloads/`, verify, chmod 755, `mv` into `$VERS/<ver>`. Warn
   for versions older than 2.1.330 (F14).
7. **`adopt --launch`** (runs the gate). On failure: diagnostic, non-zero exit, files left in place.
8. **Register** like the official installer: `claude install <target>` through our stub (non-fatal). With our
   launcher present this only records `installMethod: native` and the channel; nothing is re-downloaded (U9, U12).
9. **Summary**, with a note when `LD_PRELOAD`/`TERMUX_VERSION` are missing from the current shell (not started from
   the Termux app).

Re-running the installer is the upgrade and repair path for our files and is idempotent. `claude-termux
self-update` downloads the installer from `${CLAUDE_TERMUX_INSTALLER_URL:-<raw GitHub URL>}`, checks the shebang,
the project marker and `bash -n`, and runs it with `--wrapper-only`.

## Management command (`claude-termux`)

`status` (default), `doctor` (active checks, exit 1 on any FAIL), `repair` (glue + stubs + config, then
`adopt --retry`), `use <version> [--force]` (`adopt --select`), `retry` (`adopt --retry`), `prune`
(`adopt --prune`), `self-update`, `uninstall [--purge]`, `version`, `help`.

`uninstall` removes only our stubs (by marker), the libexec directory, `claude-termux`, glue links that still point
where we pointed them, and `$RT`. `--purge` also removes `$VERS`, `~/.cache/claude` and `~/.local/state/claude`.
It never removes `~/.claude`/`~/.claude.json` (user data) or the glibc packages (it prints the `apt remove` hint).

## Rejected alternatives

| Alternative | Why rejected | Evidence |
|---|---|---|
| **Run through the loader** (`ld.so claude ...`) | `process.execPath` becomes the loader: Grep/Glob and the shell `grep`/`find`/`rg` functions silently find nothing or run ld.so, self-spawns run the bare loader. dpkg owns the loader, so Claude classifies itself as a package-manager install and `claude update` refuses. | F5, U5 (V) |
| **`grun` / `patchelf`** | `grun` is loader invocation (above). `patchelf-glibc --set-rpath` and `grun -c` produce a segfaulting binary. Bionic `patchelf --set-interpreter` works but needs ~812 MB RSS and is not in the bootstrap. | G3 (V) |
| **In-place patching of `versions/<ver>`** | Claude's updater owns that file. A different-version process hashes it against the signed manifest and re-downloads it on mismatch (an older running session overwrote a patched file at its next 30-minute check). Keeping the pristine file and a separate copy avoids this entirely. | U8 (V), research item C20 |
| **Only `unset LD_PRELOAD` in the launcher** | Fixes the glibc start (G6), but children lose termux-exec: `#!/usr/bin/env` scripts fail (rc 126), git hooks `cannot exec`, `/bin/sh` is Android's mksh on phones. | research items C3, C5; X4 run C (V) |
| **Re-arming bionic termux-exec via `CLAUDE_CODE_SHELL_PREFIX`** (+ `USE_BUILTIN_RIPGREP=0`) | The research's earlier suite passed only because it used `--tools ...,Grep,Glob`, which turns off the default search mode. In the default mode every `grep` and `find` the model runs dies with `libc.so: invalid ELF header`, rc 127, because the shell functions re-exec the glibc binary under the bionic preload. | C1, F4 (V) |
| **Disabling Claude's updater** (`DISABLE_AUTOUPDATER=1` + our own updater, as prior-art projects do) | Does not meet the goal: Claude's update UI, channels and minimum-version handling are bypassed. Unnecessary: Claude's updater works end to end with an externally managed launcher on both architectures. The useful part of that approach, a start-up gate with rollback, is kept. | U6, research item C21 (V, V-qemu) |
| **Keeping the official symlink at `~/.local/bin/claude`, launcher only in `$PREFIX/bin`** | After every update the symlink points at an unrunnable pristine binary until our launcher has run once; Claude's own spawns of `~/.local/bin/claude` (daemon, `--bg`, relaunch) fail in that window. | U4, F6 (V) |
| **musl loader as an alternative runtime** (official musl build + a patched "musl-termux" loader) | It works (default-arguments scenario passes on a pristine image without glibc, M5) and is simpler at run time, but we would own and distribute a patched libc binary (supply chain, per-arch CI artefacts) or require clang (~600 MB) on the device; on Android <= 12 musl itself issues trapped syscalls (K7); on phones `/bin/sh` would be Android's mksh unless the patch changes; musl builds are Anthropic's secondary Linux target. The launcher is kept libc-agnostic enough that this could be added later. | M1-M6, K7 (V, V-emu) |
| **Shipping Claude Code in a `.deb`** | Redistribution; also dpkg would then own the binary path (U5). | DC15, U5, E7 |
| **`LD_LIBRARY_PATH=$PREFIX/glibc/lib` or `GLIBC_LD_PRELOAD` ordering tricks** | `LD_LIBRARY_PATH` kills bionic programs; the ordering trick breaks after dash. | G8 (V) |
| **A DNS shim / resolv redirect** (prior art) | Not needed for 2.1.333: everything except a Datadog probe uses `dns.lookup`, which goes through glibc and `$PREFIX/glibc/etc/resolv.conf`. | F16, C6 (V, V-src) |

## Known gaps

What the container tests cannot show (research section 3):

| Item | Containers | Real phone |
|---|---|---|
| `/bin/sh` | absent | Android >= 9: `/bin -> /system/bin` (mksh); simulated in tests |
| `/etc/resolv.conf` | Docker's | absent; glibc ignores it anyway (uses `$PREFIX/glibc/etc/resolv.conf`) |
| DNS servers | 8.8.8.8 reachable | static 8.8.8.8/8.8.4.4 in `$PREFIX/etc/resolv.conf`; networks blocking public DNS, private DNS and VPN split DNS would break Claude while Android apps work (INFERRED) |
| SELinux | none | exec of app-data files allowed only for the F-Droid/GitHub build's domain; policy read, never exercised; dlopen of `$TMPDIR/.bun-*.node` untested |
| seccomp | none, or the emulated arm64-equivalent list on x86_64 | the real arm64 filter and Bun's arm64 SIGSYS handler never ran on a real kernel |
| ELF loading on arm64 | qemu-user's loader | the PT_INTERP-at-EOF rewrite ran on a real kernel only on x86_64 |
| bionic linker | Android 9 linker from the image | `$LIB` non-expansion source-verified for Android 10 and 16; OEM linkers unknown |
| `LD_PRELOAD`, `TERMUX_VERSION` | simulated | set by `login`; sshd, Tasker, `RUN_COMMAND` may lack both |
| hard links, procfs, netlink | allowed, or emulated denial | denied by SELinux |
| `getprop` | faked | present (time zone) |
| exec routed through `linker64` | not testable | one REPORTED F-Droid device (Android 16) could not run glibc at all |
| phantom process killer, low-memory killer, 16 KB pages, 4.x kernels | not reproducible | documentation only |
| performance | copy 0.3 s, rewrite 0.07 s | first launch after an update copies ~400 MB on phone flash (unmeasured) |

Open items (research section 6):

1. A real-device run of the acceptance set on at least one arm64 phone (ideally Android 10, 13 and 15/16):
   seccomp + Bun handler, SELinux exec and `.node` dlopen, `/bin/sh`, `$LIB` in `LD_PRELOAD`, PT_INTERP rewrite,
   `TZ` from `getprop`, interactive TUI, auto-update, `claude --bg`.
2. x86_64 Android emulator: does Termux glibc start at all (the installer's loader test decides at run time).
3. 16 KB-page devices, 4.x kernels, devices that route exec through `linker64`.
4. Interactive TUI through a PTY under the final launcher (start, `/doctor`, resize, exit).
5. OAuth login: `BROWSER=termux-open-url` and the paste-code fallback are inferred from code, not run.
6. MCP: stdio servers via `npx`/`uvx`/absolute paths, MCP OAuth callback, the browser-bridge socket (possibly in
   `/tmp`); statusLine commands; plugins.
7. Which features reach the two unguarded `os.networkInterfaces()` call sites (F15), which throw when netlink is
   denied (Android 13+).
8. DNS on networks that block 8.8.8.8 or use private DNS: no mitigation beyond documenting
   `$PREFIX/etc/resolv.conf`.
9. `pkg upgrade` of `glibc` with existing runnable copies (the interpreter path stays the same; not exercised), and a
   later install of `bash-glibc`/`glibc-runner`, which may replace our `$PREFIX/glibc/bin` links (then `/bin/sh` in
   the glibc process becomes glibc bash).
10. termux-exec library layouts: the 2.x name (`libtermux-exec-ld-preload.so`) and the 1.x name
    (`libtermux-exec.so`) are both detected, but only 2.x was tested; a future 3.x layout is unknown.
11. Signature verification of the first download (`manifest.json.sig`, GPG): not done; only the manifest sha256 over
    HTTPS is checked. Later versions are downloaded and checked by Claude's own updater.
12. Stability of the externally-managed-launcher mode in future Claude Code releases (verified with 2.1.330 and
    2.1.333) and of server-side gates (dpkg probe, manifest signature enforcement).
13. Disk usage: the two-copies-per-version cost (~800 MB on arm64). A stub in place of the pristine file would halve
    it, but an older running session would then re-download the pristine file (U8); not adopted.

## Tests

`tests/run.sh` runs the acceptance tests T01-T14 in `termux/termux-docker` containers (x86_64 natively, aarch64
under qemu for T13, the emulated Android 14 seccomp filter for T12) against a local release mirror and a mock
Anthropic API; see [tests/README.md](../tests/README.md). CI (`.github/workflows/ci.yml`) runs shellcheck and
`tools/build.sh --check` on every push and pull request; the Docker suite is a manually triggered job.
