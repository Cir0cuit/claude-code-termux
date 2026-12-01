# shellcheck shell=bash
register T15 "interactive TUI: background auto-update from the real server, restart adopts, old session keeps working (opt-in)" extra network
# Needs the Python module pyte on the host (not vendored) and the real release server (~400 MB download).
test_T15() {
	local py=${CCT_TEST_PYTHON:-python3} rc
	if ! "$py" -c 'import pyte' 2>/dev/null; then
		say "SKIP: T15 needs the Python module pyte on the host: pip install pyte (or set PYTHONPATH / CCT_TEST_PYTHON)"
		return 3
	fi
	need_installed || return 1
	ctr_run -D -n tui "$INSTALLED_IMAGE" t15-tui.sh hold || { h_fail "cannot start the T15 container"; return 1; }
	local c=$LAST_CTR
	# the driver must import pyte from the user's environment, so no -I here (it only runs files from tests/lib)
	PYTHONDONTWRITEBYTECODE=1 "$py" "$TESTS_DIR/lib/t15_tui.py" --container "$c" --outdir "$T_OUT/tui" --old "$OLD" --new "$NEW" --gw "$GW"
	rc=$?
	[ "$KEEP" = 1 ] || docker rm -f "$c" >/dev/null 2>&1
	return $rc
}
