#!/data/data/com.termux/files/usr/bin/bash
# T03: from NEW, `claude install OLD` (Claude's own installer command, explicit downgrade) -> next launch runs OLD.
. /t/container/lib.sh
OLDV=$CCT_OLD NEWV=$CCT_NEW
section "install.sh $NEWV (local mirror) over the $OLDV install"
install_product install "$NEWV"
show "$LASTLOG" 12
assert_rc "install.sh $NEWV exits 0" 0
run_cap v1 claude --version
assert_contains "claude --version = $NEWV" "$SOUT" "$NEWV (Claude Code)"
assert_eq ".selected = $NEWV" "$(selected)" "$NEWV"
check_not "old pristine $OLDV pruned" test -e "$VERS/$OLDV"
check_not "old runnable copy $OLDV pruned" test -e "$RT/$OLDV"

section "claude install $OLDV (downgrade through Claude's updater; network)"
run_cap install-old timeout 1200 claude install "$OLDV"
show "$LASTLOG" 15
assert_rc "claude install $OLDV exits 0" 0
check "pristine versions/$OLDV written by Claude" test -f "$VERS/$OLDV"

section "next launch runs $OLDV"
run_cap v2 claude --version
show "$LASTLOG" 5
assert_rc "claude --version exits 0" 0
assert_contains "claude --version = $OLDV" "$SOUT" "$OLDV (Claude Code)"
assert_eq ".selected = $OLDV" "$(selected)" "$OLDV"
check "runnable copy $OLDV" test -x "$RT/$OLDV"
check_not "runnable copy $NEWV pruned" test -e "$RT/$NEWV"
check_not "pristine $NEWV (older than the selection) pruned" test -e "$VERS/$NEWV"
assert_eq "no temp files left" "$(leftover_tmp)" ""
run_cap v3 claude --version
assert_contains "the downgrade sticks" "$SOUT" "$OLDV (Claude Code)"
finish
