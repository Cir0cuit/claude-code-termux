#!/data/data/com.termux/files/usr/bin/bash
# T07: launcher self-heal (docs/DESIGN.md, "Launcher algorithm") and `claude-termux repair`; a dual preload that
# the Android linker cannot load is switched off instead of being blamed on Claude (DEV-1, FIXES A5).
. /t/container/lib.sh
CUR=$(current_version)
load_config
STUB=$HOME/.local/bin/claude
PD=$LIBEXEC/preload
BL="$PD/\$LIB/libtermux-exec.so"
printf '#!/usr/bin/env bash\necho env-shebang-ok\n' >"$HOME/envscript.sh"
chmod 755 "$HOME/envscript.sh"
spawn_probe() { # NAME [env...]
	local n=$1
	shift
	run_cap "$n" env "$@" CCT_SPAWN_SCRIPT="$HOME/envscript.sh" BUN_OPTIONS="--preload /t/container/js/spawn-probe.js" claude --version
}
spawn_ok() { grep -q "^CCT_SPAWN $1 ok" <<<"$SOUT"; }

section "baseline: children of the Claude process"
spawn_probe base
assert_contains "claude runs" "$SOUT" "$CUR"
for c in bash coreutils bash-grandchild shell-true env-shebang; do check "child '$c' works" spawn_ok "$c"; done

section "~/.local/bin/claude replaced by a symlink to the pristine binary (official installer layout)"
rm -f "$STUB" && ln -s "$VERS/$CUR" "$STUB"
run_cap a1 claude --version
assert_contains "claude still works" "$SOUT" "$CUR (Claude Code)"
check "stub restored as our regular file" is_our_stub "$STUB"
assert_eq "restored stub mode 755" "$(mode "$STUB")" 755

section "~/.local/bin/claude deleted"
rm -f "$STUB"
run_cap b1 claude --version
assert_contains "claude still works" "$SOUT" "$CUR"
check "stub recreated" is_our_stub "$STUB"

section "foreign regular file at ~/.local/bin/claude is left alone"
printf '#!%s/bin/sh\necho foreign-claude\n' "$P" >"$STUB"
chmod 755 "$STUB"
sum=$(sha256sum "$STUB")
run_cap c1 claude --version
assert_contains "claude (\$PREFIX/bin) still works" "$SOUT" "$CUR"
assert_eq "foreign file untouched" "$(sha256sum "$STUB")" "$sum"
cp "$P/bin/claude" "$STUB" # restore our stub for the rest of the test

section "glue: \$PREFIX/glibc/etc/resolv.conf removed"
rm -f "$P/glibc/etc/resolv.conf"
run_cap d1 claude --version
assert_contains "claude works" "$SOUT" "$CUR"
check "resolv.conf link restored by the launcher" test -e "$P/glibc/etc/resolv.conf"

section "glue: \$PREFIX/glibc/bin/sh removed -> claude-termux repair"
rm -f "$P/glibc/bin/sh"
run_cap d2 claude-termux repair
show "$LASTLOG" 10
assert_rc "repair exits 0" 0
check "\$PREFIX/glibc/bin/sh restored" test -e "$P/glibc/bin/sh"
spawn_probe d3
check "shell:true child works again" spawn_ok shell-true

section "dangling bionic preload link, repairable"
ln -sfn "$P/lib/does-not-exist.so" "$BL"
spawn_probe e1
assert_contains "claude works" "$SOUT" "$CUR"
check "preload link repaired" test -e "$BL"
for c in bash coreutils env-shebang; do check "child '$c' works" spawn_ok "$c"; done

section "dangling bionic preload, NOT repairable (termux-exec libraries gone)"
unset LD_PRELOAD # children of this test shell would otherwise preload the missing library themselves
mkdir -p "$HOME/libbak"
for f in "$P"/lib/libtermux-exec*.so; do [ -e "$f" ] || [ -L "$f" ] && mv "$f" "$HOME/libbak/"; done
spawn_probe f1
show "$LASTLOG" 8
assert_rc "claude --version exits 0" 0
assert_contains "claude works" "$SOUT" "$CUR"
for c in bash coreutils bash-grandchild; do check "bionic child '$c' still works (no dangling LD_PRELOAD, G9)" spawn_ok "$c"; done
check "launcher warns" grep -q '^claude:' <<<"$SERR"
run_cap f2 env BUN_OPTIONS="--preload /t/container/js/env-probe.js" claude --version
assert_eq "LD_PRELOAD not exported" "$(probe_get LD_PRELOAD)" "<unset>"
mv "$HOME"/libbak/* "$P/lib/"
[ "${CCT_PHONE_ENV:-1}" = 1 ] && phone_env
run_cap f3 env BUN_OPTIONS="--preload /t/container/js/env-probe.js" claude --version
assert_eq "dual preload back once the libraries return" "$(probe_get LD_PRELOAD)" "$LIBEXEC/preload/\$LIB/libtermux-exec.so"
check_not "no warning once healthy" grep -q '^claude:' <<<"$SERR"

section "glibc loader missing"
if [ -n "$C_LDSO" ] && [ -e "$C_LDSO" ]; then
	mv "$C_LDSO" "$C_LDSO.cct-test"
	run_cap g1 claude --version
	show "$LASTLOG" 5
	assert_rc_nonzero "claude fails"
	assert_contains "explains: Termux glibc missing, run repair" "$OUT" "glibc" "claude-termux repair"
	mv "$C_LDSO.cct-test" "$C_LDSO"
	run_cap g2 claude --version
	assert_contains "works again once glibc is back" "$SOUT" "$CUR"
else
	bad "CCT_LDSO from config not found ('$C_LDSO')"
fi

# DEV-1 / A5: valid links are not enough - the Android linker has to load the bionic half of the dual preload.
# Simulated with a library the bionic linker cannot link (the glibc termux-exec) in place of the bionic one.
section "the Android linker cannot load the dual preload (DEV-1, A5)"
unset LD_PRELOAD # this shell's own children would otherwise preload the unloadable library themselves
DUAL="$LIBEXEC/preload/\$LIB/libtermux-exec.so"
BIONIC=$(readlink -f "$BL")
cfg_mode() { sed -n "s/^CCT_PRELOAD_MODE=//p" "$LIBEXEC/config"; }
assert_eq "config before: CCT_PRELOAD_MODE='dual'" "$(cfg_mode)" "'dual'"
cp -p "$BIONIC" "$HOME/bionic-termux-exec.bak"
cp "$P/glibc/lib/libtermux-exec.so" "$BIONIC.cct-test" && mv -f "$BIONIC.cct-test" "$BIONIC"
run_cap u-control env "LD_PRELOAD=$DUAL" "$P/bin/true"
assert_rc_nonzero "control: a bionic program does not start with the dual preload now"
run_cap u-doctor claude-termux doctor
show "$LASTLOG" 30
assert_rc "doctor exits 1" 1
assert_contains "doctor: FAIL the Android linker cannot load the dual preload: <linker message>" "$OUT" \
	"FAIL  the Android linker cannot load the dual preload: " "fix: claude-termux repair"
assert_not_contains "doctor does not blame Claude's search tool or child processes" "$OUT" "FAIL  embedded search tool" "FAIL  Claude Code can start"
# the start-up check (here: retry = check of the current copy) must not blame the Claude version
run_cap u-retry claude-termux retry
show "$LASTLOG" 6
assert_rc "retry exits 0" 0
assert_contains "retry: still using $CUR" "$SOUT" "using Claude Code $CUR"
assert_contains "the start-up check says why it runs without the preload" "$SERR" \
	"claude: warning: the Android linker cannot load the dual preload (" "); checking Claude Code $CUR without it - run: claude-termux repair"
assert_eq "no .bad marker: a preload problem is never blamed on a Claude version" "$(ls "$RT" | grep '\.bad$')" ""
run_cap u-repair claude-termux repair
show "$LASTLOG" 10
assert_rc "repair exits 0" 0
assert_contains "repair warns and switches the preload off" "$SERR" \
	"claude-termux: warning: this device's Android linker cannot load the dual preload (" \
	"); Claude Code will run without termux-exec: scripts with #!/usr/bin/env or /bin/sh shebangs may fail inside Claude"
assert_eq "config: CCT_PRELOAD_MODE='off'" "$(cfg_mode)" "'off'"
run_cap u-status claude-termux status
assert_contains "status: preload: OFF (unloadable on this device)" "$OUT" "preload: OFF (unloadable on this device)"
spawn_probe u-spawn
assert_contains "claude works with the preload off" "$SOUT" "$CUR"
for c in bash coreutils bash-grandchild; do check "bionic child '$c' works (no unloadable LD_PRELOAD handed down)" spawn_ok "$c"; done
run_cap u-env env BUN_OPTIONS="--preload /t/container/js/env-probe.js" claude --version
assert_eq "the launcher exports no LD_PRELOAD while the mode is off" "$(probe_get LD_PRELOAD)" "<unset>"
run_cap u-doctor2 claude-termux doctor
assert_rc "doctor exits 0 once the mode is off (a warning, nothing to repair)" 0
assert_contains "doctor: WARN preload is off" "$OUT" "WARN  preload is off: the Android linker cannot load the dual preload: "
run_cap u-wrapper bash /repo/install.sh --wrapper-only
assert_rc "install.sh --wrapper-only exits 0" 0
assert_contains "the installer prints the same warning" "$SERR" "this device's Android linker cannot load the dual preload ("
assert_eq "and keeps CCT_PRELOAD_MODE='off'" "$(cfg_mode)" "'off'"
# the library is fine again (e.g. termux-exec was reinstalled)
cp -p "$HOME/bionic-termux-exec.bak" "$BIONIC.cct-test" && mv -f "$BIONIC.cct-test" "$BIONIC"
run_cap u-doctor3 claude-termux doctor
assert_contains "doctor: the preload is switched off although it loads now" "$OUT" \
	"WARN  the dual preload is switched off although the Android linker can load it now"
run_cap u-repair2 claude-termux repair
assert_rc "repair exits 0" 0
assert_not_contains "repair: no preload warning any more" "$SERR" "cannot load the dual preload"
assert_eq "config: CCT_PRELOAD_MODE='dual' again" "$(cfg_mode)" "'dual'"
run_cap u-status2 claude-termux status
assert_contains "status: preload: ok" "$OUT" "preload: ok ("
[ "${CCT_PHONE_ENV:-1}" = 1 ] && phone_env
run_cap u-env2 env BUN_OPTIONS="--preload /t/container/js/env-probe.js" claude --version
assert_eq "the dual preload is exported again" "$(probe_get LD_PRELOAD)" "$DUAL"
run_cap u-doctor4 claude-termux doctor
assert_rc "doctor exits 0" 0
assert_contains "doctor: the Android linker loads the dual preload" "$OUT" "ok    the Android linker loads the dual preload"
finish
