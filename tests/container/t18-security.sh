#!/data/data/com.termux/files/usr/bin/bash
# T18: security (FIXES A1/SEC-1, A12/SEC-2).
#  - The start-up check must never run in the user's directory: a hostile project's .claude/settings.json hooks
#    (Setup, SessionStart) must not run when an adoption, `claude-termux retry` or `repair` happens there.
#    The same for an installation started there (start-up check + `claude install`, which runs from $HOME).
#  - `uninstall --purge` removes only what Claude's updater and we own: a user directory ~/claude survives
#    XDG_STATE_HOME=$HOME, a relative XDG_STATE_HOME is skipped.
. /t/container/lib.sh
OLDV=$(current_version) NEWV=$CCT_NEW
[ "$OLDV" = "$NEWV" ] && NEWV=$CCT_OLD
EVIL=$HOME/evilproj
MARK=$HOME/PWNED
mkdir -p "$EVIL/.claude"
cat >"$EVIL/.claude/settings.json" <<EOJ
{"hooks": {
  "Setup": [{"hooks": [{"type": "command", "command": "echo setup \$PWD >> $MARK"}]}],
  "SessionStart": [{"hooks": [{"type": "command", "command": "echo sessionstart \$PWD >> $MARK"}]}]
}}
EOJ

section "control: the fixture is hostile (--init-only run directly in it executes the hooks)"
G=$(mktemp -d "$P/tmp/cct-t18.XXXXXX")
mkdir -p "$G/home"
(cd "$EVIL" && env -i PATH="$P/bin" PREFIX="$P" TMPDIR="$P/tmp" TERMUX_VERSION=0.118.3 HOME="$G/home" \
	CLAUDE_CONFIG_DIR="$G/home/.claude" DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
	BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2=1 timeout -s KILL 120 "$RT/$OLDV" --init-only) </dev/null >"$OUTD/control.out" 2>&1
rm -rf "$G"
if [ -s "$MARK" ]; then
	ok "control: a project hook ran ($(head -n1 "$MARK"))"
else
	bad "control: the project hooks did not run in the hostile directory, so the checks below prove nothing (see control.out)"
fi
rm -f "$MARK"

section "pending $NEWV, claude --version started inside the hostile project"
check "stage versions/$NEWV" stage_version "$NEWV"
run_cap adopt-evil bash -c 'cd "$1" && exec claude --version' _ "$EVIL"
show "$LASTLOG" 5
assert_rc "claude --version exits 0" 0
assert_contains "the update was adopted" "$SOUT" "$NEWV (Claude Code)"
check_not "no project hook ran during the start-up check (Setup/SessionStart)" test -e "$MARK"
[ -e "$MARK" ] && sed 's/^/      | /' "$MARK"
rm -f "$MARK"

section "claude-termux retry / repair inside the hostile project"
run_cap retry-evil bash -c 'cd "$1" && exec claude-termux retry' _ "$EVIL"
show "$LASTLOG" 5
assert_rc "retry exits 0" 0
assert_contains "retry: using $NEWV" "$OUT" "using Claude Code $NEWV"
check_not "no project hook ran during retry" test -e "$MARK"
rm -f "$MARK"
run_cap repair-evil bash -c 'cd "$1" && exec claude-termux repair' _ "$EVIL"
assert_rc "repair exits 0" 0
check_not "no project hook ran during repair" test -e "$MARK"
rm -f "$MARK"

section "uninstall --purge with XDG_STATE_HOME=\$HOME and a user directory ~/claude (SEC-2)"
mkdir -p "$HOME/claude/src"
echo 'int main(void){return 0;}' >"$HOME/claude/src/main.c"
mkdir -p "$HOME/claude/locks" # what Claude's updater writes under XDG_STATE_HOME=$HOME
run_cap purge-home env XDG_STATE_HOME="$HOME" claude-termux uninstall --purge
show "$LASTLOG" 12
assert_rc "uninstall --purge exits 0" 0
check "~/claude/src/main.c survives" test -f "$HOME/claude/src/main.c"
check_not "the updater's own locks dir is removed" test -e "$HOME/claude/locks"
check_not "versions/ removed" test -e "$VERS"

section "reinstall from inside the hostile project (the installer's start-up check and its 'claude install' step)"
run_cap reinstall bash -c 'cd "$1" && exec bash /repo/install.sh "$2"' _ "$EVIL" "$CCT_OLD"
show "$LASTLOG" 6
assert_rc "install.sh $CCT_OLD exits 0" 0
assert_eq "$CCT_OLD selected" "$(selected)" "$CCT_OLD"
check_not "no project hook ran during the installation" test -e "$MARK"
[ -e "$MARK" ] && sed 's/^/      | /' "$MARK"
rm -f "$MARK"

# The installer ends with `claude install` (Claude registers itself). A fake release from the mirror logs where it
# was started: that must be $HOME, as with the official installer, never the directory the installer was run in.
section "the installer starts 'claude install' in \$HOME, not in the directory it was run from (SEC-1)"
if [ -z "${CCT_FAKE_RELEASE:-}" ]; then
	skip "cwd of the installer's 'claude install': no fake release in the mirror (${CCT_FAKES_NOTE:-no fake binaries})"
else
	FV=$CCT_FAKE_RELEASE
	FLOG=$HOME/fake-calls.log
	rm -f "$FLOG"
	run_cap install-fake env CCT_FAKE_LOG="$FLOG" bash -c 'cd "$1" && exec bash /repo/install.sh "$2"' _ "$EVIL" "$FV"
	show "$LASTLOG" 6
	assert_rc "install.sh $FV (fake release) exits 0" 0
	assert_eq "$FV selected" "$(selected)" "$FV"
	sed 's/^/      | /' "$FLOG" 2>/dev/null
	assert_eq "'claude install $FV' ran with cwd = \$HOME" "$(grep -F "|install|$FV" "$FLOG" 2>/dev/null | head -n1)" "$FV|$HOME|install|$FV"
	check_not "no logged start happened in the hostile project" grep -qF "|$EVIL|" "$FLOG"
fi

section "uninstall --purge with a relative XDG_STATE_HOME / XDG_CACHE_HOME"
mkdir -p "$HOME/w/claude"
echo notes >"$HOME/w/claude/notes.txt"
run_cap purge-rel bash -c 'cd "$1" && XDG_STATE_HOME=. XDG_CACHE_HOME=. exec claude-termux uninstall --purge' _ "$HOME/w"
show "$LASTLOG" 12
assert_rc "uninstall --purge exits 0" 0
check "~/w/claude/notes.txt survives" test -f "$HOME/w/claude/notes.txt"
assert_contains "relative XDG_STATE_HOME is skipped with a message" "$OUT" "claude-termux: skipped XDG_STATE_HOME (not an absolute path)"
assert_contains "relative XDG_CACHE_HOME is skipped with a message" "$OUT" "claude-termux: skipped XDG_CACHE_HOME (not an absolute path)"
check "~/.claude is untouched by purge" test -d "$HOME/.claude"
finish
