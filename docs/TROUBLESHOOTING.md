# Troubleshooting

Start with:

```sh
claude-termux doctor
```

It checks the glibc loader, DNS, the preload links, the launchers, `claude --version`, the built-in search tool,
the environment, the Termux build and free space, and prints a fix for every `WARN` and `FAIL`.
`claude-termux status` shows which Claude Code versions are on the device and why a version failed the start-up
check.

Remember that this project has so far been tested in Termux containers, not on a physical phone (see the
[README](../README.md)). If you hit a problem that is not listed here, please report it together with the output of
`claude-termux doctor`.

## Quick reference

| Symptom | Likely cause | Fix |
|---|---|---|
| Exit status 159, `Bad system call` | Android's seccomp filter blocked a system call | [details](#exit-status-159-or-bad-system-call) |
| `cannot execute: required file not found` (status 127) | the unmodified binary was started directly, or Termux glibc is missing | [details](#cannot-execute-required-file-not-found) |
| `libc.so: invalid ELF header` | a glibc program was started with Android's `termux-exec` in `LD_PRELOAD` | [details](#libcso-invalid-elf-header) |
| `CANNOT LINK EXECUTABLE ... not found` from ordinary Termux commands | a dangling entry in `LD_PRELOAD` | [details](#cannot-link-executable--not-found) |
| Network errors, `EAI_AGAIN`, `getaddrinfo`, `api.anthropic.com` cannot be resolved | glibc uses `$PREFIX/etc/resolv.conf`, which this network blocks, or a DNS link is missing | [details](#dns-failures) |
| `claude: Claude Code X failed the Termux start-up check (...); staying on Y` | a new version crashed in the start-up check; you keep the previous one | [details](#a-new-version-failed-the-start-up-check) |
| `claude: no runnable Claude Code version is available` | no version passed the start-up check, or none is on disk | [details](#no-runnable-claude-code-version-is-available) |
| Installer refuses because of free space; `claude` cannot prepare a new version | not enough storage | [details](#low-disk-space) |
| Shell commands, hooks or MCP servers die with signal 9; `[Process completed (signal 9)]` | Android's phantom process killer | [details](#processes-killed-with-signal-9-phantom-process-killer) |
| Login does not open a browser | `termux-open-url` missing or not working | [details](#login-and-the-browser) |
| Installer says this is the Google Play build | the Play build has no glibc packages and cannot run the binary | [details](#google-play-build-of-termux) |
| `claude doctor` / `claude update`: launcher "was not created by the native installer" | expected with this project | [details](#the-launcher-note-in-claude-doctor) |
| `claude doctor` reports an npm installation | leftover `npm install -g @anthropic-ai/claude-code` | [details](#npm-leftover-warning) |
| `Claude is managed by a package manager` | Claude was started through the glibc loader instead of the launcher | [details](#claude-is-managed-by-a-package-manager) |
| Installer refuses: architecture `arm` or `i686` | 32-bit Termux | [details](#32-bit-termux) |

## Exit status 159 or `Bad system call`

Status 159 is 128 + 31, the SIGSYS signal: Android's seccomp filter for apps blocked a system call.

- **During installation** (the loader test): this device does not let Termux's glibc start at all. This is
  expected on x86_64 Android, where the filter blocks a system call inside glibc's own loader. There is no fix in
  this project; Claude Code cannot run natively on such a device.
- **In the start-up check of a new version:** the version is marked as failed and you stay on the previous one, see
  [below](#a-new-version-failed-the-start-up-check).
- **While Claude Code runs:** the launcher sets `BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1` (avoids the one system
  call that Android 11 to 14 block for Claude Code). It only sets it if it is unset: make sure your shell does not set
  it to something else. Claude Code 2.1.330 and newer handle the remaining blocked calls; older versions may not
  (the installer warns about them). Run `claude-termux doctor` and report the case with your Android version.

## `cannot execute: required file not found`

The official binary names `/lib/ld-linux-aarch64.so.1` (or `/lib64/ld-linux-x86-64.so.2`) as its loader, which does
not exist on Android. You see this message when the file Claude downloaded is started directly, for example:

- you ran `~/.local/share/claude/versions/<version>` by hand: start Claude Code with `claude` instead;
- `~/.local/bin/claude` was replaced by a symlink into `versions/` (for example by Claude's official installer, or
  after `claude doctor`'s suggestion to remove it). Running `claude` once rewrites it; `claude-termux repair` does
  the same.

If the message is `claude: Termux glibc is missing - run: claude-termux repair`, the glibc loader itself is gone
(the `glibc` package was removed). Run `claude-termux repair`; if the package is not installed, re-run the
installer, which installs it:

```sh
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash
```

## `libc.so: invalid ELF header`

Full form: `error while loading shared libraries: .../libtermux-exec...so: invalid ELF header` or
`.../glibc/lib/libc.so: invalid ELF header`, status 127. A glibc program (Claude Code, or its embedded `rg`, `ugrep`
or `bfs`) was started with Android's own `termux-exec` library in `LD_PRELOAD`, which glibc cannot load.

The launcher avoids this by setting `LD_PRELOAD` to a path that works for both C libraries. You see the error when:

- the runnable copy in `~/.local/share/claude/versions/termux/` was started directly instead of through `claude`;
- something set `LD_PRELOAD` again inside Claude Code's process tree, for example `export LD_PRELOAD=...` in a
  shell startup file that the Bash tool reads (`~/.bash_profile`, `~/.profile`): remove that line;
- `CLAUDE_TERMUX_PRELOAD=off` is set and a child process brought the Android library back.

Run `claude-termux doctor`; its preload and search-tool checks show whether the launcher's setup is intact.

## `CANNOT LINK EXECUTABLE ... not found`

Every ordinary Termux program (bash, git, ls) fails this way when `LD_PRELOAD` names a file that does not exist.
The launcher checks its preload links at every start, repairs them, and if that is not possible starts Claude Code
without `LD_PRELOAD` and prints a one-line warning (shebang scripts and git hooks may then fail inside Claude Code).
Fix the links with:

```sh
claude-termux repair
```

If the warning stays, check that the `termux-exec` and `termux-exec-glibc` packages are installed
(`claude-termux status` shows their versions); re-running the installer installs missing packages.

## DNS failures

Symptoms: Claude Code cannot connect, errors mention `EAI_AGAIN`, `getaddrinfo` or `ENOTFOUND`, while the Android
browser works. `claude-termux doctor` reports `cannot resolve api.anthropic.com through Termux glibc`.

Claude Code resolves names through Termux's glibc, which reads the nameservers from `$PREFIX/etc/resolv.conf`
(through a link at `$PREFIX/glibc/etc/resolv.conf`). It does not use Android's resolver, Android's private DNS
setting or a VPN's DNS. Termux ships `8.8.8.8` and `8.8.4.4` there.

- If doctor says `$PREFIX/glibc/etc/resolv.conf` is missing: run `claude-termux repair`.
- If the network blocks public DNS servers (some company, school or hotel networks): edit `$PREFIX/etc/resolv.conf`
  and put a nameserver there that this network allows (for example the router's address), one line per server:
  `nameserver <address>`.

## A new version failed the start-up check

Message (always printed once, even outside a terminal):

```
claude: Claude Code X failed the Termux start-up check (<reason>); staying on Y. Details: claude-termux status
```

Before switching to a version that Claude's updater installed, the launcher runs it a few times in a clean
environment. If it crashes, the version is marked as failed and you keep using the previous one. Nothing else is
needed: the next update from Claude (or a fixed release) is tested again automatically.

- `claude-termux status` shows the reason and exit status (159: blocked system call; 139: segmentation fault;
  137: the check timed out after 120 s; 126/127: the file could not be executed).
- `claude-termux retry` runs the check again (useful after `claude-termux repair` or a Termux package upgrade).
- On a slow or busy phone the check may time out. Retry; the time limit can be raised with
  `CLAUDE_TERMUX_GATE_TIMEOUT=<seconds> claude-termux retry`.
- To go to a specific version that is on the device: `claude-termux use <version>`. `claude-termux use <version>
  --force` skips the check (at your own risk).

Please report versions that fail the check, with the output of `claude-termux status`.

## `no runnable Claude Code version is available`

The launcher found no version that passed the start-up check. Run `claude-termux doctor`. Common causes:

- every version on disk failed the check: see the reasons in `claude-termux status`, then `claude-termux retry`;
- the downloaded versions were deleted: re-run the installer, which downloads Claude Code again;
- not enough space to prepare the new version: see [Low disk space](#low-disk-space).

## Low disk space

Each Claude Code version is about 400 MB and is kept twice (the original plus the runnable copy); during an update
old and new version exist side by side. The installer refuses to start with less than about 1.1 GiB free (override
with `--force` at your own risk). When a new version arrives and there is not enough space to prepare it (its size
plus 32 MiB), the launcher prints an error and keeps running the current version.

Free space:

```sh
claude-termux prune
```

removes old versions that nothing uses any more (a version a running Claude session still uses is kept until it
ends; close other sessions and prune again). Also check `~/.claude/downloads/` for interrupted downloads of the
installer.

## Processes killed with signal 9 (phantom process killer)

Android 12 and newer limit the number of background child processes of apps and kill the rest with signal 9. Termux
shows `[Process completed (signal 9) - press Enter]`, or shell commands, hooks and MCP servers that Claude Code
starts die without a message. This affects all of Termux, not only Claude Code; `claude-termux doctor` prints a note
on Android 12+.

The Termux wiki page on the phantom process killer explains how to turn it off. On recent Android versions the
developer options have a setting "Disable child process restrictions"; on others it needs `adb` from a computer.

## Login and the browser

When Claude Code wants to open a web page (for example to log in), the launcher has set `BROWSER=termux-open-url`,
which opens the page in your Android browser. If nothing opens:

- check that `termux-open-url` exists (`termux-tools` package, part of every Termux installation);
- copy the URL that Claude Code prints, open it in a browser yourself, and paste the code shown after login back
  into Claude Code.

This flow has not been tested on a real device yet.

## Google Play build of Termux

The installer refuses with a message about the Google Play build. That build's package repository has no `glibc`
packages, and it cannot execute program files from the app's data directory the way this project needs. Install
Termux from F-Droid or from the Termux GitHub releases instead. The Play build and the F-Droid/GitHub builds are
signed with different keys and cannot be installed over each other: back up your Termux files, uninstall the Play
build, then install the other one.

## The launcher note in `claude doctor`

`claude doctor` and `claude update` print a note that `~/.local/bin/claude` "was not created by the native
installer" and that "auto-update leaves it untouched", followed by "If you put a launcher wrapper there on purpose,
this is expected". **This is expected** with this project and is the only such note you should see. Updates still
install, and doctor still says `Running: native`. Do not remove `~/.local/bin/claude` as the note suggests; the
launcher would recreate it on the next start.

If doctor also says that `~/.local/bin` is not in your `PATH`, you started Claude Code without the launcher (for
example by running the copy in `versions/termux/` directly); start it with `claude`.

## npm leftover warning

`claude doctor` reports a second installation when both `$PREFIX/bin/claude` from npm and the npm package
`@anthropic-ai/claude-code` exist. The installer moves an existing `$PREFIX/bin/claude` aside
(`$PREFIX/bin/claude.pre-claude-code-termux`) and prints the command to remove the npm package:

```sh
npm uninstall -g @anthropic-ai/claude-code
```

Run it, then run `claude-termux repair` if `claude-termux status` shows that `$PREFIX/bin/claude` is no longer the
launcher.

## `Claude is managed by a package manager`

`claude update` prints this when Claude Code was started through the glibc loader (`ld.so claude`, or a `grun`
style wrapper from another project): the loader belongs to the `glibc` package, so Claude believes a package manager
owns it. Start Claude Code with `claude` (this project's launcher). `claude-termux status` shows whether
`$PREFIX/bin/claude` and `~/.local/bin/claude` are this project's launchers.

## 32-bit Termux

Claude Code is only built for 64-bit processors. If the installer says the Termux architecture is `arm` or `i686`
but your device has a 64-bit processor, install the 64-bit (aarch64) Termux build.

## Starting Claude Code outside the Termux app

Over SSH, from Tasker or with `RUN_COMMAND`, the Termux app's environment (`LD_PRELOAD`, `TERMUX_VERSION`) may be
missing. The launcher sets what Claude Code needs itself, and the installer summary notes it when you install from
such a shell. This has not been tested; please report problems.
