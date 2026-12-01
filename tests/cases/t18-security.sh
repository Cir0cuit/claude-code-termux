# shellcheck shell=bash
register T18 "security: no project hooks run by the start-up check (hostile cwd); --purge keeps user dirs (XDG)" default
test_T18() {
	need_installed || return 1
	ctr_run -n security "$INSTALLED_IMAGE" t18-security.sh
}
