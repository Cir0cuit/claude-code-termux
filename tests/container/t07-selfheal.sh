#!/data/data/com.termux/files/usr/bin/bash
# T07: launcher self-heal (SPEC section 4) and `claude-termux repair`.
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
finish
