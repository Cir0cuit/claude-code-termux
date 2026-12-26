#!/data/data/com.termux/files/usr/bin/bash
# T01: install from a PRISTINE Termux image (default target = "latest" of the local mirror), check the installed
# layout (docs/DESIGN.md, "On-disk layout"), `claude --version`, `claude doctor` "Running: native", launcher
# environment, and that a second run is idempotent and fast (no download, nothing rewritten).
. /t/container/lib.sh
WANT=$CCT_NEW # mirror "latest"

section "pristine image"
check_not "no Termux glibc before the install" test -e "$P/glibc/lib/libc.so.6"
check_not "no claude before the install" test -e "$P/bin/claude"
# Container artifact: the Termux app runs the bootstrap second stage on first start; a fresh image has not.
bootstrap_second_stage

section "first install: bash install.sh (latest from the local mirror)"
g0=$(mirror_binary_gets)
z0=$(mirror_stat zst_gets) p0=$(mirror_stat plain_gets)
install_product install1
show "$LASTLOG" 30
assert_rc "install.sh exits 0" 0
note "first install took ${DUR}s"
assert_contains "installer reports the version" "$OUT" "$WANT"
# A9 (INS-7): the first network request is announced (it can take a while on a bad connection)
assert_contains "installer announces the release check" "$SOUT" "claude-termux: Checking the Claude Code release (latest)..."
# T-ZST: phones have zstd (Termux bootstrap) and upstream serves claude.zst: that is the path real installs take
if ! command -v zstd >/dev/null 2>&1; then
	skip "compressed download path: no zstd in this Termux image"
elif ! mirror_has_zst "$WANT"; then
	skip "compressed download path: the local mirror has no claude.zst for $WANT (see the harness warning)"
else
	assert_contains "installer took the compressed download" "$OUT" "compressed"
	assert_eq "mirror: claude.zst fetched once" "$(($(mirror_stat zst_gets) - z0))" 1
	assert_eq "mirror: uncompressed claude not fetched" "$(($(mirror_stat plain_gets) - p0))" 0
	assert_not_contains "no fallback warning" "$OUT" "could not be verified"
fi

section "stubs and commands"
check "claude resolves to \$PREFIX/bin/claude" test "$(command -v claude)" = "$P/bin/claude"
for s in "$P/bin/claude" "$HOME/.local/bin/claude"; do
	check "$s is our stub (regular file with marker)" is_our_stub "$s"
	assert_eq "$s mode 755" "$(mode "$s")" 755
	assert_eq "$s shebang" "$(head -n1 "$s" 2>/dev/null)" "#!$P/bin/sh"
	check "$s execs the launcher" grep -q "^exec \"$LIBEXEC/launcher\" \"\$@\"" "$s"
done
check "\$PREFIX/bin/claude-termux is a symlink" test -L "$P/bin/claude-termux"
assert_eq "claude-termux symlink target" "$(readlink "$P/bin/claude-termux")" "../libexec/claude-code-termux/claude-termux"
for f in launcher adopt set-interp common.sh claude-termux VERSION config; do
	check "libexec/$f present" test -f "$LIBEXEC/$f"
done
for f in launcher adopt set-interp claude-termux; do check "libexec/$f executable" test -x "$LIBEXEC/$f"; done

section "config"
cfg() { bash -c '. "$1"; eval "printf %s \"\${$2:-}\""' _ "$LIBEXEC/config" "$1"; }
assert_eq "CCT_PREFIX" "$(cfg CCT_PREFIX)" "$P"
assert_eq "CCT_ARCH" "$(cfg CCT_ARCH)" "$CCT_ARCH_T"
assert_eq "CCT_PLATFORM" "$(cfg CCT_PLATFORM)" "$CCT_PLATFORM_T"
case $CCT_ARCH_T in aarch64) ldso=$P/glibc/lib/ld-linux-aarch64.so.1 ;; *) ldso=$P/glibc/lib/ld-linux-x86-64.so.2 ;; esac
assert_eq "CCT_LDSO" "$(cfg CCT_LDSO)" "$ldso"
check "CCT_LDSO is executable" test -x "$ldso"
assert_eq "CCT_USER" "$(cfg CCT_USER)" "$(id -un)"
assert_eq "CCT_VERSION matches VERSION file" "$(cfg CCT_VERSION)" "$(head -n1 "$LIBEXEC/VERSION" 2>/dev/null)"
# A5: the installer tested that the Android linker loads the dual preload and recorded the result
assert_eq "CCT_PRELOAD_MODE (the bionic linker loads the dual preload)" "$(cfg CCT_PRELOAD_MODE)" "dual"

section "runtime glue"
PD=$LIBEXEC/preload
check "preload/\$LIB/libtermux-exec.so resolves (bionic termux-exec)" test -e "$PD/\$LIB/libtermux-exec.so"
bt=$(readlink -f "$PD/\$LIB/libtermux-exec.so")
case $bt in
"$P/lib/libtermux-exec-ld-preload.so" | "$P/lib/libtermux-exec.so" | "$P"/lib/libtermux-exec-*ld-preload.so) ok "bionic preload target $bt" ;;
*) bad "bionic preload target unexpected: $bt" ;;
esac
check "preload/lib/libtermux-exec.so resolves (glibc termux-exec)" test -e "$PD/lib/libtermux-exec.so"
assert_eq "glibc preload target" "$(readlink -f "$PD/lib/libtermux-exec.so")" "$(readlink -f "$P/glibc/lib/libtermux-exec.so")"
assert_eq "preload/lib64 -> lib" "$(readlink "$PD/lib64")" "lib"
for f in etc/resolv.conf etc/hosts bin/sh bin/bash bin/env; do check "\$PREFIX/glibc/$f exists" test -e "$P/glibc/$f"; done

section "versions"
check "pristine versions/$WANT present" test -f "$VERS/$WANT"
sum=$(manifest_checksum "$WANT" "$CCT_PLATFORM_T")
assert_eq "pristine versions/$WANT is byte-identical to the release (sha256)" "$(sha256sum "$VERS/$WANT" | cut -d' ' -f1)" "$sum"
check "runnable copy versions/termux/$WANT executable" test -x "$RT/$WANT"
assert_eq ".selected" "$(selected)" "$WANT"
assert_eq ".selected mtime = pristine mtime" "$(mtime "$RT/.selected")" "$(mtime "$VERS/$WANT")"
assert_eq "no temp files left" "$(leftover_tmp)" ""
check_not "no adoption lock left" test -e "$RT/.lock"
run_cap direct env -u LD_PRELOAD "$RT/$WANT" --version
assert_contains "runnable copy runs directly (PT_INTERP rewritten)" "$SOUT" "$WANT"

section "claude"
run_cap version claude --version
assert_rc "claude --version exits 0" 0
assert_contains "claude --version" "$SOUT" "$WANT (Claude Code)"
run_cap doctor timeout 180 claude doctor
show "$LASTLOG" 40
assert_contains "claude doctor: Running: native" "$OUT" "Running: native"
assert_contains "claude doctor: runs the runnable copy" "$OUT" "versions/termux/$WANT"

section "launcher environment (SessionStart hook probe)"
probe_env envprobe -u TZ
assert_eq "LD_PRELOAD = dual-libc preload (literal \$LIB)" "$(probe_get LD_PRELOAD)" "$LIBEXEC/preload/\$LIB/libtermux-exec.so"
if is_qemu; then skip "execPath = runnable copy ($QEMU_WHY)"; else assert_eq "execPath = runnable copy" "$(probe_get execPath)" "$RT/$WANT"; fi
assert_eq "PREFIX" "$(probe_get PREFIX)" "$P"
assert_eq "TMPDIR" "$(probe_get TMPDIR)" "$P/tmp"
assert_eq "USER (F12)" "$(probe_get USER)" "$(id -un)"
assert_eq "BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2 (K2)" "$(probe_get BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2)" "1"
check "TERMUX_VERSION set" test -n "$(probe_get TERMUX_VERSION | grep -v '<unset>')"
check "PATH contains ~/.local/bin (U13)" grep -q ":$HOME/.local/bin\(:\|$\)" <<<":$(probe_get PATH)"
assert_eq "LD_LIBRARY_PATH untouched" "$(probe_get LD_LIBRARY_PATH)" "<unset>"
if [ -x /system/bin/getprop ]; then
	assert_eq "TZ from getprop persist.sys.timezone when unset (F12)" "$(probe_get TZ)" "Europe/Berlin"
	probe_env envprobe-tz TZ=America/New_York
	assert_eq "inherited TZ is kept" "$(probe_get TZ)" "America/New_York"
else
	note "no getprop (phone fs fixture off): TZ check skipped"
fi
# T-ENV (TST-9): termux-docker's entrypoint already exports PREFIX/TMPDIR/TZ, so remove everything the launcher is
# responsible for (e.g. a start from termux-job-scheduler or `env -i`) and check that the launcher sets each one
probe_env envprobe-nophone -u LD_PRELOAD -u TERMUX_VERSION -u PREFIX -u TMPDIR -u USER -u TZ
check "TERMUX_VERSION exported when missing (F9)" test -n "$(probe_get TERMUX_VERSION | grep -v '<unset>')"
assert_eq "LD_PRELOAD exported when missing" "$(probe_get LD_PRELOAD)" "$LIBEXEC/preload/\$LIB/libtermux-exec.so"
assert_eq "PREFIX exported when missing" "$(probe_get PREFIX)" "$P"
assert_eq "TMPDIR exported when missing" "$(probe_get TMPDIR)" "$P/tmp"
assert_eq "USER exported when missing (F12)" "$(probe_get USER)" "$(id -un)"
if [ -x /system/bin/getprop ]; then
	assert_eq "TZ exported from getprop when missing (F12)" "$(probe_get TZ)" "Europe/Berlin"
else
	skip "TZ from getprop with an empty environment: no /system/bin/getprop (phone fs fixture off)"
fi
mkdir -p "$HOME/tmp-cct"
probe_env envprobe-inherit TMPDIR="$HOME/tmp-cct" PREFIX="$P" USER=someone
assert_eq "inherited TMPDIR is kept" "$(probe_get TMPDIR)" "$HOME/tmp-cct"
assert_eq "inherited USER is kept" "$(probe_get USER)" "someone"

section "claude-termux"
run_cap status claude-termux status
assert_rc "claude-termux status exits 0" 0
assert_contains "status shows the selected version" "$OUT" "$WANT"
run_cap ctversion claude-termux version
assert_contains "claude-termux version" "$OUT" "$(head -n1 "$LIBEXEC/VERSION" 2>/dev/null)"
run_cap ctdoctor timeout 300 claude-termux doctor
show "$LASTLOG" 40
assert_rc "claude-termux doctor exits 0 (no FAIL)" 0
assert_contains "doctor: the Android linker loads the dual preload (A5)" "$OUT" "ok    the Android linker loads the dual preload"
assert_contains "doctor: Bun starts a child process (A6)" "$OUT" "ok    Claude Code can start child processes"

section "second run: idempotent and fast"
snap() { sha256sum "$P/bin/claude" "$HOME/.local/bin/claude" "$LIBEXEC"/* 2>/dev/null; find "$VERS" -maxdepth 2 \( -type f -o -type l \) -printf '%p %s %m %T@\n' 2>/dev/null | sort; }
before=$(snap)
g1=$(mirror_binary_gets)
note "mirror binary downloads during first install: $((g1 - g0))"
install_product install2
show "$LASTLOG" 15
assert_rc "second install.sh exits 0" 0
assert_eq "second run downloads nothing" "$(mirror_binary_gets)" "$g1"
assert_lt "second run is fast" "$DUR" "${CCT_T01_RERUN_MAX:-60}"
assert_contains "second run says the version is already installed" "$OUT" "already"
assert_eq "second run leaves stubs, payload and versions unchanged" "$(snap)" "$before"
run_cap version2 claude --version
assert_contains "claude --version after the second run" "$SOUT" "$WANT"
finish
