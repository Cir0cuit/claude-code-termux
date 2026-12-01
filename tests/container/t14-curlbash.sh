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

# T-INSTALLER (A12/INS-9): `sh install.sh` / `curl | sh` must explain that bash is needed, not die in a syntax error
section "sh install.sh / cat install.sh | sh"
run_cap shrun sh /repo/install.sh "$CCT_OLD"
show "$LASTLOG" 4
assert_rc "sh install.sh exits 1" 1
assert_contains "sh install.sh: bash hint" "$OUT" "claude-termux: this installer needs bash" "bash install.sh"
assert_not_contains "sh install.sh: no syntax error" "$OUT" "Syntax error"
run_cap shpipe sh -c 'cat /repo/install.sh | sh'
assert_rc "cat install.sh | sh exits 1" 1
assert_contains "cat install.sh | sh: bash hint" "$OUT" "this installer needs bash"
check_not "nothing installed by sh" test -e "$LIBEXEC"

# T-INSTALLER (TST-7): a damaged installer (one embedded file changed) refuses before installing anything
section "tampered install.sh"
awk '{ print } !done && /^cct_payload_file_launcher\(\) *\{/ { getline; print; print "# tampered by the test suite"; done = 1 }' \
	/repo/install.sh >"$HOME/bad-install.sh"
check "the tampered copy differs from install.sh" test "$(cmp -s /repo/install.sh "$HOME/bad-install.sh"; echo $?)" = 1
check "the tampered copy still parses" bash -n "$HOME/bad-install.sh"
run_cap tampered bash "$HOME/bad-install.sh" "$CCT_OLD"
show "$LASTLOG" 6
assert_rc_nonzero "tampered installer refuses"
assert_contains "tampered installer: 'installer is damaged'" "$OUT" "installer is damaged"
check_not "nothing installed (libexec)" test -e "$LIBEXEC"
check_not "nothing installed (\$PREFIX/bin/claude)" test -e "$P/bin/claude"
rm -f "$HOME/bad-install.sh"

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

# A12 (INS-8): self-update must not report success for an installer that would run nothing
section "claude-termux self-update: a download cut before its last line, and an update that does not take effect"
snap() { sha256sum "$LIBEXEC"/launcher "$LIBEXEC"/adopt "$LIBEXEC"/common.sh "$LIBEXEC"/VERSION "$P/bin/claude" 2>/dev/null; }
before=$(snap)
head -n -1 /repo/install.sh >"$HOME/cut-install.sh"
check "the cut copy still parses (functions only, the final call is missing)" bash -n "$HOME/cut-install.sh"
run_cap selfupdate-cut env CLAUDE_TERMUX_INSTALLER_URL="file://$HOME/cut-install.sh" claude-termux self-update
show "$LASTLOG" 5
assert_rc "self-update of a cut installer exits 1" 1
assert_contains "it is refused" "$OUT" "the downloaded file is not a valid claude-code-termux installer; nothing was changed"
assert_eq "nothing was changed" "$(snap)" "$before"
INSTALLED_V=$(head -n1 "$LIBEXEC/VERSION")
cat >"$HOME/noop-install.sh" <<'EOT'
#!/usr/bin/env bash
# claude-code-termux installer (test double: announces a version, installs nothing, exits 0)
CCT_VERSION='9.9.9'
cct_run() { exit 0; }
cct_run
EOT
run_cap selfupdate-noop env CLAUDE_TERMUX_INSTALLER_URL="file://$HOME/noop-install.sh" claude-termux self-update
show "$LASTLOG" 5
assert_rc "self-update that leaves the old version installed exits 1" 1
assert_contains "it says that the update did not take effect" "$OUT" \
	"claude-termux: the update did not take effect: claude-code-termux $INSTALLED_V is installed, 9.9.9 was expected."
rm -f "$HOME/cut-install.sh" "$HOME/noop-install.sh"
run_cap version3 claude --version
assert_contains "claude still works" "$SOUT" "$CCT_OLD"
finish
