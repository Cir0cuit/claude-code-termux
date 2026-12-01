# shellcheck shell=bash
register T12 "emulated Android 14 app seccomp (arm64-equivalent, hard links EACCES): install + default-arguments e2e" default
test_T12() {
	require_product || return 1
	local rc=0 prof=${CCT_TEST_SECCOMP:-$TESTS_DIR/seccomp/android14-arm64eq-nolink.json}
	[ -f "$prof" ] || { h_fail "seccomp profile $prof missing"; return 1; }
	say "seccomp profile: $prof"
	need_base || return 1
	hdr "install + basic commands under seccomp"
	ctr_run -n install -s "$prof" "$BASE_IMAGE" t12-seccomp.sh || rc=1
	need_installed || return 1
	hdr "default-arguments e2e under seccomp"
	run_e2e e2e "$INSTALLED_IMAGE" "$TESTS_DIR/scenarios/default-search.json" -s "$prof" || rc=1
	t04_post_checks "$T_OUT/e2e" || rc=1
	return $rc
}
