#!/data/data/com.termux/files/usr/bin/bash
# T08: a running old-version Claude keeps its runnable copy through adoption/prune of a newer version (live
# sessions bake process.execPath into their shell snapshot, F4/DC11); the copy is pruned after the process exits.
. /t/container/lib.sh
OLDV=$(current_version) NEWV=$CCT_NEW
[ "$OLDV" = "$NEWV" ] && NEWV=$CCT_OLD
section "a long-running $OLDV process"
rm -f "$OUTD/release" "$OUTD/ready"
CCT_HOLD_RELEASE=$OUTD/release CCT_HOLD_READY=$OUTD/ready claude --settings "$(hook_settings hold)" --init-only </dev/null >"$OUTD/holder.out" 2>"$OUTD/holder.err" &
HPID=$!
for _ in $(seq 300); do [ -s "$OUTD/ready" ] && break; sleep 0.2; done
check "holder process started" test -s "$OUTD/ready"
CPID=$(cat "$OUTD/ready" 2>/dev/null)
if is_qemu; then
	# prune recognises a live copy by /proc/<pid>/exe, which is the qemu binary here: the in-use checks cannot hold
	skip "holder runs the runnable copy, in-use copy kept through adoption and prune ($QEMU_WHY)"
else
	assert_eq "holder runs the runnable copy" "$(readlink "/proc/$CPID/exe" 2>/dev/null)" "$RT/$OLDV"
fi

section "update to $NEWV while $OLDV runs"
check "stage versions/$NEWV" stage_version "$NEWV"
run_cap l1 claude --version
assert_contains "new launch runs $NEWV" "$SOUT" "$NEWV (Claude Code)"
is_qemu || check "in-use runnable copy $OLDV kept" test -x "$RT/$OLDV"
check_not "old pristine $OLDV pruned (not in use by path)" test -e "$VERS/$OLDV"
run_cap prune claude-termux prune
is_qemu || assert_contains "prune says that $OLDV is kept for a running session" "$OUT" "kept, a running session still uses it: $OLDV"
is_qemu || check "explicit prune keeps the in-use copy" test -x "$RT/$OLDV"
assert_eq "holder still alive" "$(kill -0 "$CPID" 2>/dev/null && echo yes)" yes

section "old process exits"
touch "$OUTD/release"
wait "$HPID"
assert_eq "holder exit 0" "$?" 0
run_cap l2 claude --version
assert_contains "runs $NEWV" "$SOUT" "$NEWV"
check_not "runnable copy $OLDV pruned after exit" test -e "$RT/$OLDV"
assert_eq "exactly one runnable copy" "$(ls "$RT" | grep -cE '^[0-9]+\.[0-9]+\.[0-9]+')" 1
finish
