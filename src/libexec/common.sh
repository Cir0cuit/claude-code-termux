# shellcheck shell=bash
# shellcheck disable=SC2034 # a library: several variables set here are read by the scripts that source it
# claude-code-termux - shared helpers.
#
# Sourced (never executed) by adopt, claude-termux and the installer. It only defines functions and
# constants: nothing here runs a command at source time.
#
# Rules for this file:
#  - Functions return a status and never rely on `set -e` (the installer runs under `set -euo pipefail`,
#    adopt and claude-termux do not). Every command that may fail is guarded.
#  - The caller sets CCT_PREFIX (or calls cct_load_config) and then cct_derive / cct_paths.
#  - Only tools of the fresh Termux bootstrap are used (E1).

CCT_STUB_MARKER='# claude-code-termux launcher stub'
CCT_INSTALLER_MARKER='claude-code-termux installer'
CCT_BACKUP_SUFFIX='.pre-claude-code-termux'
CCT_LOG_NAME='claude-code-termux.log' # in $TMPDIR: output of apt and `claude install`, shown on failure
CCT_VERSION_RE='^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.+_-]+)?$'
# G5: termux-exec-glibc rewrites /bin/X and /usr/bin/X to $PREFIX/glibc/bin/X; these names get a link to bionic.
CCT_GLUE_BINS=(sh bash env dash zsh fish python python3 node perl ruby)
# DEV-2, F18: the spawn probe of the start-up check and of the doctor: the settings.json of a private
# CLAUDE_CONFIG_DIR. `claude --init-only` runs its SessionStart hook (F17), so Claude has to start a real child
# process (/bin/sh, the way it starts every hook), and that child leaves the file spawn.ok in the private working
# directory. (Up to 0.2.0 a Bun preload script did this; since 2.1.339 Claude Code ignores it, and the check passed
# without having tested anything. Hence the file: "nothing crashed" is not proof that a child ran.)
CCT_SPAWN_SETTINGS='{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":": > spawn.ok"}]}]}}'

# ---------------------------------------------------------------------------------------------------------
# messages

cct_say() { printf '%s: %s\n' "${CCT_TAG:-claude-termux}" "$*"; }

cct_warn() {
  if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
    printf '\033[33m%s: warning: %s\033[0m\n' "${CCT_TAG:-claude-termux}" "$*" >&2
  else
    printf '%s: warning: %s\n' "${CCT_TAG:-claude-termux}" "$*" >&2
  fi
}

cct_err() {
  if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
    printf '\033[31m%s: %s\033[0m\n' "${CCT_TAG:-claude-termux}" "$*" >&2
  else
    printf '%s: %s\n' "${CCT_TAG:-claude-termux}" "$*" >&2
  fi
}

# cct_spawn_prepare DIR: DIR becomes a private HOME for the spawn probe (run with cwd = HOME = DIR and
# CLAUDE_CONFIG_DIR = DIR/.claude; afterwards DIR/spawn.ok exists if a child process ran).
cct_spawn_prepare() {
  rm -f -- "$1/spawn.ok"
  mkdir -p -- "$1/.claude" 2> /dev/null &&
    { printf '%s\n' "$CCT_SPAWN_SETTINGS" > "$1/.claude/settings.json"; } 2> /dev/null
}

# ---------------------------------------------------------------------------------------------------------
# configuration and paths

cct_load_config() {
  CCT_PRELOAD_MODE=dual # a config without the line means dual; an inherited environment value never counts
  if [ -r "$CCT_LIBEXEC/config" ]; then
    # shellcheck source=/dev/null
    . "$CCT_LIBEXEC/config" 2>/dev/null || true
  fi
  if [ -z "${CCT_PREFIX:-}" ] || [ -z "${CCT_LDSO:-}" ] || [ -z "${CCT_ARCH:-}" ]; then
    cct_err "$CCT_LIBEXEC/config is missing or damaged - re-run the claude-code-termux installer"
    return 1
  fi
  cct_derive
}

cct_derive() {
  CCT_LIBEXEC=${CCT_LIBEXEC:-$CCT_PREFIX/libexec/claude-code-termux}
  CCT_GLIBC=$CCT_PREFIX/glibc
  CCT_PRELOAD_DIR=$CCT_LIBEXEC/preload
  # G7: the value contains the four literal characters $LIB. bionic takes them literally (K8), glibc expands them.
  CCT_PRELOAD="$CCT_PRELOAD_DIR/\$LIB/libtermux-exec.so"
  # Our own tool lookups need Termux's coreutils; do not reorder a PATH that already has them.
  case ":${PATH:-}:" in
    *":$CCT_PREFIX/bin:"*) ;;
    *) PATH="$CCT_PREFIX/bin${PATH:+:$PATH}" ;;
  esac
  return 0
}

# Same rule as the Claude binary, evaluated at run time (U1).
cct_paths() {
  CCT_VERS=${XDG_DATA_HOME:-${HOME:-}/.local/share}/claude/versions
  CCT_RT=$CCT_VERS/termux
}

cct_is_version() { [[ ${1:-} =~ $CCT_VERSION_RE ]]; }

# CCT_SEL = the selected version if `.selected` names a valid version whose runnable copy exists, else empty.
cct_read_selected() {
  local s=''
  CCT_SEL=''
  if [ -r "$CCT_RT/.selected" ]; then
    IFS= read -r s < "$CCT_RT/.selected" || true
  fi
  if cct_is_version "$s" && [ -f "$CCT_RT/$s" ] && [ -x "$CCT_RT/$s" ]; then
    CCT_SEL=$s
  fi
  return 0
}

# CCT_PIN = the version pinned by `claude-termux use` (RT/.pinned, one line), else empty.
cct_read_pin() {
  local s=''
  CCT_PIN=''
  if [ -f "$CCT_RT/.pinned" ] && [ -r "$CCT_RT/.pinned" ]; then
    IFS= read -r s < "$CCT_RT/.pinned" || true
  fi
  if cct_is_version "$s"; then
    CCT_PIN=$s
  fi
  return 0
}

# Single-quote a value for a sourceable file.
cct_sq() { printf "'%s'" "${1//\'/\'\\\'\'}"; }

# Sets CCT_ARCH from the Termux package architecture (E3), else from the ELF header of bash.
cct_detect_arch() {
  local a='' out
  local -a b=()
  if command -v dpkg > /dev/null 2>&1; then
    a=$(dpkg --print-architecture 2>/dev/null) || a=''
  fi
  if [ -z "$a" ]; then
    out=$(od -An -v -tu1 -N20 -- "$CCT_PREFIX/bin/bash" 2>/dev/null) || out=''
    read -r -d '' -a b <<<"$out" || true
    if [ "${#b[@]}" -eq 20 ]; then
      case "${b[4]}:$((b[18] + 256 * b[19]))" in
        2:183) a=aarch64 ;;
        2:62) a=x86_64 ;;
        1:40) a=arm ;;
        1:3) a=i686 ;;
      esac
    fi
  fi
  CCT_ARCH=${a:-unknown}
}

# Sets CCT_PLATFORM and CCT_LDSO for CCT_ARCH; fails for anything but the two 64-bit architectures.
cct_arch_config() {
  case ${CCT_ARCH:-} in
    aarch64) CCT_PLATFORM=linux-arm64; CCT_LDSO=$CCT_PREFIX/glibc/lib/ld-linux-aarch64.so.1 ;;
    x86_64) CCT_PLATFORM=linux-x64; CCT_LDSO=$CCT_PREFIX/glibc/lib/ld-linux-x86-64.so.2 ;;
    *) return 1 ;;
  esac
}

# Writes $CCT_LIBEXEC/config (sourced by the launcher, which must not fork to learn these values).
cct_write_config() {
  local t="$CCT_LIBEXEC/.config.tmp.$$"
  mkdir -p -- "$CCT_LIBEXEC" 2>/dev/null || return 1
  {
    printf '# claude-code-termux configuration - written by the installer and by "claude-termux repair".\n'
    printf 'CCT_PREFIX=%s\n' "$(cct_sq "$CCT_PREFIX")"
    printf 'CCT_ARCH=%s\n' "$(cct_sq "$CCT_ARCH")"
    printf 'CCT_PLATFORM=%s\n' "$(cct_sq "$CCT_PLATFORM")"
    printf 'CCT_LDSO=%s\n' "$(cct_sq "$CCT_LDSO")"
    printf 'CCT_USER=%s\n' "$(cct_sq "${CCT_USER:-}")"
    printf 'CCT_VERSION=%s\n' "$(cct_sq "${CCT_VERSION:-unknown}")"
    # DEV-1: 'off' = this device's Android linker cannot load the dual preload (decided by cct_preload_decide)
    if [ "${CCT_PRELOAD_MODE:-dual}" = off ]; then
      printf "CCT_PRELOAD_MODE='off'\n"
    else
      printf "CCT_PRELOAD_MODE='dual'\n"
    fi
  } > "$t" 2>/dev/null || { rm -f -- "$t"; return 1; }
  # LAU-4: never `chmod MODE -- FILE` - with POSIXLY_CORRECT GNU getopt takes the "--" after an operand as a file
  if chmod 644 "$t" && mv -f -- "$t" "$CCT_LIBEXEC/config"; then
    return 0
  fi
  rm -f -- "$t"
  return 1
}

# cct_install_file SRC DST MODE - copy through a temp file in the destination directory, then rename.
cct_install_file() {
  local src=$1 dst=$2 mode=$3 dir base t
  dir=${dst%/*}
  base=${dst##*/}
  t="$dir/.$base.tmp.$$"
  mkdir -p -- "$dir" 2>/dev/null || return 1
  if cp -- "$src" "$t" 2>/dev/null && chmod "$mode" "$t" && mv -T -f -- "$t" "$dst"; then
    return 0
  fi
  rm -f -- "$t"
  return 1
}

# cct_symlink TARGET LINK - atomic create/replace of a symlink; never replaces something that is not a symlink.
# Atomicity matters for the preload links: a missing preload entry kills every bionic child of a live session (G9).
cct_symlink() {
  local target=$1 link=$2 t="$2.tmp.$$"
  if [ -L "$link" ]; then
    [ "$(readlink -- "$link" 2>/dev/null)" != "$target" ] || return 0
  elif [ -e "$link" ]; then
    return 1
  fi
  rm -f -- "$t"
  ln -s -- "$target" "$t" 2>/dev/null || return 1
  if mv -T -f -- "$t" "$link" 2>/dev/null; then
    return 0
  fi
  rm -f -- "$t"
  return 1
}

# ---------------------------------------------------------------------------------------------------------
# launcher stubs

# The stub is a POSIX sh script (dash: no start-up files). LAU-3: the launcher is bash, and a non-interactive
# bash sources $BASH_ENV, whose output would land in front of Claude's own stdout. The stub therefore moves
# BASH_ENV aside; the launcher puts it back right before it execs Claude.
cct_stub_text() {
  printf '#!%s/bin/sh\n%s (managed by claude-termux; do not edit)\n' "$CCT_PREFIX" "$CCT_STUB_MARKER"
  # shellcheck disable=SC2016 # the stub's own variables
  printf '%s\n' 'if [ -n "${BASH_ENV+x}" ]; then CCT_SAVED_BASH_ENV=$BASH_ENV; export CCT_SAVED_BASH_ENV; unset BASH_ENV; else unset CCT_SAVED_BASH_ENV; fi'
  printf 'exec "%s/libexec/claude-code-termux/launcher" "$@"\n' "$CCT_PREFIX"
}

# True for a regular file (not a symlink) that carries our marker line.
cct_is_our_stub() {
  [ -f "$1" ] || return 1
  [ ! -L "$1" ] || return 1
  head -c 512 -- "$1" 2>/dev/null | grep -qaF -- "$CCT_STUB_MARKER"
}

# Writes our stub at PATH (temp + rename: a symlink at PATH is replaced, never written through).
cct_install_stub() {
  local dst=$1 dir t
  dir=${dst%/*}
  t="$dir/.claude.tmp.$$"
  mkdir -p -- "$dir" 2>/dev/null || return 1
  if [ -d "$dst" ] && [ ! -L "$dst" ]; then
    return 1
  fi
  if cct_stub_text > "$t" 2>/dev/null && chmod 755 "$t" && mv -T -f -- "$t" "$dst"; then
    return 0
  fi
  rm -f -- "$t"
  return 1
}

# DC4: ~/.local/bin/claude must be our regular-file stub at every moment (Claude execs exactly that path for
# its daemon/background/relaunch spawns, and a regular file keeps Claude's updater in externally-managed mode).
# Returns 0 = ours and healthy, 1 = could not write it, 2 = a foreign regular file is there (left alone).
cct_heal_home_stub() {
  local f
  [ -n "${HOME:-}" ] || return 1
  f=$HOME/.local/bin/claude
  if [ -L "$f" ] || [ ! -e "$f" ]; then
    cct_install_stub "$f"
    return
  fi
  if cct_is_our_stub "$f"; then
    if [ ! -x "$f" ] || [ "$(cat -- "$f" 2>/dev/null)" != "$(cct_stub_text)" ]; then
      cct_install_stub "$f"
      return
    fi
    return 0
  fi
  return 2
}

# ---------------------------------------------------------------------------------------------------------
# runtime glue (shared by the installer, `claude-termux repair` and the launcher's self-heal)

# Creates LINK -> TARGET only if nothing at all (not even a dangling symlink) is at LINK, and records it so
# that uninstall can remove exactly what we created.
cct_glue_link() {
  local target=$1 link=$2
  if [ -e "$link" ] || [ -L "$link" ]; then
    return 0
  fi
  ln -s -- "$target" "$link" 2>/dev/null || return 1
  printf '%s\t%s\n' "$link" "$target" >> "$CCT_LIBEXEC/glue.list" 2>/dev/null || true
  return 0
}

# Idempotent. Returns 0 when the dual preload and the glibc-side links are all in place.
cct_glue() {
  local rc=0 g=$CCT_GLIBC p=$CCT_PREFIX pre=$CCT_PRELOAD_DIR bionic t i

  # Dual-libc preload (G7): a directory literally named $LIB holds the bionic termux-exec, lib/ the glibc one.
  if mkdir -p -- "$pre/\$LIB" "$pre/lib" 2>/dev/null; then
    bionic=$p/lib/libtermux-exec-ld-preload.so
    [ -e "$bionic" ] || bionic=$p/lib/libtermux-exec.so # termux-exec 1.x
    if [ -e "$bionic" ]; then
      cct_symlink "$bionic" "$pre/\$LIB/libtermux-exec.so" || rc=1
    else
      rc=1
    fi
    cct_symlink "$g/lib/libtermux-exec.so" "$pre/lib/libtermux-exec.so" || rc=1
    cct_symlink lib "$pre/lib64" || rc=1 # covers a multilib $LIB
    [ -e "$pre/lib/libtermux-exec.so" ] || rc=1
  else
    rc=1
  fi

  # glibc side: DNS files (G4) and the targets of termux-exec-glibc's /bin rewrite (G5).
  if [ -d "$g/lib" ]; then
    mkdir -p -- "$g/etc" "$g/bin" 2>/dev/null || rc=1
    cct_glue_link "$p/etc/resolv.conf" "$g/etc/resolv.conf" || rc=1
    t=''
    if [ -e "$p/etc/hosts" ]; then
      t=$p/etc/hosts
    elif [ -e /system/etc/hosts ]; then
      t=/system/etc/hosts
    fi
    if [ -n "$t" ]; then
      cct_glue_link "$t" "$g/etc/hosts" || rc=1
    fi
    for i in "${CCT_GLUE_BINS[@]}"; do
      [ -e "$p/bin/$i" ] || continue
      cct_glue_link "$p/bin/$i" "$g/bin/$i" || rc=1
    done
    [ -e "$g/bin/sh" ] || rc=1
    [ -e "$g/bin/env" ] || rc=1
  else
    rc=1
  fi
  return "$rc"
}

# DC8: both preload targets must resolve (`-e` follows the symlinks) before the dual preload may be exported.
cct_preload_ok() {
  [ -e "$CCT_PRELOAD_DIR/\$LIB/libtermux-exec.so" ] && [ -e "$CCT_PRELOAD_DIR/lib/libtermux-exec.so" ]
}

# DEV-1: does this device's Android linker load the bionic half of the dual preload? A linker that expands or
# rejects "$LIB" (AOSP 8-17 does not; vendor linkers cannot be read) fails every bionic program started with it
# ("CANNOT LINK EXECUTABLE"). One fork: the subshell execs a bionic program with the dual preload.
# Sets CCT_PRELOAD_ERR to the first line of the linker's message (empty on success).
cct_preload_bionic_test() {
  local rc=0
  if [ -x "$CCT_PREFIX/bin/true" ]; then
    CCT_PRELOAD_ERR=$(LD_PRELOAD=$CCT_PRELOAD exec "$CCT_PREFIX/bin/true" 2>&1 < /dev/null) || rc=$?
  else
    # no coreutils `true`?! The stub's own interpreter is a bionic program that must exist.
    CCT_PRELOAD_ERR=$(LD_PRELOAD=$CCT_PRELOAD exec "$CCT_PREFIX/bin/sh" -c : 2>&1 < /dev/null) || rc=$?
  fi
  if [ "$rc" -eq 0 ]; then
    CCT_PRELOAD_ERR=''
    return 0
  fi
  CCT_PRELOAD_ERR=${CCT_PRELOAD_ERR%%$'\n'*}
  [ -n "$CCT_PRELOAD_ERR" ] || CCT_PRELOAD_ERR="$(cct_status_name "$rc")"
  return 1
}

# Decides CCT_PRELOAD_MODE for the config (installer step_glue, `claude-termux repair`); call it after cct_glue.
# Returns 1 only when the links themselves are missing (then the mode is left alone).
cct_preload_decide() {
  cct_preload_ok || return 1
  if cct_preload_bionic_test; then
    CCT_PRELOAD_MODE=dual
  else
    CCT_PRELOAD_MODE=off
    cct_warn "this device's Android linker cannot load the dual preload ($CCT_PRELOAD_ERR); Claude Code will run without termux-exec: scripts with #!/usr/bin/env or /bin/sh shebangs may fail inside Claude"
  fi
  return 0
}

# True when the dual preload may be handed to a process: links valid, not switched off, loadable by bionic.
# One fork (the bionic test). CCT_PRELOAD_ERR is set when the test itself failed.
cct_preload_usable() {
  CCT_PRELOAD_ERR=''
  cct_preload_ok || return 1
  [ "${CCT_PRELOAD_MODE:-dual}" != off ] || return 1
  [ "${CLAUDE_TERMUX_PRELOAD:-}" != off ] || return 1
  cct_preload_bionic_test
}

# Glue + ~/.local/bin/claude. Quiet when everything is fine; one warning per thing it could not fix.
# cct_heal quiet: say nothing about a broken preload (the launcher prints its own line about it).
cct_heal() {
  local rc=0 st=0
  if ! cct_glue; then
    rc=1
    if ! cct_preload_ok; then
      [ "${1:-}" = quiet ] || cct_warn "the termux-exec preload links cannot be repaired (is termux-exec / termux-exec-glibc installed?) - run: claude-termux repair"
    elif [ ! -e "$CCT_GLIBC/bin/sh" ] || [ ! -e "$CCT_GLIBC/bin/env" ]; then
      cct_warn "cannot create $CCT_GLIBC/bin/{sh,env}; hooks and /bin/sh scripts will fail - run: claude-termux repair"
    fi
  fi
  cct_heal_home_stub || st=$?
  if [ "$st" -eq 1 ]; then
    rc=1
    cct_warn "cannot write ${HOME:-~}/.local/bin/claude; Claude's background features will not start"
  fi
  return "$rc"
}

# Removes the glue links we created, if they still are symlinks pointing where we pointed them and no
# package took them over meanwhile (openssl-glibc ships identical resolv.conf/hosts links).
cct_unglue() {
  local list="$CCT_LIBEXEC/glue.list" link target
  [ -r "$list" ] || return 0
  while IFS=$'\t' read -r link target; do
    if [ -z "$link" ] || [ -z "$target" ]; then
      continue
    fi
    case $link in "$CCT_GLIBC"/*) ;; *) continue ;; esac
    [ -L "$link" ] || continue
    [ "$(readlink -- "$link" 2>/dev/null)" = "$target" ] || continue
    if cct_path_owned "$link"; then
      continue
    fi
    rm -f -- "$link" || true
  done < "$list"
  return 0
}

# True if a package owns PATH.
cct_path_owned() {
  case $(cct_pkg_manager) in
    apt) dpkg -S "$1" > /dev/null 2>&1 ;;
    pacman) pacman -Qo "$1" > /dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------------------------------------------------
# environment probes

# The loader is a static-pie ELF: running it proves that the kernel/SELinux let us exec app-data ELF files and
# that Termux glibc starts under this device's seccomp filter. Sets CCT_LOADER_RC and CCT_LOADER_OUT.
cct_loader_test() {
  CCT_LOADER_RC=0
  # G6: a bionic preload must never reach a glibc program
  # --foreground: no process group of its own, so a Ctrl-C reaches the test (LAU-2)
  CCT_LOADER_OUT=$(env -u LD_PRELOAD timeout --foreground -s KILL 30 "$CCT_LDSO" --version 2>&1 < /dev/null) || CCT_LOADER_RC=$?
  [ "$CCT_LOADER_RC" -eq 0 ]
}

cct_status_name() {
  case $1 in
    126) echo 'cannot execute, status 126' ;;
    127) echo 'not found or loader missing, status 127' ;;
    132) echo 'SIGILL, status 132' ;;
    134) echo 'SIGABRT, status 134' ;;
    135) echo 'SIGBUS, status 135' ;;
    137) echo 'killed or timed out, status 137' ;;
    139) echo 'SIGSEGV, status 139' ;;
    159) echo 'SIGSYS (blocked system call), status 159' ;;
    *) echo "status $1" ;;
  esac
}

cct_explain_status() {
  case $1 in
    159) echo "Android's seccomp filter blocked a system call (SIGSYS). This device or Android build does not allow Termux glibc programs (known for x86_64 Android); Claude Code cannot run natively here." ;;
    126 | 127) echo "the system refused to execute the file, or the glibc loader is missing. This happens with the Google-Play build of Termux (exec restrictions); use the F-Droid or GitHub build, then run: claude-termux repair" ;;
    137) echo "the process was killed (start-up timeout, low memory, or Android's phantom-process killer)." ;;
    132) echo "illegal instruction (SIGILL): this CPU is not supported by the binary." ;;
    139) echo "segmentation fault (SIGSEGV)." ;;
    *) echo "exit status $1." ;;
  esac
}

# cct_crash_like STATUS OUTPUT: the process crashed (as opposed to: ended with a normal exit status).
cct_crash_like() {
  [ "$1" -lt 126 ] || return 0
  case $2 in
    *'Bun has crashed'* | *'panic('* | *'Bad system call'* | *'Segmentation fault'* | *'Illegal instruction'*)
      return 0
      ;;
  esac
  return 1
}

# Free space in KiB on the filesystem holding DIR (prints nothing and fails if unknown).
# INS-1: Termux's df is Android's toybox behind a termux-tools wrapper; it has no --output. The POSIX format
# (-P: one line per filesystem, "Available" is the 4th field) works with toybox and with GNU df.
cct_free_kb() {
  local out IFS=$' \t\n'
  local -a f=()
  out=$(df -Pk -- "$1" 2>/dev/null) || return 1
  out=${out##*$'\n'}
  read -r -a f <<<"$out" || true
  case ${f[3]:-} in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' "${f[3]}"
}

cct_pid_alive() {
  case ${1:-} in '' | *[!0-9]*) return 1 ;; esac
  kill -0 "$1" 2> /dev/null
}

# REPLY = the start time of process PID (field 22 of /proc/<pid>/stat), empty when unknown. Together with the pid
# it names one process: a recycled pid - on a phone easily a long-lived shell - has another start time.
cct_proc_start() {
  local line=''
  REPLY=''
  [ -r "/proc/$1/stat" ] || return 0
  { IFS= read -r line < "/proc/$1/stat"; } 2> /dev/null || true
  line=${line##*) } # the command name (field 2) may contain spaces and parentheses
  # shellcheck disable=SC2086 # split on purpose
  set -- $line
  REPLY=${20:-}
}

# True when the installer's download lock DIR (a directory with a file "pid": the pid, then the holder's start
# time) is held by a live process other than this one. A pid that is alive but has another start time than the
# recorded one was recycled: that lock is stale. Sets CCT_LOCK_PID to the recorded pid.
cct_dl_lock_held() {
  local pid='' start=''
  CCT_LOCK_PID=''
  if [ -r "$1/pid" ]; then
    { IFS= read -r pid && IFS= read -r start; } 2> /dev/null < "$1/pid" || true
  fi
  CCT_LOCK_PID=$pid
  cct_pid_alive "$pid" || return 1
  [ "$pid" != "$$" ] || return 1
  [ -n "$start" ] || return 0
  cct_proc_start "$pid"
  [ -z "$REPLY" ] || [ "$start" = "$REPLY" ]
}

# E6: the Google-Play build has no glibc repository and cannot exec app-data ELF files directly.
cct_is_play_build() {
  case ${TERMUX_VERSION:-} in googleplay*) return 0 ;; esac
  grep -Eqs '^[[:space:]]*(deb|URIs:)[^#]*termux\.net' \
    "$CCT_PREFIX/etc/apt/sources.list" "$CCT_PREFIX"/etc/apt/sources.list.d/* 2> /dev/null
}

# ---------------------------------------------------------------------------------------------------------
# packages

cct_pkg_manager() {
  if [ -x "$CCT_PREFIX/bin/apt-get" ]; then
    echo apt
  elif [ -x "$CCT_PREFIX/bin/pacman" ]; then
    echo pacman
  else
    echo none
  fi
}

cct_pkg_installed() {
  case $(cct_pkg_manager) in
    apt) [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = 'install ok installed' ] ;;
    pacman) pacman -Q "$1" > /dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

cct_pkg_version() {
  case $(cct_pkg_manager) in
    apt) dpkg-query -W -f='${Version}' "$1" 2>/dev/null || true ;;
    pacman) pacman -Q "$1" 2>/dev/null | cut -d' ' -f2 || true ;;
    *) : ;;
  esac
}

# True when the files the runtime needs are on disk (independent of the package database).
cct_runtime_present() {
  [ -x "$CCT_LDSO" ] && [ -e "$CCT_GLIBC/lib/libtermux-exec.so" ]
}

# E2: hardened, non-interactive apt. Output goes to $CCT_LOG (default /dev/null); stdin is never the script.
cct_apt() {
  DEBIAN_FRONTEND=noninteractive apt-get -y -q \
    -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
    -o DPkg::Lock::Timeout=300 "$@" < /dev/null >> "${CCT_LOG:-/dev/null}" 2>&1
}

# INS-5: `apt-get update` and `pkg update` exit 0 even when every source failed, so their output decides too.
# The output of the last such run is kept in CCT_UPDATE_OUT (and appended to $CCT_LOG) for the checks below.
CCT_UPDATE_OUT=
CCT_MIRROR_HOST=
CCT_MIRROR_URL=
cct_lists_ok() { # RC: exit status of the run whose output is in CCT_UPDATE_OUT
  printf '%s\n' "$CCT_UPDATE_OUT" >> "${CCT_LOG:-/dev/null}" 2>/dev/null || true
  [ "$1" -eq 0 ] || return 1
  case $CCT_UPDATE_OUT in
    *'Failed to fetch'* | *'Some index files failed to download'*) return 1 ;;
  esac
  return 0
}

cct_apt_update() {
  local rc=0
  CCT_UPDATE_OUT=$(DEBIAN_FRONTEND=noninteractive apt-get -y -q -o DPkg::Lock::Timeout=300 update 2>&1 < /dev/null) || rc=$?
  cct_lists_ok "$rc"
}

cct_pkg_update() { # ARGS for pkg
  local rc=0
  CCT_UPDATE_OUT=$(pkg "$@" 2>&1 < /dev/null) || rc=$?
  cct_lists_ok "$rc"
}

# The last run stopped at a package lock that another pkg/apt holds: no mirror helps with that (INS-7).
cct_update_locked() {
  case $CCT_UPDATE_OUT in
    *'Could not get lock'* | *'Unable to lock'* | *'Unable to acquire the dpkg frontend lock'*) return 0 ;;
  esac
  return 1
}

# True when the last run failed to fetch from the main repository's mirror: the first `deb` line of sources.list
# as that run left it (pkg rewrites the file when it picks a mirror). A failure of another source (a third-party
# repository, the glibc repository's own host) or a pkg error without a fetch does not count: another pick of
# the main mirror cannot fix those. Sets CCT_MIRROR_URL to the mirror's URL (without a trailing /) and
# CCT_MIRROR_HOST to its host name.
cct_main_mirror_failed() {
  local line url='' list=$CCT_PREFIX/etc/apt/sources.list re='(https?://[^[:space:]]+)'
  [ -r "$list" ] || return 1
  while IFS= read -r line; do
    case ${line#"${line%%[![:space:]]*}"} in # without leading blanks
      deb[[:space:]]*) ;;
      *) continue ;;
    esac
    [[ $line =~ $re ]] && url=${BASH_REMATCH[1]%/}
    break # pkg, too, takes the first deb line
  done < "$list"
  [ -n "$url" ] || return 1
  CCT_MIRROR_URL=$url
  CCT_MIRROR_HOST=${url#*://}
  CCT_MIRROR_HOST=${CCT_MIRROR_HOST%%/*}
  # apt names the source in "Err:N <uri> <suite> ..." and "E:/W: Failed to fetch <uri>/dists/..."
  while IFS= read -r line; do
    case $line in
      Err:* | *'Failed to fetch '*) ;;
      *) continue ;;
    esac
    case "$line " in
      *" $url "* | *" $url/"*) return 0 ;;
    esac
  done <<< "$CCT_UPDATE_OUT"
  return 1
}

# True when `pkg --check-mirror update` may move to a mirror other than the one that just failed (CCT_MIRROR_URL,
# set by cct_main_mirror_failed). Same rules, and for a group the same `find`, as pkg's select_mirror: never with
# TERMUX_PKG_NO_MIRROR_SELECT; without chosen_mirrors (or with a broken link) pkg picks among all mirrors; a group
# of several mirrors (termux-change-repo links chosen_mirrors to the group directory) may give another one. With
# one candidate (chosen_mirrors is a mirror's file, or a group of one) pkg can only move to that mirror, which helps
# only when it is not the failed one. Its MAIN is read from the file (not sourced: the last assignment wins, as in
# pkg's `source`); a file we cannot read or parse counts as no other mirror.
cct_pkg_can_pick() {
  local chosen=$CCT_PREFIX/etc/termux/chosen_mirrors list f one='' n=0 line main='' q="'"
  local re="^MAIN=(\"([^\"]*)\"|${q}([^${q}]*)${q}|([^[:space:]\"${q};#]*))([[:space:];#]|\$)"
  [ -z "${TERMUX_PKG_NO_MIRROR_SELECT-}" ] || return 1
  if [ -d "$chosen" ]; then
    list=$(find "$chosen/" -type f ! -name '*.dpkg-old' ! -name '*.dpkg-new' ! -name '*~' 2> /dev/null) || true
    while IFS= read -r f; do
      [ -z "$f" ] || { n=$((n + 1)); one=$f; }
    done <<< "$list"
    [ "$n" -le 1 ] || return 0
  elif [ -f "$chosen" ]; then
    one=$chosen
  else
    return 0
  fi
  [ -n "$one" ] && [ -r "$one" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line#"${line%%[![:space:]]*}"} # without leading blanks
    case $line in
      MAIN=*) main='' ;; # an assignment we cannot parse leaves no usable URL
      *) continue ;;
    esac
    [[ $line =~ $re ]] && main=${BASH_REMATCH[2]}${BASH_REMATCH[3]}${BASH_REMATCH[4]}
  done < "$one"
  main=${main%/}
  [[ $main =~ ^https?://[^[:space:]]+$ ]] && [ "$main" != "$CCT_MIRROR_URL" ]
}

# INS-5: package lists. apt first; when that fails (a dead or retired mirror in sources.list) `pkg update` lets
# Termux pick a live mirror. pkg keeps the current mirror while it answers a HEAD request for its Release file
# (and its last update, pkgcache.bin, is at most 6 hours old), which a mirror in the middle of a sync does
# ("Mirror sync in progress?"), so while the main repository's mirror still fails, `pkg --check-mirror update`
# makes pkg test the mirrors and pick again (at most 3 times; its weighted random pick may return the same
# mirror, hence "pick again", not "another mirror").
# No rotation when it cannot help: a package lock (returned at once, so that the caller's lock message comes
# quickly), a failed source other than the main mirror, a pkg that cannot move to a mirror other than the failed
# one (cct_pkg_can_pick: after one move to a single chosen mirror, that mirror is the current one and the loop
# stops). A pkg that does not know --check-mirror gets one (announced) attempt: its "Unknown command" carries no
# failed fetch.
# Returns 0 when the lists came, 2 on a lock, 1 otherwise.
cct_update_lists() {
  local try=0
  cct_apt_update && return 0
  cct_update_locked && return 2
  cct_pkg_update update -y && return 0
  while [ "$try" -lt 3 ] && ! cct_update_locked && cct_main_mirror_failed && cct_pkg_can_pick; do
    try=$((try + 1))
    cct_say "the package mirror $CCT_MIRROR_HOST did not deliver its package lists (it may be synchronising); asking pkg to pick a mirror again ($try/3)..."
    cct_pkg_update --check-mirror update && return 0
  done
  cct_update_locked && return 2
  return 1
}

# Installs what is missing of: glibc, termux-exec-glibc (from glibc-repo, without Recommends: G1), termux-exec,
# curl. Does nothing (no network, no apt) when everything is installed. Returns 1 with a message on failure, without
# one when another pkg/apt holds the package lock (apt's words are in $CCT_LOG; the installer names it: INS-7).
cct_install_deps() {
  local -a runtime=() other=() flags=(--no-install-recommends)
  local rc=0
  if [ "$(cct_pkg_manager)" != apt ]; then
    if cct_runtime_present; then
      return 0
    fi
    cct_err "Termux glibc is not installed and this Termux has no apt. Install it yourself, then re-run:"
    cct_err "    pacman -Sy --needed glibc termux-exec-glibc"
    return 1
  fi
  cct_pkg_installed glibc || runtime+=(glibc)
  cct_pkg_installed termux-exec-glibc || runtime+=(termux-exec-glibc)
  cct_pkg_installed termux-exec || other+=(termux-exec)
  if [ ! -x "$CCT_PREFIX/bin/curl" ]; then
    other+=(curl)
  fi
  if [ "${#runtime[@]}" -eq 0 ] && [ "${#other[@]}" -eq 0 ]; then
    if cct_runtime_present; then
      return 0
    fi
    # the packages are registered as installed but their files are gone
    runtime=(glibc termux-exec-glibc)
    flags+=(--reinstall)
  fi

  cct_say "Updating package lists..."
  cct_update_lists || rc=$?
  if [ "$rc" -eq 2 ]; then
    return 1 # another pkg/apt holds the package lock: installing would wait for it, then fail (INS-7)
  elif [ "$rc" -ne 0 ]; then
    cct_warn "could not update the package lists; trying to install anyway"
  fi
  if [ "${#runtime[@]}" -gt 0 ]; then
    if ! apt-cache show glibc > /dev/null 2>&1; then
      cct_say "Enabling the Termux glibc repository (glibc-repo)..."
      if ! cct_apt install glibc-repo; then
        cct_err "could not enable the Termux glibc repository (package glibc-repo)"
        return 1
      fi
      # the repository's own index: same rule (a failed fetch does not show in apt's exit status)
      if ! cct_update_lists || ! apt-cache show glibc > /dev/null 2>&1; then
        cct_err "could not enable the Termux glibc repository (package glibc-repo)"
        return 1
      fi
    fi
    cct_say "Installing the Termux glibc runtime (${runtime[*]}, about 70 MB)..."
    if ! cct_apt install "${flags[@]}" "${runtime[@]}"; then
      cct_err "could not install: ${runtime[*]}"
      return 1
    fi
  fi
  if [ "${#other[@]}" -gt 0 ]; then
    cct_say "Installing ${other[*]}..."
    if ! cct_apt install "${other[@]}"; then
      cct_err "could not install: ${other[*]}"
      return 1
    fi
  fi
  return 0
}

# ---------------------------------------------------------------------------------------------------------
# optional phone features (`claude-termux notify | awake | keys | dns`): what uninstall has to undo as well

CCT_PLUGIN=phone@claude-code-termux
CCT_KEYS_BEGIN='# >>> claude-code-termux extra keys >>>'
CCT_KEYS_END='# <<< claude-code-termux extra keys <<<'
CCT_DNS_MARK='# written by claude-termux dns'

# Runs one of Claude's own plugin commands. From $HOME (SEC-1), stdin closed, output in $CCT_LOG.
cct_plugin_cmd() {
  (cd -- "$HOME" && exec timeout --foreground -s KILL 120 "$CCT_PREFIX/bin/claude" plugin "$@") \
    < /dev/null >> "${CCT_LOG:-/dev/null}" 2>&1
}

# Takes the hook plugin out of Claude's settings (Claude does that itself) and releases our wake lock.
cct_phone_off() {
  local d=$CCT_PREFIX/tmp/claude-code-termux-phone rc=0
  if [ -d "$CCT_LIBEXEC/plugin" ]; then
    cct_plugin_cmd uninstall "$CCT_PLUGIN" || rc=1
    cct_plugin_cmd marketplace remove "${CCT_PLUGIN#*@}" || rc=1
    if [ "$rc" -eq 0 ]; then
      rm -rf -- "${CCT_LIBEXEC:?}/plugin"
      cct_say "removed the plugin $CCT_PLUGIN from Claude's settings"
    fi
  fi
  if [ -e "$d/held" ]; then
    timeout 20 "$CCT_PREFIX/bin/termux-wake-unlock" > /dev/null 2>&1 < /dev/null || true
  fi
  rm -rf -- "$d"
  return "$rc"
}

# REPLY = the termux.properties the Termux app reads: the first of its two places that is a regular file (the app
# ignores symlinks). With `create`: else the first place where nothing is. Fails when there is none.
cct_termux_properties() {
  local f
  for f in "$HOME/.termux/termux.properties" "$HOME/.config/termux/termux.properties"; do
    REPLY=$f
    [ ! -f "$f" ] || [ -L "$f" ] || return 0
  done
  [ "${1:-}" = create ] || return 1
  for f in "$HOME/.termux/termux.properties" "$HOME/.config/termux/termux.properties"; do
    REPLY=$f
    [ -e "$f" ] || [ -L "$f" ] || return 0
  done
  return 1
}

cct_keys_present() { # FILE: holds our complete block
  grep -qxF -- "$CCT_KEYS_BEGIN" "$1" 2> /dev/null && grep -qxF -- "$CCT_KEYS_END" "$1" 2> /dev/null
}

# Removes our block from FILE; everything else stays as it is. A file that holds nothing else is removed.
cct_keys_strip() {
  local f=$1 t="$1.tmp.$$"
  cct_keys_present "$f" || return 0
  if ! cp -p -- "$f" "$t" 2> /dev/null ||
    ! sed "/^$CCT_KEYS_BEGIN\$/,/^$CCT_KEYS_END\$/d" "$f" > "$t"; then
    rm -f -- "$t"
    return 1
  fi
  if [ -s "$t" ]; then
    mv -f -- "$t" "$f"
  else
    rm -f -- "$t" "$f"
  fi
}

cct_reload_termux() { timeout 20 "$CCT_PREFIX/bin/termux-reload-settings" > /dev/null 2>&1 < /dev/null; }

# Puts back the resolv.conf that `claude-termux dns set | auto` replaced. Returns 1 when there is nothing of ours.
cct_dns_restore() {
  local f=$CCT_PREFIX/etc/resolv.conf
  grep -qF -- "$CCT_DNS_MARK" "$f" 2> /dev/null && [ -f "$f$CCT_BACKUP_SUFFIX" ] || return 1
  mv -f -- "$f$CCT_BACKUP_SUFFIX" "$f"
}

# ---------------------------------------------------------------------------------------------------------
# uninstall (shared by `claude-termux uninstall` and `install.sh --uninstall`)

# NEW-6: what killed runs of ours left in the temp directory DIR (nothing ever cleans $PREFIX/tmp on Android):
#   claude-code-termux.XXXXXX            stage directory of an installer (SIGKILL, or a hang-up at a bad moment)
#   claude-gate.<pid>.XXXXXX             private HOME of a start-up check whose adopt (process <pid>) is gone
#   claude-doctor.XXXXXX                 private directory of the doctor's spawn check
#   claude-code-termux-installer.XXXXXX  download of `claude-termux self-update`
# The names alone do not prove that a directory is ours (mktemp's six characters could be a word): a stage
# directory is removed when it holds the embedded files, a doctor directory when it holds the probe, both when
# they are empty. The stage directory of the installer that runs this uninstall is left to its own EXIT trap.
cct_clean_temps() {
  local base=${1%/} f pid
  if [ -z "$base" ] || [ ! -d "$base" ]; then
    return 0
  fi
  for f in "$base"/claude-code-termux.??????; do
    if [ ! -d "$f" ] || [ -L "$f" ] || [ "$f" = "${STAGE:-}" ]; then
      continue
    fi
    if [ -e "$f/launcher.orig" ]; then
      rm -rf -- "$f" && cct_say "removed $f"
    else
      rmdir -- "$f" 2> /dev/null && cct_say "removed $f"
    fi
  done
  for f in "$base"/claude-gate.*.??????; do
    if [ ! -d "$f" ] || [ -L "$f" ]; then
      continue
    fi
    pid=${f##*/claude-gate.}
    pid=${pid%%.*}
    case $pid in '' | *[!0-9]*) continue ;; esac
    if cct_pid_alive "$pid"; then
      continue
    fi
    rm -rf -- "$f" && cct_say "removed $f"
  done
  for f in "$base"/claude-doctor.??????; do
    if [ ! -d "$f" ] || [ -L "$f" ]; then
      continue
    fi
    if [ -e "$f/spawn.js" ] || [ -e "$f/.claude/settings.json" ]; then # spawn.js: releases up to 0.2.0
      rm -rf -- "$f" && cct_say "removed $f"
    else
      rmdir -- "$f" 2> /dev/null && cct_say "removed $f"
    fi
  done
  for f in "$base"/claude-code-termux-installer.??????; do
    if [ -f "$f" ] && [ ! -L "$f" ]; then
      rm -f -- "$f" && cct_say "removed $f"
    fi
  done
  return 0
}

# cct_uninstall [1]   (1 = purge: also Claude's pristine binaries, staging and locks)
# Never touches ~/.claude (except our own partial downloads), ~/.claude.json or the glibc packages.
# SEC-2: nothing is removed below a relative XDG_* value, and with purge only what Claude's updater and we own
# is removed - never a directory as a whole that the user may share with something else.
cct_uninstall() {
  local purge=${1:-0} f d n data_ok=1 var def sub
  cct_paths
  if [ -z "${HOME:-}" ] || [ -z "${CCT_PREFIX:-}" ]; then
    cct_err "HOME or PREFIX is not set; nothing removed"
    return 1
  fi
  case ${XDG_DATA_HOME:-/} in
    /*) ;;
    *)
      data_ok=0
      cct_say "skipped XDG_DATA_HOME (not an absolute path)"
      ;;
  esac

  # the optional phone features first: taking the hook plugin out of Claude's settings needs a working `claude`
  if ! cct_phone_off; then
    cct_warn "could not remove the plugin $CCT_PLUGIN from Claude's settings (it does nothing without this project); remove it with: claude plugin uninstall $CCT_PLUGIN"
  fi
  if cct_termux_properties && cct_keys_present "$REPLY"; then
    if cct_keys_strip "$REPLY"; then
      cct_say "removed the extra keys from $REPLY"
      cct_reload_termux || true
    fi
  fi
  ! cct_dns_restore || cct_say "restored the previous $CCT_PREFIX/etc/resolv.conf"

  # launcher stubs: only ours; put back what the installer moved aside
  for f in "$CCT_PREFIX/bin/claude" "$HOME/.local/bin/claude"; do
    if cct_is_our_stub "$f"; then
      rm -f -- "$f" && cct_say "removed $f"
      if [ -e "$f$CCT_BACKUP_SUFFIX" ] || [ -L "$f$CCT_BACKUP_SUFFIX" ]; then
        if mv -T -f -- "$f$CCT_BACKUP_SUFFIX" "$f"; then
          cct_say "restored the previous $f"
        fi
      fi
    elif [ -e "$f" ] || [ -L "$f" ]; then
      cct_say "left $f alone (not the claude-code-termux launcher)"
    fi
  done

  f=$CCT_PREFIX/bin/claude-termux
  if [ -L "$f" ]; then
    case $(readlink -- "$f" 2>/dev/null) in
      *libexec/claude-code-termux/claude-termux) rm -f -- "$f" && cct_say "removed $f" ;;
    esac
  fi

  cct_unglue

  # runnable copies, selection, pin, markers, lock: the directory is ours alone
  if [ "$data_ok" = 1 ]; then
    case $CCT_RT in
      */claude/versions/termux)
        if [ -d "$CCT_RT" ] && [ ! -L "$CCT_RT" ]; then
          rm -rf -- "$CCT_RT" && cct_say "removed $CCT_RT"
        fi
        ;;
    esac
  fi

  # our own partial downloads and their lock (INS-4); nothing else under ~/.claude
  d=$HOME/.claude/downloads
  for f in "$d"/cct-*; do
    if [ -f "$f" ] && [ ! -L "$f" ]; then
      rm -f -- "$f" && cct_say "removed $f"
    fi
  done
  # INS-4: names of claude-code-termux 0.1.0 (claude-<ver>-<platform>.<pid>[.zst]). Its installer removed them
  # only when it ended by itself; later installers do so only on a run that downloads. The file of a process that
  # is alive is left alone (the same rule as the installer's clean_stale).
  for f in "$d"/claude-*-linux-*.[0-9]*; do
    if [ ! -f "$f" ] || [ -L "$f" ]; then
      continue
    fi
    [[ ${f##*/} =~ ^claude-.+-linux-(x64|arm64)\.([0-9]+)(\.zst)?$ ]] || continue
    if ! cct_pid_alive "${BASH_REMATCH[2]}"; then
      rm -f -- "$f" && cct_say "removed $f"
    fi
  done
  # a stolen lock that its thief (a killed installer) did not get to delete
  for f in "$d"/cct.lock.stale.*; do
    if [ -d "$f" ] && [ ! -L "$f" ]; then
      rm -rf -- "$f" || true
    fi
  done
  # NEW-6: "held" as the installer itself judges it - a recorded pid that now belongs to another process (its
  # start time differs) is not a running installer
  f=$d/cct.lock
  if [ -d "$f" ] && [ ! -L "$f" ]; then
    if cct_dl_lock_held "$f"; then
      cct_say "left $f alone (an installer is running, process $CCT_LOCK_PID)"
    else
      rm -rf -- "$f" || true
    fi
  fi

  if [ "$purge" = 1 ]; then
    # versions/: the version-named files and unfinished downloads (*.tmp.*) of Claude's updater
    if [ "$data_ok" = 1 ]; then
      case $CCT_VERS in
        */claude/versions)
          if [ -d "$CCT_VERS" ] && [ ! -L "$CCT_VERS" ]; then
            for f in "$CCT_VERS"/*; do
              if [ ! -f "$f" ] || [ -L "$f" ]; then
                continue
              fi
              n=${f##*/}
              case $n in
                *.tmp.*) rm -f -- "$f" || true ;;
                *) ! cct_is_version "$n" || rm -f -- "$f" || true ;;
              esac
            done
            if rmdir -- "$CCT_VERS" 2> /dev/null; then
              cct_say "removed $CCT_VERS"
              rmdir -- "${CCT_VERS%/versions}" 2> /dev/null || true
            else
              cct_say "kept $CCT_VERS (it contains files that are not Claude Code versions)"
            fi
          fi
          ;;
      esac
    fi
    # U1: staging and locks of Claude's updater - those two subdirectories only
    for var in XDG_CACHE_HOME:.cache:staging XDG_STATE_HOME:.local/state:locks; do
      sub=${var##*:}
      def=${var#*:}
      def=${def%%:*}
      var=${var%%:*}
      d=${!var:-}
      case $d in
        '') d=$HOME/$def ;;
        /*) ;;
        *)
          cct_say "skipped $var (not an absolute path)"
          continue
          ;;
      esac
      f=${d%/}/claude/$sub
      if [ -d "$f" ] && [ ! -L "$f" ]; then
        if rm -rf -- "$f"; then
          cct_say "removed $f"
          # the parent only if it was the updater's alone
          rmdir -- "${d%/}/claude" 2> /dev/null || true
        fi
      fi
    done
  fi

  case $CCT_LIBEXEC in
    */libexec/claude-code-termux)
      if [ -d "$CCT_LIBEXEC" ]; then
        rm -rf -- "$CCT_LIBEXEC" && cct_say "removed $CCT_LIBEXEC"
      fi
      ;;
  esac
  rmdir -- "$HOME/.local/bin" 2> /dev/null || true
  rm -f -- "${TMPDIR:-$CCT_PREFIX/tmp}/$CCT_LOG_NAME" "$CCT_PREFIX/tmp/$CCT_LOG_NAME" 2> /dev/null || true
  cct_clean_temps "$CCT_PREFIX/tmp"
  if [ -n "${TMPDIR:-}" ] && [ "${TMPDIR%/}" != "$CCT_PREFIX/tmp" ]; then
    cct_clean_temps "$TMPDIR"
  fi

  cct_say "claude-code-termux is uninstalled."
  if [ "$purge" != 1 ] && [ -d "$CCT_VERS" ]; then
    cct_say "Claude Code's downloaded binaries were kept in $CCT_VERS (remove them with: uninstall --purge)."
  fi
  cct_say "Your Claude settings and sessions (~/.claude, ~/.claude.json) were not touched."
  cct_say "The Termux glibc packages were kept; remove them with: apt remove glibc termux-exec-glibc glibc-repo"
  return 0
}
