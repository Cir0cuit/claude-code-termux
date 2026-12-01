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
command -v strace >/dev/null && TRACE=(strace -f -s 300 -e trace=execve -o "$OUTD/bg.strace")
"${TRACE[@]}" claude --bg "say hi" </dev/null >"$OUTD/bg.out" 2>&1 &
SPID=$!
for _ in $(seq 120); do grep -q 'backgrounded' "$OUTD/bg.out" 2>/dev/null && break; sleep 0.5; done
sed 's/^/      | /' "$OUTD/bg.out" | head -10
check "claude --bg reports a backgrounded session" grep -q 'backgrounded' "$OUTD/bg.out"
DPID=
for _ in $(seq 60); do
	for p in $(pgrep -f 'daemon run' 2>/dev/null); do
		[ "$(readlink "/proc/$p/exe" 2>/dev/null)" = "$RT/$CUR" ] && DPID=$p
	done
	[ -n "$DPID" ] && break
	sleep 0.5
done
check "daemon process runs the runnable copy ($RT/$CUR)" test -n "$DPID"
if [ -n "$DPID" ]; then
	DENV=$(tr '\0' '\n' <"/proc/$DPID/environ" 2>/dev/null)
	assert_contains "daemon has the dual preload" "$DENV" "LD_PRELOAD=$LIBEXEC/preload/\$LIB/libtermux-exec.so"
fi
run_cap status timeout 60 claude daemon status
show "$LASTLOG" 8
assert_contains "claude daemon status: running" "$OUT" "running"
assert_not_contains "claude daemon status: not 'not running'" "$OUT" "not running"
if [ ${#TRACE[@]} -gt 0 ]; then
	sleep 2
	if grep -a "execve(\"$HOME/.local/bin/claude\"" "$OUTD/bg.strace" | grep -a '"daemon", "run"' | grep -qa ' = 0'; then
		ok "daemon spawned through ~/.local/bin/claude (F6)"
	else bad "no successful execve of ~/.local/bin/claude daemon run in bg.strace"; fi
	failed=$(grep -a 'execve(' "$OUTD/bg.strace" | grep -a -E 'claude|versions' | grep -a ' = -1' | head -3)
	assert_eq "no failed execve of claude paths" "$failed" ""
else
	note "strace not available: spawn path not traced"
fi
run_cap stop timeout 60 claude daemon stop --any
show "$LASTLOG" 4
for _ in $(seq 40); do [ -z "$DPID" ] || ! kill -0 "$DPID" 2>/dev/null && break; sleep 0.5; done
check_not "daemon stopped" kill -0 "${DPID:-999999}"
kill "$SPID" 2>/dev/null
wait "$SPID" 2>/dev/null
finish
