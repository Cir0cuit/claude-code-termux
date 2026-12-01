#!/data/data/com.termux/files/usr/bin/bash
# T09: install -> uninstall (keeps versions/) -> reinstall -> uninstall --purge -> reinstall.
# Compares a file manifest of $PREFIX and $HOME before the first install with the state after each uninstall:
# nothing of ours may be left; user data (~/.claude, ~/.claude.json) is never touched; glibc packages stay.
. /t/container/lib.sh
V=$CCT_OLD
manifest() { # everything except volatile dirs
	find "$P" "$HOME" -xdev \( -path "$P/tmp" -o -path "$P/var/cache" -o -path "$P/var/lib/apt" -o -path "$P/var/log" \
		-o -path "$P/var/run" -o -path "$HOME/.claude" -o -path "$HOME/libbak" \) -prune -o -print 2>/dev/null | sort
}
# allowed differences vs. the pre-install manifest (regex over the extra paths)
diff_extra() { comm -13 "$OUTD/before.txt" <(manifest) | grep -vE "$1" || true; }
diff_missing() { comm -23 "$OUTD/before.txt" <(manifest) || true; }
USERDATA="^$HOME/\.claude(\.json.*)?$"

section "pre-install state"
mkdir -p "$HOME/.claude"
echo "user-data" >"$HOME/.claude/user-file"
printf '{"cctTestUser":"keep-me"}\n' >"$HOME/.claude.json"
manifest >"$OUTD/before.txt"
note "$(wc -l <"$OUTD/before.txt") paths recorded"
UF=$(sha256sum "$HOME/.claude/user-file")

section "install $V"
install_product install1 "$V"
assert_rc "install.sh $V exits 0" 0
run_cap v1 claude --version
assert_contains "claude --version" "$SOUT" "$V"

section "claude-termux uninstall"
run_cap uninstall claude-termux uninstall
show "$LASTLOG" 15
assert_rc "uninstall exits 0" 0
check_not "\$PREFIX/bin/claude removed" test -e "$P/bin/claude"
check_not "~/.local/bin/claude removed" test -e "$HOME/.local/bin/claude"
check_not "\$PREFIX/bin/claude-termux removed" test -L "$P/bin/claude-termux"
check_not "libexec dir removed" test -e "$LIBEXEC"
check_not "runnable copies (versions/termux) removed" test -e "$RT"
check "pristine versions/$V kept (no --purge)" test -f "$VERS/$V"
assert_eq "~/.claude untouched" "$(sha256sum "$HOME/.claude/user-file")" "$UF"
check "~/.claude.json still has the user's data" grep -q '"cctTestUser"' "$HOME/.claude.json"
check "glibc package still installed" dpkg -s glibc
extra=$(diff_extra "$USERDATA|^$HOME/\.local(/bin|/share|/state|/share/claude|/state/claude.*)?$|^$VERS(/$V)?$|^$HOME/\.cache(/claude.*)?$")
assert_eq "no files of ours left behind" "$extra" ""
assert_eq "nothing that existed before was removed" "$(diff_missing)" ""

section "reinstall (pristine $V still on disk)"
g0=$(mirror_binary_gets)
install_product install2 "$V"
assert_rc "install.sh $V exits 0" 0
assert_eq "no download (pristine reused)" "$(mirror_binary_gets)" "$g0"
run_cap v2 claude --version
assert_contains "claude --version" "$SOUT" "$V"

section "claude-termux uninstall --purge"
run_cap purge claude-termux uninstall --purge
show "$LASTLOG" 15
assert_rc "uninstall --purge exits 0" 0
check_not "versions/ removed" test -e "$VERS"
check_not "~/.cache/claude removed" test -e "$HOME/.cache/claude"
check_not "~/.local/state/claude removed" test -e "$HOME/.local/state/claude"
assert_eq "~/.claude untouched" "$(sha256sum "$HOME/.claude/user-file")" "$UF"
check "~/.claude.json kept" grep -q '"cctTestUser"' "$HOME/.claude.json"
check "glibc package still installed" dpkg -s glibc
assert_contains "prints the apt remove hint" "$OUT" "apt"
extra=$(diff_extra "$USERDATA|^$HOME/\.local(/bin|/share|/state|/share/claude)?$|^$HOME/\.cache$")
assert_eq "no files of ours left behind" "$extra" ""
assert_eq "nothing that existed before was removed" "$(diff_missing)" ""

section "reinstall after purge"
g0=$(mirror_binary_gets)
install_product install3 "$V"
assert_rc "install.sh $V exits 0" 0
check "downloaded again" test "$(mirror_binary_gets)" -gt "$g0"
run_cap v3 claude --version
assert_contains "claude --version" "$SOUT" "$V (Claude Code)"
finish
