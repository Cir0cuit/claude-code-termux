# shellcheck shell=bash
register T14 "curl | bash: piped installer works (install, --version, --help, self-update); tools/build.sh --check" default
test_T14() {
	require_product || return 1
	local rc=0
	hdr "tools/build.sh --check (host)"
	if [ -f "$REPO_DIR/tools/build.sh" ]; then
		if (cd "$REPO_DIR" && bash tools/build.sh --check) >"$T_OUT/build-check.log" 2>&1; then h_ok "tools/build.sh --check passes"; else
			h_fail "tools/build.sh --check fails (install.sh stale?)"; sed 's/^/      | /' "$T_OUT/build-check.log" | tail -10; rc=1
		fi
	else
		h_fail "tools/build.sh missing"; rc=1
	fi
	h_check "install.sh passes bash -n" bash -n "$REPO_DIR/install.sh"
	need_base || return 1
	hdr "piped installer in Termux"
	ctr_run -n pipe "$BASE_IMAGE" t14-curlbash.sh || rc=1
	return $rc
}
