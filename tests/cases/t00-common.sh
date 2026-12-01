# shellcheck shell=bash
# Shared host-side helpers for the test cases (sourced by run.sh; file name sorts first).

# run_e2e SUFFIX IMAGE SCENARIO [ctr_run options...] -- [K=V env for the container...]
# Starts the mock Anthropic API for SCENARIO, runs container/e2e.sh (claude -p against the mock) and asserts the
# result with lib/check.py. Output dir: $T_OUT/SUFFIX. Returns 0 if check.py passes.
run_e2e() {
	local suffix=$1 image=$2 scen=$3 rc
	shift 3
	local -a copts=()
	while [ $# -gt 0 ] && [ "$1" != -- ]; do copts+=("$1"); shift; done
	[ "${1:-}" = -- ] && shift
	local -a envs=()
	local kv
	for kv in "$@"; do envs+=(-e "$kv"); done
	mock_start "$scen" "$T_OUT/$suffix" || { h_fail "mock API did not start"; return 1; }
	ctr_run -n "$suffix" "${copts[@]}" -e "MOCK_URL=$MOCK_URL" "${envs[@]}" "$image" e2e.sh
	rc=$?
	mock_stop
	say "--- check.py $T_OUT/$suffix"
	if python3 -I "$TESTS_DIR/lib/check.py" "$T_OUT/$suffix"; then h_ok "e2e $suffix: all scripted tool calls passed"; else
		h_fail "e2e $suffix: check.py failed (see $T_OUT/$suffix)"
		rc=1
	fi
	return "$rc"
}

need_installed() { ensure_installed_image "$ARCH" || { h_fail "fixture: installed snapshot unavailable"; return 1; }; }
need_base() { ensure_base_image "$ARCH" || { h_fail "fixture: base snapshot unavailable"; return 1; }; }
