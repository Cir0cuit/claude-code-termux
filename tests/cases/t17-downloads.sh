# shellcheck shell=bash
register T17 "installer downloads: low storage (real df), corrupt zst, bad checksum, lock, stall, resume after drop / curl error / kill, hang-up and signals, channel; apt lock, dead apt mirror, mirror rotation" default
test_T17() {
	require_product || return 1
	need_base || return 1
	local rc=0
	hdr "download step (base snapshot, mirror faults)"
	ctr_run -n downloads -T /small:200m "$BASE_IMAGE" t17-downloads.sh || rc=1
	mirror_fault_clear
	hdr "package step (pristine image): apt lock message, dead apt mirror, mirror rotation"
	ensure_pristine "$ARCH" || { h_fail "fixture: pristine image unavailable"; return 1; }
	ctr_run -n apt "$(pristine_image "$ARCH")" t17-apt.sh || rc=1
	return $rc
}
