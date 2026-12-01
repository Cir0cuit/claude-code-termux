# shellcheck shell=bash
register T16 "pinning: claude-termux use/unpin = explicit visible pin; waiting version kept, pin note, UPD-2, damaged marker, concurrent starts" default
test_T16() {
	need_installed || return 1
	ctr_run -n pin "$INSTALLED_IMAGE" t16-pin.sh
}
