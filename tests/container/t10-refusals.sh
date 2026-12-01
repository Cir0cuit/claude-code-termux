#!/data/data/com.termux/files/usr/bin/bash
# T10 (uid 1000 part): Play-Store build (TERMUX_VERSION=googleplay*, termux.net apt source) and unsupported
# architectures (dpkg --print-architecture faked) must be refused with an explanation and leave nothing behind.
. /t/container/lib.sh
nothing_installed() {
	check_not "$1: nothing installed (libexec)" test -e "$LIBEXEC"
	check_not "$1: nothing installed (\$PREFIX/bin/claude)" test -e "$P/bin/claude"
}

section "Play-Store build: TERMUX_VERSION=googleplay.2025.10.05"
run_cap play1 env TERMUX_VERSION=googleplay.2025.10.05 bash /repo/install.sh "$CCT_OLD"
show "$LASTLOG" 6
assert_rc_nonzero "refused"
if grep -qiE 'play|f-droid|github' <<<"$OUT"; then ok "explains the Play-Store build / F-Droid alternative"; else bad "no Play-Store explanation"; fi
nothing_installed play1

section "Play-Store build: termux.net apt source"
mkdir -p "$P/etc/apt/sources.list.d"
echo "deb https://termux.net stable main" >"$P/etc/apt/sources.list.d/cct-test-termux-net.list"
run_cap play2 bash /repo/install.sh "$CCT_OLD"
show "$LASTLOG" 6
assert_rc_nonzero "refused"
if grep -qiE 'play|f-droid|github' <<<"$OUT"; then ok "explains the Play-Store build / F-Droid alternative"; else bad "no Play-Store explanation"; fi
rm -f "$P/etc/apt/sources.list.d/cct-test-termux-net.list"
nothing_installed play2

section "unsupported architectures (dpkg --print-architecture faked)"
mv "$P/bin/dpkg" "$P/bin/dpkg.cct-real"
cat >"$P/bin/dpkg" <<EOT
#!$P/bin/bash
for a; do [ "\$a" = --print-architecture ] && { echo "\${CCT_FAKE_ARCH:-arm}"; exit 0; }; done
exec "$P/bin/dpkg.cct-real" "\$@"
EOT
chmod 755 "$P/bin/dpkg"
for a in arm i686; do
	run_cap "arch-$a" env CCT_FAKE_ARCH=$a bash /repo/install.sh "$CCT_OLD"
	show "$LASTLOG" 6
	assert_rc_nonzero "$a refused"
	if grep -qiE '64-bit|64 bit|aarch64' <<<"$OUT"; then ok "$a: suggests the 64-bit Termux"; else bad "$a: no 64-bit hint"; fi
	nothing_installed "$a"
done
# DEV-4/A12: a 32-bit-only Android (ro.product.cpu.abilist64 empty) cannot run a 64-bit Termux at all
if [ -x /system/bin/getprop ]; then
	run_cap arch-arm-32only env CCT_FAKE_ARCH=arm CCT_FAKE_ABILIST64= bash /repo/install.sh "$CCT_OLD"
	show "$LASTLOG" 6
	assert_rc_nonzero "arm on a 32-bit-only Android refused"
	assert_contains "explains the 32-bit-only Android" "$OUT" \
		"this device runs a 32-bit-only Android; Claude Code has no 32-bit build and cannot run here (reinstalling Termux does not help)."
	assert_not_contains "does not send the user to the 64-bit Termux app" "$OUT" "install the 64-bit Termux"
	nothing_installed arm-32only
else
	skip "32-bit-only Android refusal: no /system/bin/getprop (phone fs fixture off)"
fi
mv -f "$P/bin/dpkg.cct-real" "$P/bin/dpkg"
check "dpkg restored" test "$(dpkg --print-architecture)" = "$CCT_ARCH_T"
finish
