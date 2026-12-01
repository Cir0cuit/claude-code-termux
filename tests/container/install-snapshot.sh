#!/data/data/com.termux/files/usr/bin/bash
# Builds the per-run "installed" snapshot: base snapshot + install.sh $CCT_OLD from the local mirror.
. /t/container/lib.sh
section "installed snapshot: install.sh $CCT_OLD"
install_product install "$CCT_OLD"
show "$LASTLOG" 40
assert_rc "install.sh $CCT_OLD exits 0" 0
run_cap version claude --version
assert_contains "claude --version = $CCT_OLD" "$SOUT" "$CCT_OLD"
finish
