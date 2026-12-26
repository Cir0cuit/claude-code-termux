#!/usr/bin/env bash
# claude-code-termux installer - https://github.com/Cir0cuit/claude-code-termux
#@@CCT_NOTICE@@
#
# Installs the OFFICIAL Claude Code native binary in Termux (Android, no proot) so that it behaves like on a
# normal Linux machine, including Claude's own updater (`claude update`, background auto-update, channels).
#
#   curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash
#   bash install.sh [stable|latest|VERSION] [--no-deps] [--wrapper-only] [--force] [--uninstall [--purge]]
#
# What it does: installs Termux's glibc + termux-exec-glibc packages, a small launcher (`claude`) and the
# management command `claude-termux`, then downloads Claude Code from Anthropic (sha256-verified against the
# release manifest). Nothing is patched in the files Claude's updater owns; the launcher keeps a runnable copy.
#
# The whole script is functions plus one call on the last line, and nothing reads stdin: a truncated download
# runs nothing, and `curl | bash` cannot swallow its own script (E8).

# shellcheck disable=SC2034 # several CCT_* variables set here are read by the embedded helper library
# shellcheck source-path=SCRIPTDIR/libexec source-path=SCRIPTDIR/src/libexec

# INS-9: this must stay the first command and plain POSIX sh. `curl ... | sh` (Termux's sh is dash) then gets a
# hint instead of a syntax error further down.
if [ -z "${BASH_VERSION:-}" ]; then
  echo 'claude-termux: this installer needs bash. Run:  curl -fsSL https://raw.githubusercontent.com/Cir0cuit/claude-code-termux/main/install.sh | bash   (or: bash install.sh)' >&2
  exit 1
fi

set -euo pipefail
# LAU-3 / LAU-4: an exported BASHOPTS must not change how this script globs and matches, and with
# POSIXLY_CORRECT bash runs in POSIX mode and the GNU tools stop reading options at the first operand.
shopt -u nullglob failglob dotglob nocaseglob nocasematch extglob 2>/dev/null || true
unset POSIXLY_CORRECT

CCT_VERSION='0.3.0'
CCT_DEFAULT_BASE='https://downloads.claude.ai/claude-code-releases'
CCT_MIN_CLAUDE='2.1.330' # F14: first version confirmed to carry Bun's SIGSYS (seccomp) handler
CCT_FRESH_NEED_MB=1100   # download + pristine file + runnable copy of a ~400 MB binary

TARGET=''
NO_DEPS=0
WRAPPER_ONLY=0
FORCE=0
UNINSTALL=0
PURGE=0
STAGE=''
VER=''
REGISTER=0
DIED=0
CLEANUP_FILES=()
DL_DIR=''   # ~/.claude/downloads
DL_LOCK=''  # the lock directory in it, while this process holds it
DL_PID=''   # the curl of the download attempt that is running right now
DL_RC=0     # its exit status
DL_CODE=''  # and the HTTP status it reported
OLD_PIN=''  # the version that was pinned (claude-termux use) when the installer started

#@@CCT_PAYLOAD@@

# ---------------------------------------------------------------------------------------------------------
# output

C_BOLD=''
C_BOLD_OFF=''
C_RED=''
C_YELLOW=''
C_OFF=''
setup_colors() {
  [ -z "${NO_COLOR:-}" ] || return 0
  if [ -t 1 ]; then
    C_BOLD=$'\033[1m'
    C_BOLD_OFF=$'\033[0m'
  fi
  if [ -t 2 ]; then
    C_RED=$'\033[31m'
    C_YELLOW=$'\033[33m'
    C_OFF=$'\033[0m'
  fi
}
say() { printf 'claude-termux: %s\n' "$*"; }
step() { printf '%sclaude-termux: %s%s\n' "$C_BOLD" "$*" "$C_BOLD_OFF"; }
warn() { printf '%sclaude-termux: warning: %s%s\n' "$C_YELLOW" "$*" "$C_OFF" >&2; }
# die LINE...: every argument is one line of the explanation
die() {
  local line
  DIED=1
  for line in "$@"; do
    printf '%sclaude-termux: %s%s\n' "$C_RED" "$line" "$C_OFF" >&2
  done
  exit 1
}

usage() {
  cat << EOF
claude-code-termux $CCT_VERSION - official Claude Code, natively in Termux, with Claude's own updater.

Usage: install.sh [stable|latest|VERSION] [options]

  stable | latest | X.Y.Z   release channel or exact Claude Code version (default: the channel in
                            Claude's settings, autoUpdatesChannel; else latest)
  --no-deps                 do not install Termux packages (glibc and termux-exec-glibc must be present)
  --wrapper-only            install or upgrade this project's files and packages; do not download Claude Code
  --force                   download again even if that version is present; ignore low-storage refusals
  --uninstall [--purge]     remove claude-code-termux (--purge: also Claude Code's downloaded versions)
  --version                 print the version of this installer
  -h, --help                this text

Environment:
  CLAUDE_TERMUX_ALLOW_ROOT=1    allow running as root (not recommended)
  CLAUDE_TERMUX_DOWNLOAD_BASE   download base URL (default: $CCT_DEFAULT_BASE)

Afterwards: 'claude' starts Claude Code, 'claude update' updates it, 'claude-termux status' shows health.
EOF
}

usage_error() {
  DIED=1
  printf 'claude-termux: %s\n' "$1" >&2
  printf "claude-termux: run 'install.sh --help' for the options\n" >&2
  exit 2
}

# Runs from `trap cleanup EXIT`. shellcheck only follows a trap to the end of the file, which is unreachable
# now that cct_run ends in an explicit exit - hence the directive (SC2317 up to shellcheck 0.10, SC2329 "this
# function is never invoked" from 0.11).
# shellcheck disable=SC2317,SC2329
cleanup() {
  local rc=$? f
  trap '' HUP INT TERM # a second signal must not cut the clean-up short
  # NEW-1: a curl that outlives the installer goes on writing the partial file after the lock is gone; the next
  # run would resume a file that still grows. SIGKILL is fine: the file stays a prefix of the download.
  if [ -n "$DL_PID" ]; then
    kill -KILL "$DL_PID" 2>/dev/null || true
    wait "$DL_PID" 2>/dev/null || true
    DL_PID=''
  fi
  if [ "$rc" -ne 0 ] && [ "$DIED" = 0 ]; then
    # `set -e` stopped the script somewhere without a message of ours: never fail silently
    printf 'claude-termux: the installer stopped unexpectedly (status %s, at: %s). Please report this.\n' \
      "$rc" "$BASH_COMMAND" >&2
  fi
  # Partial downloads (cct-*.part) are NOT removed here: the next run resumes them (INS-3).
  for f in "${CLEANUP_FILES[@]}"; do
    rm -f -- "$f" 2>/dev/null || true
  done
  dl_unlock
  if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
    rm -rf -- "$STAGE" 2>/dev/null || true
  fi
}

# Lock for the download step: two installers must never append to the same partial file. A directory with a
# pid file; line 2 is the holder's start time (field 22 of /proc/<pid>/stat), so that a recycled pid - on a
# phone easily a long-lived shell - is not taken for a running installer (cct_dl_lock_held).
dl_lock() {
  local d=$DL_DIR/cct.lock pid tries=0 gone=0
  while ! mkdir -- "$d" 2>/dev/null; do
    if [ ! -d "$d" ]; then
      # the holder released the lock between our mkdir and this test - or it cannot be created at all
      gone=$((gone + 1))
      [ "$gone" -le 5 ] || die "cannot create $d"
      continue
    fi
    if cct_dl_lock_held "$d"; then
      die "another claude-code-termux installer is running (process $CCT_LOCK_PID)" \
        'Wait for it to finish, then run the installer again.'
    fi
    pid=$CCT_LOCK_PID
    # Stale: the holder is dead (killed installer). Without a pid the holder may be between its mkdir and
    # writing the file: give it a few seconds first.
    tries=$((tries + 1))
    if [ -z "$pid" ] && [ "$tries" -le 5 ]; then
      sleep 1
      continue
    fi
    [ "$tries" -le 20 ] || die "cannot take the download lock $d (remove that directory and run the installer again)"
    # steal: the rename is atomic, so only one of two installers that arrive together gets the stale lock
    if mv -T -- "$d" "$d.stale.$$" 2>/dev/null; then
      rm -rf -- "${d:?}.stale.$$" 2>/dev/null || true
    fi
  done
  cct_proc_start "$$"
  printf '%s\n%s\n' "$$" "$REPLY" > "$d/pid" 2>/dev/null || true
  DL_LOCK=$d
}

# NEW-1: the curl (or zstd) of an installer that was killed with SIGKILL lives on and keeps writing its partial
# file. Resuming next to it means two writers on one file: a corrupt download that only the checksum catches,
# after everything has been downloaded - and then all of it is thrown away. Called with the download lock held,
# so whoever still writes below $DL_DIR/cct-* is such an orphan: end it first. Builtins and one kill.
# (Under an emulator the command line starts with the emulator, hence "a curl somewhere before the file".)
dl_reap() {
  local f pid a prog n
  local -a args=() pids=()
  for f in /proc/[0-9]*/cmdline; do
    pid=${f#/proc/}
    pid=${pid%/cmdline}
    [ "$pid" != "$$" ] || continue
    args=()
    { mapfile -d '' -t args < "$f"; } 2>/dev/null || continue
    prog=0
    for a in "${args[@]}"; do
      case $a in
        curl | */curl | zstd | */zstd) prog=1 ;;
        "$DL_DIR"/cct-*)
          [ "$prog" = 0 ] || pids+=("$pid")
          break
          ;;
      esac
    done
  done
  [ "${#pids[@]}" -gt 0 ] || return 0
  say "an earlier installer run was killed and its download was still running; stopping it (process ${pids[*]})"
  kill -KILL "${pids[@]}" 2>/dev/null || true
  # not our children, so no `wait`: gone, or a zombie (empty command line), means it writes no more
  for pid in "${pids[@]}"; do
    n=0
    while [ "$n" -lt 50 ]; do
      args=()
      { mapfile -d '' -t args < "/proc/$pid/cmdline"; } 2>/dev/null || break
      [ "${#args[@]}" -gt 0 ] || break
      sleep 0.1
      n=$((n + 1))
    done
  done
}

# Also runs from the EXIT trap.
# shellcheck disable=SC2317
dl_unlock() {
  local pid=''
  [ -n "$DL_LOCK" ] || return 0
  if [ -r "$DL_LOCK/pid" ]; then
    IFS= read -r pid < "$DL_LOCK/pid" 2>/dev/null || true
  fi
  if [ "$pid" = "$$" ]; then
    rm -rf -- "${DL_LOCK:?}" 2>/dev/null || true
  fi
  DL_LOCK=''
}

# ---------------------------------------------------------------------------------------------------------
# arguments

parse_args() {
  local target_re='^(stable|latest|[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.+_-]+)?)$'
  while [ $# -gt 0 ]; do
    case $1 in
      --no-deps) NO_DEPS=1 ;;
      --wrapper-only) WRAPPER_ONLY=1 ;;
      --force) FORCE=1 ;;
      --uninstall) UNINSTALL=1 ;;
      --purge) PURGE=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      --version)
        echo "claude-code-termux $CCT_VERSION"
        exit 0
        ;;
      -*) usage_error "unknown option: $1" ;;
      *)
        [ -z "$TARGET" ] || usage_error "more than one version given: $TARGET and $1"
        [[ $1 =~ $target_re ]] || usage_error "invalid version '$1' (expected: stable, latest, or a number like 2.1.333)"
        TARGET=$1
        ;;
    esac
    shift
  done
  if [ "$PURGE" = 1 ] && [ "$UNINSTALL" = 0 ]; then
    usage_error '--purge is only valid together with --uninstall'
  fi
}

# ---------------------------------------------------------------------------------------------------------
# step 1: preflight. Every refusal says what to do instead.

preflight_termux() {
  local os uid
  PREFIX=${PREFIX:-/data/data/com.termux/files/usr}
  os=$(uname -o 2>/dev/null) || os=''
  if [ "$os" != Android ] || [ ! -d "$PREFIX" ] || { [ ! -x "$PREFIX/bin/dpkg" ] && [ ! -x "$PREFIX/bin/pacman" ]; }; then
    die "this installer is for Termux on Android; this system is not Termux (uname -o: ${os:-unknown})." \
      'On Linux, macOS and WSL use the official installer instead:' \
      '    curl -fsSL https://claude.ai/install.sh | bash'
  fi
  # The prefix is baked into shebang lines and scripts: only plain path characters are accepted.
  case $PREFIX in
    *[!A-Za-z0-9._/+-]* | [!/]*) die "unsupported Termux prefix: $PREFIX" ;;
  esac
  PREFIX=${PREFIX%/}
  export PREFIX # for apt/pkg when the shell was not started by the Termux app
  if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ]; then
    die 'HOME is not set or is not a directory; start a normal Termux session and run the installer again.'
  fi
  uid=$(id -u 2>/dev/null) || uid=$EUID
  if [ "$uid" = 0 ] && [ "${CLAUDE_TERMUX_ALLOW_ROOT:-}" != 1 ]; then
    die 'do not run this installer as root.' \
      'Termux packages and Claude Code belong to the Termux app user; as root they get the wrong owner (E2).' \
      'Run it again as the normal Termux user (no su / sudo / tsu).' \
      'To install as root anyway, set CLAUDE_TERMUX_ALLOW_ROOT=1.'
  fi
}

# Write the embedded files to a private directory, verify them, bake the prefix in, load the shared helpers.
stage_payload() {
  local base name sum
  declare -F cct_payload_emit > /dev/null ||
    die 'this file is the installer template; build the real installer with tools/build.sh'
  for base in "${TMPDIR:-}" "$PREFIX/tmp"; do
    if [ -n "$base" ] && [ -d "$base" ] && [ -w "$base" ]; then
      STAGE=$(mktemp -d "$base/claude-code-termux.XXXXXX" 2>/dev/null) || STAGE=''
      [ -z "$STAGE" ] || break
    fi
  done
  [ -n "$STAGE" ] || die "cannot create a temporary directory in ${TMPDIR:-$PREFIX/tmp} (storage full?)"
  for name in "${CCT_PAYLOAD_NAMES[@]}"; do
    cct_payload_emit "$name" > "$STAGE/$name.orig" || die "cannot write to $STAGE (storage full?)"
    sum=$(sha256sum < "$STAGE/$name.orig") || die 'sha256sum failed'
    if [ "${sum%% *}" != "$(cct_payload_sha "$name")" ]; then
      die "the installer is damaged (embedded file '$name' does not match its checksum)." \
        'Download install.sh again.'
    fi
    sed "s|@TERMUX_PREFIX@|$PREFIX|g" "$STAGE/$name.orig" > "$STAGE/$name" ||
      die "cannot write to $STAGE (storage full?)"
  done
  # shellcheck source=common.sh
  . "$STAGE/common.sh"
  CCT_TAG=claude-termux
  CCT_PREFIX=$PREFIX
  CCT_LIBEXEC=$PREFIX/libexec/claude-code-termux
  CCT_LOG=/dev/null
  CCT_PRELOAD_MODE=dual # decided in step_glue
  cct_derive
  cct_paths
  cct_read_pin
  OLD_PIN=$CCT_PIN
}

preflight_platform() {
  local abi64=''
  if cct_is_play_build; then
    die 'the Google-Play build of Termux is not supported (E6):' \
      'it has no glibc packages and Android does not let it run the Claude Code binary.' \
      'Install Termux from F-Droid (https://f-droid.org/packages/com.termux/) or from GitHub' \
      '(https://github.com/termux/termux-app/releases), then run this installer again.'
  fi
  cct_detect_arch
  case $CCT_ARCH in
    aarch64) ;;
    x86_64)
      warn 'x86_64 Android usually blocks Termux glibc (seccomp); the loader test below will tell.'
      ;;
    arm | i686)
      # DEV-4: many budget phones run a 32-bit-only Android on a 64-bit CPU; no 64-bit app can be installed
      # there. ro.product.cpu.abilist64 lists the 64-bit ABIs of the Android system: empty = 32-bit only.
      if [ -x /system/bin/getprop ] &&
        abi64=$(env -u LD_PRELOAD -u LD_LIBRARY_PATH /system/bin/getprop ro.product.cpu.abilist64 2>/dev/null) &&
        [ -z "${abi64//[[:space:]]/}" ]; then
        die "32-bit Termux ($CCT_ARCH) is not supported: Claude Code has no 32-bit build." \
          'this device runs a 32-bit-only Android; Claude Code has no 32-bit build and cannot run here (reinstalling Termux does not help).'
      fi
      die "32-bit Termux ($CCT_ARCH) is not supported: Claude Code has no 32-bit build." \
        'If this device has a 64-bit CPU, install the 64-bit Termux app (arm64-v8a or universal APK)' \
        'and run this installer again.'
      ;;
    *) die "unsupported architecture: $CCT_ARCH (Claude Code needs aarch64 or x86_64)" ;;
  esac
  cct_arch_config || die "unsupported architecture: $CCT_ARCH"
  CCT_USER=$(id -un 2>/dev/null) || CCT_USER=${USER:-}
}

# A fresh install needs room for the download and the runnable copy.
preflight_space() {
  local free
  [ "$WRAPPER_ONLY" = 0 ] || return 0
  cct_read_selected
  [ -z "$CCT_SEL" ] || return 0
  free=$(cct_free_kb "$HOME") || free=''
  [ -n "$free" ] || return 0
  if [ "$free" -lt $((CCT_FRESH_NEED_MB * 1024)) ]; then
    if [ "$FORCE" = 1 ]; then
      warn "only $((free / 1024)) MiB free in $HOME (about $CCT_FRESH_NEED_MB MiB recommended); continuing because of --force"
    else
      die "not enough free storage: $((free / 1024)) MiB free in $HOME, a fresh install needs about $CCT_FRESH_NEED_MB MiB." \
        'Free some storage and run the installer again (or pass --force to try anyway).'
    fi
  fi
}

show_log_tail() {
  if [ "$CCT_LOG" != /dev/null ] && [ -s "$CCT_LOG" ]; then
    printf 'claude-termux: last lines of %s:\n' "$CCT_LOG" >&2
    tail -n 25 -- "$CCT_LOG" >&2 || true
  fi
}

# ---------------------------------------------------------------------------------------------------------
# steps 2-5

step_deps() {
  # apt and `claude install` output goes here; shown only when something fails. Removed by uninstall.
  CCT_LOG=${STAGE%/*}/$CCT_LOG_NAME
  : > "$CCT_LOG" 2>/dev/null || CCT_LOG=/dev/null
  if [ "$NO_DEPS" = 1 ]; then
    cct_runtime_present || die '--no-deps was given, but the Termux glibc runtime is not installed. Install it with:' \
      '    apt install glibc-repo && apt update && apt install --no-install-recommends glibc termux-exec-glibc' \
      '    (pacman: pacman -Sy --needed glibc termux-exec-glibc)'
    return 0
  fi
  if ! cct_install_deps; then
    show_log_tail
    # INS-7: apt waited (up to 5 minutes) for a lock another pkg/apt holds - not a network problem
    if [ "$CCT_LOG" != /dev/null ] &&
      grep -Eqs 'Could not get lock|Unable to acquire the dpkg frontend lock|Unable to lock (the|directory)' "$CCT_LOG"; then
      die 'another pkg/apt process is running (it holds the package lock). Wait for it to finish, then run the installer again.'
    fi
    die 'could not install the required Termux packages (glibc-repo, glibc, termux-exec-glibc).' \
      "Check the network connection, run 'pkg update' and then this installer again." \
      "If a package mirror keeps failing (for example 'Mirror sync in progress?' above), pick another one with 'termux-change-repo'."
  fi
  if ! cct_runtime_present; then
    show_log_tail
    die "the Termux glibc runtime is still incomplete after installing the packages ($CCT_LDSO)." \
      'Try: apt install --reinstall glibc termux-exec-glibc'
  fi
}

step_glue() {
  if ! cct_glue; then
    cct_preload_ok || die 'cannot set up the termux-exec preload links.' \
      "Is the 'termux-exec' package installed? Try: apt install --reinstall termux-exec termux-exec-glibc"
    warn "some links in $CCT_GLIBC could not be created (see 'claude-termux doctor' afterwards)"
  fi
  # DEV-1: the links exist; does this device's Android linker load the dual preload? If not, say so and
  # record CCT_PRELOAD_MODE=off (written to the config in step_files): Claude Code then runs without
  # termux-exec, and the start-up check never blames a Claude version for it.
  cct_preload_decide || true
}

step_loader() {
  if cct_loader_test; then
    return 0
  fi
  case $CCT_LOADER_RC in
    159)
      die "Termux glibc cannot run on this device: Android's seccomp filter blocks it (exit 159)." \
        'This is known for x86_64 Android. Claude Code cannot run natively here.'
      ;;
    126 | 127)
      die "Termux glibc cannot be executed on this device (exit $CCT_LOADER_RC)." \
        'Android refuses to run program files from app storage here. This happens with the Google-Play' \
        'build of Termux and with a few vendor ROMs; the F-Droid / GitHub build of Termux is required.'
      ;;
    *)
      die "the Termux glibc loader failed its self-test ($(cct_status_name "$CCT_LOADER_RC"))." \
        "Output: ${CCT_LOADER_OUT:-none}" \
        'Try: apt install --reinstall glibc'
      ;;
  esac
}

# Move a foreign file out of the way by rename (it may be a symlink into npm's node_modules: never write
# through it).
set_aside() {
  local f=$1
  mv -T -f -- "$f" "$f$CCT_BACKUP_SUFFIX" || die "cannot move the existing $f out of the way"
  say "found an existing $f that is not ours; moved it to $f$CCT_BACKUP_SUFFIX"
}

step_files() {
  local name f
  mkdir -p -- "$CCT_LIBEXEC" || die "cannot create $CCT_LIBEXEC"
  # The helper library first: an upgrade replaces the files one by one while `claude` may be starting. The
  # scripts of the previous release work with a newer common.sh (functions are only added), not the reverse.
  cct_install_file "$STAGE/common.sh" "$CCT_LIBEXEC/common.sh" 644 || die "cannot write $CCT_LIBEXEC/common.sh"
  for name in "${CCT_PAYLOAD_NAMES[@]}"; do
    [ "$name" != common.sh ] || continue
    cct_install_file "$STAGE/$name" "$CCT_LIBEXEC/$name" 755 || die "cannot write $CCT_LIBEXEC/$name"
  done
  printf '%s\n' "$CCT_VERSION" > "$STAGE/VERSION" || die "cannot write to $STAGE"
  cct_install_file "$STAGE/VERSION" "$CCT_LIBEXEC/VERSION" 644 || die "cannot write $CCT_LIBEXEC/VERSION"
  cct_write_config || die "cannot write $CCT_LIBEXEC/config"

  f=$PREFIX/bin/claude
  if { [ -e "$f" ] || [ -L "$f" ]; } && ! cct_is_our_stub "$f"; then
    set_aside "$f"
  fi
  if [ -d "$PREFIX/lib/node_modules/@anthropic-ai/claude-code" ]; then
    say 'note: an npm installation of Claude Code is present; remove it with: npm uninstall -g @anthropic-ai/claude-code'
  fi
  cct_install_stub "$f" || die "cannot write $f"

  # An official-installer symlink is simply replaced; a foreign regular file is kept as a backup.
  f=$HOME/.local/bin/claude
  if [ -e "$f" ] && [ ! -L "$f" ] && ! cct_is_our_stub "$f"; then
    set_aside "$f"
  fi
  cct_install_stub "$f" || die "cannot write $f"

  f=$PREFIX/bin/claude-termux
  if [ -e "$f" ] && [ ! -L "$f" ]; then
    set_aside "$f"
  fi
  cct_symlink ../libexec/claude-code-termux/claude-termux "$f" || die "cannot create $f"

  # a new wrapper may fix what made a version fail: let every version be tested again
  rm -f -- "$CCT_RT"/*.bad
}

# ---------------------------------------------------------------------------------------------------------
# step 6: the Claude Code binary

# The small requests (version, manifests). INS-7: 30 s per try, not 120.
fetch() {
  curl --fail --silent --show-error --location --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 30 \
    "$1" < /dev/null
}

# One curl run of download(), in the background, with the HTTP status going to a file. Sets DL_RC and DL_CODE.
# NEW-2: not `code=$(curl ...)` - while bash waits in a command substitution, a SIGHUP to the process group
# (the Termux session is closed) usually ends the shell without its EXIT trap: lock and stage directory stayed
# behind. The wait builtin returns as soon as a trapped signal arrives; cleanup then ends the curl (DL_PID).
# `wait ... 2>/dev/null` also keeps bash's "Killed" job message off the terminal when curl is killed.
dl_curl() {
  DL_RC=0
  DL_CODE=''
  curl "$@" < /dev/null > "$STAGE/http_code" &
  DL_PID=$!
  wait "$DL_PID" 2>/dev/null || DL_RC=$?
  DL_PID=''
  { IFS= read -r DL_CODE < "$STAGE/http_code"; } 2>/dev/null || true
}

# download URL FILE -> 0 complete; 1 trouble on the way that five attempts did not get past (FILE is kept: the
# next attempt or the next run resumes it); 2 the server refused (an HTTP error status) or FILE cannot be
# written. DL_RC = curl's last exit status.
#  - No whole-file time limit (400 MB on a slow link), but a stall limit (INS-2): under 1 KiB/s for 60 s.
#  - No curl --retry: on a retry curl throws away what the attempt has received. The loop here resumes with
#    `-C -` instead (INS-3), on HTTP 408/429/5xx, which curl's --retry would have covered, and on EVERYTHING
#    that is not an HTTP status or a write error: the errors of a flaky mobile connection (5/6/7 proxy, DNS,
#    connect - 18 partial file - 28 timeout or stall - 35 TLS - 52 empty reply - 55/56 send and receive -
#    16/92/95/96 HTTP/2 and HTTP/3 framing) and a curl that was killed (128 + signal: on Android 12+ the
#    phantom-process killer SIGKILLs single child processes, and curl is such a child for minutes). None of
#    them says anything about the file on the server, so none may cost the partial download or trigger the
#    fallback to the three times larger uncompressed file.
download() {
  local url=$1 dest=$2 n=1 stall=${CLAUDE_TERMUX_STALL_TIMEOUT:-60}
  local -a opts
  case $stall in '' | *[!0-9]* | 0) stall=60 ;; esac # seconds; the knob exists for the tests
  opts=(--fail --location --connect-timeout 30 --speed-limit 1024 --speed-time "$stall"
    --write-out '%{http_code}' -o "$dest")
  if [ -t 2 ]; then
    opts+=(--progress-bar)
  else
    opts+=(--silent --show-error)
  fi
  while :; do
    dl_curl "${opts[@]}" -C - "$url"
    case $DL_RC in
      33 | 36)
        # the server cannot resume: start over
        rm -f -- "$dest"
        dl_curl "${opts[@]}" "$url"
        ;;
    esac
    case $DL_RC:$DL_CODE in
      0:*) return 0 ;;
      22:416)
        # "range not satisfiable": the partial file is as long as the server's file, or longer. Complete or
        # garbage - the checksum decides.
        return 0
        ;;
      22:408 | 22:429 | 22:5[0-9][0-9]) ;;
      22:* | 23:*) return 2 ;;
      *) ;;
    esac
    [ "$n" -lt 5 ] || return 1
    n=$((n + 1))
    say "download interrupted (curl $DL_RC); resuming ($n/5)..."
    sleep 3
  done
}

sha_matches() {
  local sum
  sum=$(sha256sum < "$1" 2>/dev/null) || return 1
  [ "${sum%% *}" = "$2" ]
}

fsize() { stat -c %s -- "$1" 2>/dev/null || echo 0; }

# manifest_field JSON PLATFORM checksum|size - same pure-bash approach as the official installer; [^{}] keeps
# the match inside the platform's own object.
manifest_field() {
  local json=$1 re
  json=${json//[$'\n\r\t']/ }
  case $3 in
    checksum) re="\"$2\"[[:space:]]*:[[:space:]]*[{][^{}]*\"checksum\"[[:space:]]*:[[:space:]]*\"([a-f0-9]{64})\"" ;;
    size) re="\"$2\"[[:space:]]*:[[:space:]]*[{][^{}]*\"size\"[[:space:]]*:[[:space:]]*([0-9]+)" ;;
    *) return 1 ;;
  esac
  [[ $json =~ $re ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

# version_lt A B: A < B, numerically on X.Y.Z (a pre-release suffix is ignored)
version_lt() {
  local i
  local -a x=() y=()
  IFS=. read -r -a x <<<"${1%%-*}" || true
  IFS=. read -r -a y <<<"${2%%-*}" || true
  for i in 0 1 2; do
    if ((10#${x[i]:-0} < 10#${y[i]:-0})); then return 0; fi
    if ((10#${x[i]:-0} > 10#${y[i]:-0})); then return 1; fi
  done
  return 1
}

# INS-6: without an explicit target the channel is the one Claude itself is configured for. A bare
# `claude install` (step 8) follows that setting; downloading "latest" first would mean two downloads and a
# summary that names the wrong version.
configured_channel() {
  local f=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json json=''
  local re='"autoUpdatesChannel"[[:space:]]*:[[:space:]]*"(stable|latest)"'
  REPLY=latest
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    return 0
  fi
  json=$(cat -- "$f" 2>/dev/null) || return 0
  if [[ $json =~ $re ]]; then
    REPLY=${BASH_REMATCH[1]}
  fi
  return 0
}

# INS-4: what a killed installer left behind. Called with the download lock held.
#  - partial downloads of other versions (ours are named cct-<ver>-<platform>.{zst,bin}.part)
#  - names of claude-code-termux 0.1.0: claude-<ver>-<platform>.<pid>[.zst], when <pid> is not running
#  - installer stage directories older than a day in the temp directory
clean_stale() {
  local keep=$1 f n pid
  for f in "$DL_DIR"/cct-*.part; do
    [ -f "$f" ] || continue
    case ${f##*/} in "$keep".zst.part | "$keep".bin.part) continue ;; esac
    rm -f -- "$f" || true
  done
  for f in "$DL_DIR"/claude-*-"$CCT_PLATFORM".[0-9]*; do
    [ -f "$f" ] || continue
    n=${f##*/}
    pid=${n##*-"$CCT_PLATFORM".}
    pid=${pid%.zst}
    case $pid in '' | *[!0-9]*) continue ;; esac
    cct_pid_alive "$pid" || rm -f -- "$f" || true
  done
  for f in "$DL_DIR"/cct.lock.stale.*; do
    [ -d "$f" ] || continue
    pid=${f##*.}
    cct_pid_alive "$pid" || rm -rf -- "${f:?}" || true
  done
  if [ -n "$STAGE" ]; then
    find "${STAGE%/*}" -maxdepth 1 -type d -name 'claude-code-termux.??????' -mtime +0 \
      -exec rm -rf -- {} + 2>/dev/null || true
  fi
}

step_claude() {
  local base=${CLAUDE_TERMUX_DOWNLOAD_BASE:-$CCT_DEFAULT_BASE} channel ver manifest sum size zmanifest zsum zsize
  local name zpart bpart free need have got=0 rc
  base=${base%/}

  cct_read_selected
  if [ -z "$TARGET" ] && [ -n "$CCT_SEL" ] && [ "$FORCE" = 0 ]; then
    say "Claude Code $CCT_SEL is already installed; update it with: claude update"
    return 0
  fi
  REGISTER=1

  channel=$TARGET
  if [ -z "$channel" ]; then
    configured_channel
    channel=$REPLY
  fi
  # INS-7: say what is going on before the first request, which can take a while on a bad network
  say "Checking the Claude Code release ($channel)..."
  case $channel in
    stable | latest)
      ver=$(fetch "$base/$channel") || die "cannot reach the Claude Code download service ($base)." \
        'Check the network connection and run the installer again.'
      ver=${ver//[[:space:]]/}
      cct_is_version "$ver" || die "unexpected answer from $base/$channel (not a version number)." \
        'The download service may be unavailable in your region: https://www.anthropic.com/supported-countries'
      ;;
    *) ver=$channel ;;
  esac
  VER=$ver
  if version_lt "$ver" "$CCT_MIN_CLAUDE"; then
    warn "Claude Code $ver is older than $CCT_MIN_CLAUDE, the first version known to cope with Android's seccomp filter; it may crash."
  fi

  mkdir -p -- "$CCT_VERS" || die "cannot create $CCT_VERS"
  manifest=$(fetch "$base/$ver/manifest.json") || manifest=''
  if [ -z "$manifest" ]; then
    if [ "$FORCE" = 0 ] && [ -f "$CCT_VERS/$ver" ] && [ -s "$CCT_VERS/$ver" ]; then
      warn "cannot download the release manifest of Claude Code $ver; using the copy already on this device unverified"
      return 0
    fi
    die "cannot download the release manifest of Claude Code $ver from $base." \
      'Check the version number and the network connection.'
  fi
  sum=$(manifest_field "$manifest" "$CCT_PLATFORM" checksum) || sum=''
  size=$(manifest_field "$manifest" "$CCT_PLATFORM" size) || size=''
  [[ $sum =~ ^[a-f0-9]{64}$ ]] || die "the release manifest of Claude Code $ver has no $CCT_PLATFORM build."
  [[ $size =~ ^[1-9][0-9]*$ ]] || size=''

  if [ "$FORCE" = 0 ] && [ -f "$CCT_VERS/$ver" ] && sha_matches "$CCT_VERS/$ver" "$sum"; then
    say "Claude Code $ver is already downloaded (checksum ok)"
    return 0
  fi

  # Stable names, so that a later run can resume (INS-3); one installer at a time (the lock); the leftovers
  # of killed runs go first (INS-4), before the free-space check.
  DL_DIR=$HOME/.claude/downloads
  mkdir -p -- "$DL_DIR" || die "cannot create $DL_DIR"
  dl_lock
  dl_reap
  name=cct-$ver-$CCT_PLATFORM
  zpart=$DL_DIR/$name.zst.part
  bpart=$DL_DIR/$name.bin.part
  clean_stale "$name"
  CLEANUP_FILES+=("$CCT_VERS/$ver.tmp.$$.cct")
  if [ "$FORCE" = 1 ]; then
    rm -f -- "$zpart" "$bpart" # --force means: from scratch
  fi

  if [ -n "$size" ]; then
    have=$(fsize "$bpart")
    [ "$have" -le "$size" ] || have=0
    need=$(((size - have) / 1024 + size / 1024 + 65536)) # KiB: the rest of the download, its runnable copy, slack
    free=$(cct_free_kb "$HOME") || free=''
    if [ -n "$free" ] && [ "$free" -lt "$need" ]; then
      if [ "$FORCE" = 1 ]; then
        warn "only $((free / 1024)) MiB free in $HOME, about $((need / 1024)) MiB needed; continuing because of --force"
      else
        die "not enough free storage: $((free / 1024)) MiB free in $HOME, about $((need / 1024)) MiB needed for Claude Code $ver." \
          "Free some storage ('claude-termux prune' removes old versions) or pass --force to try anyway."
      fi
    fi
  fi

  # Prefer the zstd artefact (about a third of the size); verify both the compressed and the final file.
  # Not when a partial uncompressed download is waiting without a compressed one: that is an earlier run
  # that already had to give up on the compressed file - resume it instead.
  if command -v zstd > /dev/null 2>&1 && [ -n "$size" ] && { [ -e "$zpart" ] || [ ! -s "$bpart" ]; }; then
    zmanifest=$(fetch "$base/$ver/manifest.zst.json" 2>/dev/null) || zmanifest=''
    zsum=$(manifest_field "$zmanifest" "$CCT_PLATFORM" checksum) || zsum=''
    zsize=$(manifest_field "$zmanifest" "$CCT_PLATFORM" size) || zsize=''
    if [[ $zsum =~ ^[a-f0-9]{64}$ ]]; then
      step "Downloading Claude Code $ver ($CCT_PLATFORM, compressed)..."
      rc=0
      if [[ $zsize =~ ^[1-9][0-9]*$ ]] && [ "$(fsize "$zpart")" = "$zsize" ]; then
        : # complete already (a run that was killed after the download): only verify
      else
        if [[ $zsize =~ ^[1-9][0-9]*$ ]] && [ "$(fsize "$zpart")" -gt "$zsize" ]; then
          rm -f -- "$zpart" # longer than the release: not a partial download of it
        fi
        if [ -s "$zpart" ]; then
          say "resuming at $(($(fsize "$zpart") / 1048576)) MiB"
        fi
        download "$base/$ver/$CCT_PLATFORM/claude.zst" "$zpart" || rc=$?
      fi
      case $rc in
        0)
          # head -c: never write more than the manifest promises
          if sha_matches "$zpart" "$zsum" &&
            zstd -d -q -c -- "$zpart" 2>/dev/null | head -c "$size" > "$bpart" && sha_matches "$bpart" "$sum"; then
            got=1
          else
            warn 'the compressed download could not be verified; downloading the uncompressed file instead'
          fi
          ;;
        1)
          # the network, not the artefact: keep what we have, never fall back to the three times larger file
          die 'the download was interrupted. Run the installer again to resume it.' \
            'Check the network connection and run the installer again.'
          ;;
        *)
          [ "$DL_RC" != 23 ] || die "cannot write $zpart (storage full?)."
          warn "the compressed download is not available (curl $DL_RC); downloading the uncompressed file instead"
          ;;
      esac
      rm -f -- "$zpart"
      [ "$got" = 1 ] || rm -f -- "$bpart"
    fi
  fi
  if [ "$got" = 0 ]; then
    if [ -n "$size" ]; then
      step "Downloading Claude Code $ver ($CCT_PLATFORM, $((size / 1048576)) MiB)..."
    else
      step "Downloading Claude Code $ver ($CCT_PLATFORM)..."
    fi
    rc=0
    if [ -n "$size" ] && [ "$(fsize "$bpart")" = "$size" ]; then
      : # complete already: only verify
    else
      if [ -n "$size" ] && [ "$(fsize "$bpart")" -gt "$size" ]; then
        rm -f -- "$bpart" # longer than the release: not a partial download of it
      fi
      if [ -s "$bpart" ]; then
        say "resuming at $(($(fsize "$bpart") / 1048576)) MiB"
      fi
      download "$base/$ver/$CCT_PLATFORM/claude" "$bpart" || rc=$?
    fi
    case $rc in
      0) ;;
      1)
        die 'the download was interrupted. Run the installer again to resume it.' \
          'Check the network connection and run the installer again.'
        ;;
      *)
        [ "$DL_RC" != 23 ] || die "cannot write $bpart (storage full?)."
        rm -f -- "$bpart"
        die "the download failed (curl $DL_RC)." \
          'Check the network connection and run the installer again.'
        ;;
    esac
    if ! sha_matches "$bpart" "$sum"; then
      rm -f -- "$bpart"
      die 'the downloaded file does not match the checksum of the release manifest.' \
        'Run the installer again; if it keeps failing, the download is being altered on the way.'
    fi
  fi

  # LAU-4: no `chmod MODE -- FILE` (POSIXLY_CORRECT); the path is absolute
  chmod 755 "$bpart" || die "cannot chmod $bpart"
  # Into the versions directory under a name every tool ignores (*.tmp.*), then an atomic rename (DC10).
  mv -f -- "$bpart" "$CCT_VERS/$ver.tmp.$$.cct" || die "cannot move the download into $CCT_VERS"
  mv -f -- "$CCT_VERS/$ver.tmp.$$.cct" "$CCT_VERS/$ver" || die "cannot move the download into $CCT_VERS"
  dl_unlock
  say "Claude Code $ver downloaded and verified (sha256 ${sum:0:16}...)"
}

# ---------------------------------------------------------------------------------------------------------
# steps 7-9

# adopt is called with BASH_ENV empty (LAU-3): it is a bash script, and a BASH_ENV file that prints would end
# up in the version string we capture.
step_adopt() {
  local sel='' rc=0 pinned=0
  cct_read_pin
  cct_read_selected
  # NEW-4: a marker that exists but holds no version (cut short by a power loss) still pins the selected version:
  # `adopt --launch` writes it again and says so, where `adopt --select` would end the pin without a word.
  if [ -n "$CCT_PIN" ] || { [ -n "$CCT_SEL" ] && { [ -e "$CCT_RT/.pinned" ] || [ -L "$CCT_RT/.pinned" ]; }; }; then
    pinned=1
  fi
  if [ -n "$VER" ] && { [ -n "$TARGET" ] || [ "$pinned" = 0 ]; }; then
    step "Preparing Claude Code $VER for Termux (start-up check)..."
    # The requested version must end up selected even if another file on disk is newer. An explicit target is
    # a new explicit choice: a pin set with `claude-termux use` ends here (adopt --select without --pin).
    sel=$(BASH_ENV='' "$CCT_LIBEXEC/adopt" --select "$VER") || rc=$?
  else
    # nothing was requested (or: a forced re-download while pinned): a pin stays in force
    sel=$(BASH_ENV='' "$CCT_LIBEXEC/adopt" --launch) || rc=$?
  fi
  if [ "$rc" -ne 0 ] || [ -z "$sel" ]; then
    die "Claude Code ${VER:-} could not be made runnable on this device (see the messages above)." \
      "The downloaded files were kept. For a diagnosis run: claude-termux doctor"
  fi
  cct_read_pin
  if [ -n "$OLD_PIN" ] && [ -z "$CCT_PIN" ]; then
    say "note: the pin on $OLD_PIN was removed"
  elif [ -n "$CCT_PIN" ] && [ -n "$VER" ] && [ "$VER" != "$sel" ]; then
    say "note: Claude Code is pinned to $CCT_PIN (claude-termux use); $VER was downloaded but is not used until you run: claude-termux unpin"
  fi
  VER=$sel
}

# Like the official installer: `claude install` records installMethod=native and the channel (U12). With our
# launcher in place nothing is downloaded again (U9). Not fatal.
# SEC-1: it runs from $HOME, never from the directory the installer was started in (the official installer
# changes to its download directory for the same call): a project's .claude/settings.json must not be read.
# --foreground: no process group of its own, so a Ctrl-C or a hang-up reaches `claude install` as well (LAU-2).
# In a group of its own it never saw the signal, and the installer's trap ran only when the command was over
# (about 90 s when the network hangs; the limit is 600 s). The braces keep bash's own line about a command that a
# signal ended ("Hangup ...", "Terminated ...") off the terminal.
step_register() {
  local -a args=(install)
  [ -z "$TARGET" ] || args+=("$TARGET")
  if { (cd -- "$HOME" && exec timeout --foreground -s KILL 600 "$PREFIX/bin/claude" "${args[@]}") < /dev/null >> "$CCT_LOG" 2>&1; } 2> /dev/null; then
    return 0
  fi
  warn "'claude ${args[*]}' did not finish cleanly; this is harmless (Claude registers itself at its first update check)"
}

# INS-6: `claude install` may have downloaded a version itself (its channel head can differ from what we just
# installed). Adopt it now - a quick no-op otherwise - so that the summary names the version that will run.
step_settle() {
  local sel='' rc=0
  sel=$(BASH_ENV='' "$CCT_LIBEXEC/adopt" --launch) || rc=$?
  if [ "$rc" -eq 0 ] && [ -n "$sel" ] && [ "$sel" != "$VER" ]; then
    say "note: 'claude install' selected Claude Code $sel"
    VER=$sel
  fi
}

summary() {
  cct_read_selected
  cct_read_pin
  if [ "$WRAPPER_ONLY" = 1 ]; then
    say "claude-code-termux $CCT_VERSION is installed (launcher files only)."
    [ -z "$CCT_SEL" ] || say "  Claude Code $CCT_SEL"
  else
    say "Claude Code ${CCT_SEL:-$VER} is installed (claude-code-termux $CCT_VERSION)."
  fi
  say "  command:  $PREFIX/bin/claude"
  say "  start:    claude"
  say "  update:   claude update          (Claude also updates itself in the background)"
  say "  health:   claude-termux status   (or: claude-termux doctor)"
  say "  phone:    claude-termux keys on  (Shift+Tab and new-line keys; more: claude-termux help)"
  if [ -n "$CCT_PIN" ] && [ "$CCT_PIN" = "$CCT_SEL" ]; then
    say "  pinned:   Claude Code $CCT_PIN stays in use until you run: claude-termux unpin"
  fi
  if [ -z "${TERMUX_VERSION:-}" ] || [ -z "${LD_PRELOAD:-}" ]; then
    say 'note: this shell was not started by the Termux app (TERMUX_VERSION or LD_PRELOAD is not set).'
    say '      claude sets what it needs itself; other programs in this shell may miss termux-exec.'
  fi
}

# ---------------------------------------------------------------------------------------------------------

main() {
  # E8: when piped (`curl | bash`), stdin is this script. It has been read completely by now (this call is its
  # last line); from here on no child may ever see it, so stdin becomes /dev/null for everything.
  exec < /dev/null
  setup_colors
  parse_args "$@"
  trap cleanup EXIT
  # NEW-2: explicit traps instead of bash's own "run the EXIT trap when a signal ends the shell", which it
  # skips more often than not for a SIGHUP that arrives while it waits in a command substitution. With a trap
  # the lock and the stage directory are removed whenever the session is closed, Ctrl-C is pressed or the
  # installer is killed; a partial download is kept (INS-3). While a foreground command runs, bash runs the trap
  # when that command ends; the long download is waited for with the wait builtin, which returns at once, and
  # apt and `claude install` stay in the installer's process group, where the terminal's signal reaches them too.
  # (A hang-up often comes twice - from the kernel and from the session's shell: nothing may interrupt the exit.)
  trap 'trap "" HUP INT TERM; DIED=1; exit 129' HUP
  trap 'trap "" HUP INT TERM; DIED=1; exit 130' INT
  trap 'trap "" HUP INT TERM; DIED=1; exit 143' TERM

  preflight_termux
  stage_payload

  if [ "$UNINSTALL" = 1 ]; then
    cct_uninstall "$PURGE" || die 'uninstall did not complete'
    exit 0
  fi

  step "claude-code-termux $CCT_VERSION"
  preflight_platform
  preflight_space
  step_deps
  step_glue
  step_loader
  step 'Installing the launcher...'
  step_files
  if [ "$WRAPPER_ONLY" = 0 ]; then
    step_claude
    step_adopt
    # not when "already installed" short-circuited: a bare `claude install` would then update Claude Code
    if [ "$REGISTER" = 1 ]; then
      step_register
      step_settle
    fi
  fi
  summary
}

cct_run() {
  main "${CCT_ARGS[@]}"
  # Stop here explicitly. bash reads a script file incrementally: if install.sh is replaced in place while it
  # runs (downloaded again, rebuilt), "falling off the end" would continue in the new text and run it again.
  exit 0
}

# The arguments are saved first so that the last line has none: a download cut off inside it is "command not
# found", never the installer running with part of its arguments. `claude-termux self-update` refuses a file
# whose last line is not exactly this call (INS-8).
CCT_ARGS=("$@")
cct_run
