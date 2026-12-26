# shellcheck shell=bash
register T20 "phone features: notify / awake (Claude's own plugin commands + hooks, driven by a real prompt), extra keys; undone by off and uninstall" default
test_T20() {
	need_installed || return 1
	local out=$T_OUT/phone rc=0
	mock_start "$TESTS_DIR/scenarios/bg-text.json" "$out" || return 1
	chmod -R a+rwX "$out"
	ctr_run -n phone -e "MOCK_URL=$MOCK_URL" "$INSTALLED_IMAGE" t20-phone.sh || rc=1
	mock_stop
	return $rc
}
