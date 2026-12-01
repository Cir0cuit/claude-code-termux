# shellcheck shell=bash
register T02 "claude update OLD -> latest via Claude's own updater; newer version adopted, old pruned (U6)" default network
test_T02() {
	need_installed || return 1
	ctr_run -n update "$INSTALLED_IMAGE" t02-update.sh
}
