# shellcheck shell=bash
register T01 "install from a pristine image: layout, claude --version, doctor 'Running: native', idempotent re-run" default upstream
test_T01() {
	require_product || return 1
	ensure_pristine "$ARCH" || { h_fail "cannot pull $(pristine_image "$ARCH")"; return 1; }
	ctr_run -n pristine "$(pristine_image "$ARCH")" t01-install.sh
}
