#!/data/data/com.termux/files/usr/bin/bash
# T05: start-up gate. Fake "newer versions" appear in versions/ (as if Claude's updater had written them):
#   99.0.0  a shell script that exits 139            (not an ELF / crash)
#   99.0.1  a truncated copy of the real ELF          (crash on exec)
#   99.0.2  the real current binary under a new name  (--version does not print 99.0.2)
# Expect: each is marked bad once with a warning, the current version keeps working, the fast path stays fast,
# `claude-termux status` lists them, `claude-termux retry` re-tests them, bad pristine files are not pruned.
# With fake binaries (fixtures/fake.c): failures of the later gate steps, a hang, a kill by the system, Ctrl-C
# during the check, a file replaced during its check, and the doctor's spawn check.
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

# ---- T-GATE (TST-1): fakes that pass --version but crash in a later gate step, a hang, and a system kill.
# Each is staged alone (newest mtime): the gate must reach the failing step, mark it bad with that reason, warn
# once, keep the selection, and the next start must be fast and silent.
gate_case() { # FAKE VERSION REASON-SUBSTRING [env assignments for the start...]
	local fake=$1 v=$2 why=$3 n
	shift 3
	section "gate: $fake as $v -> bad ($why)"
	t=$((t + 20))
	stage_fake "$fake" "$v" "$t" || { bad "stage $fake as $v"; return; }
	run_cap "g-$fake" env "$@" claude --version
	show "$LASTLOG" 6
	assert_rc "claude --version exits 0" 0
	assert_contains "still runs $CUR" "$SOUT" "$CUR (Claude Code)"
	n=$(grep -c "Claude Code $v failed the Termux start-up check" <<<"$SERR")
	assert_eq "one warning for $v" "$n" 1
	check "marker $v.bad written" test -f "$RT/$v.bad"
	assert_contains "$v.bad reason" "$(bad_field "$v" reason)" "$why"
	assert_contains "warning names the reason" "$SERR" "$why"
	check_not "no runnable copy for $v" test -e "$RT/$v"
	assert_eq ".selected unchanged" "$(selected)" "$CUR"
	assert_eq "no temp files left" "$(leftover_tmp)" ""
	run_cap "g-$fake-2" claude --version
	assert_contains "next start runs $CUR" "$SOUT" "$CUR"
	assert_eq "next start is silent (known bad, fast path)" "$SERR" ""
	rm -f "$VERS/$v"
}
if ! have_fakes; then
	skip "gate steps b-d, hang and system-kill cases with fake binaries: ${CCT_FAKES_NOTE:-no fakes}"
else
	gate_case rgsigsys 99.0.3 'embedded rg (exec -a rg): SIGSYS'
	gate_case initcrash 99.0.4 '--init-only: SIGSEGV'
	gate_case hang 99.0.6 '--version: killed or timed out' CLAUDE_TERMUX_GATE_TIMEOUT=3

	# A4: status 137 long before the timeout, also on the one retry = killed from outside, not the binary's fault
	section "gate: selfkill as 99.0.7 (SIGKILL before the timeout, twice) -> not marked bad"
	t=$((t + 20))
	stage_fake selfkill 99.0.7 "$t"
	KMSG='claude: the start-up check of Claude Code 99.0.7 was killed by the system (low memory?); it will run again at the next start'
	run_cap g-selfkill claude --version
	show "$LASTLOG" 6
	assert_rc "claude --version exits 0" 0
	assert_contains "still runs $CUR" "$SOUT" "$CUR (Claude Code)"
	assert_eq "'killed by the system' message printed once" "$(grep -cxF "$KMSG" <<<"$SERR")" 1
	assert_not_contains "no 'failed the start-up check' warning" "$SERR" "failed the Termux start-up check"
	check_not "no .bad marker for 99.0.7" test -e "$RT/99.0.7.bad"
	check_not "no runnable copy for 99.0.7" test -e "$RT/99.0.7"
	check "pristine 99.0.7 kept (it will be tested again)" test -f "$VERS/99.0.7"
	assert_eq ".selected unchanged" "$(selected)" "$CUR"
	assert_eq "no temp files left" "$(leftover_tmp)" ""
	run_cap g-selfkill-2 claude --version
	assert_contains "the next start tests it again" "$SERR" "$KMSG"
	assert_contains "and still runs $CUR" "$SOUT" "$CUR (Claude Code)"
	rm -f "$VERS/99.0.7"
	run_cap g-end claude-termux prune
	run_cap g-end2 claude --version
	assert_eq "afterwards: silent start" "$SERR" ""

	# A4 (LAU-2): Ctrl-C while a gate step runs. `set -m` gives the start a process group of its own, like the
	# foreground job of a terminal; the signal goes to that group = the launcher and adopt (timeout(1) puts the
	# checked binary into another group, adopt has to end that one itself).
	gate_dirs() { ls -d "${TMPDIR:-$P/tmp}"/claude-gate.* 2>/dev/null; }
	if sig_ignored 2; then ISIG=TERM IRC=143; else ISIG=INT IRC=130; fi
	section "gate interrupted (SIG$ISIG to the foreground process group): exit $IRC at once, nothing marked, nothing left"
	[ "$ISIG" = INT ] || note "SIGINT is ignored in this container (no terminal): using SIGTERM"
	t=$((t + 20))
	stage_fake hang 99.0.6 "$t"
	set -m
	CLAUDE_TERMUX_GATE_TIMEOUT=60 claude --version </dev/null >"$OUTD/int.out" 2>"$OUTD/int.err" &
	IPG=$!
	set +m
	check "the check of the hanging version is running" wait_gate 99.0.6
	i0=$SECONDS
	kill "-$ISIG" -- "-$IPG"
	wait "$IPG"
	irc=$?
	assert_eq "the start exits $IRC" "$irc" "$IRC"
	assert_lt "and returns at once (seconds; the gate timeout is 60)" "$((SECONDS - i0))" 10
	# after SIGTERM the launcher is gone at once and adopt cleans up on its own: give it a moment
	for _ in $(seq 50); do [ -e "$RT/.lock" ] || [ -n "$(leftover_tmp)" ] || [ -n "$(gate_dirs)" ] || break; sleep 0.1; done
	assert_eq "nothing on stderr (no warning, no job-control noise)" "$(cat "$OUTD/int.err")" ""
	assert_eq "nothing on stdout" "$(cat "$OUTD/int.out")" ""
	check_not "no .bad marker: an interrupted check is not a verdict" test -e "$RT/99.0.6.bad"
	assert_eq "no temp copy left" "$(leftover_tmp)" ""
	check_not "no adoption lock left" test -e "$RT/.lock"
	assert_eq "no private gate directory left" "$(gate_dirs)" ""
	check_not "the checked binary and its timeout are gone" pgrep -f '\.99\.0\.6\.tmp\.'
	assert_eq ".selected unchanged" "$(selected)" "$CUR"
	run_cap int-next env CLAUDE_TERMUX_GATE_TIMEOUT=3 claude --version
	assert_contains "the next start checks the version again (and now marks the hang)" "$SERR" "99.0.6 failed the Termux start-up check"
	rm -f "$VERS/99.0.6"
	run_cap int-end claude-termux prune

	# LAU-5: Claude's updater replaces a pristine file while its predecessor is still being checked. The marker
	# must describe the file that was tested (its mtime), so that the replacement gets a check of its own.
	section "LAU-5: a file replaced during its check is not blamed for its predecessor"
	s=$(mtime "$RT/.selected")
	stage_fake hang 99.0.6 "$((s + 1))"
	if is_qemu; then GT=30; else GT=6; fi # long enough to replace the file while the check still runs
	CLAUDE_TERMUX_GATE_TIMEOUT=$GT claude --version </dev/null >"$OUTD/lau5.out" 2>"$OUTD/lau5.err" &
	LPID=$!
	check "the check of the hanging 99.0.6 is running" wait_gate 99.0.6
	stage_fake good-99.0.6 99.0.6 "$((s + 2))" # the updater downloads 99.0.6 again: a good file this time
	wait "$LPID"
	assert_contains "the hanging file fails its check" "$(cat "$OUTD/lau5.err")" "Claude Code 99.0.6 failed the Termux start-up check"
	assert_contains "that start still runs $CUR" "$(cat "$OUTD/lau5.out")" "$CUR (Claude Code)"
	assert_eq "99.0.6.bad has the mtime of the file that was tested, not of its replacement" "$(mtime "$RT/99.0.6.bad")" "$((s + 1))"
	run_cap lau5-next claude --version
	show "$LASTLOG" 4
	assert_contains "the replacement is checked at the next start and adopted" "$SOUT" "99.0.6 (Claude Code)"
	assert_eq ".selected = 99.0.6" "$(selected)" "99.0.6"
	check_not "the marker of the replaced file is gone" test -e "$RT/99.0.6.bad"
	CUR=$(selected)
	# A6: gate step d runs `--version` with BUN_OPTIONS=--preload ./spawn.js (Bun.spawnSync of $PREFIX/bin/true).
	# Last, because a gate without step d adopts this fake and prunes $CUR.
	gate_case spawncrash 99.0.5 'process spawn (Bun.spawnSync)'

	# A6: the doctor runs the same spawn check on the selected version (here selected without the gate)
	section "claude-termux doctor: a selected version that cannot start child processes"
	run_cap doc-prune claude-termux prune # the marker of the removed 99.0.5
	stage_fake spawncrash 99.0.5 "$(($(mtime "$RT/.selected") + 1))"
	run_cap doc-adopt env CLAUDE_TERMUX_SKIP_GATE=1 claude --version
	assert_contains "99.0.5 selected without the start-up check" "$SOUT" "99.0.5 (Claude Code)"
	run_cap doc claude-termux doctor
	show "$LASTLOG" 12
	assert_rc "doctor exits 1" 1
	assert_contains "doctor: FAIL for the spawn check" "$OUT" \
		"FAIL  Claude Code can start child processes: the test crashed (SIGSEGV, status 139)"
	assert_not_contains "doctor does not claim that child processes work" "$OUT" "ok    Claude Code can start child processes"
fi
finish
