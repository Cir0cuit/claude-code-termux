# shellcheck shell=bash
register T11 "claude --bg: daemon self-spawn through ~/.local/bin/claude (F6) works" default
test_T11() {
	need_installed || return 1
	local rc
	mock_start "$TESTS_DIR/scenarios/bg-text.json" "$T_OUT/bg" || { h_fail "mock API did not start"; return 1; }
	ctr_run -n bg -e "MOCK_URL=$MOCK_URL" "$INSTALLED_IMAGE" t11-bg.sh
	rc=$?
	mock_stop
	return $rc
}
