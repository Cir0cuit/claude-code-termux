# Troubleshooting

Start with:

```sh
claude-termux doctor
```

It checks the Termux build, the glibc loader, the preload links and whether this device's Android linker loads
them, DNS, the launchers, `claude --version`, the built-in search tool, whether Claude Code can start a child
process, the environment and free space, and prints a fix for `WARN` and `FAIL` lines where there is one.
`claude-termux status` shows which Claude Code versions are on the device, which one is selected or pinned, and why
a version failed the start-up check.

If you hit a problem that is not listed here, please report it together with the output of `claude-termux report`
(the doctor's output plus device details, without your user name; `--copy` puts it on the clipboard).

## Quick reference

| Symptom | Likely cause | Fix |
|---|---|---|
| Exit status 159, `Bad system call` | Android's seccomp filter blocked a system call | [details](#exit-status-159-or-bad-system-call) |
| `cannot execute: required file not found` (status 127) | the unmodified binary was started directly, or Termux glibc is missing | [details](#cannot-execute-required-file-not-found) |
| `libc.so: invalid ELF header` | a glibc program was started with Android's `termux-exec` in `LD_PRELOAD` | [details](#libcso-invalid-elf-header) |
| `CANNOT LINK EXECUTABLE ... not found` from ordinary Termux commands | a dangling entry in `LD_PRELOAD` | [details](#cannot-link-executable--not-found) |
| `this device's Android linker cannot load the dual preload` | the preload setting does not work on this device | [details](#the-android-linker-cannot-load-the-dual-preload) |
| Network errors, `EAI_AGAIN`, `getaddrinfo`, `api.anthropic.com` cannot be resolved | glibc uses `$PREFIX/etc/resolv.conf`, which this network blocks, or a DNS link is missing | [details](#dns-failures) |
| `claude: Claude Code X failed the Termux start-up check (...); staying on Y` | a new version crashed in the start-up check; you keep the previous one | [details](#a-new-version-failed-the-start-up-check) |
| `the start-up check of Claude Code X was killed by the system (low memory?)` | Android killed the check; nothing is marked | [details](#the-start-up-check-was-killed-interrupted-or-could-not-run) |
| A new version starts but misbehaves | a bug in that release | `claude-termux rollback`, [details](#a-new-version-misbehaves) |
| `claude update` says "Successfully updated", but `claude --version` shows the old version | a version is pinned with `claude-termux use` | [details](#claude-says-it-updated-but-the-old-version-still-runs) |
| `claude: no runnable Claude Code version is available` | no version passed the start-up check, or none is on disk | [details](#no-runnable-claude-code-version-is-available) |
| Installer: `the download was interrupted`, or it seems stuck | network loss or a stalled connection | [details](#installer-download-interrupted) |
| Installer: `another claude-code-termux installer is running` / `another pkg/apt process is running` | a second installer, or `pkg`/`apt` in another session | [details](#another-installer-or-pkg-is-running) |
| Installer: `Mirror sync in progress?`, `Unable to locate package glibc-repo`, `asking pkg to pick a mirror again` | the package mirror is being synchronised or broken | [details](#a-package-mirror-is-synchronising-or-broken) |
| Installer refuses because of free space; `claude` cannot prepare a new version | not enough storage | [details](#low-disk-space) |
| Shell commands, hooks or MCP servers die with signal 9; `[Process completed (signal 9) - press Enter]` | Android's phantom process killer | [details](#processes-killed-with-signal-9-phantom-process-killer) |
| `claude: note: the selected version was dated in the future (device clock was wrong); corrected` | the clock was wrong when a version was installed | [details](#messages-about-the-clock-and-the-pin-marker) |
| No notification, the wake lock stays, extra keys do not appear | Termux:API missing, or a session from before | [details](#notifications-keep-awake-and-extra-keys) |
| Login does not open a browser | `termux-open-url` missing or not working | [details](#login-and-the-browser) |
| Installer says this is the Google Play build | the Play build has no glibc packages and cannot run the binary | [details](#google-play-build-of-termux) |
| `claude doctor` / `claude update`: launcher "was not created by the native installer" | expected with this project | [details](#the-launcher-note-in-claude-doctor-and-claude-update) |
| `claude doctor` reports an npm installation | leftover `npm install -g @anthropic-ai/claude-code` | [details](#npm-leftover-warning) |
| `claude update` refuses because Claude thinks a package manager installed it | Claude was started through the glibc loader instead of the launcher | [details](#claude-update-refuses-package-manager) |
| Installer refuses: architecture `arm` or `i686` | 32-bit Termux, or a 32-bit-only Android | [details](#32-bit-termux) |

## Exit status 159 or `Bad system call`

Status 159 is 128 + 31, the SIGSYS signal: Android's seccomp filter for apps blocked a system call.

- **During installation** (the loader test): this device does not let Termux's glibc start at all. This is
  expected on x86_64 Android, where the filter blocks a system call inside glibc's own loader. There is no fix in
  this project; Claude Code cannot run natively on such a device.
- **In the start-up check of a new version:** the version is marked as failed and you stay on the previous one, see
  [below](#a-new-version-failed-the-start-up-check). A reason that starts with `process spawn (hook)`
  means the version crashed while starting a child process. Please report it with your Android version.
- **While Claude Code runs:** the launcher sets `BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1` (avoids the one system
  call that Android 11 to 14 block for Claude Code). It only sets it if it is unset: make sure your shell does not set
  it to something else: then Android 11 to 14 block that call; Claude Code 2.1.330 and newer recover from it, older
  versions crash (the installer warns about them). Run `claude-termux doctor` (its line `Claude Code can start child processes`
  tests one child process) and report the case with your Android version.

## `cannot execute: required file not found`

The official binary names `/lib/ld-linux-aarch64.so.1` (or `/lib64/ld-linux-x86-64.so.2`) as its loader, which does
not exist on Android. You see this message when the file Claude downloaded is started directly, for example:

- you ran `~/.local/share/claude/versions/<version>` by hand: start Claude Code with `claude` instead;
- `~/.local/bin/claude` was replaced by a symlink into `versions/` (for example by Claude's official installer).
  Running `claude` once rewrites it; `claude-termux repair` does the same.

If the message is `claude: Termux glibc is missing - run: claude-termux repair`, the glibc loader itself is gone
(the `glibc` package was removed). Run `claude-termux repair`, which installs the packages again when their files
are missing; or re-run the installer:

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
  `~/.bashrc` (or `~/.zshrc`), which Claude Code sources for its Bash tool: remove that line;
- `CLAUDE_TERMUX_PRELOAD=off` is set, or the preload is switched off on this device (see
  [below](#the-android-linker-cannot-load-the-dual-preload)), and a child process brought the Android library back.

Run `claude-termux doctor`; its preload and search-tool checks show whether the launcher's setup is intact.

## `CANNOT LINK EXECUTABLE ... not found`

Every ordinary Termux program (bash, git, ls) fails this way when `LD_PRELOAD` names a file that does not exist.
The launcher checks its preload links at every start, repairs them, and if that is not possible starts Claude Code
without `LD_PRELOAD` and prints
`claude: warning: termux-exec preload is broken; #!/usr/bin/env and /bin/sh scripts may fail - run: claude-termux repair`.
Fix the links with:

```sh
claude-termux repair
```

If the warning stays, check that the `termux-exec` and `termux-exec-glibc` packages are installed
(`claude-termux status` shows their versions); re-running the installer installs missing packages.

## The Android linker cannot load the dual preload

The launcher puts one path into `LD_PRELOAD` that works for both C libraries: it contains a directory literally
named `$LIB`, which Android's linker takes literally and glibc expands (see the README, "How it works"). Android's
own linker does this in every release from 11 to 17 (checked in the Android source); a phone maker's modified
linker could behave differently. The installer and `claude-termux repair` therefore start one Termux program with
this setting. If that fails they print

```
claude-termux: warning: this device's Android linker cannot load the dual preload (<linker message>); Claude Code will run without termux-exec: scripts with #!/usr/bin/env or /bin/sh shebangs may fail inside Claude
```

and record `CCT_PRELOAD_MODE='off'` in `$PREFIX/libexec/claude-code-termux/config`. Claude Code then starts without
`LD_PRELOAD` (`claude-termux status`: `preload: OFF (unloadable on this device)`; doctor:
`WARN  preload is off: ...`). Claude Code itself works, but scripts started inside it whose first line is
`#!/usr/bin/env ...` or `#!/bin/sh`, and git hooks, may fail.

If doctor says `FAIL  the Android linker cannot load the dual preload: ...`, the test fails now but the
configuration still says the preload is on: run `claude-termux repair`. A start-up check that finds the preload
unloadable says so (`checking Claude Code X without it - run: claude-termux repair`) and does not blame the Claude
Code version. If a later Termux update fixes it, doctor says
`the dual preload is switched off although the Android linker can load it now`; `claude-termux repair` switches it
back on.

Please report such a device (phone model, Android version, the linker message).

## DNS failures

Symptoms: Claude Code cannot connect, errors mention `EAI_AGAIN`, `getaddrinfo` or `ENOTFOUND`, while the Android
browser works. `claude-termux doctor` reports `cannot resolve api.anthropic.com through Termux glibc`.

Claude Code resolves names through Termux's glibc, which reads the nameservers from `$PREFIX/etc/resolv.conf`
(through a link at `$PREFIX/glibc/etc/resolv.conf`). It does not use Android's resolver, Android's private DNS
setting or a VPN's DNS. Termux ships `8.8.8.8` and `8.8.4.4` there.

- If doctor says `$PREFIX/glibc/etc/resolv.conf is missing or dangling`: run `claude-termux repair`.
- If doctor says `although Android can: this network blocks the nameservers that glibc uses` (some company, school or
  hotel networks do): run `claude-termux dns auto`. It asks the configured servers, some public ones and the router of
  the network, and writes the first two that answer to `$PREFIX/etc/resolv.conf`. If none does, look up the DNS
  address in the Android Wi-Fi settings and run `claude-termux dns set <address>`. `claude-termux dns` tests the
  current servers; `claude-termux dns reset` restores the original file, for example when you are back on another
  network.
- If it says `neither through Termux glibc nor through Android`: the phone has no working connection.

## A new version failed the start-up check

Message (always printed once, even outside a terminal):

```
claude: Claude Code X failed the Termux start-up check (<reason>); staying on Y. Details: claude-termux status
```

Before switching to a version that Claude's updater installed, the launcher runs it three times in a clean
environment and a private temporary directory: `--version` (must print the version), the built-in search tool
(`exec -a rg`) and a short start-up (`--init-only`) during which a hook makes it start one child process. If that last
step crashes it is run once more without the hook, to tell `--init-only` from `process spawn (hook)`. Each step has a time limit of 120 seconds. If `--version` does not exit 0 with the version, or a
step crashes (a signal, an exit status of 126 or more, or crash output such as `Bun has crashed`, `panic(` or
`Segmentation fault`) or hits its time limit, the version is marked as failed
and you keep using the previous one; a normal non-zero exit of the last two steps is not a failure. Nothing else
is needed: the next update from Claude (or a fixed release) is tested again automatically, and the launcher does
not test the failed file again on every start.

- `claude-termux status` shows the reason, for example `--version: SIGSEGV, status 139`,
  `process spawn (hook): SIGSYS (blocked system call), status 159`,
  `--init-only: killed or timed out, status 137` (the step hit its time limit), or
  `--version: not found or loader missing, status 127` (the file could not be executed).
- `claude-termux retry` runs the check again (useful after `claude-termux repair` or a Termux package upgrade).
  `claude-termux repair` and every run of the installer also clear the failure marks.
- On a slow or busy phone the check may time out. Retry; the time limit can be raised with
  `CLAUDE_TERMUX_GATE_TIMEOUT=<seconds> claude-termux retry`.
- To go to a specific version that is on the device: `claude-termux use <version>` (this pins it, see the README).
  `claude-termux use <version> --force` skips the check (at your own risk).

Please report versions that fail the check, with the output of `claude-termux status`.

## The start-up check was killed, interrupted or could not run

None of these marks the version as failed; the check simply runs again at the next start of `claude`, and this
start runs the version you had before.

- `claude: the start-up check of Claude Code X was killed by the system (low memory?); it will run again at the next start`:
  a step was killed with SIGKILL before its time limit, twice in a row. That does not come from Claude Code itself
  but from Android (low memory, or the phantom process killer, see
  [below](#processes-killed-with-signal-9-phantom-process-killer)). Close other apps, or start `claude` again later.
- `claude: the start-up check of Claude Code X was interrupted; it will run again at the next start`: the checked
  program received a hang-up, interrupt, quit or termination signal from outside.
- `claude: the start-up check of Claude Code X could not be run (the system could not start it); it will run again at the next start`:
  no process could be started for the check (for example the process limit was reached).
- Ctrl-C, or closing the Termux session, while `claude` prepares a new version: `claude` stops at once with nothing
  printed; the temporary copy is removed and nothing is recorded.

## A new version misbehaves

The version passed the start-up check, but something does not work in it. Go back to the version you had before
and pin it:

```sh
claude-termux rollback
```

The previous version's file is normally deleted as soon as the new version runs, so it has to be downloaded again;
`rollback` asks first and lets Claude's own updater do it. Without the pin, Claude's background update would bring
the newer version back at the next check. When a fixed release is out, run `claude-termux unpin`.

- For another version than the previous one: `claude-termux use 2.1.330`.
- `no earlier version is recorded yet`: the switch happened before claude-code-termux 0.3.0; use `claude-termux use`.
- If the current version cannot even download: re-run the installer with the version you want, then pin it:

```sh
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- 2.1.330
```

```sh
claude-termux use 2.1.330
```

## Claude says it updated, but the old version still runs

`claude-termux use` pins a version. While it is pinned, Claude's updater still downloads new versions and reports
`Successfully updated ...` or `Update installed · Restart to update`, but `claude` keeps running the pinned version.
`claude update` and `claude install` print a note about it first:

```
claude: note: Claude Code is pinned to X (claude-termux use); updates are downloaded but not used until you run: claude-termux unpin
```

`claude-termux status` shows `Claude Code: X (pinned)` and the downloaded version as `waiting`. To use it:

```sh
claude-termux unpin
```

## `no runnable Claude Code version is available`

The launcher found no version that passed the start-up check. Run `claude-termux doctor`. Common causes:

- every version on disk failed the check: see the reasons in `claude-termux status`, then `claude-termux retry`;
- the downloaded versions were deleted: re-run the installer, which downloads Claude Code again;
- not enough space to prepare the new version: see [Low disk space](#low-disk-space);
- a pinned version could not be prepared just now
  (`claude: the pinned Claude Code X could not be prepared just now, and no other version is ready to run`): start
  `claude` again; free some space if the message before it says so.

## Installer download interrupted

The installer downloads Claude Code to `~/.claude/downloads/cct-<version>-<platform>.zst.part` (compressed) or
`.bin.part`. When the connection drops or stalls (under 1 KiB/s for 60 seconds), or curl fails or is killed in any
other way except an HTTP error status (408, 429 and 5xx are resumed too) or a write error, it continues where it
stopped, up to five attempts in one run:

```
claude-termux: download interrupted (curl 56); resuming (2/5)...
```

After the fifth attempt it stops with

```
claude-termux: the download was interrupted. Run the installer again to resume it.
claude-termux: Check the network connection and run the installer again.
```

and keeps the partial file. Run the installer again (same command); it prints `resuming at N MiB`. The same
happens when you press Ctrl-C, close Termux, or Android kills the installer: the next run resumes. If the earlier
installer was killed while its download was still running, the next run first stops that download
(`claude-termux: an earlier installer run was killed and its download was still running; stopping it (process N)`).

- `the downloaded file does not match the checksum of the release manifest.`: the file is deleted; run the
  installer again. If it keeps failing, something on the network alters the download.
- `warning: the compressed download could not be verified; downloading the uncompressed file instead`: the
  compressed file was damaged; the installer takes the uncompressed one (about three times larger). The same with
  `warning: the compressed download is not available (curl N)` when the server refuses the compressed file.
- `the download failed (curl N).`: the server refused the uncompressed file with an HTTP error; the partial file is
  deleted. Check the network connection, then run the installer again.
- `cannot reach the Claude Code download service`: no connection to `downloads.claude.ai`. The installer first
  prints `Checking the Claude Code release (...)...`; each of these small requests gives up after 30 seconds and is
  tried up to four times.
- To start a download from zero, run the installer with `--force`.

Partial downloads of other versions are removed by the next installer run that downloads; `claude-termux uninstall`
removes all of them. The same goes for what an interrupted installer of release 0.1.0 left there
(`claude-<version>-<platform>.<number>` or `...<number>.zst`, up to about 400 MB): such a file is not used by
anything and can also be deleted by hand.

## Another installer or pkg is running

- `claude-termux: another claude-code-termux installer is running (process N)` /
  `Wait for it to finish, then run the installer again.`: only one installer can download at a time. If no
  installer is running any more (for example its Termux session was closed), run the installer again: it detects
  a lock that no running process holds and takes it over.
- `claude-termux: another pkg/apt process is running (it holds the package lock). Wait for it to finish, then run the installer again.`:
  `pkg` or `apt` is running in another Termux session (when it held the lock for installing, the installer waited
  up to 5 minutes for it). Let it finish, then run the installer again.
- `could not install the required Termux packages (glibc-repo, glibc, termux-exec-glibc).`: the installer shows
  the last lines of apt's output. If the package mirror is unreachable, the installer has already tried
  `pkg update`, which picks another mirror; check the network, run `pkg update` (or `termux-change-repo`) and the
  installer again. See also the next section.

## A package mirror is synchronising or broken

apt's output (shown by the installer when it fails) contains
`File has unexpected size (...). Mirror sync in progress?`, `Some index files failed to download` or, later,
`E: Unable to locate package glibc-repo`: the Termux package mirror in use delivered no usable package lists.
Mirrors copy the main repository regularly and can be inconsistent while a copy runs; some are slow or dead.
`pkg update` alone often does not help: pkg keeps the current mirror as long as it answers at all and its last
update is less than 6 hours old (only after that does `pkg update` test the mirrors and pick again by itself).

What the installer (and `claude-termux repair`) does by itself: when `apt-get update` fails it runs `pkg update`;
when the main repository's mirror still fails, it asks pkg to test the mirrors and pick again
(`pkg --check-mirror update`) up to three times, printing
`the package mirror <host> did not deliver its package lists (it may be synchronising); asking pkg to pick a mirror again (1/3)...`
(pkg picks at random by weight, so it may pick the same mirror again).

It does not do that
- for a failing third-party repository: fix or remove that source in `$PREFIX/etc/apt/sources.list.d/`;
- when pkg may not choose: the failed mirror is the single mirror, or the only mirror of the group, chosen with
  `termux-change-repo`, or `TERMUX_PKG_NO_MIRROR_SELECT` is set. When `sources.list` names another mirror than
  the chosen one, the installer asks pkg once, and pkg moves to the chosen mirror.

An older pkg that does not know `--check-mirror` gets one attempt only.

The way out by hand (the installer's final message names it too): run `termux-change-repo`, choose another mirror
group or a single mirror, then `pkg update` and the installer again. Waiting until the mirror has finished its sync
also helps.

## Notifications, keep-awake and extra keys

- `notifications need the Termux:API app and the termux-api package`: install both. The app must come from the same
  place as Termux (F-Droid or GitHub), because the two are only allowed to talk to each other with the same signature.
- `the Termux:API app does not answer`: the package is installed but the app is not, comes from another place, or was
  never opened. On Android 13 and newer also allow its notifications.
- `claude-termux notify test` works, but Claude Code sends nothing: restart sessions that were open when you switched it
  on; `/hooks` in Claude Code must list the hooks of the plugin `phone`. A prompt that took less than the limit (30
  seconds) is not notified on purpose. `disableAllHooks` in Claude's settings switches these hooks off as well.
- The Termux notification says "wake lock held" although Claude is idle: a Claude Code that Android killed in the middle
  of a task could not release it. The next prompt in any session, or `claude-termux awake off`, does. On Claude Code
  before 2.1.335 the same happens after you interrupt a task with Esc, until the next prompt has finished.
- The extra keys do not change after `claude-termux keys on`: close Termux completely (its notification: Exit) and open it
  again. If your `~/.termux/termux.properties` is a symlink, Termux ignores it; the keys then go to
  `~/.config/termux/termux.properties`.

## Low disk space

Each Claude Code version is 300 to 400 MB and is kept twice (the original plus the runnable copy); during an update
old and new version exist side by side. Messages:

- Installer, fresh install:
  `not enough free storage: N MiB free in <HOME>, a fresh install needs about 1100 MiB.`
- Installer, download step:
  `not enough free storage: N MiB free in <HOME>, about M MiB needed for Claude Code X.`
  (`--force` tries anyway, at your own risk.)
- Launcher, when a new version arrives:
  `claude: not enough free space to prepare Claude Code X (need N MiB, have M MiB in <dir>)`; it keeps running the
  current version and tries again at the next start.

Free space:

```sh
claude-termux prune
```

removes old versions that nothing uses any more (a version a running Claude session still uses is kept until it
ends; close other sessions and prune again). While a version is pinned, one newer downloaded version is kept on
purpose; `claude-termux unpin` (or `use` of the newest one) lets prune remove the older ones. Also check
`~/.claude/downloads/` for an interrupted installer download (`cct-*.part`): finish it by running the installer
again, or delete it.

## Processes killed with signal 9 (phantom process killer)

Android 12 and newer kill child processes of apps with signal 9 when more than 32 run across all apps together, or
when one uses too much CPU. Termux
shows `[Process completed (signal 9) - press Enter]`, or shell commands, hooks and MCP servers that Claude Code
starts die without a message. This affects all of Termux, not only Claude Code; `claude-termux doctor` prints a note
on Android 12+. The same killer can end the start-up check of a new version (see
[above](#the-start-up-check-was-killed-interrupted-or-could-not-run)) or an installer download (run the installer
again to resume it).

The Termux wiki page on the phantom process killer explains how to turn it off. On Android 14 and newer the
developer options have "Disable child process restrictions". On 12L and 13 it takes an `adb` command; on Android 12
only the 32-process limit can be raised, and only with `adb`. `adb` can run on the phone itself through Wireless
debugging.

## Messages about the clock and the pin marker

- `claude: note: the selected version was dated in the future (device clock was wrong); corrected`: the launcher
  switches versions when a downloaded file is newer than the selection. A selection dated in the future (the clock
  was ahead when it was installed) would block every later update, so the dates are moved back once. Nothing else
  to do.
- `claude: warning: the pin marker .../versions/termux/.pinned was damaged; Claude Code X stays pinned - to end the pin run: claude-termux unpin`:
  the file that records the pin was damaged (for example by a power loss); it was written again for the version
  that runs now. Run `claude-termux unpin` if you no longer want the pin. If no version was selected, the message
  ends `... was damaged and no version is selected; pin removed` instead.
- `claude: the pinned Claude Code X is no longer on this device; pin removed` or
  `claude: the pinned Claude Code X does not pass the start-up check any more; pin removed`: the pin ended; the
  newest version on the device is used.

## Login and the browser

When Claude Code wants to open a web page (for example to log in), the launcher has set `BROWSER=termux-open-url`,
which opens the page in your Android browser. If nothing opens:

- check that your shell does not set `BROWSER` to something else (the launcher keeps an existing value);
- check that `termux-open-url` exists (`termux-tools` package, part of every Termux installation);
- copy the URL that Claude Code prints, open it in a browser yourself, and paste the code shown after login back
  into Claude Code.

## Google Play build of Termux

The installer refuses with a message about the Google Play build. That build's package repository has no `glibc`
packages, and it cannot execute program files from the app's data directory the way this project needs. Install
Termux from F-Droid or from the Termux GitHub releases instead. The Play build and the F-Droid/GitHub builds are
signed with different keys and cannot be installed over each other: back up your Termux files, uninstall the Play
build, then install the other one.

## The launcher note in `claude doctor` and `claude update`

`claude update` prints two lines, starting with `Warning: ... ~/.local/bin/claude was not created by the native
installer (it is not a symlink into the versions/ directory), so auto-update leaves it untouched.` and
`Fix: If you put a launcher wrapper there on purpose, this is expected ...`; `claude doctor` lists the same as
`1 warning found` (full text in the README, "What `claude update` and `claude doctor` print"). **This is expected**
with this project and is the only such warning you should see. Updates still install, and doctor still says
`Running: native`. The sentence "automatic version cleanup is disabled on this machine ... so it keeps them all"
describes Claude Code's own cleanup: this project removes old versions itself. You do not need to remove
`~/.local/bin/claude` as the note suggests; if you do, the launcher recreates it on the next start.

If doctor also says that `~/.local/bin` is not in your `PATH`, you started Claude Code without the launcher (for
example by running the copy in `versions/termux/` directly); start it with `claude`.

## npm leftover warning

`claude doctor` reports a second installation when both `$PREFIX/bin/claude` from npm and the npm package
`@anthropic-ai/claude-code` exist. The installer moves an existing `$PREFIX/bin/claude` aside
(`$PREFIX/bin/claude.pre-claude-code-termux`) and prints the command to remove the npm package:

```sh
npm uninstall -g @anthropic-ai/claude-code
```

Run it. Then, if `claude-termux status` shows `$PREFIX/bin/claude` as missing, run `claude-termux repair`; if it
shows that `$PREFIX/bin/claude` is not the claude-code-termux launcher, re-run the installer. (`claude-termux uninstall` puts the moved file back.)

<a id="claude-update-refuses-package-manager"></a>
## `claude update` refuses because Claude thinks a package manager installed it

`claude update` refuses when Claude Code was started through the glibc loader (`ld.so claude`, or a `grun`
style wrapper from another project): the loader belongs to the `glibc` package, so Claude believes a package manager
owns it. Start Claude Code with `claude` (this project's launcher). `claude-termux status` shows whether
`$PREFIX/bin/claude` and `~/.local/bin/claude` are this project's launchers.

## 32-bit Termux

Claude Code is only built for 64-bit processors. The installer says `32-bit Termux (arm) is not supported` (or
`i686`) and then one of two things:

- `If this device has a 64-bit CPU, install the 64-bit Termux app (arm64-v8a or universal APK)`: Android itself is
  64-bit; install the aarch64 Termux build and run the installer again.
- `this device runs a 32-bit-only Android; Claude Code has no 32-bit build and cannot run here (reinstalling Termux does not help).`:
  many low-cost phones have a 64-bit processor but a 32-bit-only Android. No 64-bit app can run there; there is no
  fix.

## Starting Claude Code outside the Termux app

Over SSH, from Tasker or with `RUN_COMMAND`, the Termux app's environment (`LD_PRELOAD`, `TERMUX_VERSION`) may be
missing. The launcher sets what Claude Code needs itself, and the installer summary notes it when you install from
such a shell.
