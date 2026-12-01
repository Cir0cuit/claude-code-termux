# claude-code-termux

Run the official Claude Code native binary directly in Termux on Android, with no proot and no Linux distribution
container. Claude Code's own updater keeps working: `claude update`, background auto-update and release channels
work as they do on a normal Linux machine.

> **Status and disclaimer.** This is an unofficial community project. It is not affiliated with, endorsed by or
> supported by Anthropic. It does not redistribute Claude Code: the installer downloads the unmodified official
> binary from Anthropic's release server (`downloads.claude.ai`) and checks its sha256 against the release manifest.
>
> At the time of writing it has been verified only in Termux Docker containers: x86_64 natively, arm64 under qemu
> emulation, and with an emulated Android app seccomp filter. **It has not yet been tested on a physical Android
> device.** Reports from real phones (working or not) are very welcome.

## Requirements

- **Termux from F-Droid or from the Termux GitHub releases.** The Google Play build of Termux is not supported (its
  package repository has no `glibc`, and it cannot execute the program files this needs). The installer refuses it.
- **64-bit ARM (aarch64)**, which covers almost all current phones. 32-bit ARM and 32-bit x86 are refused. x86_64
  Android (some emulators, Chromebooks) is accepted by the installer but most likely blocked by Android's seccomp
  filter; the installer tests this and stops with an explanation if so.
- **Android version:** Android 8 to 16 were checked against an emulation of their app seccomp rules on arm64.
  Android 7 was not checked.
- **About 1.2 GB of free space** in Termux's home storage (the installer refuses below about 1.1 GiB unless you pass
  `--force`). See [Disk usage](#disk-usage).
- A network connection for the first install. Claude Code itself needs an Anthropic account as usual.
- Claude Code 2.1.330 or newer. Older versions can be installed, but the installer warns: the Bun runtime in older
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

`install.sh` is a single self-contained file. The files it installs on the device are embedded as plain text, each
with a sha256 that the installer checks after writing it.

The installer:

1. checks that this is the right Termux build and architecture, that you are not root, and that there is enough
   space;
2. installs the Termux packages `glibc-repo`, `glibc` and `termux-exec-glibc` (about 68 MB) with `apt`, plus
   `termux-exec` and `curl` if they are missing;
3. checks that Termux's glibc loader can run on this device;
4. installs its launcher and the `claude-termux` command;
5. downloads Claude Code, verifies the sha256, runs a start-up check, and registers the installation with Claude
   Code (`claude install`), as the official installer does.

Then start Claude Code with:

```sh
claude
```

Log in as usual. When Claude Code wants to open a browser, the launcher points it at `termux-open-url`, which opens
the page in your Android browser; you can also copy the printed URL by hand. (The login flow has not been tested on a
device yet.)

### Choosing a version or channel

```sh
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- stable
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- latest
curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash -s -- 2.1.333
```

The default is `latest`. With the downloaded script: `bash install.sh stable`, `bash install.sh 2.1.333`, and so on.

Installer options:

| Option | Meaning |
|---|---|
| `stable`, `latest`, `X.Y.Z` | release channel or exact Claude Code version (default `latest`) |
| `--no-deps` | do not install Termux packages (`glibc` and `termux-exec-glibc` must already be installed) |
| `--wrapper-only` | install or upgrade only this project's files; do not download Claude Code |
| `--force` | download again even if the version is already present; ignore the low-storage refusal |
| `--uninstall [--purge]` | remove claude-code-termux (see [Uninstall](#uninstall)) |
| `--version`, `-h`, `--help` | print the installer version or the help text |

Re-running the installer is safe. It is also the way to repair or upgrade this project's files; a second run skips
everything that is already in place and downloads nothing.

On a Termux installation that uses `pacman` instead of `apt`, the installer does not install packages. Install them
first with `pacman -Sy --needed glibc termux-exec-glibc`, then run the installer.

If an old `claude` is already in `$PREFIX/bin` (for example from `npm install -g @anthropic-ai/claude-code`), the
installer renames it to `claude.pre-claude-code-termux` and tells you. It also prints the
`npm uninstall -g @anthropic-ai/claude-code` command if the npm package is still installed; run it, otherwise
`claude doctor` reports the leftover npm installation.

## Updates

Claude Code is updated by Claude Code itself. This project adds no updater of its own and does not disable
Claude's:

- `claude update` updates to the newest version of your channel.
- The interactive app checks for updates in the background (shortly after start, then every 30 minutes) and
  installs them, as on any Linux machine.
- The release channel (`latest` or `stable`) is chosen in Claude Code's own settings, as usual.
- `claude install 2.1.330` (or any version or channel) installs that version, including downgrades.

New versions are downloaded by Claude into `~/.local/share/claude/versions/`. The next time `claude` starts, the
launcher prepares the new version for Termux (this takes a few seconds once per version, longer on slow storage,
and prints `claude: preparing X.Y.Z for Termux...`), runs a short start-up check, and switches to it. If the new
version fails the check, you keep using the previous version and see a one-line warning. See
[How it works](#how-it-works).

### The launcher note in `claude doctor` and `claude update`

`claude doctor` and `claude update` print one informational note saying that `~/.local/bin/claude` "was not created
by the native installer", that "auto-update leaves it untouched", and that "If you put a launcher wrapper there on
purpose, this is expected". **This is expected.** Updates still install, and `claude doctor` still reports
`Running: native`. Do not follow the note's suggestion to remove `~/.local/bin/claude`; the launcher would put
itself back on the next start anyway.

## The `claude-termux` command

| Command | What it does |
|---|---|
| `claude-termux` or `claude-termux status` | wrapper version, selected Claude Code version, versions on disk with sizes, versions that failed the start-up check (with the reason), glibc and termux-exec package versions, launcher health |
| `claude-termux doctor` | status plus active checks (glibc loader, DNS through glibc, preload links, launchers, `claude --version`, the built-in search tools, environment, Termux build, free space, Android phantom-process note); each check prints `ok`, `WARN` or `FAIL` with a fix; exit status 1 if a check fails |
| `claude-termux repair` | redo the runtime setup (links, launchers, configuration), then re-test versions that failed the start-up check |
| `claude-termux use VERSION` | switch to a Claude Code version that is already on the device; it stays selected until Claude's updater installs a newer one (`--force` skips the start-up check) |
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
  scripts, `#!/usr/bin/env` scripts, git hooks and Claude Code hooks therefore run normally.
- **Launcher in Claude's place.** `~/.local/bin/claude` and `$PREFIX/bin/claude` are small launcher scripts.
  Claude's updater sees that the launcher is not its own symlink, still installs updates into `versions/`, and
  leaves the launcher alone. The launcher always runs the most recently installed version, which gives the same
  result as Claude's own symlink (updates, channel switches and `claude install X.Y.Z` all install a new file).
- **Start-up check with fallback.** Before switching to a new version, the launcher runs it a few times in a clean
  environment (`--version`, the built-in search tool, a short start-up). If it crashes (for example with a blocked
  system call), the version is marked as failed, a warning is printed, and the previous version keeps running.
  `claude-termux status` shows the reason; `claude-termux retry` tests again.
- **Environment.** The launcher also sets what Claude Code expects on Linux and Termux does not provide:
  `TERMUX_VERSION` and `PREFIX` if missing, `TMPDIR`, `USER`, `TZ` from Android's time zone setting,
  `BROWSER=termux-open-url`, and `~/.local/bin` on `PATH`. It sets
  `BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1`, which avoids the only system call that Android 11 to 14 block for
  Claude Code. It also creates a few links in `$PREFIX/glibc` so glibc programs find DNS settings and `/bin/sh`.

Maintainers: see [docs/DESIGN.md](docs/DESIGN.md) for the details and the evidence behind each decision.

## What does not work, or may not

- **Google Play build of Termux:** not supported (no `glibc` package, exec restrictions). Use the F-Droid or GitHub
  build.
- **32-bit devices:** not supported (Claude Code has no 32-bit build).
- **x86_64 Android:** most likely blocked: Android's seccomp filter for x86_64 apps stops Termux's glibc before it
  starts. The installer tests this and stops with an explanation.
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
- **Physical devices:** see the status note at the top. Things that only a real phone can show (SELinux rules,
  the real arm64 seccomp filter, OEM changes to the Android linker) have not been tested.

If something fails, run `claude-termux doctor` and see [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## Disk usage

Each Claude Code version is a single file of about 400 MB. Because the file Claude downloaded is kept unchanged,
the current version exists **twice**: the original in `~/.local/share/claude/versions/<version>` and the runnable
copy in `~/.local/share/claude/versions/termux/<version>`. Together with the glibc packages (about 68 MB) that is
about 0.9 GB.

While a new version is being installed and prepared, the old and the new version are both on disk: briefly up to
four copies, about 1.6 GB. Once the new version runs, old versions are removed automatically (Claude's own clean-up is off when a
launcher like this one is used, so this project does the clean-up). A version that a running Claude session still
uses is kept until that session ends. `claude-termux prune` runs the clean-up by hand.

## Uninstall

```sh
claude-termux uninstall
```

This removes the launchers, the `claude-termux` command, this project's files in `$PREFIX/libexec`, the runnable
copies, and the links it created in `$PREFIX/glibc` (only those that still point where it pointed them). Claude
Code's downloaded versions in `~/.local/share/claude/versions/` are kept, so a reinstall does not download again.

```sh
claude-termux uninstall --purge
```

also removes Claude Code's downloaded versions and its download and lock directories (`~/.cache/claude`,
`~/.local/state/claude`).

Neither command touches your Claude Code settings, login and history (`~/.claude/`, `~/.claude.json`), and neither
removes the glibc packages. Remove those yourself if nothing else uses them:

```sh
apt remove glibc termux-exec-glibc glibc-repo
```

`bash install.sh --uninstall [--purge]` does the same as `claude-termux uninstall [--purge]`.

## License

MIT, see [LICENSE](LICENSE). This license covers this project's scripts and documents only. Claude Code is
Anthropic's software and is subject to Anthropic's terms; this project does not include or redistribute it.
