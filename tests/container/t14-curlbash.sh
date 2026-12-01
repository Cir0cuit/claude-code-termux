#!/data/data/com.termux/files/usr/bin/bash
# T14: the installer works when piped into bash (curl -fsSL URL | bash -s -- ARGS): nothing may read stdin (E8).
. /t/container/lib.sh
section "cat install.sh | bash -s -- --version / --help"
run_cap pver bash -c 'cat /repo/install.sh | bash -s -- --version'
assert_rc "--version exits 0" 0
v=$(sed -n 's/^CCT_VERSION=["'\'']\{0,1\}\([0-9][0-9.]*[^"'\'' ]*\).*/\1/p' /repo/install.sh | head -n1)
[ -n "$v" ] && assert_contains "--version prints CCT_VERSION ($v)" "$OUT" "$v"
run_cap phelp bash -c 'cat /repo/install.sh | bash -s -- --help'
assert_rc "--help exits 0" 0
if grep -qi 'usage' <<<"$OUT"; then ok "--help prints usage"; else bad "--help prints no usage"; fi

section "curl -fsSL \$MIRROR/install.sh | bash -s -- $CCT_OLD"
run_cap pinstall bash -c 'curl -fsSL "$1/install.sh" | bash -s -- "$2"' _ "$CCT_MIRROR" "$CCT_OLD"
show "$LASTLOG" 20
assert_rc "piped install exits 0" 0
assert_contains "summary printed (script was not cut short)" "$OUT" "claude-termux status"
run_cap version claude --version
assert_contains "claude --version" "$SOUT" "$CCT_OLD (Claude Code)"
check "\$PREFIX/bin/claude is our stub" is_our_stub "$P/bin/claude"

section "claude-termux self-update (CLAUDE_TERMUX_INSTALLER_URL = local mirror)"
run_cap selfupdate env CLAUDE_TERMUX_INSTALLER_URL="$CCT_MIRROR/install.sh" claude-termux self-update
show "$LASTLOG" 12
assert_rc "self-update exits 0" 0
run_cap version2 claude --version
assert_contains "claude still works after self-update" "$SOUT" "$CCT_OLD"
finish
