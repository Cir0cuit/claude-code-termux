# shellcheck shell=bash
register T13 "aarch64 (qemu) smoke: T01 + T02 on the arm64 Termux image (slow)" extra network
test_T13() {
	if ! docker run --rm --platform linux/arm64 --entrypoint /system/bin/true "$(pristine_image aarch64)" >/dev/null 2>&1; then
		ensure_pristine aarch64 >/dev/null 2>&1
		docker run --rm --platform linux/arm64 --entrypoint /system/bin/true "$(pristine_image aarch64)" >/dev/null 2>&1 ||
			{ say "SKIP: cannot run arm64 containers (qemu binfmt missing?)"; return 3; }
	fi
	local ARCH=aarch64 rc=0 T_OUT_SAVE=$T_OUT
	T_OUT=$T_OUT_SAVE/T01; mkdir -p "$T_OUT"; hdr "T01 on aarch64"; test_T01 || rc=1
	T_OUT=$T_OUT_SAVE/T02; mkdir -p "$T_OUT"; hdr "T02 on aarch64"; test_T02 || rc=1
	T_OUT=$T_OUT_SAVE
	return $rc
}
