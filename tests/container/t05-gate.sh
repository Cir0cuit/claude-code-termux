#!/data/data/com.termux/files/usr/bin/bash
# T05: start-up gate. Fake "newer versions" appear in versions/ (as if Claude's updater had written them):
#   99.0.0  a shell script that exits 139            (not an ELF / crash)
#   99.0.1  a truncated copy of the real ELF          (crash on exec)
#   99.0.2  the real current binary under a new name  (--version does not print 99.0.2)
# Expect: each is marked bad once with a warning, the current version keeps working, the fast path stays fast,
# `claude-termux status` lists them, `claude-termux retry` re-tests them, bad pristine files are not pruned.
. /t/container/lib.sh
CUR=$(current_version)
section "setup: current selection $CUR, three broken candidates"
check "current selection runnable" test -x "$RT/$CUR"
t=$(date +%s)
printf '#!%s/bin/bash\nexit 139\n' "$P" >"$VERS/99.0.0"
head -c 3000000 "$VERS/$CUR" >"$VERS/99.0.1"
cp "$VERS/$CUR" "$VERS/99.0.2"
chmod 755 "$VERS/99.0.0" "$VERS/99.0.1" "$VERS/99.0.2"
# distinct mtimes, all newer than .selected, newest = 99.0.2
touch -d "@$((t + 1))" "$VERS/99.0.0"
touch -d "@$((t + 2))" "$VERS/99.0.1"
touch -d "@$((t + 3))" "$VERS/99.0.2"
FAKES="99.0.0 99.0.1 99.0.2"

section "first launch: candidates gated, current keeps working"
run_cap l1 claude --version
show "$LASTLOG" 12
assert_rc "claude --version exits 0" 0
assert_contains "still runs $CUR" "$SOUT" "$CUR (Claude Code)"
for v in $FAKES; do
	n=$(grep -c "Claude Code $v failed the Termux start-up check" <<<"$SERR")
	assert_eq "warning for $v printed once" "$n" 1
	check "marker versions/termux/$v.bad" test -f "$RT/$v.bad"
	assert_eq "$v.bad mtime = pristine mtime" "$(mtime "$RT/$v.bad")" "$(mtime "$VERS/$v")"
	check_not "no runnable copy for $v" test -e "$RT/$v"
	check "bad pristine $v is kept (no re-download loop)" test -f "$VERS/$v"
done
assert_contains "warning names the current version" "$SERR" "staying on $CUR"
assert_eq ".selected unchanged" "$(selected)" "$CUR"
assert_eq "no temp files left" "$(leftover_tmp)" ""

section "second launch: fast path, no warnings, no adoption"
run_cap l2 claude --version
assert_contains "still runs $CUR" "$SOUT" "$CUR"
assert_not_contains "no warning on the second launch" "$SERR" "start-up check"
note "second launch took ${DUR}s"
run_cap trace bash -x "$LIBEXEC/launcher" --version
if grep -qE '/adopt( |$)' "$OUTD/trace.err"; then bad "launcher fast path invoked adopt (see trace.log)"; else ok "launcher fast path does not invoke adopt"; fi
assert_contains "traced launcher still runs $CUR" "$SOUT" "$CUR"

section "claude-termux status shows the bad versions"
run_cap status claude-termux status
show "$LASTLOG" 30
assert_rc "status exits 0" 0
assert_contains "status lists the bad versions" "$OUT" 99.0.0 99.0.1 99.0.2

section "claude-termux retry re-tests"
m0=$(stat -c %Y.%Z "$RT/99.0.2.bad")
run_cap retry claude-termux retry
show "$LASTLOG" 12
assert_contains "retry re-tests the candidates (warnings again)" "$SERR$SOUT" "99.0.2 failed the Termux start-up check"
for v in $FAKES; do check "$v marked bad again" test -f "$RT/$v.bad"; done
note "99.0.2.bad mtime/ctime before $m0, after $(stat -c %Y.%Z "$RT/99.0.2.bad")"
run_cap l3 claude --version
assert_contains "still runs $CUR after retry" "$SOUT" "$CUR (Claude Code)"
assert_not_contains "no warning after retry" "$SERR" "start-up check"

section "a bad version that changes is re-tested"
touch -d "@$((t + 10))" "$VERS/99.0.0"
run_cap l4 claude --version
assert_contains "changed 99.0.0 re-tested (one warning)" "$SERR" "99.0.0 failed the Termux start-up check"
assert_not_contains "unchanged 99.0.1 not re-tested" "$SERR" "99.0.1 failed"
assert_contains "still runs $CUR" "$SOUT" "$CUR"

section "removing the bad pristine files"
rm -f "$VERS/99.0.0" "$VERS/99.0.1" "$VERS/99.0.2"
run_cap prune claude-termux prune
for v in $FAKES; do check_not "stale marker $v.bad pruned" test -e "$RT/$v.bad"; done
run_cap l5 claude --version
assert_contains "runs $CUR" "$SOUT" "$CUR"
finish
