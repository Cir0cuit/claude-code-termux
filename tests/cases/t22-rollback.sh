# shellcheck shell=bash
register T22 "claude-termux use NEW --yes and rollback --yes download through Claude's own updater (real release server)" default network
test_T22() {
	need_installed || return 1
	ctr_run -n rollback "$INSTALLED_IMAGE" t22-rollback.sh
}
