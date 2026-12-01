#!/data/data/com.termux/files/usr/bin/bash
# T02: installed OLD -> `claude update` (Claude's OWN updater, downloads from downloads.claude.ai) -> the launcher
# adopts the new version on the next start; old pristine + old runnable copy pruned; .selected updated (U6).
. /t/container/lib.sh
OLDV=$CCT_OLD
section "before: $OLDV installed"
assert_eq "selected = $OLDV" "$(selected)" "$OLDV"
run_cap v0 claude --version
assert_contains "claude --version = $OLDV" "$SOUT" "$OLDV"

section "claude update (Claude's own updater; network)"
run_cap update timeout 1200 claude update
show "$LASTLOG" 20
assert_rc "claude update exits 0" 0
if grep -qiE 'successfully updated|updated .*to' <<<"$OUT"; then ok "claude update reports success"; else bad "no success message from claude update"; fi
NEWV=$(newest_pristine)
assert_ne "updater wrote a new pristine version" "${NEWV:-none}" "$OLDV"
[ -n "${CCT_UPSTREAM_LATEST:-}" ] && assert_eq "new version = upstream latest" "$NEWV" "$CCT_UPSTREAM_LATEST"
check "~/.local/bin/claude is still our stub (externally managed launcher, U6)" is_our_stub "$HOME/.local/bin/claude"
check "\$PREFIX/bin/claude is still our stub" is_our_stub "$P/bin/claude"

section "next launch adopts $NEWV"
run_cap v1 claude --version
show "$LASTLOG" 5
assert_rc "claude --version exits 0" 0
assert_contains "claude --version = $NEWV" "$SOUT" "$NEWV (Claude Code)"
assert_eq ".selected = $NEWV" "$(selected)" "$NEWV"
check "runnable copy versions/termux/$NEWV" test -x "$RT/$NEWV"
assert_eq ".selected mtime = pristine mtime" "$(mtime "$RT/.selected")" "$(mtime "$VERS/$NEWV")"
check_not "old pristine versions/$OLDV pruned" test -e "$VERS/$OLDV"
check_not "old runnable copy versions/termux/$OLDV pruned" test -e "$RT/$OLDV"
assert_eq "no temp files left" "$(leftover_tmp)" ""
sum=$(manifest_checksum "$NEWV" "$CCT_PLATFORM_T" 2>/dev/null)
if [ -n "$sum" ]; then
	assert_eq "pristine $NEWV untouched (sha256 = release)" "$(sha256sum "$VERS/$NEWV" | cut -d' ' -f1)" "$sum"
else
	note "manifest of $NEWV not in the local mirror: sha256 check skipped"
fi

section "second launch: fast path"
run_cap v2 claude --version
assert_contains "claude --version = $NEWV" "$SOUT" "$NEWV"
assert_eq "no launcher diagnostics on the fast path" "$SERR" ""

section "claude update again: up to date"
run_cap update2 timeout 600 claude update
show "$LASTLOG" 8
assert_rc "claude update exits 0" 0
assert_contains "reports up to date" "$OUT" "up to date"
run_cap doctor timeout 180 claude doctor
show "$LASTLOG" 30
assert_contains "doctor: Running: native ($NEWV)" "$OUT" "Running: native"
finish
