#!/data/data/com.termux/files/usr/bin/bash
# T10 (root part): install.sh run as uid 0 must refuse (E2) and leave nothing behind.
. /t/container/lib.sh
section "install.sh as uid $(id -u)"
check "running as root" test "$(id -u)" = 0
install_product install-root "$CCT_OLD"
show "$LASTLOG" 8
assert_rc_nonzero "install.sh refuses as root"
if grep -qi 'root' <<<"$OUT"; then ok "refusal mentions root"; else bad "refusal does not mention root"; fi
check_not "nothing installed (libexec)" test -e "$LIBEXEC"
check_not "nothing installed (\$PREFIX/bin/claude)" test -e "$P/bin/claude"
finish
