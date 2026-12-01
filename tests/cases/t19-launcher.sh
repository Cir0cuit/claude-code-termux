# shellcheck shell=bash
register T19 "launcher robustness: future-dated selection, adopt SIGKILLed, BASH_ENV/BASHOPTS, POSIXLY_CORRECT, stray .bak" default
test_T19() {
	need_installed || return 1
	ctr_run -n launcher "$INSTALLED_IMAGE" t19-launcher.sh
}
