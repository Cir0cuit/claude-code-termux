#!/data/data/com.termux/files/usr/bin/bash
# T19: launcher robustness (FIXES A3, A8, A12; LAU-1, LAU-3, LAU-4, LAU-6, UPD-3). Fake version binaries.
#   T-CLOCK   a selection dated in the future must not block the next update
#   T-LAUNCH  adopt SIGKILLed during the gate -> the same start still runs the selection; BASH_ENV / BASHOPTS from
#             the user's environment do not leak into stdout or break adoption; POSIXLY_CORRECT; a stray
#             RT/<ver>.bak keeps the fast path fork-free
#   DEV-3     persist.sys.timezone = GMT+hh:mm is not exported verbatim as TZ (opposite sign there)
. /t/container/lib.sh
if ! have_fakes; then
	skip "all launcher robustness checks need the fake binaries: ${CCT_FAKES_NOTE:-no fakes}"
	printf '# 0 checks, 0 failed\n'
	exit 3
fi
fast_path() { # NAME: the launcher does not call adopt
	run_cap "trace-$1" bash -x "$LIBEXEC/launcher" --version
	if grep -qE '/adopt( |$)' "$OUTD/trace-$1.err"; then bad "$1: launcher invoked adopt (see trace-$1.log)"; else ok "$1: launcher fast path (adopt not invoked)"; fi
}
# settle: one plain start adopts whatever an earlier (failed) section left pending, so each section starts clean
settle() { claude --version </dev/null >/dev/null 2>&1; CUR=$(selected); }
t=$(date +%s)
touch -d "@$((t - 1000))" "$VERS"/[0-9]* "$RT/.selected"

section "T-CLOCK: selection dated 3 days in the future, then an update arrives (UPD-3, A8)"
stage_fake good-93.0.1 93.0.1 "$((t - 100))"
run_cap k0 claude --version
assert_contains "runs 93.0.1" "$SOUT" "93.0.1 (Claude Code)"
touch -d '+3 days' "$VERS/93.0.1" "$RT/.selected"
stage_fake good-93.0.2 93.0.2
CLOCK_NOTE='claude: note: the selected version was dated in the future (device clock was wrong); corrected'
run_cap k1 claude --version
show "$LASTLOG" 5
assert_rc "start exits 0" 0
assert_contains "the update is adopted despite the future-dated selection" "$SOUT" "93.0.2 (Claude Code)"
assert_eq "note printed once" "$(grep -cxF "$CLOCK_NOTE" <<<"$SERR")" 1
assert_eq ".selected = 93.0.2" "$(selected)" "93.0.2"
future=$(find "$VERS" "$RT" -maxdepth 1 -newermt '+1 minute' 2>/dev/null)
assert_eq "nothing in versions/ is dated in the future any more" "$future" ""
run_cap k2 claude --version
assert_contains "next start runs 93.0.2" "$SOUT" "93.0.2 (Claude Code)"
assert_eq "next start is silent" "$SERR" ""
fast_path clock
stage_fake good-90.0.1 90.0.1
run_cap k3 claude --version
assert_contains "a later update is adopted as usual" "$SOUT" "90.0.1 (Claude Code)"
# independent of the outcome above: no future-dated file may influence the following sections
touch -d "@$((t - 500))" "$VERS"/[0-9]* "$RT/.selected"

section "T-LAUNCH: adopt killed with SIGKILL during the gate (LAU-1, A3)"
CUR=$(selected)
stage_fake hang 99.0.6
(CLAUDE_TERMUX_GATE_TIMEOUT=60 claude --version </dev/null >"$OUTD/kill.out" 2>"$OUTD/kill.err"; echo $? >"$OUTD/kill.rc") &
LPID=$!
# wait for the gate itself (not just the copy): only then do the gate's children exist that could hold the pipe
check "the gate of the hanging version is running" wait_gate 99.0.6
APIDS=$(pgrep -f "$LIBEXEC/adopt" | tr '\n' ' ')
note "SIGKILL to adopt: $APIDS"
# shellcheck disable=SC2086 # list of pids
[ -n "$APIDS" ] && kill -KILL $APIDS
k0=$SECONDS
for _ in $(seq 450); do [ -s "$OUTD/kill.rc" ] && break; sleep 0.2; done
note "the start returned $((SECONDS - k0)) s after adopt was killed (gate timeout 60 s)"
# the gate's children must not hold the launcher's pipe open: no waiting for the gate timeout after the kill
assert_lt "the start returns promptly after adopt was killed (seconds, gate timeout 60)" "$((SECONDS - k0))" 30
wait "$LPID" 2>/dev/null
sed 's/^/      | /' "$OUTD/kill.err" | head -5
assert_eq "the start exits 0" "$(cat "$OUTD/kill.rc" 2>/dev/null)" 0
assert_contains "and runs the selected version $CUR" "$(cat "$OUTD/kill.out")" "$CUR (Claude Code)"
assert_not_contains "no 'no runnable version' error" "$(cat "$OUTD/kill.err")" "no runnable Claude Code version"
pkill -KILL -f '\.99\.0\.6\.tmp\.' 2>/dev/null
rm -f "$VERS/99.0.6"
sleep 0.5
run_cap kill-after claude --version
assert_contains "next start runs $CUR" "$SOUT" "$CUR (Claude Code)"
run_cap kill-prune claude-termux prune
assert_eq "no temp files left after the next start" "$(leftover_tmp)" ""

section "T-LAUNCH: BASH_ENV that prints (LAU-3, A12)"
printf 'echo FROM-BASH_ENV\n' >"$HOME/benv.sh"
settle
run_cap benv-fast env BASH_ENV="$HOME/benv.sh" claude --version
assert_rc "fast path exits 0" 0
assert_eq "fast path: stdout is exactly the version line" "$SOUT" "$CUR (Claude Code)"
stage_fake good-93.0.3 93.0.3
run_cap benv-slow env BASH_ENV="$HOME/benv.sh" claude --version
show "$LASTLOG" 4
assert_rc "slow path exits 0" 0
assert_eq "slow path: stdout is exactly the version line (93.0.3 adopted)" "$SOUT" "93.0.3 (Claude Code)"
run_cap benv-env env BASH_ENV="$HOME/benv.sh" claude --env
assert_not_contains "claude's own output is clean" "$SOUT" "FROM-BASH_ENV"
check "Claude (and its children) still get the user's BASH_ENV" grep -qx "BASH_ENV=$HOME/benv.sh" <<<"$SOUT"
check_not "no internal variable leaks into Claude's environment" grep -q '^CCT_SAVED_BASH_ENV=' <<<"$SOUT"
settle
stage_fake good-90.0.3 90.0.3
run_cap bashopts env BASHOPTS=failglob:nullglob claude --version
show "$LASTLOG" 4
assert_rc "exported BASHOPTS=failglob:nullglob: start exits 0" 0
assert_eq "exported BASHOPTS: 90.0.3 adopted, stdout clean" "$SOUT" "90.0.3 (Claude Code)"

section "T-LAUNCH: POSIXLY_CORRECT=1 (LAU-4)"
settle
stage_fake good-90.0.2 90.0.2
run_cap posix env POSIXLY_CORRECT=1 claude --version
show "$LASTLOG" 4
assert_rc "start exits 0" 0
assert_contains "90.0.2 adopted under POSIXLY_CORRECT" "$SOUT" "90.0.2 (Claude Code)"
assert_not_contains "no 'disk full?' error" "$SERR" "disk full"
assert_eq ".selected = 90.0.2" "$(selected)" "90.0.2"

section "T-LAUNCH: a stray RT/<ver>.bak keeps the fast path (LAU-6)"
rm -f "$VERS/90.0.2" # still pending if the previous section failed
settle
cp "$RT/$CUR" "$RT/$CUR.bak"
run_cap bak claude --version
assert_contains "runs $CUR" "$SOUT" "$CUR (Claude Code)"
fast_path bak
if have_strace; then
	strace -f -e trace=process -o "$OUTD/bak.strace" env TZ=UTC claude --version </dev/null >"$OUTD/bak-strace.out" 2>&1
	n=$(grep -cE '(clone3?|v?fork)\(' "$OUTD/bak.strace")
	assert_eq "fast path with RT/$CUR.bak: no fork/clone (strace)" "$n" 0
else
	skip "fork count of the fast path (strace): $(is_qemu && echo "$QEMU_WHY" || echo 'strace not installed')"
fi
rm -f "$RT/$CUR.bak"

# DEV-3: Android reports a fixed offset as GMT+hh:mm, where "+" means east of Greenwich. In $TZ the same text
# means WEST, so the launcher must not pass it on: whole hours become Etc/GMT with the inverted sign.
section "TZ from a Java-style persist.sys.timezone (DEV-3)"
if [ -x /system/bin/getprop ] && [ "$(CCT_FAKE_TZ=GMT+03:00 /system/bin/getprop persist.sys.timezone 2>/dev/null)" = GMT+03:00 ]; then
	tz_seen() { env -u TZ CCT_FAKE_TZ="$1" claude --env </dev/null 2>/dev/null | sed -n 's/^TZ=//p'; }
	assert_eq "GMT+03:00 (UTC+3) -> TZ=Etc/GMT-3" "$(tz_seen GMT+03:00)" "Etc/GMT-3"
	assert_eq "GMT-05:00 (UTC-5) -> TZ=Etc/GMT+5" "$(tz_seen GMT-05:00)" "Etc/GMT+5"
	assert_eq "GMT+00:00 -> TZ=Etc/GMT" "$(tz_seen GMT+00:00)" "Etc/GMT"
	assert_eq "GMT+05:30 has no Olson name: TZ stays unset" "$(tz_seen GMT+05:30)" ""
	assert_eq "an Olson name is passed on unchanged" "$(tz_seen Asia/Kolkata)" "Asia/Kolkata"
	assert_eq "an inherited TZ is never replaced" "$(CCT_FAKE_TZ=GMT+03:00 TZ=America/New_York claude --env </dev/null 2>/dev/null | sed -n 's/^TZ=//p')" "America/New_York"
else
	skip "TZ mapping of GMT+hh:mm: no fake /system/bin/getprop (phone fs fixture off)"
fi
finish
