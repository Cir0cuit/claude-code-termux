# shellcheck shell=bash
register T05 "gate: crashing / truncated / wrong-version 'new versions' are marked bad, current keeps working, retry" default
test_T05() {
	need_installed || return 1
	ctr_run -n gate "$INSTALLED_IMAGE" t05-gate.sh
}
