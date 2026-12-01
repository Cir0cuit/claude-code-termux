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

# NEW-6: what killed runs leave behind. Nothing ever cleans $PREFIX/tmp on Android, so uninstall removes what is
# recognisably ours there (and the stolen-lock directory in ~/.claude/downloads) - and nothing else. INS-4: the
# same for the partial downloads of an interrupted 0.1.0 installer.
section "claude-termux uninstall --purge (with the leftovers of killed runs, NEW-6)"
TMPB=${TMPDIR:-$P/tmp}
DL=$HOME/.claude/downloads
# LEGACY: partial downloads in the naming of claude-code-termux 0.1.0, claude-<ver>-<platform>.<pid>[.zst]. Its
# installer left them behind when the session was closed or it was killed, and an upgrade does not look for them.
LEGACY=$DL/claude-$V-$CCT_PLATFORM_T
OURS=("$TMPB/claude-code-termux.AbCdEf" "$TMPB/claude-code-termux.EmPtY1" "$TMPB/claude-gate.999999.abcdef"
	"$TMPB/claude-doctor.abcdef" "$TMPB/claude-code-termux-installer.abcdef" "$DL/cct.lock.stale.999999" "$DL/cct.lock"
	"$LEGACY.999999" "$LEGACY.999998.zst")
mkdir -p "$TMPB/claude-code-termux.AbCdEf" "$TMPB/claude-code-termux.EmPtY1" "$TMPB/claude-gate.999999.abcdef/home" \
	"$TMPB/claude-doctor.abcdef" "$DL/cct.lock.stale.999999" "$DL/cct.lock"
# a stage directory holds the embedded files; one that was killed right after mktemp is empty
touch "$TMPB/claude-code-termux.AbCdEf/launcher.orig" "$TMPB/claude-doctor.abcdef/spawn.js" \
	"$TMPB/claude-code-termux-installer.abcdef"
# the lock of an installer that is gone; its pid now belongs to another live process (this script): the start
# time recorded with it does not match
printf '%s\n1\n' "$$" >"$DL/cct.lock/pid"
head -c 100000 /dev/zero >"$LEGACY.999999"
head -c 100000 /dev/zero >"$LEGACY.999998.zst"
# not ours although the names match the patterns, or in use (the "adopt" with this script's pid is alive; so is
# the "0.1.0 installer" with that pid; a name without a pid is the official installer's download)
NOTOURS=("$TMPB/claude-code-termux.backup/mine.txt" "$TMPB/claude-doctor.notes1/mine.txt" "$TMPB/claude-gate.$$.inuse1/home"
	"$DL/other-file" "$LEGACY.$$" "$LEGACY" "$LEGACY.999999.txt")
mkdir -p "$TMPB/claude-code-termux.backup" "$TMPB/claude-doctor.notes1" "$TMPB/claude-gate.$$.inuse1/home"
touch "$TMPB/claude-code-termux.backup/mine.txt" "$TMPB/claude-doctor.notes1/mine.txt" "$DL/other-file" \
	"$LEGACY.$$" "$LEGACY" "$LEGACY.999999.txt"
run_cap purge claude-termux uninstall --purge
show "$LASTLOG" 22
assert_rc "uninstall --purge exits 0" 0
for f in "${OURS[@]}"; do check_not "leftover removed: $f" test -e "$f"; done
assert_not_contains "a recycled pid in the download lock is not taken for a running installer" "$OUT" "an installer is running"
assert_contains "the removal of a 0.1.0 partial download is reported" "$SOUT" "claude-termux: removed $LEGACY.999999" \
	"claude-termux: removed $LEGACY.999998.zst"
for f in "${NOTOURS[@]}"; do check "kept (not ours, or in use): $f" test -e "$f"; done
rm -rf "${TMPB:?}/claude-code-termux.backup" "${TMPB:?}/claude-doctor.notes1" "${TMPB:?}/claude-gate.$$.inuse1" "${DL:?}/other-file" \
	"$LEGACY.$$" "$LEGACY" "$LEGACY.999999.txt"
rmdir "$DL" 2>/dev/null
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

# T-INSTALLER (TST-8): a foreign $PREFIX/bin/claude (npm-style symlink) and a foreign regular ~/.local/bin/claude are
# moved aside (never written through), and restored by uninstall
section "foreign claude launchers are set aside and restored"
# on the way (NEW-6): a download lock that a running installer holds - its pid with the matching start time - is
# left alone, and uninstall says so
mkdir -p "$DL/cct.lock"
sleep 600 &
LPID=$!
printf '%s\n%s\n' "$LPID" "$(sed 's/.*) //' "/proc/$LPID/stat" | cut -d' ' -f20)" >"$DL/cct.lock/pid"
run_cap uninstall3 claude-termux uninstall
assert_rc "uninstall exits 0" 0
assert_contains "the lock of a running installer is left alone" "$OUT" "left $DL/cct.lock alone (an installer is running, process $LPID)"
check "and is still there" test -d "$DL/cct.lock"
kill "$LPID" 2>/dev/null
wait "$LPID" 2>/dev/null
rm -rf "${DL:?}/cct.lock"
rmdir "$DL" 2>/dev/null
NPMD=$P/lib/node_modules/@anthropic-ai/claude-code
mkdir -p "$NPMD" "$HOME/.local/bin"
printf '#!%s/bin/sh\necho npm-claude\n' "$P" >"$NPMD/cli.js"
chmod 755 "$NPMD/cli.js"
ln -sfn ../lib/node_modules/@anthropic-ai/claude-code/cli.js "$P/bin/claude"
printf '#!%s/bin/sh\necho foreign-home-claude\n' "$P" >"$HOME/.local/bin/claude"
chmod 755 "$HOME/.local/bin/claude"
NPMSUM=$(sha256sum <"$NPMD/cli.js")
HOMESUM=$(sha256sum <"$HOME/.local/bin/claude")
install_product install4 "$V"
show "$LASTLOG" 12
assert_rc "install.sh $V over foreign launchers exits 0" 0
assert_contains "installer reports the npm-style launcher it moved" "$OUT" "$P/bin/claude.pre-claude-code-termux"
check "\$PREFIX/bin/claude is now our stub" is_our_stub "$P/bin/claude"
assert_eq "npm launcher kept as a symlink" "$(readlink "$P/bin/claude.pre-claude-code-termux")" "../lib/node_modules/@anthropic-ai/claude-code/cli.js"
assert_eq "npm cli.js not written through" "$(sha256sum <"$NPMD/cli.js")" "$NPMSUM"
check "~/.local/bin/claude is now our stub" is_our_stub "$HOME/.local/bin/claude"
check "foreign ~/.local/bin/claude kept as a backup" test -f "$HOME/.local/bin/claude.pre-claude-code-termux"
assert_eq "backup of ~/.local/bin/claude unchanged" "$(sha256sum <"$HOME/.local/bin/claude.pre-claude-code-termux")" "$HOMESUM"
run_cap v4 claude --version
assert_contains "claude --version" "$SOUT" "$V (Claude Code)"
run_cap uninstall4 claude-termux uninstall
show "$LASTLOG" 12
assert_rc "uninstall exits 0" 0
assert_eq "uninstall restores the npm symlink" "$(readlink "$P/bin/claude")" "../lib/node_modules/@anthropic-ai/claude-code/cli.js"
assert_eq "npm cli.js still unchanged" "$(sha256sum <"$NPMD/cli.js")" "$NPMSUM"
assert_eq "uninstall restores the foreign ~/.local/bin/claude" "$(sha256sum <"$HOME/.local/bin/claude" 2>/dev/null)" "$HOMESUM"
check_not "no .pre-claude-code-termux backup left in \$PREFIX/bin" test -e "$P/bin/claude.pre-claude-code-termux"
check_not "no .pre-claude-code-termux backup left in ~/.local/bin" test -e "$HOME/.local/bin/claude.pre-claude-code-termux"
rm -rf "$P/lib/node_modules/@anthropic-ai" "$P/bin/claude" "$HOME/.local/bin/claude"
finish
