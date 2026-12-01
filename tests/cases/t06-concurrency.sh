# shellcheck shell=bash
register T06 "concurrency: simultaneous first launches after an update -> all succeed, one copy, no temp left" default
test_T06() {
	need_installed || return 1
	ctr_run -n race "$INSTALLED_IMAGE" t06-concurrency.sh
}
