#!/data/data/com.termux/files/usr/bin/bash
# Drives `claude -p` against the host's mock Anthropic API (lib/mock_anthropic.py). Port of the research harness
# e2e/in-container.sh. Inputs via /out/env.sh: MOCK_URL (required); optional E2E_ARGS, E2E_PROMPT, E2E_TIMEOUT,
# E2E_LAUNCHER (default: `claude` from PATH = $PREFIX/bin/claude stub). Scenario files setup.sh/post.sh/prompt.txt
# were written into /out by the host. Phone env (TERMUX_VERSION + bionic LD_PRELOAD) comes from lib.sh.
. /t/container/lib.sh
section "e2e: claude -p against the mock API ($MOCK_URL)"
W=$HOME/e2e-work
mkdir -p "$W" && cd "$W" || exit 99
bootstrap_second_stage
if [ -s "$OUTD/setup.sh" ]; then
	bash -e "$OUTD/setup.sh" >"$OUTD/setup.log" 2>&1
	r=$?
	if [ "$r" = 0 ]; then ok "scenario setup"; else bad "scenario setup rc=$r"; show "$OUTD/setup.log"; fi
fi
PROMPT=${E2E_PROMPT:-$(cat "$OUTD/prompt.txt" 2>/dev/null)}
PROMPT=${PROMPT:-e2e}
export ANTHROPIC_BASE_URL=$MOCK_URL
# fake key; the mock never checks it. Never use real credentials in tests.
export ANTHROPIC_API_KEY=sk-ant-api03-mock-not-a-real-key-000000000000000000000000000000
unset ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN
export DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_ERROR_REPORTING=1
export SHELL=$P/bin/bash
LAUNCHER=${E2E_LAUNCHER:-claude}
ARGS=${E2E_ARGS:---output-format stream-json --verbose --dangerously-skip-permissions}
{
	echo "launcher: $LAUNCHER"; echo "args: $ARGS"; echo "prompt: $PROMPT"; echo "id: $(id)"; echo "cwd: $PWD"
	env | grep -E '^(ANTHROPIC_BASE_URL|DISABLE_|CLAUDE_|SHELL|LD_PRELOAD|PATH|TMPDIR|PREFIX|TERMUX|TZ)' | sort
} >"$OUTD/run-info.txt"
# shellcheck disable=SC2086 # word-splitting of launcher/args is intended
timeout -k 5 "${E2E_TIMEOUT:-240}" $LAUNCHER -p "$PROMPT" $ARGS >"$OUTD/claude.stdout" 2>"$OUTD/claude.stderr" </dev/null
RC=$?
echo "$RC" >"$OUTD/claude.rc"
if [ "$RC" = 0 ]; then ok "claude -p exit 0"; else bad "claude -p exit $RC"; tail -n 15 "$OUTD/claude.stderr" | sed 's/^/      | /'; fi
[ -s "$OUTD/post.sh" ] && bash "$OUTD/post.sh" >"$OUTD/post.log" 2>&1
finish
