#!/data/data/com.termux/files/usr/bin/bash
# T06: Claude's updater has just written a new version; N launches start at the same time (e.g. two terminals).
# All must succeed; exactly one runnable copy is made (at most one in-flight temp copy at any moment); no temp
# file or lock is left; the next launch runs the new version and the old copy is pruned.
. /t/container/lib.sh
OLDV=$(current_version) NEWV=$CCT_NEW N=${CCT_T06_N:-3}
[ "$OLDV" = "$NEWV" ] && NEWV=$CCT_OLD
section "setup: selected $OLDV, stage $NEWV as if Claude's updater wrote it"
check "stage versions/$NEWV" stage_version "$NEWV"
# watcher: max number of simultaneous in-flight copies of $NEWV
(
	max=0
	while [ ! -e "$OUTD/stop-watch" ]; do
		c=$(ls -a "$RT" 2>/dev/null | grep -c "^\.$NEWV\.")
		[ "$c" -gt "$max" ] && { max=$c; echo "$max" >"$OUTD/watch.max"; }
		sleep 0.05
	done
) &
WPID=$!
echo 0 >"$OUTD/watch.max"

section "$N simultaneous launches"
PIDS=()
for i in $(seq "$N"); do
	( claude --version </dev/null >"$OUTD/race$i.out" 2>"$OUTD/race$i.err"; echo $? >"$OUTD/race$i.rc" ) &
	PIDS+=($!)
done
wait "${PIDS[@]}"
touch "$OUTD/stop-watch"
wait "$WPID" 2>/dev/null
for i in $(seq "$N"); do
	assert_eq "launch $i exit 0" "$(cat "$OUTD/race$i.rc")" 0
	v=$(first_version "$(cat "$OUTD/race$i.out")")
	case $v in "$OLDV" | "$NEWV") ok "launch $i ran a valid version ($v)" ;; *) bad "launch $i printed '$(head -c 200 "$OUTD/race$i.out")'" ;; esac
	sed 's/^/      | /' "$OUTD/race$i.err" | head -5
done
wmax=$(cat "$OUTD/watch.max")
note "max simultaneous in-flight copies seen by the 50 ms watcher: $wmax"
if [ "$wmax" -le 1 ]; then ok "at most one in-flight copy at any time"; else bad "$wmax copies of $NEWV in flight at once"; fi
check "runnable copy of $NEWV made" test -x "$RT/$NEWV"
assert_eq "no temp files left" "$(leftover_tmp)" ""
check_not "lock released" test -e "$RT/.lock"
assert_eq ".selected = $NEWV" "$(selected)" "$NEWV"

section "next launch"
run_cap after claude --version
assert_contains "runs $NEWV" "$SOUT" "$NEWV (Claude Code)"
check_not "old runnable copy $OLDV pruned once unused" test -e "$RT/$OLDV"
assert_eq "exactly one runnable copy" "$(ls "$RT" | grep -cE '^[0-9]+\.[0-9]+\.[0-9]+')" 1
finish
