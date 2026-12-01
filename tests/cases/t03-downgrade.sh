# shellcheck shell=bash
register T03 "downgrade: install NEW, then 'claude install OLD' -> next launch runs OLD" default network
test_T03() {
	need_installed || return 1
	ctr_run -n downgrade "$INSTALLED_IMAGE" t03-downgrade.sh
}
