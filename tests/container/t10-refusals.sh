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
mv -f "$P/bin/dpkg.cct-real" "$P/bin/dpkg"
check "dpkg restored" test "$(dpkg --print-architecture)" = "$CCT_ARCH_T"
finish
