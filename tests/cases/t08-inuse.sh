# shellcheck shell=bash
register T08 "in-use protection: a running old version keeps its runnable copy through prune; pruned after exit" default
test_T08() {
	need_installed || return 1
	ctr_run -n inuse "$INSTALLED_IMAGE" t08-inuse.sh
}
