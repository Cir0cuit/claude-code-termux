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

# ---------------------------------------------------------------------------------------------------------
# configuration and paths

cct_load_config() {
  # shellcheck source=/dev/null
  . "$CCT_LIBEXEC/config" 2>/dev/null || true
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
  } > "$t" 2>/dev/null || { rm -f -- "$t"; return 1; }
  if chmod 644 -- "$t" && mv -f -- "$t" "$CCT_LIBEXEC/config"; then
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
  if cp -- "$src" "$t" 2>/dev/null && chmod "$mode" -- "$t" && mv -T -f -- "$t" "$dst"; then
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

cct_stub_text() {
  printf '#!%s/bin/sh\n%s (managed by claude-termux; do not edit)\nexec "%s/libexec/claude-code-termux/launcher" "$@"\n' \
    "$CCT_PREFIX" "$CCT_STUB_MARKER" "$CCT_PREFIX"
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
  if cct_stub_text > "$t" 2>/dev/null && chmod 755 -- "$t" && mv -T -f -- "$t" "$dst"; then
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
  CCT_LOADER_OUT=$(env -u LD_PRELOAD timeout -s KILL 30 "$CCT_LDSO" --version 2>&1 < /dev/null) || CCT_LOADER_RC=$?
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

# Free space in KiB on the filesystem holding DIR (prints nothing and fails if unknown).
cct_free_kb() {
  local out
  out=$(df -k --output=avail -- "$1" 2>/dev/null) || return 1
  out=${out##*$'\n'}
  out=${out//[[:space:]]/}
  case $out in '' | *[!0-9]*) return 1 ;; esac
  printf '%s\n' "$out"
}

cct_pid_alive() {
  case ${1:-} in '' | *[!0-9]*) return 1 ;; esac
  kill -0 "$1" 2> /dev/null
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

# Installs what is missing of: glibc, termux-exec-glibc (from glibc-repo, without Recommends: G1), termux-exec,
# curl. Does nothing (no network, no apt) when everything is installed. Returns 1 with a message on failure.
cct_install_deps() {
  local -a runtime=() other=() flags=(--no-install-recommends)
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
  if ! cct_apt update; then
    # a dead mirror in sources.list: let Termux pick another one
    if ! pkg update -y < /dev/null >> "${CCT_LOG:-/dev/null}" 2>&1; then
      cct_warn "could not update the package lists; trying to install anyway"
    fi
  fi
  if [ "${#runtime[@]}" -gt 0 ]; then
    if ! apt-cache show glibc > /dev/null 2>&1; then
      cct_say "Enabling the Termux glibc repository (glibc-repo)..."
      if ! cct_apt install glibc-repo || ! cct_apt update; then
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
# uninstall (shared by `claude-termux uninstall` and `install.sh --uninstall`)

# cct_uninstall [1]   (1 = purge: also Claude's pristine binaries, staging and locks)
# Never touches ~/.claude, ~/.claude.json or the glibc packages.
cct_uninstall() {
  local purge=${1:-0} f d
  cct_paths
  if [ -z "${HOME:-}" ] || [ -z "${CCT_PREFIX:-}" ]; then
    cct_err "HOME or PREFIX is not set; nothing removed"
    return 1
  fi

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

  # runnable copies, selection, markers, lock
  case $CCT_RT in
    */claude/versions/termux)
      if [ -d "$CCT_RT" ] && [ ! -L "$CCT_RT" ]; then
        rm -rf -- "$CCT_RT" && cct_say "removed $CCT_RT"
      fi
      ;;
  esac

  if [ "$purge" = 1 ]; then
    case $CCT_VERS in
      */claude/versions)
        if [ -d "$CCT_VERS" ] && [ ! -L "$CCT_VERS" ]; then
          rm -rf -- "$CCT_VERS" && cct_say "removed $CCT_VERS"
        fi
        rmdir -- "${CCT_VERS%/versions}" 2> /dev/null || true
        ;;
    esac
    # U1: staging and locks of Claude's updater
    d=${XDG_CACHE_HOME:-}
    case $d in /*) ;; *) d=$HOME/.cache ;; esac
    for f in "$d/claude" "${XDG_STATE_HOME:-$HOME/.local/state}/claude"; do
      if [ -d "$f" ] && [ ! -L "$f" ]; then
        rm -rf -- "$f" && cct_say "removed $f"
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

  cct_say "claude-code-termux is uninstalled."
  if [ "$purge" != 1 ] && [ -d "$CCT_VERS" ]; then
    cct_say "Claude Code's downloaded binaries were kept in $CCT_VERS (remove them with: uninstall --purge)."
  fi
  cct_say "Your Claude settings and sessions (~/.claude, ~/.claude.json) were not touched."
  cct_say "The Termux glibc packages were kept; remove them with: apt remove glibc termux-exec-glibc glibc-repo"
  return 0
}
