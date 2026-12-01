#!/data/data/com.termux/files/usr/bin/bash
# T15 container side (driven from the host by lib/t15_tui.py through `docker exec -it`):
#   t15-tui.sh hold            keep the container alive (the detached main process)
#   t15-tui.sh prep            seed ~/.claude.json and settings so the TUI starts at the prompt (no onboarding, no
#                              API-key approval, no trust dialog; Bash allowed, permission mode "default")
#   t15-tui.sh run TAG [ARGS]  start the interactive TUI like a phone user: phone env, mock API, auto-updater and
#                              background traffic NOT disabled; debug log /out/TAG.debug.txt
#   t15-tui.sh have VERSION    exit 0 when versions/VERSION is a complete download (non-empty, executable)
#   t15-tui.sh snap            machine-readable state: sel=, pristine <v>, runnable <v>, stub <kind>, proc <pid> <exe>
#   t15-tui.sh cmd ARGS...     run a command non-interactively in the project dir, merged output
. /t/container/lib.sh
PROJ=$HOME/proj
sub=${1:-}
shift
case $sub in
hold)
	exec sleep "${1:-7200}"
	;;
prep)
	bootstrap_second_stage
	mkdir -p "$PROJ" "$HOME/.claude"
	printf 'needle-alpha\nhaystack\n' >"$PROJ/hay.txt"
	cur=$(current_version)
	c=$HOME/.claude.json
	{
		echo '{'
		echo "  \"hasCompletedOnboarding\": true, \"theme\": \"dark\", \"lastOnboardingVersion\": \"$cur\","
		echo '  "customApiKeyResponses": { "approved": ["00000000000000000000"], "rejected": [] },'
		echo "  \"projects\": { \"$PROJ\": { \"hasTrustDialogAccepted\": true, \"hasCompletedProjectOnboarding\": true, \"allowedTools\": [] } },"
		if [ -s "$c" ] && grep -q '^{' "$c"; then sed 1d "$c"; else echo '  "numStartups": 1'; echo '}'; fi
	} >"$c.new"
	mv "$c.new" "$c"
	echo '{ "permissions": { "allow": ["Bash"], "defaultMode": "default" } }' >"$HOME/.claude/settings.json"
	cat "$c" "$HOME/.claude/settings.json"
	;;
run)
	tag=$1
	shift
	ANTHROPIC_BASE_URL=$(cat /out/mock_url)
	export ANTHROPIC_BASE_URL ANTHROPIC_API_KEY=sk-ant-api03-mock-not-a-real-key-000000000000000000000000000000
	unset ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN DISABLE_AUTOUPDATER CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC
	export DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 SHELL=$P/bin/bash TERM=xterm-256color
	cd "$PROJ" || exit 1
	claude --debug-file "/out/$tag.debug.txt" "$@"
	;;
have)
	[ -f "$VERS/$1" ] && [ -s "$VERS/$1" ] && [ -x "$VERS/$1" ]
	;;
snap)
	echo "sel=$(selected)"
	for f in "$VERS"/[0-9]*; do [ -f "$f" ] && echo "pristine ${f##*/}"; done
	for f in "$RT"/[0-9]*; do [ -f "$f" ] && echo "runnable ${f##*/}"; done
	s=$HOME/.local/bin/claude
	if [ -L "$s" ]; then echo "stub symlink"; elif is_our_stub "$s"; then echo "stub ours"; elif [ -e "$s" ]; then echo "stub foreign"; else echo "stub missing"; fi
	for p in /proc/[0-9]*; do
		e=$(readlink "$p/exe" 2>/dev/null)
		case $e in *claude/versions*) echo "proc ${p##*/} $e" ;; esac
	done
	find "$HOME/.local/state/claude/locks" -mindepth 1 -maxdepth 1 -printf "lock %f\n" 2>/dev/null
	echo "last-update-result $(tr -d '\n' <"$HOME/.claude/.last-update-result.json" 2>/dev/null)"
	;;
cmd)
	cd "$PROJ" 2>/dev/null || cd "$HOME" || exit 1
	"$@" </dev/null 2>&1 | strip_ansi
	echo "[rc=${PIPESTATUS[0]}]"
	;;
*)
	echo "usage: t15-tui.sh hold|prep|run TAG|have VERSION|snap|cmd ARGS" >&2
	exit 2
	;;
esac
