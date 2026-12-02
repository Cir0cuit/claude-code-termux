# claude-code-termux

Run the official Claude Code native binary directly in Termux on Android, with no proot and no Linux distribution
container. Claude Code's own updater keeps working: `claude update`, background auto-update and release channels
work as they do on a normal Linux machine.

> **Status and disclaimer.** This is an unofficial community project. It is not affiliated with, endorsed by or
> supported by Anthropic. It does not redistribute Claude Code: the installer downloads the unmodified official
> binary from Anthropic's release server (`downloads.claude.ai`) and checks its sha256 against the release manifest.
>
> It is tested in Termux Docker containers (x86_64 natively, arm64 under qemu emulation) and against emulated
> Android restrictions (the app seccomp filter of Android 8 to 16, denied hard links, a masked `/proc`). **From a
> physical Android device there is one report so far:** an arm64 phone with Android 17, on which a basic interactive
> session worked (see [Reports from real devices](#reports-from-real-devices)). Updates and the `claude-termux`
> commands have not been reported from a real device yet. More reports from real phones (working or not) are very
> welcome.

## Requirements

- **Termux from F-Droid or from the Termux GitHub releases.** The Google Play build of Termux is not supported (its
  package repository has no `glibc`, and it cannot execute the program files this needs). The installer refuses it.
- **64-bit ARM (aarch64)**, which covers almost all current phones. 32-bit ARM and 32-bit x86 are refused; this
  includes phones with a 64-bit processor that run a 32-bit-only Android. x86_64 Android (some emulators,
  Chromebooks) is accepted by the installer but most likely blocked by Android's seccomp filter; the installer tests
  this and stops with an explanation if so.
- **Android version:** Android 8 to 16 were checked against an emulation of their app seccomp rules (arm64 rules,
  applied on x86_64). Android 17 is known from one real phone (see
  [Reports from real devices](#reports-from-real-devices)). Android 7 was not checked. **Android 8 to 10:** there,
  every process Claude Code starts (shell commands, hooks) depends on Claude Code's runtime recovering from a system
  call that Android blocks (`pidfd_open`). That recovery has only been run under emulation, and other projects
  report failures on such devices. The start-up check (see [Updates](#updates)) starts one child process, so a
  version that cannot do it is not used.
- **About 1.2 GB of free space** in Termux's home storage (a fresh install refuses below about 1.1 GiB unless you
  pass `--force`). See [Disk usage](#disk-usage).
- A network connection for the first install. Claude Code itself needs an Anthropic account as usual.
- Claude Code 2.1.330 or newer. Older versions can be installed, but the installer warns: the runtime in older
  releases is not known to handle Android's seccomp filter.

## Install

Open the Termux app and run:

```sh
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash
```

If you prefer to read the script before running it:

```sh
curl -fsSLo install.sh https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh
less install.sh
bash install.sh
```

Use `bash`, not `sh`: with `sh` the installer only prints a hint to run it with bash.

`install.sh` is a single self-contained file. The files it installs on the device are embedded as plain text, each
with a sha256 that the installer checks after writing it.

The installer:

1. checks that this is the right Termux build and architecture, that you are not root, and that there is enough
   space;
2. installs the Termux packages `glibc-repo`, `glibc` and `termux-exec-glibc` (about 70 MB) with `apt`, plus
   `termux-exec` and `curl` if they are missing;
3. sets up the links Termux's glibc needs and tests that this device's Android linker accepts the preload setting
   described in [How it works](#how-it-works);
4. checks that Termux's glibc loader can run on this device;
5. installs its launcher and the `claude-termux` command;
6. downloads Claude Code (`claude-termux: Checking the Claude Code release (latest)...`, then the download),
   verifies the sha256, runs the start-up check, and registers the installation with Claude Code
   (`claude install`), as the official installer does.

It ends with a short summary (`claude-termux: Claude Code X.Y.Z is installed ...`). Then start Claude Code with:

```sh
claude
```

Log in as usual. When Claude Code wants to open a browser, the launcher points it at `termux-open-url`, which opens
the page in your Android browser; you can also copy the printed URL by hand. (On the one phone reported so far a
Claude account was logged in; whether the browser opened by itself there was not recorded.)

**If the download is interrupted** (network loss, Ctrl-C, Termux closed, the phone killed the process), run the
installer again: it continues where it stopped (`claude-termux: resuming at N MiB`). Within one run it already
makes up to five attempts (`claude-termux: download interrupted (curl N); resuming (2/5)...`). After the fifth
failed attempt it stops with `the download was interrupted. Run the installer again to resume it.` and keeps the partial file in
`~/.claude/downloads/`. A stalled connection (under 1 KiB/s for 60 seconds) counts as interrupted.

### Choosing a version or channel

```sh
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- stable
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- latest
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- 2.1.333
```

With the downloaded script: `bash install.sh stable`, `bash install.sh 2.1.333`, and so on.

Without a version argument the installer uses the release channel set in Claude Code's settings
(`autoUpdatesChannel` in `~/.claude/settings.json`, `stable` or `latest`), and `latest` if none is set. If Claude
Code is already installed, a run without a version argument does not download anything (it says
`Claude Code X.Y.Z is already installed; update it with: claude update`). A run with a version or channel argument
installs and selects exactly that version, also an older one, and ends a pin (see
[Staying on a version](#staying-on-a-version-pinning)).

Installer options:

| Option | Meaning |
|---|---|
| `stable`, `latest`, `X.Y.Z` | release channel or exact Claude Code version (default: the channel in Claude Code's settings, else `latest`) |
| `--no-deps` | do not install Termux packages (`glibc` and `termux-exec-glibc` must already be installed) |
| `--wrapper-only` | install or upgrade only this project's files; do not download Claude Code |
| `--force` | download again even if the version is already present (starting from zero); ignore the low-storage refusals |
| `--uninstall [--purge]` | remove claude-code-termux (see [Uninstall](#uninstall)) |
| `--version`, `-h`, `--help` | print the installer version or the help text |

Environment: `CLAUDE_TERMUX_ALLOW_ROOT=1` lets the installer run as root (not recommended);
`CLAUDE_TERMUX_DOWNLOAD_BASE` replaces the download base URL (default
`https://downloads.claude.ai/claude-code-releases`).

Re-running the installer is safe. It is also the way to repair or upgrade this project's files; a second run skips
everything that is already in place and downloads nothing. Only one installer can download at a time; a second one
stops with `another claude-code-termux installer is running (process N)`.

On a Termux installation that uses `pacman` instead of `apt`, the installer does not install packages. Install them
first with `pacman -Sy --needed glibc termux-exec-glibc`, then run the installer.

If an old `claude` is already in `$PREFIX/bin` (for example from `npm install -g @anthropic-ai/claude-code`), the
installer renames it to `claude.pre-claude-code-termux` and tells you. The same happens to a `~/.local/bin/claude`
that is a regular file of someone else. It also prints the `npm uninstall -g @anthropic-ai/claude-code` command if
the npm package is still installed; run it, otherwise `claude doctor` reports the leftover npm installation.

## Updates

Claude Code is updated by Claude Code itself. This project adds no updater of its own and does not disable
Claude's:

- `claude update` updates to the newest version of your channel.
- The interactive app checks for updates in the background (about 10 seconds after start, then every 30 minutes)
  and installs them, as on any Linux machine. Claude Code does not run this check while a dialog (for example a
  start-up or permission question) is open; this is Claude Code's own behaviour. `claude update` always works.
- The release channel (`latest` or `stable`) is chosen in Claude Code's own settings, as usual.
- `claude install 2.1.330` (or any version or channel) installs that version, including downgrades.

New versions are downloaded by Claude into `~/.local/share/claude/versions/`. The next time `claude` starts, the
launcher prepares the new version for Termux and switches to it. On a terminal this prints

```
claude: preparing Claude Code X.Y.Z for Termux...
```

and takes a few seconds once per version (longer on slow storage). Before switching, the launcher runs a short
**start-up check** of the new version in a private temporary directory: `--version`, the built-in search tool, a
short start-up of the app, and starting one child process. If the new version fails the check, you keep using the
previous version and see one line:

```
claude: Claude Code X.Y.Z failed the Termux start-up check (<reason>); staying on W.V.U. Details: claude-termux status
```

- Pressing Ctrl-C or closing the session during the check stops `claude` at once; nothing is recorded, and the
  check runs again at the next start.
- If Android kills the check before its time limit (low memory, the phantom process killer), it is tried once more;
  if that is killed too you see
  `claude: the start-up check of Claude Code X.Y.Z was killed by the system (low memory?); it will run again at the next start`
  and the version is not marked as failed.

See [How it works](#how-it-works) and, for failures, [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

**Every switch between versions downloads again.** As soon as a new version runs, the launcher deletes the
previous version's file (each version is kept twice on this system, see [Disk usage](#disk-usage)). On Linux the
previous file stays and switching back costs nothing; here going back to the previous version, or forth again
(`claude install <older>`, `claude update`, a channel change), means a new download of up to about 400 MB.

### What `claude update` and `claude doctor` print

`claude update` prints two extra lines on every run, and `claude doctor` reports them as `1 warning found`:

```
Warning: /data/data/com.termux/files/home/.local/bin/claude was not created by the native installer (it is not a symlink into the versions/ directory), so auto-update leaves it untouched.
Fix: If you put a launcher wrapper there on purpose, this is expected — new versions still install under $XDG_DATA_HOME/claude/versions, your launcher decides what runs, and automatic version cleanup is disabled on this machine (the installer cannot tell which version your launcher needs, so it keeps them all). To let Claude Code manage the launcher again, remove /data/data/com.termux/files/home/.local/bin/claude and run claude update.
```

(Text as printed by Claude Code 2.1.330 and 2.1.333; later versions may word it differently.) **This is expected.**
`~/.local/bin/claude` is this project's launcher on purpose. Updates still install, and `claude doctor` still
reports `Running: native`. "Automatic version cleanup is disabled" refers to Claude Code's own cleanup; this
project does the cleanup instead, so old versions are not kept (see [Disk usage](#disk-usage)). You do not need to
follow the "remove ... and run claude update" advice; if you do, nothing breaks: the launcher puts itself back on
the next start.

### Staying on a version (pinning)

```sh
claude-termux use 2.1.330
```

selects a version that is on the device and **pins** it:

```
claude-termux: now using Claude Code 2.1.330 (pinned). Claude's updater may still download newer versions; they are not used until you run: claude-termux unpin
```

While a version is pinned:

- `claude` always runs the pinned version.
- Claude's updater still downloads new versions, and still says so (`Successfully updated ...`,
  `Update installed · Restart to update`), but they are not used. `claude update` and `claude install` first print
  `claude: note: Claude Code is pinned to 2.1.330 (claude-termux use); updates are downloaded but not used until you run: claude-termux unpin`.
- The newest downloaded version is kept on the device ("waiting"; `claude-termux status` lists it as
  `waiting (pinned to 2.1.330; claude-termux unpin)`), so it is not downloaded again. Versions in between are
  deleted.

```sh
claude-termux unpin
```

removes the pin and switches to the newest waiting version, after the start-up check
(`claude-termux: unpinned; now using Claude Code X.Y.Z`). Running the installer with a version or channel argument
also removes a pin (`claude-termux: note: the pin on 2.1.330 was removed`).

`claude-termux use` only works for a version that is on the device (`claude-termux status` lists them). Otherwise it
prints `claude: Claude Code X.Y.Z is not on this device - install it first with: claude install X.Y.Z   (or: bash install.sh X.Y.Z)`.
`claude-termux use X.Y.Z --force` skips the start-up check (at your own risk).

**A new version misbehaves** (it passed the start-up check, but something does not work): go back to the previous
version and keep it.

```sh
claude-termux status                    # is the older version still listed? then skip the next line
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- 2.1.330
claude-termux use 2.1.330
```

The installer downloads the older version again (see above) and selects it; `claude-termux use` pins it, otherwise
the next background update would bring the newer version back. When a fixed release is out, run
`claude-termux unpin` (it switches to the newest version that has been downloaded meanwhile; `claude update`
afterwards gets the newest one).

## The `claude-termux` command

| Command | What it does |
|---|---|
| `claude-termux` or `claude-termux status` | wrapper version, selected Claude Code version (and whether it is pinned), versions on disk with sizes, versions that failed the start-up check (with the reason), glibc and termux-exec package versions, preload state, launcher health |
| `claude-termux doctor` | status plus active checks (Termux build, glibc loader, preload links, whether the Android linker loads the preload, glibc links, DNS through glibc, launchers, npm leftover, `claude --version`, the built-in search tool, whether Claude Code can start a child process, failed versions, environment, free space, Android phantom-process note); each check prints `ok`, `note`, `WARN` or `FAIL`, with a fix where there is one; exit status 1 if a check fails |
| `claude-termux repair` | redo the runtime setup (packages if files are missing, links, preload test, configuration, launchers), then re-test versions that failed the start-up check |
| `claude-termux use VERSION [--force]` | switch to a Claude Code version that is on the device and pin it (see [above](#staying-on-a-version-pinning)); `--force` skips the start-up check |
| `claude-termux unpin` | remove the pin and switch to the newest downloaded version |
| `claude-termux retry` | re-run the start-up check for versions that failed it |
| `claude-termux prune` | remove old versions that are no longer needed (it never removes a version a running session uses) |
| `claude-termux self-update` | update claude-code-termux itself (downloads the current installer and runs it with `--wrapper-only`); this does not update Claude Code, use `claude update` for that |
| `claude-termux uninstall [--purge]` | remove claude-code-termux, see below |
| `claude-termux version`, `claude-termux help` | version, help text |

## How it works

In short: the official, unmodified Linux binary runs on Termux's glibc, and a small bash launcher sits where Claude
Code expects its own launcher to be.

- **Official binary, Termux glibc.** Claude Code's native build for Linux (glibc, arm64 or x64) is used unchanged.
  It runs on the `glibc` package from Termux's `glibc-repo`, not on Android's own C library.
- **A rewritten copy, not a patched original.** The binary's ELF header names its loader as `/lib/ld-linux-*.so.1`,
  which does not exist on Android. The launcher copies each new version to `~/.local/share/claude/versions/termux/`
  and rewrites only the loader path in the copy (a few bytes of the ELF program header, done in pure bash). The
  file Claude downloaded stays byte-identical, so Claude's updater never sees a modified file. The copy is executed
  directly, so Claude sees itself as a normal native installation, and its built-in search tools, which re-execute
  the binary under another name, keep working.
- **One preload setting for two C libraries.** Termux programs (Android libc) and the Claude process (glibc) each
  need their own `termux-exec` library in `LD_PRELOAD`, and each one crashes the other kind of program. The
  launcher sets `LD_PRELOAD` to a path that contains a directory literally named `$LIB`: glibc expands `$LIB` to
  `lib` and loads its own library, Android's linker takes the path literally and loads the Android one. Shell
  scripts, `#!/usr/bin/env` scripts, git hooks and Claude Code hooks therefore run normally. The installer and
  `claude-termux repair` test once that this device's Android linker loads this setting. If it does not, they print
  a warning and Claude Code runs without termux-exec (scripts with `#!/usr/bin/env` or `/bin/sh` shebangs may then
  fail inside Claude); `claude-termux status` shows `preload: OFF (unloadable on this device)`.
- **Launcher in Claude's place.** `~/.local/bin/claude` and `$PREFIX/bin/claude` are small launcher scripts.
  Claude's updater sees that the launcher is not its own symlink, still installs updates into `versions/`, and
  leaves the launcher alone. Unless a version is pinned, the launcher runs the most recently installed version,
  which gives the same result as Claude's own symlink (updates, channel switches and `claude install X.Y.Z` all
  install a new file).
- **Start-up check with fallback.** Before switching to a new version, the launcher runs it four times in a clean
  environment and a private temporary directory (never in your project directory, so a project's hooks are not
  run): `--version`, the built-in search tool, a short start-up, and starting one child process. If `--version` does
  not report the version, or a step crashes (for example with a blocked system call) or hits its time limit, the
  version is marked as failed, a warning is printed, and the previous version keeps running. `claude-termux status` shows the reason; `claude-termux retry` tests again.
- **Environment.** The launcher also sets what Claude Code expects on Linux and Termux does not provide:
  `TERMUX_VERSION` and `PREFIX` if missing, `TMPDIR`, `USER`, `TZ` from Android's time zone setting,
  `BROWSER=termux-open-url`, and `~/.local/bin` on `PATH`. It sets
  `BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1`, which avoids the only system call that Android 11 to 14 block for
  Claude Code. It also creates a few links in `$PREFIX/glibc` so glibc programs find DNS settings and `/bin/sh`.

Maintainers: see [docs/DESIGN.md](docs/DESIGN.md) for the details and the evidence behind each decision.

## What does not work, or may not

- **Google Play build of Termux:** not supported (no `glibc` package, exec restrictions). Use the F-Droid or GitHub
  build.
- **32-bit devices** and 32-bit-only Android on a 64-bit processor: not supported (Claude Code has no 32-bit build).
- **x86_64 Android:** most likely blocked: Android's seccomp filter for x86_64 apps stops Termux's glibc before it
  starts. The installer tests this and stops with an explanation.
- **Android 8 to 10:** see [Requirements](#requirements); unverified on real devices, with negative reports from
  other projects.
- **Sandboxed Bash commands** (Claude Code's bubblewrap-based sandbox): not available on Android.
- **Voice input:** does not work (it needs ALSA audio libraries, which Android does not provide).
- **DNS:** Claude Code resolves host names through glibc, which reads the nameservers from
  `$PREFIX/etc/resolv.conf` (Termux ships 8.8.8.8 and 8.8.4.4). It does not use Android's resolver, private DNS or a
  VPN's DNS. On networks that block public DNS servers, put a reachable nameserver into `$PREFIX/etc/resolv.conf`.
- **Android 12 and newer: the phantom process killer** may kill Claude Code's child processes (shell commands,
  hooks, MCP servers) with signal 9 when many of them run. This is an Android feature that affects all of Termux,
  not this project. The Termux wiki describes how to turn it off ("phantom process killer").
- **Commands outside Termux's `PATH`:** programs that Claude itself starts by an absolute path such as `/usr/bin/git`
  do not exist on Android. Commands run through the Bash tool are not affected.
- **Started without the Termux app** (sshd, Tasker, `RUN_COMMAND`): the launcher sets the environment itself, but
  this has not been tested.
- **Physical devices:** one report so far, see [Reports from real devices](#reports-from-real-devices). What only
  a real phone can show (SELinux rules, the real arm64 seccomp filter, vendor changes to the Android linker, 16 KB
  memory pages at run time) is therefore known for that one phone and Android version at most; other vendors and
  Android versions are untested, and whether that phone uses 16 KB pages was not recorded.

If something fails, run `claude-termux doctor` and see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Reports from real devices

| Reported | Device | Android | Termux | Claude Code | Result |
|---|---|---|---|---|---|
| 2026-12-02 | arm64 phone (model not recorded) | 17 | 0.118.3 | 2.1.334 | installed with this installer, according to the reporter; a basic interactive session worked |

What that session checked, run by Claude Code on the phone: shell commands (the Bash tool) and the file tools
(Write, Edit, Read); search with ripgrep; `git`, `python3` and `curl` started from Claude Code; access to the API; a
subagent in the background; a workflow with two agents in parallel; loading tools on demand; a claude.ai connector;
web search; the session's temporary files under Termux's own `usr/tmp` (not `/tmp`) and its memory and history
files under `~/.claude`.

Not checked there: `claude update` and the background auto-update, the `claude-termux` commands (`doctor`,
`repair`, pinning, `uninstall`), `claude --bg`, hooks, local MCP servers, git worktrees for agents, plan mode and
long sessions.

Reports from other phones are welcome, whether it works or not: the phone model, the Android version and the output
of `claude-termux doctor` are the most useful parts.

## Disk usage

Each Claude Code version is a single file of about 400 MB. Because the file Claude downloaded is kept unchanged,
the current version exists **twice**: the original in `~/.local/share/claude/versions/<version>` and the runnable
copy in `~/.local/share/claude/versions/termux/<version>`. Together with the glibc packages (about 70 MB) that is
about 0.9 GB.

While a new version is being installed and prepared, the old and the new version are both on disk: briefly up to
four copies, about 1.6 GB. Once the new version runs, old versions are removed automatically (Claude's own clean-up
is off when a launcher like this one is used, so this project does the clean-up). A version that a running Claude
session still uses is kept until that session ends. While a version is pinned, the newest downloaded version is
kept as well (one more file of about 400 MB). `claude-termux prune` runs the clean-up by hand.

An interrupted installer download stays in `~/.claude/downloads/` (`cct-<version>-<platform>.zst.part` or
`.bin.part`) so that the next run can resume it. The next installer run that downloads removes partial downloads of
other versions;
`claude-termux uninstall` removes all of them.

## Uninstall

```sh
claude-termux uninstall
```

This removes the launchers (and puts back a `claude` the installer had moved aside), the `claude-termux` command,
this project's files in `$PREFIX/libexec`, the runnable copies, the installer's partial downloads and its download
lock (unless an installer is still running: `left ... alone (an installer is running, process N)`), leftovers of
interrupted runs in `$PREFIX/tmp`, and the links it created in `$PREFIX/glibc` (only those that still point where it
pointed them). Claude Code's downloaded versions in `~/.local/share/claude/versions/` are kept, so a reinstall does
not download again.

```sh
claude-termux uninstall --purge
```

also removes Claude Code's downloaded versions (the version files in `~/.local/share/claude/versions/`) and the
download staging and lock directories of Claude's updater (`~/.cache/claude/staging`,
`~/.local/state/claude/locks`). Other files in those directories are left alone.

Neither command touches your Claude Code settings, login and history (`~/.claude/` apart from the installer's own
partial downloads, `~/.claude.json`), and neither removes the glibc packages. Remove those yourself if nothing else
uses them:

```sh
apt remove glibc termux-exec-glibc glibc-repo
```

`bash install.sh --uninstall [--purge]` does the same as `claude-termux uninstall [--purge]`.

## License

MIT, see [LICENSE](LICENSE). This license covers this project's scripts and documents only. Claude Code is
Anthropic's software and is subject to Anthropic's terms; this project does not include or redistribute it.
