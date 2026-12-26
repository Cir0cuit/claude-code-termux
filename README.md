# claude-code-termux

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/hero-dark.webp">
    <img src="docs/hero-light.webp" alt="claude-code-termux: the official Claude Code binary in Termux, without proot or a distribution container" width="100%">
  </picture>
</p>

[![Android 11 or newer](https://img.shields.io/badge/Android-11%2B-3ddc84?logo=android&logoColor=white)](#requirements)
[![64-bit ARM (aarch64)](https://img.shields.io/badge/architecture-aarch64-lightgrey)](#requirements)
[![Build status](https://img.shields.io/github/actions/workflow/status/Cir0cuit/claude-code-termux/ci.yml?branch=main&event=push&label=build&logo=github&logoColor=white)](https://github.com/Cir0cuit/claude-code-termux/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

Run the official Claude Code native binary directly in Termux on Android, with no proot and no Linux distribution
container. Claude Code's own updater keeps working: `claude update`, background auto-update and release channels.

Project page: https://cir0cuit.dev/claude-code-termux

> **Disclaimer.** This is an unofficial community project. It is not affiliated with, endorsed by or
> supported by Anthropic. It does not redistribute Claude Code: the installer downloads the unmodified official
> binary from Anthropic's release server (`downloads.claude.ai`) and checks its sha256 against the release manifest.

## Quick install

In Termux from F-Droid or the Termux GitHub releases (not Google Play), on 64-bit ARM with Android 11 or newer:

```sh
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash
```

Then start Claude Code with `claude`. The full [requirements](#requirements), installer steps and options are below.

## Requirements

- **Termux from F-Droid or from the Termux GitHub releases.** The Google Play build of Termux is not supported (its
  package repository has no `glibc`, and it cannot execute the program files this needs). The installer refuses it.
- **64-bit ARM (aarch64)**, which covers almost all current phones. 32-bit ARM and 32-bit x86 are refused; this
  includes phones with a 64-bit processor that run a 32-bit-only Android. x86_64 Android (some emulators,
  Chromebooks) is accepted by the installer but most likely blocked by Android's seccomp filter; the installer tests
  this and stops with an explanation if so.
- **Android 11 or newer.**
- **About 1.2 GB of free space** in Termux's home storage for the install (the installer refuses below 1100 MiB
  unless you pass `--force`), and about 1 GB free for each Claude Code update. See [Disk usage](#disk-usage).
- Claude Code 2.1.330 or newer. Older versions can be installed, but the installer warns that they may crash.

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

When Claude Code wants to open a browser, the launcher points it at `termux-open-url`, which opens
the page in your Android browser; you can also copy the printed URL by hand.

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
| `--wrapper-only` | install or upgrade this project's files and the Termux packages it needs; do not download Claude Code |
| `--force` | download again even if the version is already present (starting from zero); ignore the low-storage refusals |
| `--uninstall [--purge]` | remove claude-code-termux (see [Uninstall](#uninstall)) |
| `--version`, `-h`, `--help` | print the installer version or the help text |

Environment: `CLAUDE_TERMUX_ALLOW_ROOT=1` lets the installer run as root (not recommended);
`CLAUDE_TERMUX_DOWNLOAD_BASE` replaces the download base URL (default
`https://downloads.claude.ai/claude-code-releases`).

Re-running the installer is safe. It is also the way to repair or upgrade this project's files: it rewrites them,
installs only missing packages and downloads nothing when Claude Code is already installed. Versions that failed the
start-up check are tested again at the next start. Only one installer can download at a time; a second one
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
  and installs them.
- The release channel (`latest` or `stable`) is Claude Code's `autoUpdatesChannel` setting.
- `claude install 2.1.330` (or any version or channel) installs that version, including downgrades.

New versions are downloaded by Claude into `~/.local/share/claude/versions/`. The next time `claude` starts, the
launcher prepares the new version for Termux and switches to it. On a terminal this prints

```
claude: preparing Claude Code X.Y.Z for Termux...
```

and takes a few seconds once per version (longer on slow storage). Before switching, the launcher runs a short
**start-up check** of the new version in a private temporary directory: `--version`, the built-in search tool, a
short start-up of the app during which it has to start one child process. If the new version fails the check, you keep using the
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

(Text as printed by Claude Code 2.1.330 and 2.1.333.) **This is expected.**
`~/.local/bin/claude` is this project's launcher on purpose. Updates still install, and `claude doctor` still
reports `Running: native`. "Automatic version cleanup is disabled" refers to Claude Code's own cleanup; this
project does the cleanup instead, so old versions are not kept (see [Disk usage](#disk-usage)). You do not need to
follow the "remove ... and run claude update" advice; if you do, nothing breaks: the launcher puts itself back on
the next start.

### Staying on a version (pinning)

```sh
claude-termux use 2.1.330
```

switches to that version and **pins** it:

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

If the version is not on the device (`claude-termux status` lists those that are), `claude-termux use` asks whether to
download it and then lets Claude's own updater do that (`--yes` answers the question in advance; without a terminal
and without `--yes` nothing is downloaded and it prints how to install the version).
`claude-termux use X.Y.Z --force` skips the start-up check (at your own risk).

**A new version misbehaves** (it passed the start-up check, but something does not work): go back to the previous
version and keep it.

```sh
claude-termux rollback
```

This downloads the version you had before the current one again if necessary (see above; it asks first) and pins it,
otherwise the next background update would bring the newer version back. If the current version is too broken to
download anything, the message shows the installer command that does it instead. When a fixed release is out, run
`claude-termux unpin` (it switches to the newest version that has been downloaded meanwhile; `claude update`
afterwards gets the newest one).

## On a phone

Three optional helpers make Claude Code easier to use on a phone. All of them are off until you switch them on, each
has an `off`, and `claude-termux uninstall` undoes them.

```sh
claude-termux keys on       # extra keys above the keyboard for Claude Code
claude-termux notify on     # Android notification when Claude needs you or has finished
claude-termux awake on      # keep the phone awake while Claude works
```

- **`keys`** replaces Termux's two rows of extra keys. New are `MODE` (Shift+Tab, which changes Claude Code's
  permission mode and which touch keyboards lack) and `NL` (a new line in the prompt); swiping up on a key gives
  a second one: `/` -> `@`, `-` -> `|`, `MODE` -> Home, `NL` -> End, `PGDN` -> `LOG` (Ctrl+O, the transcript). It adds a
  marked block at the end of `~/.termux/termux.properties`; your own `extra-keys` line stays in the file and counts
  again after `claude-termux keys off`.
- **`notify`** needs the Termux:API app (from the same place as Termux itself) and `pkg install termux-api`; if one of
  them is missing, the command says so. You get a notification when Claude waits for a permission or an answer, and
  when it finishes a prompt after 30 seconds or more (`claude-termux notify on 120`: two minutes or more). Tapping it
  opens Termux. It shows the name of the project directory and Claude Code's own message, never Claude's answer, but
  like every notification it can appear on the lock screen.
- **`awake`** takes the Termux wake lock when you send a prompt and releases it when Claude is done, so that Android does
  not put a long task to sleep and the battery is spared the rest of the time. While Claude waits for your permission
  in the middle of a task the lock stays. If you use `termux-wake-lock` yourself, note that there is only one such
  lock: it is released as well.

`notify` and `awake` are hooks. They are installed as a small local plugin (`phone@claude-code-termux`) with Claude
Code's own `claude plugin` commands; this project does not edit your `settings.json` itself. Sessions that are already
open have to be restarted once.

## The `claude-termux` command

| Command | What it does |
|---|---|
| `claude-termux` or `claude-termux status` | wrapper version, selected Claude Code version (and whether it is pinned), versions on disk with sizes, versions that failed the start-up check (with the reason), glibc and termux-exec package versions, preload state, launcher health |
| `claude-termux doctor` | status plus active checks (Termux build, glibc loader, preload links, whether the Android linker loads the preload, glibc links, DNS through glibc, launchers, npm leftover, `claude --version`, the built-in search tool, whether Claude Code can start a child process, failed versions, environment, free space, Android phantom-process note); each check prints `ok`, `note`, `WARN` or `FAIL`, with a fix where there is one; exit status 1 if a check fails |
| `claude-termux report [--copy]` | the doctor's output plus device, Android and kernel details as one block for a bug report; your home directory and user name are replaced. `--copy` puts it on the Android clipboard (needs Termux:API) |
| `claude-termux repair` | redo the runtime setup (packages if files are missing, links, preload test, configuration, launchers), then re-test versions that failed the start-up check |
| `claude-termux use VERSION [--force] [--yes]` | switch to a Claude Code version and pin it, after downloading it if it is not on the device (see [above](#staying-on-a-version-pinning)); `--force` skips the start-up check, `--yes` the question before a download |
| `claude-termux rollback [--yes]` | the same for the version that ran before the current one |
| `claude-termux unpin` | remove the pin and switch to the newest downloaded version |
| `claude-termux retry` | re-run the start-up check for versions that failed it |
| `claude-termux prune` | remove old versions that are no longer needed (it never removes a version a running session uses) and say how much space that freed |
| `claude-termux dns` | test the nameservers Claude Code uses; `dns auto` finds ones that work on this network, `dns set ADDRESS...` sets them, `dns reset` restores the original file (see [DNS](#what-does-not-work-or-may-not)) |
| `claude-termux keys`, `notify`, `awake` | helpers for the phone, see [On a phone](#on-a-phone) |
| `claude-termux self-update [--check]` | update claude-code-termux itself (downloads the current installer and runs it with `--wrapper-only`); this does not update Claude Code, use `claude update` for that. `--check` only says whether there is a newer release (`doctor` does so too) |
| `claude-termux uninstall [--purge]` | remove claude-code-termux, see below |
| `claude-termux version`, `claude-termux help` | version, help text |

## How it works

In short: the official, unmodified Linux binary runs on Termux's glibc, and a small bash launcher sits where Claude
Code expects its own launcher to be.

- **Official binary, Termux glibc.** Claude Code's native build for Linux (glibc, arm64 or x64) is used unchanged.
  It runs on the `glibc` package from Termux's `glibc-repo`, not on Android's own C library.
- **A rewritten copy, not a patched original.** The binary's ELF header names its loader as
  `/lib/ld-linux-aarch64.so.1` (arm64) or `/lib64/ld-linux-x86-64.so.2` (x64), which do not exist on Android. The
  launcher copies each new version to `~/.local/share/claude/versions/termux/` and points the copy's loader entry
  (PT_INTERP) at Termux's glibc loader: the new path is appended to the copy, in pure bash. The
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
- **Start-up check with fallback.** Before switching to a new version, the launcher runs it three times in a clean
  environment and a private temporary directory (never in your project directory, so a project's hooks are not
  run): `--version`, the built-in search tool, and a short start-up in which it has to start one child process. If `--version` does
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
- **Sandboxed Bash commands:** Claude Code's sandbox needs `bubblewrap`, which Termux packages only in root-repo
  (rooted phones).
- **Voice input:** not supported: Claude Code's audio module needs `libasound.so.2`, which this project does not
  install.
- **DNS:** Claude Code resolves host names through glibc, which reads the nameservers from
  `$PREFIX/etc/resolv.conf` (Termux ships 8.8.8.8 and 8.8.4.4). It does not use Android's resolver, private DNS or a
  VPN's DNS. On networks that block public DNS servers, `claude-termux dns auto` looks for one that answers (it tries
  the configured ones, 8.8.8.8, 1.1.1.1, 9.9.9.9 and the network's router) and writes it to
  `$PREFIX/etc/resolv.conf`.
- **Android 12 and newer: the phantom process killer** may kill Claude Code's child processes (shell commands,
  hooks, MCP servers) with signal 9 when many of them run. This is an Android feature that affects all of Termux,
  not this project. The Termux wiki describes how to turn it off ("phantom process killer").
- **Absolute `/bin` and `/usr/bin` paths started by Claude Code itself:** they are redirected to
  `$PREFIX/glibc/bin`, where the installer links `sh`, `bash`, `env`, `dash`, `zsh`, `fish`, `python`, `python3`,
  `node`, `perl` and `ruby`. Any other such path (for example `/usr/bin/git`) fails. Commands run through the Bash
  tool are not affected.
- **Started without the Termux app** (sshd, Tasker, `RUN_COMMAND`): the launcher sets the environment itself.

If something fails, run `claude-termux doctor` and see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Disk usage

Each Claude Code version is a single file of 300 to 400 MB. Because the file Claude downloaded is kept unchanged,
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
