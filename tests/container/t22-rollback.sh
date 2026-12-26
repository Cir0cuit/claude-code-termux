#!/data/data/com.termux/files/usr/bin/bash
# T22: `use` and `rollback` fetch a version that is not on the device through `claude install` (Claude's own updater,
# real release server) and then pin it.
. /t/container/lib.sh
A=$(selected)
B=$CCT_NEW
section "use $B --yes ($A is installed)"
run_cap use claude-termux use "$B" --yes
show "$LASTLOG" 8
assert_rc "exit 0" 0
assert_contains "downloads with Claude's updater, then pins" "$OUT" "downloading Claude Code $B with Claude's updater" "now using Claude Code $B (pinned)"
run_cap v1 claude --version
assert_contains "runs $B" "$SOUT" "$B (Claude Code)"
check_not "$A was pruned" test -e "$VERS/$A"

section "rollback --yes: $A is downloaded again"
run_cap rb claude-termux rollback --yes
show "$LASTLOG" 8
assert_rc "exit 0" 0
assert_contains "says what it does" "$OUT" "going back from Claude Code $B to $A" "now using Claude Code $A (pinned)"
assert_not_contains "no contradicting pin note" "$OUT" "updates are downloaded but not used"
run_cap v2 claude --version
assert_contains "runs $A" "$SOUT" "$A (Claude Code)"
assert_eq "$A is byte-identical to the release" "$(sha256sum <"$VERS/$A" | cut -d' ' -f1)" "$(manifest_checksum "$A" "$CCT_PLATFORM_T")"

section "a version that does not exist"
run_cap no claude-termux use 2.1.1 --yes
assert_rc "exit 1" 1
assert_eq "still $A" "$(selected)" "$A"
finish
