#!/data/data/com.termux/files/usr/bin/bash
# T11: `claude --bg` starts the on-demand daemon by exec'ing ~/.local/bin/claude (F6, DC4). With our stub there
# the daemon must come up and run the runnable copy. Uses the mock API; strace records the execve chain.
. /t/container/lib.sh
export ANTHROPIC_BASE_URL=$MOCK_URL ANTHROPIC_API_KEY=sk-ant-api03-mock-not-a-real-key-000000000000000000000000000000
export DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 SHELL=$P/bin/bash
bootstrap_second_stage
CUR=$(current_version)
mkdir -p "$HOME/proj"
cd "$HOME/proj" || exit 99
[ -f "$HOME/.claude.json" ] && cp "$HOME/.claude.json" "$OUTD/claude.json.orig"
cat >"$HOME/.claude.json" <<EOJ
{ "installMethod": "native", "autoUpdates": false, "autoUpdatesProtectedForNative": true,
  "hasCompletedOnboarding": true, "theme": "dark", "lastOnboardingVersion": "$CUR",
  "customApiKeyResponses": { "approved": ["00000000000000000000"], "rejected": [] },
  "projects": { "$HOME/proj": { "hasTrustDialogAccepted": true, "hasCompletedProjectOnboarding": true, "allowedTools": [] } } }
EOJ
section "claude --bg"
TRACE=()
if have_strace; then
	TRACE=(strace -f -s 300 -e trace=execve -o "$OUTD/bg.strace")
elif is_qemu; then
	# T-QEMU: no strace (ptrace is not implemented) and /proc/<pid>/exe is qemu: assert through `claude daemon status`
	skip "daemon exec'ed through ~/.local/bin/claude (strace) and daemon /proc/<pid>/exe + environ checks ($QEMU_WHY)"
fi
"${TRACE[@]}" claude --bg "say hi" </dev/null >"$OUTD/bg.out" 2>&1 &
SPID=$!
for _ in $(seq 120); do grep -q 'backgrounded' "$OUTD/bg.out" 2>/dev/null && break; sleep 0.5; done
sed 's/^/      | /' "$OUTD/bg.out" | head -10
check "claude --bg reports a backgrounded session" grep -q 'backgrounded' "$OUTD/bg.out"
DPID=
is_qemu || for _ in $(seq 60); do
	for p in $(pgrep -f 'daemon run' 2>/dev/null); do
		[ "$(readlink "/proc/$p/exe" 2>/dev/null)" = "$RT/$CUR" ] && DPID=$p
	done
	[ -n "$DPID" ] && break
	sleep 0.5
done
is_qemu || check "daemon process runs the runnable copy ($RT/$CUR)" test -n "$DPID"
if [ -n "$DPID" ]; then
	DENV=$(tr '\0' '\n' <"/proc/$DPID/environ" 2>/dev/null)
	assert_contains "daemon has the dual preload" "$DENV" "LD_PRELOAD=$LIBEXEC/preload/\$LIB/libtermux-exec.so"
fi
# Under qemu `claude daemon status` reports its own process as "not running" (it identifies it through /proc, where
# every guest process is the qemu binary), so there the control socket and the worker count are what can be asserted.
daemon_up() { if is_qemu; then has "$OUT" "control.sock: reachable"; else ! has "$OUT" "not running"; fi; }
for _ in $(seq 15); do # the daemon may need a moment (much longer under qemu)
	run_cap status timeout 60 claude daemon status
	daemon_up && break
	sleep 2
done
show "$LASTLOG" 8
assert_contains "claude daemon status: running" "$OUT" "running"
if is_qemu; then
	skip "claude daemon status: not 'not running' (the daemon finds its own process through /proc/<pid>/exe; $QEMU_WHY)"
	assert_contains "claude daemon status: control socket reachable" "$OUT" "control.sock: reachable"
	check "claude daemon status: a background worker is running" grep -qE 'bg workers: +[1-9][0-9]* running' <<<"$OUT"
else
	assert_not_contains "claude daemon status: not 'not running'" "$OUT" "not running"
fi
if [ ${#TRACE[@]} -gt 0 ]; then
	sleep 2
	if grep -a "execve(\"$HOME/.local/bin/claude\"" "$OUTD/bg.strace" | grep -a '"daemon", "run"' | grep -qa ' = 0'; then
		ok "daemon spawned through ~/.local/bin/claude (F6)"
	else bad "no successful execve of ~/.local/bin/claude daemon run in bg.strace"; fi
	failed=$(grep -a 'execve(' "$OUTD/bg.strace" | grep -a -E 'claude|versions' | grep -a ' = -1' | head -3)
	assert_eq "no failed execve of claude paths" "$failed" ""
elif ! is_qemu; then
	note "strace not available: spawn path not traced"
fi
run_cap stop timeout 60 claude daemon stop --any
show "$LASTLOG" 4
for _ in $(seq 40); do [ -z "$DPID" ] || ! kill -0 "$DPID" 2>/dev/null && break; sleep 0.5; done
check_not "daemon stopped" kill -0 "${DPID:-999999}"
for _ in 1 2 3 4 5 6 7 8; do
	run_cap status2 timeout 60 claude daemon status
	daemon_up || break
	sleep 2
done
assert_contains "claude daemon status after stop: not running" "$OUT" "not running"
is_qemu && assert_contains "claude daemon status after stop: control socket gone" "$OUT" "control.sock: unreachable"
kill "$SPID" 2>/dev/null
wait "$SPID" 2>/dev/null
finish
