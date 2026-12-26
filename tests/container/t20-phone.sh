#!/data/data/com.termux/files/usr/bin/bash
# T20: the optional phone features. termux-notification, termux-wake-lock and friends are stand-ins that log their
# calls (the container has no Android services); Claude, its plugin commands and its hooks are the real ones, a real
# prompt runs against the mock API.
. /t/container/lib.sh
CALLS=$OUTD/calls
PLUGIN=phone@claude-code-termux
HOOK=$LIBEXEC/phone-hook
STATE=$P/tmp/claude-code-termux-phone
SETTINGS=$HOME/.claude/settings.json
: >"$CALLS"
stand_in() { # NAME [BODY]
	rm -f "$P/bin/$1"
	printf '#!%s/bin/sh\necho "%s $*" >>%s\n%s\n' "$P" "$1" "$CALLS" "${2:-}" >"$P/bin/$1"
	chmod 755 "$P/bin/$1"
}
calls() { cat "$CALLS"; }
# the hook's slow part runs detached
wait_call() { for _ in $(seq 200); do grep -qF -- "$1" "$CALLS" && return 0; sleep 0.1; done; return 1; }
wait_released() { for _ in $(seq 200); do [ -e "$STATE/held" ] || return 0; sleep 0.1; done; return 1; }
export ANTHROPIC_BASE_URL=$MOCK_URL
export ANTHROPIC_API_KEY=sk-ant-api03-mock-not-a-real-key-000000000000000000000000000000
export DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_ERROR_REPORTING=1
stand_in termux-wake-lock
stand_in termux-wake-unlock
stand_in termux-reload-settings
mkdir -p "$HOME/.claude" "$HOME/my \"project"
echo '{"model": "opus", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "true"}]}]}}' >"$SETTINGS"

section "off by default"
run_cap st0 claude-termux status
assert_contains "status: all off" "$OUT" "Phone: notifications off, keep-awake off, extra keys off"
run_cap n0 claude-termux notify
assert_rc "notify without an argument exits 0" 0
assert_contains "and says off" "$OUT" "notifications are off"

section "notify on without Termux:API explains what to install and changes nothing"
sum=$(sha256sum <"$SETTINGS")
run_cap n1 claude-termux notify on
assert_rc "exit 1" 1
assert_contains "names the app and the package" "$OUT" "Termux:API" "pkg install termux-api"
assert_eq "Claude's settings unchanged" "$(sha256sum <"$SETTINGS")" "$sum"
stand_in termux-notification "exit 1"
run_cap n2 claude-termux notify on
assert_rc "an app that does not answer: exit 1" 1
assert_contains "says so" "$OUT" "the Termux:API app does not answer"
assert_eq "Claude's settings still unchanged" "$(sha256sum <"$SETTINGS")" "$sum"

section "notify on 0, awake on"
stand_in termux-notification
stand_in termux-notification-remove
run_cap n3 claude-termux notify on 0
show "$LASTLOG" 6
assert_rc "notify on exits 0" 0
assert_contains "a test notification was sent" "$(calls)" "termux-notification --id claude-termux-test"
assert_contains "the plugin is enabled in Claude's settings" "$(cat "$SETTINGS")" "\"$PLUGIN\": true"
assert_contains "the user's own settings are still there" "$(cat "$SETTINGS")" '"model"' '"command": "true"'
run_cap n4 claude-termux awake on
assert_rc "awake on exits 0" 0
run_cap st1 claude-termux status
assert_contains "status: on" "$OUT" "Phone: notifications on, keep-awake on, extra keys off"

section "a real prompt: wake lock while Claude works, notification at the end"
: >"$CALLS"
cd "$HOME/my \"project" || exit 99
run_cap prompt claude -p 'say hi'
show "$LASTLOG" 6
cd "$HOME" || exit 99
assert_rc "claude -p exits 0" 0
assert_contains "it answers" "$SOUT" "Hello from the mock API"
assert_eq "nothing of ours on stderr" "$(grep -i 'phone\|hook' <<<"$SERR")" ""
check "the wake lock was asked for" wait_call termux-wake-lock
check "the end of the turn is notified" wait_call 'Finished after'
assert_contains "with the project's name; a tap opens Termux" "$(calls)" 'Claude Code: my "project' "am start --user 0 -n com.termux/com.termux.app.TermuxActivity"
# taking and releasing can fall together in so short a turn; what counts is that nothing stays held
check "the wake lock is not held afterwards" wait_released
assert_eq "locks and unlocks are balanced" "$(grep -c '^termux-wake-lock' "$CALLS")" "$(grep -c '^termux-wake-unlock' "$CALLS")"
assert_eq "no turn file left" "$(ls "$STATE" | grep '^turn')" ""

section "the hook by itself: two sessions share one wake lock"
fire() { printf '{"session_id":"%s","transcript_path":"/x","cwd":"/home/p%s","hook_event_name":"%s"%s}' "$2" "$2" "$1" "${3:-}" | "$HOOK" "$1"; }
: >"$CALLS"
# (not in a command substitution: the hook takes its parent for Claude, and that subshell would be gone at once)
{ fire UserPromptSubmit s1 ',"prompt":"\"message\":\"no\""'; fire UserPromptSubmit s2; } >"$OUTD/fire.out" 2>&1
assert_eq "it prints nothing (the output of this hook becomes context)" "$(cat "$OUTD/fire.out")" ""
check "the lock is taken" wait_call termux-wake-lock
fire Stop s1
sleep 1
assert_not_contains "s2 still works: not released" "$(calls)" "termux-wake-unlock"
fire Interrupt s2
check "released after the last one" wait_call termux-wake-unlock
wait_released
assert_eq "one lock, one unlock" "$(grep -c termux-wake "$CALLS")" 2

section "messages: decoded, one line, nothing executed"
: >"$CALLS"
fire Notification s3 ',"message":"Claude needs\nyour \"permission\" to use $(touch /out/pwned) \u00e9 C:\\\\new","notification_type":"permission_prompt"'
check "Notification is shown" wait_call 'Claude needs your "permission" to use $(touch /out/pwned) é C:\new'
check_not "text is never run" test -e "$OUTD/pwned"
fire UserPromptSubmit s3
check "the next prompt removes it" wait_call "termux-notification-remove claude-s3"
fire SessionEnd s3
check "the end of a session releases the lock" wait_released

section "a Claude that was killed does not keep the lock"
: >"$CALLS"
sleep 300 &
SP=$!
fire UserPromptSubmit s4
check "taken" wait_call termux-wake-lock
printf '%s\n%s\n%s\n' 1 "$SP" 12345 >"$STATE/turn.s4" # that pid exists, but it is another process
"$HOOK" --sync-wake </dev/null
assert_contains "released" "$(calls)" "termux-wake-unlock"
kill "$SP"

section "garbage on stdin"
for s in '' '{' '{"session_id":"../../x"}' "$(head -c 200000 /dev/zero | tr '\0' a)"; do
	printf '%s' "$s" | "$HOOK" Stop >"$OUTD/g.out" 2>&1
	assert_eq "input of ${#s} bytes: exit 0, silent" "$?$(cat "$OUTD/g.out")" 0
done

section "a short turn is not notified"
run_cap n5 claude-termux notify on 30
: >"$CALLS"
fire UserPromptSubmit s5
fire Stop s5
sleep 1
assert_not_contains "no notification" "$(calls)" "termux-notification --id claude-s5"

section "extra keys"
TP=$HOME/.termux/termux.properties
rm -rf "$HOME/.termux" "$HOME/.config/termux"
run_cap k1 claude-termux keys on
assert_rc "keys on exits 0" 0
assert_contains "Shift+Tab is there" "$(cat "$TP")" "macro:'SHIFT TAB'" "macro:'CTRL j'"
assert_contains "Termux reloads" "$(calls)" "termux-reload-settings"
run_cap k2 claude-termux keys off
check_not "off removes the file that keys on created" test -e "$TP"
printf 'bell-character = ignore\nextra-keys = [[ESC]]' >"$TP" # the last line has no newline
run_cap k3 claude-termux keys on
run_cap k3b claude-termux keys on
assert_eq "one block, also after a second on" "$(grep -c '^extra-keys = ' "$TP")" 2
assert_eq "the user's line is intact" "$(sed -n 2p "$TP")" "extra-keys = [[ESC]]"
assert_contains "the last assignment is ours" "$(grep '^extra-keys' "$TP" | tail -n1)" "SHIFT TAB"
run_cap k4 claude-termux status
assert_contains "status: extra keys on" "$OUT" "extra keys on"
run_cap k5 claude-termux keys off
assert_eq "off gives the old file back" "$(cat "$TP")" "$(printf 'bell-character = ignore\nextra-keys = [[ESC]]')"
rm -f "$TP" && ln -s "$HOME/dotfiles/termux.properties" "$TP"
run_cap k6 claude-termux keys on
check "a symlink, which the app ignores, is left alone" test -L "$TP"
check "the second place is used" grep -q "SHIFT TAB" "$HOME/.config/termux/termux.properties"

section "off again"
run_cap o1 claude-termux notify off
run_cap o2 claude-termux awake off
assert_rc "exits 0" 0
assert_not_contains "the plugin is gone from Claude's settings" "$(cat "$SETTINGS")" "$PLUGIN" "claude-code-termux"
assert_contains "the user's own settings are still there" "$(cat "$SETTINGS")" '"model"' '"command": "true"'

section "uninstall while everything is on"
run_cap u1 claude-termux notify on
run_cap u2 claude-termux awake on
run_cap u3 claude-termux uninstall
show "$LASTLOG" 12
assert_rc "uninstall exits 0" 0
assert_not_contains "Claude's settings are clean" "$(cat "$SETTINGS")" "claude-code-termux"
assert_contains "the user's own settings are still there" "$(cat "$SETTINGS")" '"model"' '"command": "true"'
check_not "the extra keys are gone" test -e "$HOME/.config/termux/termux.properties"
check_not "no state left" test -e "$STATE"
check_not "no libexec left" test -e "$LIBEXEC"
finish
