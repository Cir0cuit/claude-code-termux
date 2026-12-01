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

set -euo pipefail

CCT_VERSION='0.1.0'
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

  stable | latest | X.Y.Z   release channel or exact Claude Code version (default: latest)
  --no-deps                 do not install Termux packages (glibc and termux-exec-glibc must be present)
  --wrapper-only            install or upgrade only the launcher files; do not download Claude Code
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
# now that cct_run ends in an explicit exit - hence the directive.
# shellcheck disable=SC2317
cleanup() {
  local rc=$? f
  if [ "$rc" -ne 0 ] && [ "$DIED" = 0 ]; then
    # `set -e` stopped the script somewhere without a message of ours: never fail silently
    printf 'claude-termux: the installer stopped unexpectedly (status %s, at: %s). Please report this.\n' \
      "$rc" "$BASH_COMMAND" >&2
  fi
  for f in "${CLEANUP_FILES[@]}"; do
    rm -f -- "$f" 2>/dev/null || true
  done
  if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
    rm -rf -- "$STAGE" 2>/dev/null || true
  fi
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
  cct_derive
  cct_paths
}

preflight_platform() {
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
    die 'could not install the required Termux packages (glibc-repo, glibc, termux-exec-glibc).' \
      "Check the network connection, run 'pkg update' and then this installer again."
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
  local name mode f
  mkdir -p -- "$CCT_LIBEXEC" || die "cannot create $CCT_LIBEXEC"
  for name in "${CCT_PAYLOAD_NAMES[@]}"; do
    mode=755
    [ "$name" != common.sh ] || mode=644
    cct_install_file "$STAGE/$name" "$CCT_LIBEXEC/$name" "$mode" || die "cannot write $CCT_LIBEXEC/$name"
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

fetch() {
  curl --fail --silent --show-error --location --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 120 \
    "$1" < /dev/null
}

# download URL FILE: resumable within curl's own retries; progress bar only on a terminal
download() {
  local url=$1 dest=$2 rc=0
  local -a opts=(--fail --location --retry 3 --retry-delay 2 --connect-timeout 30 -o "$dest")
  if [ -t 2 ]; then
    opts+=(--progress-bar)
  else
    opts+=(--silent --show-error)
  fi
  curl "${opts[@]}" -C - "$url" < /dev/null || rc=$?
  case $rc in
    33 | 36)
      # the server cannot resume: start over
      rm -f -- "$dest"
      rc=0
      curl "${opts[@]}" "$url" < /dev/null || rc=$?
      ;;
  esac
  return "$rc"
}

sha_matches() {
  local sum
  sum=$(sha256sum < "$1" 2>/dev/null) || return 1
  [ "${sum%% *}" = "$2" ]
}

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

step_claude() {
  local base=${CLAUDE_TERMUX_DOWNLOAD_BASE:-$CCT_DEFAULT_BASE} channel ver manifest sum size zmanifest zsum
  local dl free need got=0
  base=${base%/}

  cct_read_selected
  if [ -z "$TARGET" ] && [ -n "$CCT_SEL" ] && [ "$FORCE" = 0 ]; then
    say "Claude Code $CCT_SEL is already installed; update it with: claude update"
    return 0
  fi
  REGISTER=1

  case ${TARGET:-latest} in
    stable | latest)
      channel=${TARGET:-latest}
      ver=$(fetch "$base/$channel") || die "cannot reach the Claude Code download service ($base)." \
        'Check the network connection and run the installer again.'
      ver=${ver//[[:space:]]/}
      cct_is_version "$ver" || die "unexpected answer from $base/$channel (not a version number)." \
        'The download service may be unavailable in your region: https://www.anthropic.com/supported-countries'
      ;;
    *) ver=$TARGET ;;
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

  if [ "$FORCE" = 0 ] && [ -f "$CCT_VERS/$ver" ] && sha_matches "$CCT_VERS/$ver" "$sum"; then
    say "Claude Code $ver is already downloaded (checksum ok)"
    return 0
  fi

  if [[ $size =~ ^[1-9][0-9]*$ ]]; then
    need=$((size / 512 + 65536)) # KiB: the download and its runnable copy, plus slack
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

  mkdir -p -- "$HOME/.claude/downloads" || die "cannot create $HOME/.claude/downloads"
  dl="$HOME/.claude/downloads/claude-$ver-$CCT_PLATFORM.$$"
  CLEANUP_FILES+=("$dl" "$dl.zst" "$CCT_VERS/$ver.tmp.$$.cct")

  # Prefer the zstd artefact (about a third of the size); verify both the compressed and the final file.
  if command -v zstd > /dev/null 2>&1 && [[ $size =~ ^[1-9][0-9]*$ ]]; then
    zmanifest=$(fetch "$base/$ver/manifest.zst.json" 2>/dev/null) || zmanifest=''
    zsum=$(manifest_field "$zmanifest" "$CCT_PLATFORM" checksum) || zsum=''
    if [[ $zsum =~ ^[a-f0-9]{64}$ ]]; then
      step "Downloading Claude Code $ver ($CCT_PLATFORM, compressed)..."
      if download "$base/$ver/$CCT_PLATFORM/claude.zst" "$dl.zst" && sha_matches "$dl.zst" "$zsum"; then
        # head -c: never write more than the manifest promises
        if zstd -d -q -c -- "$dl.zst" 2>/dev/null | head -c "$size" > "$dl" && sha_matches "$dl" "$sum"; then
          got=1
        fi
      fi
      rm -f -- "$dl.zst"
      if [ "$got" = 0 ]; then
        rm -f -- "$dl"
        warn 'the compressed download could not be verified; downloading the uncompressed file instead'
      fi
    fi
  fi
  if [ "$got" = 0 ]; then
    if [[ $size =~ ^[1-9][0-9]*$ ]]; then
      step "Downloading Claude Code $ver ($CCT_PLATFORM, $((size / 1048576)) MiB)..."
    else
      step "Downloading Claude Code $ver ($CCT_PLATFORM)..."
    fi
    download "$base/$ver/$CCT_PLATFORM/claude" "$dl" || die 'the download failed.' \
      'Check the network connection and run the installer again.'
    sha_matches "$dl" "$sum" || die 'the downloaded file does not match the checksum of the release manifest.' \
      'Run the installer again; if it keeps failing, the download is being altered on the way.'
  fi

  chmod 755 -- "$dl" || die "cannot chmod $dl"
  # Into the versions directory under a name every tool ignores (*.tmp.*), then an atomic rename (DC10).
  mv -f -- "$dl" "$CCT_VERS/$ver.tmp.$$.cct" || die "cannot move the download into $CCT_VERS"
  mv -f -- "$CCT_VERS/$ver.tmp.$$.cct" "$CCT_VERS/$ver" || die "cannot move the download into $CCT_VERS"
  say "Claude Code $ver downloaded and verified (sha256 ${sum:0:16}...)"
}

# ---------------------------------------------------------------------------------------------------------
# steps 7-9

step_adopt() {
  local sel='' rc=0
  if [ -n "$VER" ]; then
    step "Preparing Claude Code $VER for Termux (start-up check)..."
    # the requested version must end up selected even if another file on disk is newer
    sel=$("$CCT_LIBEXEC/adopt" --select "$VER") || rc=$?
  else
    sel=$("$CCT_LIBEXEC/adopt" --launch) || rc=$?
  fi
  if [ "$rc" -ne 0 ] || [ -z "$sel" ]; then
    die "Claude Code ${VER:-} could not be made runnable on this device (see the messages above)." \
      "The downloaded files were kept. For a diagnosis run: claude-termux doctor"
  fi
  VER=$sel
}

# Like the official installer: `claude install` records installMethod=native and the channel (U12). With our
# launcher in place nothing is downloaded again (U9). Not fatal.
step_register() {
  local -a args=(install)
  [ -z "$TARGET" ] || args+=("$TARGET")
  if timeout -s KILL 600 "$PREFIX/bin/claude" "${args[@]}" < /dev/null >> "$CCT_LOG" 2>&1; then
    return 0
  fi
  warn "'claude ${args[*]}' did not finish cleanly; this is harmless (Claude registers itself at its first update check)"
}

summary() {
  cct_read_selected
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
# found", never the installer running with part of its arguments.
CCT_ARGS=("$@")
cct_run
