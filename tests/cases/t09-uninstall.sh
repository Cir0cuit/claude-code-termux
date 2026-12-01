# shellcheck shell=bash
register T09 "uninstall / --purge leave no files of ours (also after killed runs), keep ~/.claude*, reinstall works" default
test_T09() {
	require_product || return 1
	need_base || return 1
	ctr_run -n uninstall "$BASE_IMAGE" t09-uninstall.sh
}
