# Design

Maintainer documentation for claude-code-termux: what it does, how, and why. User documentation is in the
[README](../README.md); failure modes are in [TROUBLESHOOTING.md](TROUBLESHOOTING.md). This document is
self-contained: every identifier used here or in code comments (F1, DC4, DEV-1, ...) is defined below.

## Goal and non-goals

Goal: install the **official, unmodified Claude Code native binary** in Termux (Android, bionic userland, no proot)
so that it behaves as on a normal Linux machine, **including Claude's own updater** (`claude update`, background
auto-update, release channels, `claude install <version>`).

Non-goals: our own update transport, redistributing Claude Code, patching Claude Code's JavaScript, supporting the
Google Play build of Termux or 32-bit devices.

## Evidence base

The labelled facts in the tables below were established in two phases, neither on a physical device: a research
phase before the implementation, and an adversarial review of the implementation (its findings are listed in
[Review findings](#review-findings-referenced-in-the-code)). Experiments ran in Termux Docker containers
(`termux/termux-docker`). A later report from a physical device is summarised after the labels. Labels:

- **V**: verified hands-on in a Termux container on a real x86_64 Linux kernel.
- **V-qemu**: verified in the aarch64 Termux container under qemu-user (real arm64 userland, but qemu loads the ELF
  and emulates signals, seccomp and `/proc`).
- **V-emu**: verified against an emulation of an Android restriction (Android app seccomp allowlist generated from
  AOSP and mapped onto x86_64, `link`/`linkat` denied, masked procfs, `/bin -> /system/bin`, empty
  `/etc/resolv.conf`).
- **V-src**: verified by reading authoritative source (AOSP, Linux, Termux, the extracted Claude Code JS bundle), not
  executed. URLs are given where the source is public.
- **REPORTED**: a third-party report, not reproduced.

Research and review used Claude Code 2.1.330 (stable) and 2.1.333 (latest) on 2026-12-01. None of the labels
above means a physical device.

**One report from a physical device** (reported 2026-12-02, after the review): an arm64 phone with Android 17 and
Termux 0.118.3, Claude Code 2.1.334; according to the reporter an installation made with `install.sh`. A basic
interactive session worked: the TUI, the Bash tool (so Claude Code started child processes, among them `git`,
`python3` and `curl`), the file tools, search, access to the API, a background subagent, two parallel agents, a
claude.ai connector and web search; temporary files were under Termux's `usr/tmp`. The report does not show which
`claude` file ran (no `claude-termux status` or `doctor` output). That it was this project's installation is an
inference, though a strong one: the reporter says so, Claude Code 2.1.334 exists only as a native binary that does
not start on Android by itself, and the temporary files were where the launcher puts them. On that basis, the
official binary with the rewritten `PT_INTERP` was loaded by a real arm64 kernel and ran under the real SELinux
policy and app seccomp filter of Android 17, and the Termux programs that Claude Code started ran through the
phone's bionic linker. The report does not say whether any system call was trapped there, what the preload
self-test decided, whether the phone uses 16 KB pages, or how the login was done. Not exercised on the phone:
`claude update`, background auto-update, the `claude-termux` commands, `claude --bg`, and the test suite's
scenarios. See [Known gaps](#known-gaps) and the README's list of reports.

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
| F7 | `BUN_OPTIONS="--preload ./file.js"` is honoured by the standalone binary; the preload runs before `--version`. With an absolute preload path, a report says Bun walks up to `/`, which an Android app may not read (REPORTED); the project uses a relative path. | V |
| F8 | Temp files follow `TMPDIR`; embedded `.node` addons are extracted to `$TMPDIR` and dlopen'ed; the audio addon needs `libasound.so.2` (voice cannot work). | V |
| F9 | Without `TERMUX_VERSION` the cross-session socket directory falls back to `/tmp` and fails; with it, sockets go under `$PREFIX/tmp`. | V |
| F12 | The user name comes from `$USER`, the time zone from `TZ` (unset = UTC). | V |
| F14 | Bun in 2.1.330/2.1.333 contains a SIGSYS handler that turns seccomp traps into `-ENOSYS`. | V (x64), V-src (arm64) |
| F15 | `os.networkInterfaces()` has 6 call sites in the 2.1.333 bundle; 2 are not inside try/catch (a "is this host local" check for non-loopback hosts, and a host-path check). The call throws where netlink is denied. | V-src |
| F16 | Everything in the 2.1.333 bundle resolves names with `dns.lookup` (libc); only a Datadog probe uses the c-ares resolver, which reads `/etc/resolv.conf`. | V-src, V |
| F17 | `claude --init-only` loads the project settings of the directory it runs in and executes its `Setup` and `SessionStart` hooks without a trust dialog. | V (review finding SEC-1) |

The updater:

| Id | Fact | How verified |
|---|---|---|
| U1 | Official layout: `~/.local/bin/claude` -> symlink to `~/.local/share/claude/versions/<ver>`; staging in `~/.cache/claude/staging`, locks in `~/.local/state/claude/locks`. | V |
| U2 | An update downloads, copies to `versions/<ver>.tmp.*`, renames, swaps the symlink. The new binary is never executed by the updater. A download first creates `versions/<ver>` with size 0 and no exec bit. | V (strace, file timeline) |
| U4 | After a stock update the symlink target has the stock interpreter: `required file not found`, rc 127. | V |
| U5 | Loader invocation makes Claude classify itself as a dpkg-managed install and `claude update` refuses. | V |
| U6 | **Externally managed launcher:** if `~/.local/bin/claude` is a regular executable file, updates still install into `versions/`, the launcher is left alone, the update reports success, `claude update` prints a two-line Warning/Fix (quoted in the README) and doctor counts it as one warning, and Claude's built-in cleanup of old versions is disabled ("automatic version cleanup is disabled on this machine"). | V, V-qemu (`claude update` and TUI auto-update) |
| U7 | A copy at `versions/termux/<ver>` is treated as a normal native install ("Running: native"). Subdirectories of `versions/` are ignored by cleanup; extra executables directly in `versions/` count as versions. | V, V-qemu |
| U8 | A version file is hashed against the signed manifest only when a different-version process (or `--force`) targets it; a mismatch means re-download. | V |
| U9 | With a wrapper launcher, `claude install <version already on disk>` (and `claude update` to it) changes nothing on disk, yet reports success. | V |
| U10 | No hard links are needed (the only `linkat` has a fallback). | V-emu |
| U11 | Auto-update runs only in the interactive TUI (about 10 s after start, then every 30 min). It does not run while a start-up or permission dialog covers the prompt (no check in 10 minutes with a dialog open; 2.1.330). | V |
| U12 | `installMethod: native` is written by the first update check, even a no-op one. | V |
| U13 | Doctor's PATH warning disappears when `~/.local/bin` is in the PATH of the claude process. | V, V-qemu |
| U14 | Release manifests are GPG-signed (`manifest.json.sig`); a zstd artefact (`manifest.zst.json`, `<platform>/claude.zst`) is about a third of the raw size (144 MB vs 397 MB on arm64). | V (host) |
| U15 | Doctor reports an npm leftover only if `<npm prefix>/bin/claude` and `.../node_modules/@anthropic-ai/claude-code` both exist. | V-src |
| U16 | On plain Linux the official launcher keeps the previous version's file, so switching back and forth (`claude install OLD`, `claude update`, channel change) downloads each version once. Every CLI sequence tried (update, downgrade, channel switches, re-install) ends in the same version under this project's launcher as on Linux. | V (Debian reference vs. Termux, review) |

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
| K8 | bionic's `LD_PRELOAD` parser splits on space and colon only and never expands `$LIB` (that expansion exists only for `DT_RUNPATH`), in every AOSP release tag from 8.0 to 17 (`linker/linker_main.cpp`, `linker/linker_soinfo.cpp`, https://android.googlesource.com/platform/bionic/+/refs/tags/android-16.0.0_r1/linker/ and the same path for the other tags). An entry that cannot be loaded is fatal (`CANNOT LINK EXECUTABLE`) in every release. Hands-on only with the container's Android 9 linker. | V-src, V |

Android restrictions:

| Id | Fact | How verified |
|---|---|---|
| K2 | Under the arm64-equivalent app seccomp policy of Android 8 to 16, Claude Code behaves as unfiltered; only `epoll_pwait2` (Android <= 14) and `pidfd_open` (Android <= 10) are trapped, both issued by Bun, both recovered by its SIGSYS handler (F14). `BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1` removes the first: with it, all four start-up check steps run with no trap on Android 11-14. `pidfd_open` is issued on every child-process spawn, so on Android 8-10 every spawn depends on the handler; `--version`, `exec -a rg` and `--init-only` do not spawn, `Bun.spawnSync` does. | V-emu |
| K4 | The full architecture (launcher, bash, dash, git, multicall, hooks) passes the default-arguments scenario under the Android 14 and Android 8 arm64-equivalent filters with hard links and netlink denied. | V-emu |
| K5 | Under the x86_64-native Android policy, Termux's x86_64 glibc dies in `ld.so` on the legacy `access` syscall (exit 159) before Bun's handler exists. | V-emu |
| K6 | With masked procfs, no hard links, no netlink, commands still work; `os.networkInterfaces()` throws (F15). | V-emu |
| K7 | The official musl build under the Android 8 policy takes 5 trapped syscalls (3 from musl itself); all absorbed by Bun's handler. | V-emu |
| K9 | The kernel accepts a `PT_INTERP` string placed at the end of the file: `load_elf_binary` only checks size (2..PATH_MAX), a full read at `p_offset` and the final NUL, identically in the Android common kernels 3.18 to 6.12 (`fs/binfmt_elf.c`, https://android.googlesource.com/kernel/common/+/refs/heads/android16-6.12/fs/binfmt_elf.c and the other branches). | V-src |
| K10 | SELinux lets the F-Droid/GitHub Termux (targetSdk 28, domain `untrusted_app_27`) execute ELF files and scripts in its app data (`allow untrusted_app_27 app_data_file:file execute_no_trans`, `private/untrusted_app_27.te` in the AOSP sepolicy tags android-10.0.0_r1 to 17.0.0_r1, https://android.googlesource.com/platform/system/sepolicy/; Android 8: `untrusted_app_all.te`), and read `/proc` entries of its own processes (`domain.te`). | V-src |
| K11 | Netlink route sockets are denied to all untrusted apps from Android 13 (`app_neverallows.te`); in 11 and 12 targetSdk-28 apps were still exempt. | V-src |
| K12 | 16 KB memory pages: the official arm64 binaries (2.1.330, 2.1.333) and the arm64 Termux glibc 2.44 objects that were checked (`ld-linux-aarch64.so.1`, `libc.so.6`, `libm`, `libdl`, `libpthread`, `librt`, `libresolv`, `libnss_*`, the glibc `libtermux-exec.so`) have `PT_LOAD` alignment 64 KB (bionic bash, dash and termux-exec: 16 KB), so they are loadable on 4 KB and 16 KB kernels; the bytes `set-interp` appends lie after the last `PT_LOAD`. JavaScriptCore's arm64 Linux page-size limit is 16 KB (https://bugs.webkit.org/show_bug.cgi?id=236564). Bun at run time on a 16 KB Android kernel was not run. | V (readelf), V-src |
| K13 | A reported Android 16 device on which glibc programs could not run because exec was routed through `linker64` (https://github.com/gtbuchanan/claude-code-termux/issues/20) was a Google Play build (`TERMUX_VERSION=googleplay...`, termux-exec 1.9 from the Play repository). termux-exec 2.x routes exec through the linker only outside the `untrusted_app_25/27` domains, i.e. not on F-Droid/GitHub builds (`TermuxExecLDPreload.c`, https://github.com/termux/termux-exec-package). | V-src |
| K14 | Android's `persist.sys.timezone` can hold a Java-style `GMT+03:00`, meaning UTC+3; bionic flips the sign when it reads the property (`libc/tzcode/bionic.cpp`, https://android.googlesource.com/platform/bionic/+/refs/tags/android-10.0.0_r1/libc/tzcode/bionic.cpp), but in `$TZ` the same text means three hours west. `Etc/GMT-3` means UTC+3 to both bionic and ICU. | V-src, V |
| K15 | Android 8-10 and 32-bit-only Android: third-party projects report that newer Claude Code builds die on `pidfd_open` on Android 8-10, and list phones with a 64-bit CPU and a 32-bit-only Android on which no arm64 app can be installed (https://cdn.jsdelivr.net/gh/ferrumclaudepilgrim/claude-code-android@main/docs/troubleshooting.md). | REPORTED |

Termux environment:

| Id | Fact | How verified |
|---|---|---|
| E1 | The fresh bootstrap has bash, dash, curl, coreutils, tar, gzip, xz, zstd, dpkg, apt; it lacks jq, patchelf, git, which, getconf. Its `df` is toybox behind a wrapper: no `--output`, but `df -Pk` works. | V |
| E2 | Robust apt: `DEBIAN_FRONTEND=noninteractive`, `--force-confdef/--force-confold`, `DPkg::Lock::Timeout`, `</dev/null`; apt refuses root. `apt-get update` exits 0 even when every source failed. | V |
| E3 | `dpkg --print-architecture` gives the Termux package architecture. | V, V-qemu |
| E4 | `PATH` is `$PREFIX/bin` only; the Termux `login` script exports `LD_PRELOAD` (no other startup file does). | V (container), V-src |
| E6 | The Google Play repository (termux.net) has no `glibc` or `glibc-repo`. | V (index fetched) |
| E7 | `dpkg -S` finds no owner for `versions/termux/<v>` or an unpackaged `$PREFIX/bin/claude`. | V |
| E8 | `curl \| bash`: anything reading stdin eats the script; `main(){...}; main "$@"` plus `</dev/null` fixes it. | V |
| E9 | The Termux app clears all of `$TMPDIR` when its service is destroyed (`TermuxShellUtils.java`, https://github.com/termux/termux-app); nothing persistent may live there. | V-src |

Questions settled by experiment (referred to in [Rejected alternatives](#rejected-alternatives)):

| Id | Question | Result |
|---|---|---|
| C1 | Does re-arming the bionic termux-exec for children through `CLAUDE_CODE_SHELL_PREFIX` (+ `USE_BUILTIN_RIPGREP=0`) work? | No. With default arguments every `grep` and `find` the model runs dies with `libc.so: invalid ELF header`, rc 127 (the shell functions of F4 re-exec the glibc binary under the bionic preload). An earlier test passed only because it used `--tools ...,Grep,Glob`, which turns those functions off. (V) |
| C3 | Is "unset `LD_PRELOAD` in the launcher" enough? | No. The glibc start works, but children lose termux-exec: `#!/usr/bin/env` scripts fail (rc 126), git hooks `cannot exec`. (V) |
| C5 | Is `/bin/sh` missing on a phone? | On Android >= 9, `/bin -> /system/bin`, so `/bin/sh` is Android's mksh; with the dual preload it is Termux's dash. Simulated in the tests. (V-emu) |
| C6 | Is a DNS shim needed? | Not for 2.1.333 (F16): every libc-route API works with no nameserver in `/etc/resolv.conf`. (V) |
| C12 | Can a bash launcher keep argv[0] for the snapshot functions' fallback? | No (`exec -a rg ~/.local/bin/claude` prints the claude version). It matters only when the baked `process.execPath` no longer exists, so a runnable copy that a live session uses must never be deleted. (V) |
| C20 | Can `versions/<ver>` be patched in place? | No: an older running session hashes it (U8) and re-downloads it at its next 30-minute check (observed once). (V) |
| C21 | Must Claude's updater be disabled, as other projects do? | No: it works end to end with an externally managed launcher on both architectures (U6). (V, V-qemu) |

### Design constraints

Identifiers used in code comments:

| Id | Constraint | From |
|---|---|---|
| DC1 | The Claude ELF is exec'ed directly with a rewritten PT_INTERP; never `ld.so file`, never `grun`. | F3, F5, U5 |
| DC2 | The runnable ELF lives where no dpkg package owns it, inside `<data>/claude/versions/` in a subdirectory with the bare version as file name (`versions/termux/<ver>`). | U5, U7, F6, E7 |
| DC3 | `versions/<ver>` stays a non-empty executable regular file and is never modified (pristine). No extra executables directly in `versions/`. | U7, U8, C20 |
| DC4 | `~/.local/bin/claude` exists and is runnable at every moment (Claude execs it for daemon/background/relaunch spawns) and is our regular file, not the installer's symlink. | F6, U4, U6 |
| DC5 | `claude` resolves from `$PREFIX/bin` (the only PATH entry), and `~/.local/bin` is in the PATH of the claude process. | E4, U13 |
| DC6 | One environment valid for both libcs across the whole process tree. | F4, G6, C1 |
| DC7 | The glibc process needs its own exec translation for `/bin/sh`, `/usr/bin/env` and `#!` lines. | G5, C5 |
| DC8 | Preload entries never dangle: validate both targets at every launch, repair, or run without a preload. | G9, K8 |
| DC9 | glibc resolves names without `/etc/resolv.conf` and `/etc/hosts`. | G4 |
| DC10 | Every new runnable file is written as a temp file plus rename in the same directory; zero-size placeholders and `*.tmp.*` files are tolerated. | U2, U4, G3 |
| DC11 | Pruning old versions is our job (built-in cleanup is off) and never removes a file a live process runs. | U6, C12 |
| DC12 | No hard links; nothing persistent under `/tmp`, `/etc`, `/usr`, `/sdcard` or `$TMPDIR`. | U10, F8, E9 |
| DC13 | Export `TERMUX_VERSION`, `PREFIX`, `TZ` when missing and `BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1`; never `LD_LIBRARY_PATH`. | F9, F12, K2, G8 |
| DC14 | Installer: refuse uid 0, the Play build and 32-bit; architecture from dpkg; hardened apt; whole script in functions; check free space. | E1, E2, E3, E6, E8, G1 |
| DC15 | Never put the Claude binary in a `.deb`, never redistribute it. | U5, E7 |
| DC16 | Minimum Claude Code version 2.1.330 (Bun's SIGSYS handler); the start-up check goes beyond `--version` (event loop and one spawn) and treats exit 159 as a seccomp trap. | F14, K2 |

## Architecture

1. **Runtime** = Claude Code's official **glibc** build + Termux's `glibc` and `termux-exec-glibc` packages from
   `glibc-repo` (G1).
2. **Direct exec with a rewritten interpreter.** Only the `PT_INTERP` program header of a *copy* is rewritten to
   Termux's loader (`$PREFIX/glibc/lib/ld-linux-aarch64.so.1` or `ld-linux-x86-64.so.2`); the copy is exec'ed
   directly, so `process.execPath` is a real multicall ELF inside `versions/` (F3, F4, U7; G3, K9).
3. **Claude's updater is the only update transport.** It writes pristine binaries to `versions/<ver>`; we keep them
   byte-identical (U8) and keep a runnable copy at `versions/termux/<ver>` (U7).
4. **`~/.local/bin/claude` is our regular file** (a stub), so Claude treats the launcher as externally managed (U6):
   updates still land in `versions/`, the launcher is left alone, built-in cleanup is off (pruning is ours).
   `$PREFIX/bin/claude` is a second identical stub, because only `$PREFIX/bin` is on Termux's PATH (E4).
5. **One environment for both libcs:** the dual `$LIB` preload (G7, K8) plus glue links in `$PREFIX/glibc` (G4, G5).
   The installer and `repair` test once per device that the Android linker loads it (`CCT_PRELOAD_MODE`).
6. **Adoption on next start:** when Claude's updater has installed a new version, the next launch copies it,
   rewrites the interpreter, runs a start-up check (gate) in a private directory and switches atomically. If the
   gate fails, the previous version keeps running (rollback by not switching).
7. **Pinning:** `claude-termux use VERSION` writes `versions/termux/.pinned`; while it exists nothing else is
   adopted, whatever Claude's updater downloads. Claude's own commands cannot express "stay on this version" under an
   externally managed launcher (U9: a version already on disk is not written again, so the mtime rule below sees no
   request), hence an explicit, visible pin of our own.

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
src/libexec/adopt          adoption: copy + set-interp + gate + select + pin + prune, plus --heal
src/libexec/set-interp     PT_INTERP rewrite
src/libexec/common.sh      shared helpers (runtime glue, preload test, stubs, packages, uninstall, messages)
src/bin/claude-termux      management command
tools/build.sh             assembles install.sh; --check fails if install.sh is stale (CI)
tests/                     Docker-based test suite (tests/README.md)
```

`install.sh` embeds the payload files as quoted heredocs (plain text, auditable). `tools/build.sh` picks a heredoc
delimiter that does not occur in any payload and embeds each file's sha256; the installer verifies it after
writing (`the installer is damaged ...` otherwise). Installed files carry a `@TERMUX_PREFIX@` placeholder that the
installer replaces with the absolute prefix. The installer's first command is a POSIX-sh check that prints a "needs
bash" hint under `sh`/dash; everything else is functions, the arguments are saved into an array, and the last line
is exactly `cct_run` (which ends with an explicit `exit`), so a download cut anywhere runs nothing and a file
replaced while it runs is never read further. Every child gets `</dev/null`, so `curl | bash` works (E8).
`tools/build.sh` refuses to write an installer that breaks these two rules. Only bootstrap tools are used (E1): no
jq, patchelf, python, which, getconf.

After editing anything under `src/`, run `tools/build.sh` and commit the regenerated `install.sh`; CI runs
`tools/build.sh --check`.

## On-disk layout (installed)

```
$PREFIX/libexec/claude-code-termux/{launcher,adopt,set-interp,common.sh,claude-termux,VERSION,config,glue.list}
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
                                   (glue.list records each link we created, for uninstall)
VERS=${XDG_DATA_HOME:-$HOME/.local/share}/claude/versions
$VERS/<ver>                     pristine official binary (written by Claude's updater or by the installer)
RT=$VERS/termux
$RT/<ver>                       runnable copy (PT_INTERP rewritten); exists only after passing the gate;
                                mtime = mtime of the pristine file it was copied from
$RT/.selected                   one line: the selected version (mtime rules below)
$RT/.pinned                     one line: the version pinned by `claude-termux use` (absent = not pinned)
$RT/<ver>.bad                   gate-failure marker (reason, status, date, wrapper version);
                                mtime = mtime of the copy that was tested
$RT/.lock/pid                   adoption lock (mkdir lock); $RT/.lock.stale.<pid> while being stolen
$RT/.<name>.tmp.<pid>           in-flight files of process <pid> (copy, .selected, .pinned, .bad)
$TMPDIR/claude-gate.<pid>.XXXXXX/home       private HOME and cwd of a start-up check (mode 700; spawn.js)
$TMPDIR/claude-doctor.XXXXXX                private directory of doctor's spawn check
$TMPDIR/claude-code-termux.XXXXXX           installer stage directory (payload files)
$TMPDIR/claude-code-termux.log              output of apt and `claude install` (installer, repair)
~/.claude/downloads/cct-<ver>-<platform>.zst.part   installer download in progress (compressed); kept for resume
~/.claude/downloads/cct-<ver>-<platform>.bin.part   uncompressed download, or the decompressed file before the move
~/.claude/downloads/cct.lock/pid                    installer download lock: line 1 pid, line 2 its start time
```

`config` is a sourceable file of single-quoted assignments written by the installer and by `claude-termux repair`:
`CCT_PREFIX`, `CCT_ARCH` (`aarch64`/`x86_64`, from `dpkg --print-architecture`, E3), `CCT_PLATFORM`
(`linux-arm64`/`linux-x64`), `CCT_LDSO`, `CCT_USER`, `CCT_VERSION`, `CCT_PRELOAD_MODE` (`dual` or `off`; a config
without the line means `dual`; an inherited environment variable of that name never counts). The launcher reads it
instead of forking.

The stubs are:

```sh
#!<PREFIX>/bin/sh
# claude-code-termux launcher stub (managed by claude-termux; do not edit)
if [ -n "${BASH_ENV+x}" ]; then CCT_SAVED_BASH_ENV=$BASH_ENV; export CCT_SAVED_BASH_ENV; unset BASH_ENV; else unset CCT_SAVED_BASH_ENV; fi
exec "<PREFIX>/libexec/claude-code-termux/launcher" "$@"
```

The marker line identifies our stubs; a regular file without it is never overwritten. The stub moves `BASH_ENV`
aside because the launcher is a non-interactive bash, which would source that file and could print in front of
Claude's own output; the launcher restores it right before it execs Claude (LAU-3). The installer rewrites both
stubs when their text differs (e.g. the 3-line stub of 0.1.0); adopt's heal step and `claude-termux repair` do the
same for `~/.local/bin/claude`. The launcher itself only checks cheaply that `~/.local/bin/claude` is a regular
executable file.

Why this layout (DC2-DC5): the runnable ELF must live where no dpkg package owns it (U5, E7), inside
`<data>/claude/versions/` in a subdirectory with the bare version as file name (U7: native install, version lock,
not counted or cleaned by Claude). `versions/<ver>` itself must stay a non-empty executable regular file, so it stays
pristine (U7, U8). `~/.local/bin/claude` must be runnable at every moment because Claude execs that path for its own
daemon and relaunch spawns (F6), and must be our regular file because Claude's updater would otherwise point it at
an unrunnable pristine binary (U4, U6).

## Launcher algorithm (`libexec/launcher`)

The launcher runs on every `claude` start, including Claude's self-spawns (F6), so the fast path does not fork
(except `getprop` when `TZ` is unset). It has no `set -e`: a failed check degrades instead of aborting. It switches
off the glob/match options an exported `BASHOPTS` may have set (and switches them back on before the exec).

```
. config                               (only if readable: a failing `.` ends a POSIX-mode shell)
VERS=${XDG_DATA_HOME:-$HOME/.local/share}/claude/versions ; RT=$VERS/termux
sel = first line of $RT/.selected
slow = 0
if sel is not a valid runnable copy: slow = 1
elif $RT/.selected is newer than /proc/$$:  slow = 1        # dated in the future (UPD-3); procfs times are "now"
else for each candidate-named regular, non-empty, executable, non-symlink $VERS/<v> (skip *.tmp.*):
       if newer than $RT/.selected:
         if $RT/<v>.bad exists and the file is not newer than it: continue   # known bad, unchanged
         slow = 1; break
     if more than one runnable copy (version name, regular, executable) exists in $RT: slow = 1   # to prune
     if $RT/.pinned exists but does not hold a version: slow = 1          # adopt repairs it (NEW-4)
if slow:
  sel = $(adopt --launch)
  exit status 129/130/131/143 (hang-up, Ctrl-C, QUIT, TERM): exit with it
  adopt failed, or named something not runnable: read .selected again and run that (LAU-1);
    only if that is not runnable either: "claude: no runnable Claude Code version is available - run:
    claude-termux doctor", exit 127
if $1 is update or install and .pinned holds a version: print the pin note to stderr
self-heal (cheap stats; repairs via adopt --heal):
  - $CCT_LDSO executable, else fatal "Termux glibc is missing - run: claude-termux repair"
  - preload link targets, $PREFIX/glibc/etc/resolv.conf, $PREFIX/glibc/bin/{sh,env} exist, ~/.local/bin/claude
    is a regular executable file - else adopt --heal; if the preload is still invalid: unset LD_PRELOAD and warn
    (DC8, G9)
environment (only if unset, except LD_PRELOAD and PATH):
  PREFIX, TERMUX_VERSION (F9), TMPDIR=$PREFIX/tmp, USER (F12),
  TZ from getprop persist.sys.timezone (F12; GMT+hh[:00] -> Etc/GMT-hh with the sign inverted, other GMT offsets
    left unset, K14),
  BROWSER=termux-open-url (if present), BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1 (K2),
  PATH += ~/.local/bin if absent (U13),
  LD_PRELOAD=<libexec>/preload/$LIB/libtermux-exec.so  (always replaces the inherited value; G6, G7)
    unset instead when CLAUDE_TERMUX_PRELOAD=off or CCT_PRELOAD_MODE=off (config).
  Never touched: LD_LIBRARY_PATH (G8), HOME, SHELL, TERM, proxy and CA variables.
restore BASH_ENV (from CCT_SAVED_BASH_ENV) and the user's BASHOPTS options
exec "$RT/$sel" "$@"          (execfail: if the copy vanished in a prune race, read .selected once more and exec
                               that if it differs and is runnable, LAU-1)
```

argv[0] of the binary is the path of the runnable copy (the sh stub cannot keep the caller's argv[0], C12); an
`ARGV0` variable in the environment is passed through.

The selection rule (not pinned): `.selected`'s mtime equals the mtime of the pristine file it was adopted from
(the runnable copy keeps that mtime too), so "a pristine file newer than `.selected`" means "Claude's updater
installed something since". This gives the same semantics as Claude's own symlink: the most recently installed
version wins, whether it came from `claude update`, auto-update, a channel switch or `claude install X.Y.Z`
(downgrade). While pinned, `.selected` carries the mtime of the newest pristine file, so the fast path is taken
although newer versions are on disk.

## Adoption algorithm (`libexec/adopt`)

Modes: `--launch` (from the launcher), `--select <ver> [--force] [--pin]` (`claude-termux use` with `--pin`, the
installer without), `--unpin`, `--retry` (delete all `.bad` markers, verify the current copy, then as `--launch`),
`--prune`, `--heal`. stdout carries only the selected version; everything else goes to stderr. Progress lines
(`claude: preparing Claude Code X.Y.Z for Termux...`) only when stderr is a terminal; warnings and errors always.
adopt unsets `POSIXLY_CORRECT` and `BASH_ENV` (internal tool; LAU-3, LAU-4). If `XDG_DATA_HOME` or `TMPDIR` is
relative, adopt makes its paths absolute against its cwd (the launcher's), because the gate runs elsewhere.

`--launch`:

1. **Lock.** `mkdir "$RT/.lock"` + pid file. If a live adopt holds it and the current selection is runnable, print
   the selection and exit 0 immediately (never block a start on someone else's adoption); otherwise poll (0.2 s, up
   to 600 s). A lock of a dead pid (or without a pid for more than 10 s) is stolen by an atomic rename. A lock that
   disappears between a failed `mkdir` and the check is simply tried again (NEW-3). Explicit commands (`--select`,
   `--unpin`) always wait.
2. **Clean-up of killed runs first** (LAU-7): temp files of dead pids and gate directories of dead adopts are removed
   before anything counts free space.
3. **Pin marker.** A `.pinned` that exists but holds no version fails closed: warning, the current selection stays
   pinned, the marker is rewritten (NEW-4).
4. **Clock.** If `.selected` is dated in the future, the mtimes of the selection, its pristine file, its copy and
   other future-dated candidates are moved to the present, keeping their order relative to each other and keeping
   sanely dated files newer, and `claude: note: the selected version was dated in the future (device clock was
   wrong); corrected` is printed once (UPD-3).
5. **Pinned** (`.pinned` = P): the result is P. If `RT/P` is gone it is rebuilt from the pristine file (gate
   applies); a pristine file that is gone ends the pin (`the pinned Claude Code P is no longer on this device; pin
   removed`), a rebuild that fails the gate too (`... does not pass the start-up check any more; pin removed`); a
   rebuild that cannot be done now (space, signal) keeps the pin, runs the current or newest runnable copy and
   changes nothing. `.selected` gets the mtime of the newest candidate pristine file (bad ones included).
6. **Not pinned: candidates** = regular, non-empty, executable, non-symlink `$VERS/<name>` with `name` matching
   `^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.+_-]+)?$` (never `*.tmp.*`) and newer than `.selected`, newest first, skipping
   names with a current `.bad` marker (marker not older than the pristine file). For each: the selected version
   written again -> resynchronise `.selected`'s mtime; a runnable copy exists (interrupted earlier) -> select it;
   else adopt it (below). A FAIL moves on to the next candidate; "could not be done now" stops (older candidates
   would hit the same problem). Nothing adopted: keep the current selection, else the newest runnable copy.
7. **Prune** (below), print the result.

**Adopting one version:** check free space (size + 32 MiB on `$RT`'s filesystem, `df -Pk`; on shortage an error and
"could not be done now"), print the progress line, `cp --preserve=timestamps` to `$RT/.c.tmp.$$`, chmod 755, check
that it is ELF64 little-endian with the right `e_machine` (183 aarch64, 62 x86_64; else marked bad), `set-interp` to
`$CCT_LDSO` (a malformed ELF is marked bad), give the copy back the pristine file's mtime, gate, `sync`, `mv -f` to
`$RT/c` (atomic, same directory).

**Gate** (skipped with `CLAUDE_TERMUX_SKIP_GATE=1`). First the glibc loader test (a failure there is reported as a
runtime problem, never as a bad version). Then a private directory `$TMPDIR/claude-gate.<pid>.XXXXXX` with a `home`
subdirectory (mode 700) that is both `HOME` and the **cwd of every step**: the steps never run in the user's
directory, so a project's `.claude/settings.json` hooks cannot run (F17, SEC-1). If no such directory can be
created, the check is skipped with a warning. Environment (`env -i`): `PATH`, `PREFIX`, `TMPDIR`, `TERMUX_VERSION`,
`LANG`, `TERM=dumb`, the epoll flag, `HOME` and `CLAUDE_CONFIG_DIR` in the private directory, `DISABLE_AUTOUPDATER=1`,
`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`, `DISABLE_TELEMETRY=1`, `DISABLE_ERROR_REPORTING=1`,
`NODE_EXTRA_CA_CERTS`/`SSL_CERT_FILE` if set, and the dual preload only when it is usable: links valid, not switched
off (`CCT_PRELOAD_MODE`, `CLAUDE_TERMUX_PRELOAD`), and a bionic program actually starts with it (one fork). If that
last test fails the check runs without the preload and warns (`... checking Claude Code X without it - run:
claude-termux repair`): a preload problem must never produce a `.bad` marker (DEV-1). stdin `/dev/null`; each step
under `timeout -s KILL T`, T = 120 s (`CLAUDE_TERMUX_GATE_TIMEOUT`).

- a. `<tmp> --version` must exit 0 and print `c`.
- b. `exec -a rg <tmp> --version` from a bionic bash with the dual preload (the multicall self-exec the Bash tool's
  search functions do, F2-F4): a crash-like result fails.
- c. `<tmp> --init-only` (starts the event loop and the runtime; exits 0 in ~0.3 s for 2.1.333, offline too): a
  crash-like result fails; a normal non-zero exit does not (the flag may disappear upstream).
- d. `<tmp> --version` with `BUN_OPTIONS=--preload ./spawn.js` (F7; relative path, the cwd is the private home),
  where `spawn.js` makes Bun start `$PREFIX/bin/true` once (`Bun.spawnSync`): the one step that exercises Bun's
  recovery from the trapped `pidfd_open` on Android 8-10 (K2, DC16, DEV-2). Only a crash fails, reason
  `process spawn (Bun.spawnSync)`; any normal exit passes, because the `BUN_OPTIONS` mechanism may disappear
  upstream.

"Crash-like" = exit status >= 126 (126/127 exec failure; 128+N signal: 159 SIGSYS, 139 SEGV, 132 ILL, 134 ABRT, 137
timeout kill) or output containing a crash banner (`Bun has crashed`, `panic(`, `Bad system call`, `Segmentation
fault`, `Illegal instruction`). The gate must never fail for reasons unrelated to the binary (offline, unwritable
`HOME` elsewhere, the preload): a false failure blocks updates. Results that are **not** a verdict ("could not run
now": nothing is marked, the current version runs, the next start tries again, one line on stderr):

- a step killed with SIGKILL **before** its time limit, twice in a row (each step gets one retry): the low-memory
  or phantom-process killer, not the binary (DEV-5): `claude: the start-up check of Claude Code c was killed by
  the system (low memory?); it will run again at the next start`. 137 at or after the time limit is a hang and a
  FAIL;
- a step that ended by HUP/INT/QUIT/TERM: `... was interrupted; it will run again at the next start`;
- `timeout` exit 125 (it could not fork, or the private directory could not be entered): `... could not be run (the
  system could not start it); it will run again at the next start`.

Each step runs in the background and adopt `wait`s for it, so a signal to adopt is handled at once (LAU-2): traps
on HUP/INT/QUIT/TERM exit with 129/130/131/143; the clean-up kills the step's process group (`timeout` leads a group
of its own, so a Ctrl-C never reaches the binary directly), removes the temp copy, the gate directory and the lock,
and marks nothing. The launcher passes these statuses through. If adopt itself is SIGKILLed, nothing can end the
step but its `timeout`; the next adopt removes what is left. fd 3 (the launcher's pipe) is closed for the step,
so a step that outlives a killed adopt cannot keep the launcher waiting (LAU-1).

**FAIL:** delete the temp file, write `$RT/c.bad` (reason, status, date, wrapper version) with the mtime of the
copy that was tested (= of the pristine file it was read from, LAU-5: a pristine file replaced during the check
is newer than the marker and gets its own check), and always print
`claude: Claude Code c failed the Termux start-up check (<reason>); staying on <current>. Details: claude-termux status`.
When no candidate is left and nothing is runnable, exit 1 with a diagnostic (159: seccomp / unsupported device;
126/127: exec restrictions such as the Play build). The marker's mtime keeps the launcher on the fast path until the
pristine file changes.

**PASS / select:** write `.selected` (temp + mv) with the mtime of the new copy, remove `$RT/c.bad`, prune, print
`c`.

`--select <ver> [--force] [--pin]`: the version must have a pristine file or a runnable copy, else exit 1 with
`claude: Claude Code <ver> is not on this device - install it first with: claude install <ver>   (or: bash
install.sh <ver>)`. It is adopted if needed (gate applies unless `--force`). With `--pin` the pin marker is written
first (temp, fsync, rename; a marker that is not a regular file is removed before, and `mv -T` never moves the new
one into a directory); without it an existing pin is removed (the installer's explicit `install.sh VERSION`
is a new explicit choice). `.selected` gets the **newest** mtime among all candidate pristine files, so no file on
disk looks newer: pinned, that keeps the launcher on its fast path; not pinned, the choice holds until Claude's
updater writes a new file.

`--unpin`: remove the marker, give `.selected` back the mtime of its own copy (so everything that arrived since is
pending again), then as `--launch`: the newest waiting version is adopted (gate applies).

### Prune

Built-in cleanup is disabled under an externally managed launcher (U6), so pruning is ours (DC11). With `sel` = the
selection:

- **Pristine files, not pinned:** delete every candidate-named regular file in `$VERS` that is not `sel` and is
  **not newer** than `$VERS/sel`. Files newer than that are pending or bad candidates and are kept: deleting a bad
  pristine file would make Claude download it again at every update check. If `sel` has no pristine file (only its
  runnable copy is left), the reference is `.selected` and only files **strictly older** than it are deleted
  (UPD-2: after `--select`, `.selected` carries the newest file's mtime).
- **Pristine files, pinned:** files not newer than `RT/sel` are deleted (measured against the copy, which keeps its
  pristine file's mtime even when the pinned version's own file is written again, NEW-5). Of the newer ones the
  known-bad ones stay, and exactly one more: the newest, the "waiting" version. With it on disk Claude's updater
  finds its target and does not download it again; `unpin` adopts it. The ones in between are deleted; a zero-size
  placeholder of a download in progress is left alone.
- **Runnable copies:** delete `$RT/<v>` (`v != sel`) unless a live process executes it, found with one
  `readlink /proc/[0-9]*/exe` call (match the path or the path + ` (deleted)`); if `/proc` gives no answer at all,
  nothing is deleted. A copy in use is never deleted: live sessions bake `process.execPath` into their shell
  snapshot functions (F4), and the launcher cannot preserve argv0 for a fallback (C12).
- **Debris:** `.bad` markers whose pristine file is gone; `$RT/.*.tmp.<pid>` and `$RT/.lock.stale.<pid>` of dead
  pids; gate directories of dead adopts; `$VERS/*.tmp.*` older than one day.
- Pruning never touches anything outside `$VERS` (and the gate directories in `$TMPDIR`) and never follows symlinks
  out of it.

**Every version switch downloads again** (UPD-4, decided and documented): as soon as a new version is selected the
previous pristine file is deleted, while Linux keeps it (U16). Keeping it would cost a third ~400 MB file on the
phone permanently (each version exists twice here); not keeping it costs a download whenever the user switches back.
The README states it and gives the pin recipe for staying on an older version.

### Concurrency and crash safety

Every file someone may execute or read as state is written as a temp file plus `mv` in the same directory (DC10);
the data of a new runnable copy and of the pin marker is synced before the rename. The lock serializes adoption; a
second launcher that finds the lock held runs the current selection instead of waiting. An interrupted copy leaves
only a `.tmp.<pid>` file, which the next adopt removes once the pid is dead. No hard links are used (U10). Nothing
persistent is written under `/tmp`, `/etc`, `/usr`, `/sdcard` or `$TMPDIR` (DC12, E9).

## `set-interp FILE NEW_INTERP`

ELF64 little-endian only. Finds the `PT_INTERP` program header (`p_type` 3), appends `NEW_INTERP\0` at the end of
the file, and rewrites only that header's `p_offset` and `p_filesz`. Idempotent: if the tail slot is already ours it
is reused or truncated. Validates before writing and runs only on the temp copy. Uses only `od`, `dd`, `stat`,
`truncate`, `printf` (G3: 0.07 s and ~6 MB RSS, vs. ~812 MB RSS for bionic `patchelf`, which a phone may not have
to spare). Verified: the rewritten file starts through Termux's loader and Bun still finds its `.bun` payload
(x86_64 kernel; arm64 only under qemu, which loads the ELF itself). The kernel side is source-verified for Android
kernels 3.18-6.12 (K9), and the appended bytes lie outside every `PT_LOAD` mapping for any page size (K12).

## Installer

`install.sh [stable|latest|X.Y.Z] [--no-deps] [--wrapper-only] [--force] [--uninstall [--purge]]`.
Environment: `CLAUDE_TERMUX_ALLOW_ROOT=1`, `CLAUDE_TERMUX_DOWNLOAD_BASE` (default
`https://downloads.claude.ai/claude-code-releases`, used by tests to point at a local mirror),
`CLAUDE_TERMUX_STALL_TIMEOUT` (seconds, default 60; for tests).

1. **Preflight** (each refusal explains what to do instead): Termux detection (`uname -o` = Android and dpkg or
   pacman in `$PREFIX`; otherwise point to the official installer); a prefix with only plain path characters;
   refuse uid 0 (E2); write and verify the payload in a stage directory; refuse the Google Play build
   (`TERMUX_VERSION=googleplay*` or a `termux.net` apt source; E6); architecture from `dpkg --print-architecture`
   (E3): aarch64 -> `linux-arm64`, x86_64 -> `linux-x64` with a warning (decided by the loader test), arm/i686
   refused - with `this device runs a 32-bit-only Android ... (reinstalling Termux does not help)` when
   `getprop ro.product.cpu.abilist64` is empty (K15, DEV-4), else the advice to install the 64-bit app; free space
   ~1.1 GiB (`df -Pk`, E1) for a fresh install unless `--force`.
2. **Dependencies** (unless `--no-deps`) with the hardened apt invocation (E2): `update` - judged by exit status and
   by `Failed to fetch` / `Some index files failed to download` in its output, falling back to `pkg update`, which
   lets Termux pick a live mirror and is judged the same way (INS-5) -, `glibc-repo` if `glibc` is not yet
   installable, `update` again, `install --no-install-recommends glibc termux-exec-glibc`, plus `termux-exec` and
   `curl` if missing. Mirror rotation (INS-5): pkg keeps a mirror that answers its availability check (a HEAD
   request for `Release`) while its last update (`pkgcache.bin`) is at most 6 hours old, else it tests the mirrors
   and picks again by itself; a mirror in the middle of a sync answers ("Mirror sync in progress?"). So while the
   fetch from the main repository's mirror (the first `deb` line of `sources.list`) still fails,
   `pkg --check-mirror update` makes pkg pick again (its weighted random pick may return the same mirror), at most
   3 times, each announced (`the package mirror <host> did not deliver its package lists (it may be
   synchronising); asking pkg to pick a mirror again (n/3)...`). No rotation for a failed third-party or glibc
   source, when pkg may not choose (`TERMUX_PKG_NO_MIRROR_SELECT`, or the failed mirror is the single mirror, or
   the only one of a group, chosen with `termux-change-repo`; a group is counted with pkg's own `find`; when
   `sources.list` names another mirror than the chosen one, pkg is asked once and moves to it), or when an update
   reports a package lock (then the step stops at once - after `apt-get update` already, without calling pkg -
   and without an install attempt, with the lock message below); a pkg without `--check-mirror` gets one
   announced attempt. When the lists still did not come, the step warns, tries to install all the same and,
   failing that, ends with its final message, which names `termux-change-repo`. Installed packages are skipped,
   so a re-run is fast and works offline. A held package lock (apt waits up to 300 s for the one that installing
   needs) ends with `another pkg/apt process is running ...` instead of the network hint (INS-7). With pacman: no
   installation, require `glibc` + `termux-exec-glibc`.
3. **Runtime glue** (shared with `claude-termux repair`): the links of the layout above, idempotent, never
   overwriting a non-symlink file in `$PREFIX/glibc`. Then the **preload self-test** (DEV-1): one bionic program
   (`$PREFIX/bin/true`) started with the dual preload. Failure -> warning `this device's Android linker cannot load
   the dual preload (<linker message>); Claude Code will run without termux-exec: ...` and `CCT_PRELOAD_MODE='off'`
   in the config; success -> `'dual'`. K8 says AOSP 8-17 never fails this; the test covers vendor linkers.
4. **Loader test:** `"$CCT_LDSO" --version` must run. It is a static-pie ELF, so this proves that the kernel and
   SELinux allow exec of app-data ELF files and that Termux glibc starts under this device's seccomp filter. Exit
   159 -> seccomp explanation (K5); 126/127 -> exec-restriction explanation.
5. **Our files:** `common.sh` first (an older adopt works with a newer library, not the reverse), then the scripts,
   `VERSION`, `config`, stubs, `claude-termux` link; all atomic. A foreign `$PREFIX/bin/claude` (it may be a symlink
   into npm's tree: never written through) and a foreign regular `~/.local/bin/claude` are renamed to
   `*.pre-claude-code-termux`; the `npm uninstall -g @anthropic-ai/claude-code` hint is printed when the npm package
   exists (U15). All `.bad` markers are removed (a new wrapper may fix what failed).
6. **Claude binary** (unless `--wrapper-only`): with no target given and a runnable selection present (and no
   `--force`), skip (`Claude Code X is already installed; update it with: claude update`). Otherwise the channel is
   the target, else `autoUpdatesChannel` (`stable`/`latest`) from `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json`,
   else `latest` (INS-6). Print `Checking the Claude Code release (<channel or version>)...`, resolve the version
   (`GET $BASE/<channel>`), read checksum and size for the platform from `$BASE/<ver>/manifest.json` with pure
   bash (these small requests: 30 s each, 3 retries). Skip the download if `$VERS/<ver>` already has the right
   sha256. Warn for versions older than 2.1.330 (F14). Download:
   - under a lock `~/.claude/downloads/cct.lock` (pid + process start time, so a recycled pid is not taken for a
     running installer; a dead holder's lock is taken over); an orphaned curl/zstd of a SIGKILLed earlier run that
     still writes our partial file is killed first (NEW-1); partial files of other versions, PID-named files of
     0.1.0 and stage directories older than a day are removed (INS-4); free space for the rest of the download
     plus the runnable copy is checked;
   - to stable names `cct-<ver>-<platform>.zst.part` / `.bin.part` (INS-3). The compressed artefact (U14) is
     preferred when `zstd` exists and `manifest.zst.json` has a checksum: its sha256, then the decompressed
     file's (`head -c <size>`), are verified;
   - each curl run: `--fail --location --connect-timeout 30 --speed-limit 1024 --speed-time 60 -C -`, no
     whole-file time limit (INS-2), no curl `--retry` (its retries throw away what the attempt received). The
     function loops up to 5 attempts, resuming, printing `download interrupted (curl <rc>); resuming (<n>/5)...`.
     Resumed: every curl failure except an HTTP error status (408/429/5xx are resumed too) and a write error -
     network errors, stalls, HTTP/2 framing errors and a curl killed by a signal alike (phone killers SIGKILL
     single child processes). 33/36 (no range support) restart from zero; 416 = already complete (the checksum
     decides);
   - after 5 failed attempts: die `the download was interrupted. Run the installer again to resume it.`, partial
     kept; the next run prints `resuming at N MiB`. A bad compressed artefact (checksum/decompression) or an HTTP
     error status for it -> warning and the uncompressed file; a network failure never triggers that fallback.
     A bad uncompressed checksum -> partial deleted, `does not match the checksum of the release manifest`;
   - curl runs in the background and the installer `wait`s, with traps on HUP/INT/TERM (exit 129/130/143): a closed
     session or Ctrl-C ends curl, removes the lock and the stage directory, keeps the partial file (NEW-2);
   - verify, chmod 755, `mv` to `$VERS/<ver>.tmp.<pid>.cct`, then rename to `$VERS/<ver>`.
7. **Select:** with an explicit target, or when nothing is pinned, `adopt --select <ver>` (gate; a pin is removed:
   `note: the pin on P was removed`). Without a target and while pinned, `adopt --launch`: the pin stays, and with
   `--force` the downloaded channel head waits (`note: Claude Code is pinned to P (claude-termux use); <ver> was
   downloaded but is not used until you run: claude-termux unpin`). A pin marker that holds no version counts as
   a pin here too when a version is selected (NEW-4): `adopt --launch` then repairs it with its warning. When
   step 6 was skipped (already installed), `adopt --launch` as well. On failure: diagnostic, non-zero exit, files
   left in place.
8. **Register** like the official installer: `claude install [<target>]` through our stub, started in `$HOME`
   (never in the caller's directory, SEC-1), with a 600 s limit, not fatal. `timeout --foreground` keeps the
   command in the installer's process group, so a Ctrl-C or a hang-up reaches it too (LAU-2): Claude Code 2.1.333
   then exits within a second and the installer's trap runs. (In a process group of its own the command never saw
   the signal, and the installer reacted only when it was over: about 90 s when the network hangs.) With our
   launcher present this only
   records `installMethod: native` and the channel; nothing is re-downloaded when the target is on disk (U9, U12).
   Skipped when step 6 found Claude Code already installed.
9. **Settle:** `adopt --launch` again (a no-op unless `claude install` downloaded something else), so that the
   summary names the version that will run (`note: 'claude install' selected Claude Code <v>`).
10. **Summary**, with a `pinned:` line while pinned, and a note when `LD_PRELOAD`/`TERMUX_VERSION` are missing from
    the current shell (not started from the Termux app).

Re-running the installer is the upgrade and repair path for our files and is idempotent. `claude-termux
self-update` downloads the installer from `${CLAUDE_TERMUX_INSTALLER_URL:-<raw GitHub URL>}`, checks the shebang,
the project marker, that the last line is exactly `cct_run` (INS-8) and `bash -n`, runs it with `--wrapper-only`,
and then checks that the installed `VERSION` is the announced one (`the update did not take effect ...`).

## Management command (`claude-termux`)

`status` (default; `Claude Code: X (pinned)`, versions with `waiting (pinned to X; claude-termux unpin)`, `not
adopted yet`, `download in progress or incomplete` or the failure reason; `preload: ok|OFF (unloadable on this
device)|BROKEN`), `doctor` (active checks, exit 1 on any FAIL; includes the preload self-test, `Claude Code can start
child processes` = gate step d from a private temp directory, and a pin note), `repair` (packages if their files are
missing, glue, preload self-test, config, stubs, then `adopt --retry`), `use <version> [--force]` (`adopt --select
--pin`), `unpin` (`adopt --unpin`), `retry` (`adopt --retry`), `prune` (`adopt --prune`), `self-update`,
`uninstall [--purge]`, `version`, `help`. The pin and its waiting version are explained in the README.

doctor and the preload mode: config `dual` and the test fails -> `FAIL  the Android linker cannot load the dual
preload: <msg>` (fix: `claude-termux repair`); config `off` and the test fails -> `WARN  preload is off: ...` (nothing
left to repair); config `off` and the test passes -> `WARN  the dual preload is switched off although the Android
linker can load it now` (repair switches back).

**Uninstall** removes only our stubs (by marker; a file the installer had set aside is restored), the libexec
directory, `claude-termux`, glue links that still point where we pointed them and that no package owns, `$RT`, the
installer's `~/.claude/downloads/cct-*` files, the PID-named partial downloads of release 0.1.0 there
(`claude-<ver>-<platform>.<pid>[.zst]`, when that process is gone; INS-4), a download lock that no running
installer holds, and leftovers of
killed runs in `$PREFIX/tmp` and `$TMPDIR` (stage directories that contain our payload or are empty, gate
directories of dead adopts, doctor directories, self-update downloads; NEW-6). `--purge` also removes, in `$VERS`,
the version-named files and `*.tmp.*` files (then `rmdir`; foreign files keep the directory: `kept <VERS> ...`), and
Claude's `<cache>/claude/staging` and `<state>/claude/locks` (then `rmdir` of the empty parent) - never the
`<cache>/claude`, `<state>/claude` or `versions/` directories as a whole (SEC-2). A relative `XDG_DATA_HOME`,
`XDG_CACHE_HOME` or `XDG_STATE_HOME` is skipped (`skipped <VAR> (not an absolute path)`). It never removes
`~/.claude` user data, `~/.claude.json` or the glibc packages (it prints the `apt remove` hint).

## Rejected alternatives

| Alternative | Why rejected | Evidence |
|---|---|---|
| **Run through the loader** (`ld.so claude ...`) | `process.execPath` becomes the loader: Grep/Glob and the shell `grep`/`find`/`rg` functions silently find nothing or run ld.so, self-spawns run the bare loader. dpkg owns the loader, so Claude classifies itself as a package-manager install and `claude update` refuses. | F5, U5 (V) |
| **`grun` / `patchelf`** | `grun` is loader invocation (above). `patchelf-glibc --set-rpath` and `grun -c` produce a segfaulting binary. Bionic `patchelf --set-interpreter` works but needs ~812 MB RSS and is not in the bootstrap. | G3 (V) |
| **In-place patching of `versions/<ver>`** | Claude's updater owns that file. A different-version process hashes it against the signed manifest and re-downloads it on mismatch. Keeping the pristine file and a separate copy avoids this entirely. | U8, C20 (V) |
| **Only `unset LD_PRELOAD` in the launcher** | Fixes the glibc start (G6), but children lose termux-exec: `#!/usr/bin/env` scripts fail (rc 126), git hooks `cannot exec`, `/bin/sh` is Android's mksh on phones. Kept only as the fallback when the dual preload cannot be loaded on a device. | C3, C5 (V, V-emu) |
| **Re-arming bionic termux-exec via `CLAUDE_CODE_SHELL_PREFIX`** (+ `USE_BUILTIN_RIPGREP=0`) | In the default mode every `grep` and `find` the model runs dies with `libc.so: invalid ELF header`, rc 127, because the shell functions re-exec the glibc binary under the bionic preload. | C1, F4 (V) |
| **Disabling Claude's updater** (`DISABLE_AUTOUPDATER=1` + our own updater, as other projects do) | Does not meet the goal: Claude's update UI, channels and minimum-version handling are bypassed. Unnecessary: Claude's updater works end to end with an externally managed launcher on both architectures. The useful part of that approach, a start-up gate with rollback, is kept. | U6, C21 (V, V-qemu) |
| **Keeping the official symlink at `~/.local/bin/claude`, launcher only in `$PREFIX/bin`** | After every update the symlink points at an unrunnable pristine binary until our launcher has run once; Claude's own spawns of `~/.local/bin/claude` (daemon, `--bg`, relaunch) fail in that window. | U4, F6 (V) |
| **musl loader as an alternative runtime** (official musl build + a patched "musl-termux" loader) | It works (the default-arguments scenario passes on a pristine image without glibc) and is simpler at run time, but we would own and distribute a patched libc binary (supply chain, per-arch CI artefacts) or require clang (~600 MB) on the device; on Android <= 12 musl itself issues trapped syscalls (K7); on phones `/bin/sh` would be Android's mksh unless the patch changes; `claude install` from a musl build fetches the musl artefact, which needs the same re-patch; musl builds are Anthropic's secondary Linux target. The launcher is kept libc-agnostic enough that this could be added later. | K7 (V-emu), V |
| **Shipping Claude Code in a `.deb`** | Redistribution; also dpkg would then own the binary path (U5). | DC15, U5, E7 |
| **`LD_LIBRARY_PATH=$PREFIX/glibc/lib` or `GLIBC_LD_PRELOAD` ordering tricks** | `LD_LIBRARY_PATH` kills bionic programs; the ordering trick breaks after dash. | G8 (V) |
| **A DNS shim / resolv redirect** (other projects) | Not needed for 2.1.333: everything except a Datadog probe uses `dns.lookup`, which goes through glibc and `$PREFIX/glibc/etc/resolv.conf`. | F16, C6 (V, V-src) |
| **Ending a pin automatically when `claude update`/`claude install` succeeds** (run them as a child instead of `exec`) | Changes signal, exit-status and argv handling on the hot path; cannot tell "up to date" from a switch; does not cover the TUI auto-updater. Chosen instead: an explicit pin (`use`/`unpin`), a note on `claude update`/`claude install`, and `waiting` in `status`. | U9, UPD-1 (V) |
| **Keeping the previous pristine file** (as Linux does) | ~400 MB more storage permanently on a phone where every version already exists twice; the cost of not keeping it is a download on a switch back. Documented instead. | U16, UPD-4 |

## Review findings referenced in the code

The adversarial review of version 0.1.0 (lenses: real-device fidelity DEV, update semantics UPD, launcher LAU,
security SEC, installer INS, tests TST; NEW = issues found when re-checking the fixes) produced these ids. All were
fixed in 0.2.0 unless noted.

| Id | Finding | Resolution |
|---|---|---|
| DEV-1 | An unloadable bionic half of the dual preload showed as `preload: ok`, and the gate blamed the Claude version. | Preload self-test, `CCT_PRELOAD_MODE`, gate without preload, doctor FAIL. |
| DEV-2 | The gate never made Bun spawn a child; on Android 8-10 every spawn needs Bun's SIGSYS recovery. | Gate step d and the doctor check. |
| DEV-3 | `TZ=GMT+03:00` from the property means the opposite offset in `$TZ`. | Mapped to `Etc/GMT-3` (K14). |
| DEV-4 | 32-bit-only Android on a 64-bit CPU got the advice to install the 64-bit app. | Detected via `ro.product.cpu.abilist64`. |
| DEV-5 | Two SIGKILLs during the gate (low memory, phantom killer) marked a good version bad. | "Killed by the system": not marked. |
| DEV-6 | Docs overstated the linker64 risk and understated the `$LIB` and 16 KB evidence. | K8, K12, K13. |
| UPD-1 | While pinned, Claude's update commands reported success without effect, silently. | Explicit pin, note, `waiting`, `unpin`. |
| UPD-2 | `use OLD` with only a runnable copy of OLD deleted the newer pristine file (re-download). | Strict comparison in prune. |
| UPD-3 | A selection dated in the future blocked all later updates. | Launcher test against `/proc/$$`, date correction in adopt. |
| UPD-4 | Every version switch downloads again (Linux keeps the previous file). | Documented (decision above). |
| UPD-5 | No test of the TUI auto-updater. | T15 (opt-in). |
| LAU-1 | Launcher gave up (127) although a valid selection existed (adopt killed, prune race). | Re-read `.selected`; exec retry. |
| LAU-2 | Ctrl-C / hang-up during the gate was ignored until the step ended. | Background step + `wait`, process-group kill. |
| LAU-3 | `BASH_ENV`/`BASHOPTS` from the user's environment ran inside launcher and adopt. | Stub moves `BASH_ENV` aside; shell options reset. |
| LAU-4 | Under `POSIXLY_CORRECT`, `chmod MODE -- FILE` failed. | No `--` after operands; `POSIXLY_CORRECT` unset in internal tools. |
| LAU-5 | A `.bad` marker took the mtime of a pristine file replaced during the check. | Marker mtime from the tested copy. |
| LAU-6 | A stray non-version executable in `$RT` kept every start on the slow path. | Same test as prune. |
| LAU-7 | A temp copy orphaned by a killed adopt counted against the free-space check. | Removed right after the lock. |
| LAU-8 | A comment claimed argv0 was passed through. | Comment fixed. |
| SEC-1 | The gate ran `--init-only` in the user's cwd: a hostile project's hooks ran without a trust dialog (F17). | Private cwd; installer's `claude install` from `$HOME`. |
| SEC-2 | `uninstall --purge` removed whole `$XDG_*/claude` directories, also for odd `XDG_*` values. | Only Claude's own entries; relative values skipped. |
| INS-1 | Free-space checks used `df --output`, which Termux's toybox `df` lacks. | `df -Pk`. |
| INS-2 | A stalled download could hang forever. | Stall limit. |
| INS-3 | A dropped download was not resumed and fell back to the 3x larger file. | Resume loop, stable names, fallback only for a bad artefact. |
| INS-4 | Killed installers left partial downloads and stage directories forever. | Clean-up at the next download and at uninstall. |
| INS-5 | The dead-mirror fallback never ran (`apt-get update` exits 0); `pkg update` kept a mirror in the middle of a sync. | Output of apt and pkg checked; up to 3 new picks with `pkg --check-mirror update` (none when pkg may not choose another mirror); `termux-change-repo` hint. |
| INS-6 | A bare install ignored the configured channel. | `autoUpdatesChannel`; settle step. |
| INS-7 | Silent long waits on a hanging release request and a held apt lock. | "Checking ..." line, 30 s limit, lock message. |
| INS-8 | `self-update` accepted an installer cut before its last line. | Last line must be `cct_run`; version check. |
| INS-9 | `curl ... \| sh` failed with a cryptic syntax error. | POSIX guard with a hint. |
| NEW-1 | A curl outliving a killed installer kept writing the partial file. | Killed by clean-up; orphan reaped by the next run. |
| NEW-2 | A SIGHUP while waiting in a command substitution often skipped the EXIT trap. | Background curl + `wait`, explicit traps. |
| NEW-3 | Concurrent starts while pinned printed lock warnings and raw shell errors. | Retry when the lock vanished; quiet reads. |
| NEW-4 | A damaged pin marker silently ended the pin. | Fail closed, marker rewritten, warning. |
| NEW-5 | While pinned, re-downloading the pinned version deleted the waiting one. | Prune measures against the runnable copy. |
| NEW-6 | Uninstall left temp directories of killed runs. | Removed with content checks. |
| TST-* | Test gaps (gate crash detection, compressed path, pin, checksum, damaged installer, set-aside, environment, upstream drift, atomic `.selected`, CI). | Tests added; see tests/README.md. |

Comments in `tests/` also cite the work items of the 0.2.0 fix plan ("FIXES A<n>"), which grouped these findings:
A1 = SEC-1; A2 = INS-1; A3 = LAU-1; A4 = LAU-2 and DEV-5; A5 = DEV-1; A6 = DEV-2; A7 = the pin (UPD-1, UPD-2, and
UPD-6: `claude-termux use` had no test); A8 = UPD-3; A9 = INS-2, INS-3, INS-4, INS-7; A10 = INS-5; A11 = INS-6;
A12 = the smaller items (INS-8, INS-9, LAU-3 to LAU-8, SEC-2, DEV-3, DEV-4). The numbered test gaps are TST-1
gate crash detection, TST-2 and TST-3 CI, TST-4 compressed path, TST-5 pin, TST-6 checksum, TST-7 damaged
installer, TST-8 set-aside, TST-9 environment, TST-10 upstream drift, TST-11 atomic `.selected`; names such as
T-GATE, T-ZST or T-INSTALLER are that plan's labels for the groups of checks that close them.

## Known gaps

What the container tests cannot show:

| Item | Containers | Real phone |
|---|---|---|
| `/bin/sh` | absent, or simulated `/bin -> /system/bin` | Android >= 9: `/bin -> /system/bin` (mksh), C5 |
| `/etc/resolv.conf` | Docker's | absent; glibc ignores it anyway (uses `$PREFIX/glibc/etc/resolv.conf`) |
| DNS servers | 8.8.8.8 reachable | static 8.8.8.8/8.8.4.4 in `$PREFIX/etc/resolv.conf`; networks blocking public DNS, private DNS, VPN split DNS and IPv6-only mobile networks may break Claude while Android apps work (inferred) |
| SELinux | none | AOSP policy allows exec of app-data files and same-uid `/proc` reads for the F-Droid/GitHub build (K10); inferred to work on the one phone reported (Android 17; see Evidence base); other vendors' policies (e.g. Samsung) unknown; dlopen of `$TMPDIR/.bun-*.node` not known to have been exercised |
| seccomp | none, or the emulated arm64-equivalent list on x86_64 | the real arm64 filter was in force on the one phone reported (Android 17; whether it trapped any call there is not known); Bun's arm64 SIGSYS handler is not known to have run on a real kernel; on Android 8-10 every spawn needs it (K2), gate step d decides per version |
| ELF loading on arm64 | qemu-user's loader | PT_INTERP-at-EOF source-verified for kernels 3.18-6.12 (K9); executed on a real x86_64 kernel in the containers and, by inference (see Evidence base), on a real arm64 kernel on the one phone reported (kernel version not recorded) |
| bionic linker | Android 9 linker from the image | `$LIB` non-expansion source-verified for every AOSP release tag 8.0-17 (K8); vendor linkers unknown - the installer's preload self-test decides on the device and switches the preload off if needed |
| exec routed through `linker64` | not testable | only the Google Play build (K13); refused by the installer |
| 16 KB pages | 4 KB host pages; qemu-user has no page-size option | binary and Termux glibc are 64 KB aligned, loadable (K12); Bun/JavaScriptCore at run time on a 16 KB kernel unverified |
| old kernels (3.18-4.9, Android 8-9 phones) | not reproducible | Bun documents 5.1 as its minimum kernel; one report implies 4.14 works; unverified |
| `LD_PRELOAD`, `TERMUX_VERSION` | simulated | set by `login`; sshd, Tasker, `RUN_COMMAND` may lack both |
| hard links, procfs, netlink | allowed, or emulated denial | hard links denied; netlink denied from Android 13 (K11) |
| `getprop` | faked | present (time zone, ABI list) |
| phantom process killer, low-memory killer | simulated SIGKILLs only | gate: one retry, then "killed by the system", not marked (DEV-5); installer: download resumed |
| `$TMPDIR` cleared by the app | not reproduced | only short-lived files there (E9) |
| performance | copy 0.3 s, rewrite 0.07 s | first launch after an update copies ~400 MB on phone flash (unmeasured) |

Open items:

1. A real-device run of the acceptance set on at least one arm64 phone (ideally Android 10, 13 and 15/16):
   seccomp + Bun's handler (gate step d on Android 8-10), SELinux exec and `.node` dlopen, `/bin/sh`, `$LIB` in
   `LD_PRELOAD` (preload self-test), PT_INTERP rewrite, `TZ` from `getprop`, interactive TUI, auto-update,
   `claude --bg`, the phantom-process and low-memory killers during the gate and the download. So far there is one
   report (Android 17, see [Evidence base](#evidence-base)): the interactive TUI with its tools works there, and
   with it, by inference, the installation, the PT_INTERP rewrite and SELinux exec; everything else in this list is
   still open, on every Android version.
2. x86_64 Android emulator: does Termux glibc start at all (the installer's loader test decides at run time).
3. 16 KB-page kernels at run time, 3.18-4.9 kernels, vendor-modified linkers and sepolicy.
4. Interactive TUI on a device: a basic session worked on the one phone reported (Android 17, see
   [Evidence base](#evidence-base)); the TUI's background auto-update, the restart onto a new version, resize,
   `/doctor` and the dialog behaviour of U11 have not been seen on a device. In containers the opt-in test T15
   drives the TUI through a pty (start, background auto-update, restart, old session keeps working); resize,
   `/doctor` and the dialog behaviour of U11 on Linux were not compared.
5. OAuth login: `BROWSER=termux-open-url` and the paste-code fallback are inferred from code; on the one phone
   reported a Claude account was logged in, but how (the browser opened by itself, a pasted code, or credentials
   from elsewhere) was not recorded. Still open: the localhost callback while Termux is in the background;
   clipboard (OSC 52).
6. MCP: stdio servers via `npx`/`uvx`/absolute paths, MCP OAuth callback, the browser-bridge socket (possibly in
   `/tmp`); statusLine commands; plugins.
7. Which features reach the two unguarded `os.networkInterfaces()` call sites (F15), which throw when netlink is
   denied (Android 13+, K11).
8. DNS on networks that block 8.8.8.8 or use private DNS: no mitigation beyond documenting
   `$PREFIX/etc/resolv.conf`.
9. `pkg upgrade` of `glibc` with existing runnable copies (the interpreter path stays the same; not exercised), and a
   later install of `bash-glibc`/`glibc-runner`, which may replace our `$PREFIX/glibc/bin` links (then `/bin/sh` in
   the glibc process becomes glibc bash).
10. termux-exec library layouts: the 2.x name (`libtermux-exec-ld-preload.so`) and the 1.x name
    (`libtermux-exec.so`) are both detected, but only 2.x was tested; the 1.x packages of older F-Droid installs
    were not read; a future 3.x layout is unknown.
11. Signature verification of the first download (`manifest.json.sig`, GPG, U14): not done; only the manifest
    sha256 over HTTPS is checked. Later versions are downloaded and checked by Claude's own updater.
12. Stability of the externally-managed-launcher mode in future Claude Code releases (verified with 2.1.330 and
    2.1.333), of the wording of its Warning/Fix lines, of `--init-only` and `BUN_OPTIONS` (the gate treats a normal
    exit of steps c and d as a pass for this reason), and of server-side gates (dpkg probe, manifest signature
    enforcement).
13. Disk usage: the two-copies-per-version cost (~800 MB on arm64). A stub in place of the pristine file would halve
    it, but an older running session would then re-download the pristine file (U8); not adopted.

## Tests

`tests/run.sh` runs the acceptance tests in `termux/termux-docker` containers against a local release mirror (with
compressed artefacts and fault injection), fake version binaries and a mock Anthropic API; see
[tests/README.md](../tests/README.md). The default set is T01-T12, T14 and T16-T19 on x86_64 (T12 under the
emulated Android 14 seccomp filter); `--arch aarch64` runs it on the arm64 image under qemu, where the checks that
need `/proc/<pid>/exe` or ptrace are skipped visibly; T13 (aarch64 smoke) and T15 (interactive TUI auto-update,
needs `pyte`) are opt-in. Tests tagged `network` (T02, T03, T13, T15) need the real release server, because
Claude's own updater cannot be redirected. CI (`.github/workflows/ci.yml`) runs shellcheck, `tools/build.sh --check`
and `bash -n install.sh` on every push and pull request, `tests/run.sh --offline` (the default set without the
`network` tests) on pull requests and pushes to `main`, and, on a manual `workflow_dispatch` with the input
`integration`, the default set or the tests given in the input `tests`.
