# shellcheck shell=bash
register T07 "self-heal: ~/.local/bin/claude symlink/deleted, glue link removed, dangling preload, glibc loader missing" default
test_T07() {
	need_installed || return 1
	ctr_run -n heal "$INSTALLED_IMAGE" t07-selfheal.sh
}
