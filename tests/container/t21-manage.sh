#!/data/data/com.termux/files/usr/bin/bash
# T21: management commands that need no release server.
. /t/container/lib.sh
if ! have_fakes; then
	skip "all checks need the fake binaries: ${CCT_FAKES_NOTE:-no fakes}"
	printf '# 0 checks, 0 failed\n'
	exit 3
fi
t=$(date +%s)
A=91.0.1 B=91.0.2 C=91.0.3
touch -d "@$((t - 1000))" "$VERS"/[0-9]* "$RT/.selected"

section "rollback: nothing recorded yet"
run_cap r0 claude-termux rollback
assert_rc "exit 1" 1
assert_contains "says so" "$OUT" "no earlier version is recorded yet"

section "a switch is recorded, rollback goes back and pins"
stage_fake "good-$A" "$A" "$((t - 300))"
run_cap a claude --version
stage_fake "good-$B" "$B" "$((t - 200))"
run_cap b claude --version
assert_contains "runs $B" "$SOUT" "$B"
run_cap st claude-termux status
assert_contains "status names the version before" "$OUT" "before this one: $A (go back: claude-termux rollback)" "free storage"
run_cap r1 claude-termux rollback
assert_rc "$A was pruned and nobody can be asked: exit 1" 1
assert_contains "says how to get it" "$OUT" "Claude Code $A is not on this device - install it first with: claude install $A"
assert_eq "$B still selected" "$(selected)" "$B"
stage_fake "good-$A" "$A" "$((t - 300))" # as if it were still there
run_cap r2 claude-termux rollback
show "$LASTLOG" 5
assert_rc "exit 0" 0
assert_contains "says what it does" "$OUT" "going back from Claude Code $B to $A" "now using Claude Code $A (pinned)"
run_cap r2v claude --version
assert_contains "runs $A" "$SOUT" "$A"

section "use: Claude's updater is asked for a version that is not here"
run_cap u1 env CCT_FAKE_LOG="$OUTD/fake.log" claude-termux use "$C" --yes
assert_rc "the fake updater downloads nothing: exit 1" 1
assert_contains "it was asked, from \$HOME" "$(cat "$OUTD/fake.log")" "$A|$HOME|install|$C"
assert_contains "the failure names the installer as the other way" "$OUT" "could not download Claude Code $C" "install.sh | bash -s -- $C"
assert_not_contains "no note about the pin in between" "$OUT" "is pinned to"
assert_eq "the pin is unchanged" "$(cat "$RT/.pinned")" "$A"
run_cap u2 claude-termux use
assert_rc "no version: usage, exit 2" 2
run_cap u3 claude-termux use "$A" "$B"
assert_rc "two versions: usage, exit 2" 2
if command -v script >/dev/null; then
	printf 'n\n' | script -qec "claude-termux use $C" /dev/null >"$OUTD/tty.out" 2>&1
	assert_contains "on a terminal it asks first" "$(cat "$OUTD/tty.out")" "Download it now" "[Y/n]"
	assert_not_contains "and takes no for an answer" "$(cat "$OUTD/tty.out")" "downloading"
else skip "the question on a terminal: no script(1)"; fi

section "prune says what it freed"
run_cap p0 claude-termux prune
run_cap p1 claude-termux prune
assert_contains "nothing to remove" "$OUT" "pruned: nothing to remove."
head -c 5242880 /dev/zero >"$VERS/90.0.1"
chmod 755 "$VERS/90.0.1"
touch -d "@$((t - 5000))" "$VERS/90.0.1"
mkdir -p "$HOME/.claude/downloads"
head -c 3145728 /dev/zero >"$HOME/.claude/downloads/cct-1.2.3-x.zst.part"
run_cap p2 claude-termux prune
assert_contains "5 MiB freed" "$OUT" "pruned: freed 5 MiB."
assert_contains "the interrupted download is mentioned" "$OUT" "an interrupted installer download holds 3 MiB"

section "dns"
RC_FILE=$P/etc/resolv.conf
orig=$(cat "$RC_FILE")
export CLAUDE_TERMUX_DNS_PORT=$CCT_DNS_PORT
run_cap d1 claude-termux dns set 127.0.0.999x
assert_rc "not an address: exit 2" 2
run_cap d2 claude-termux dns set "$CCT_DNS_ADDR"
assert_rc "set exits 0" 0
assert_not_contains "it answers: no warning" "$OUT" "does not answer"
assert_contains "resolv.conf names it" "$(cat "$RC_FILE")" "nameserver $CCT_DNS_ADDR"
run_cap d3 claude-termux dns
assert_rc "dns exits 0" 0
assert_contains "it answers" "$OUT" "ok    $CCT_DNS_ADDR answers ("
run_cap d4 claude-termux dns set 192.0.2.77 "$CCT_DNS_ADDR"
assert_contains "a dead server: warning" "$OUT" "192.0.2.77 does not answer right now"
run_cap d5 claude-termux dns auto
show "$LASTLOG" 8
assert_rc "auto exits 0" 0
assert_eq "auto puts a server that answers first" "$(grep -m1 '^nameserver' "$RC_FILE")" "nameserver $CCT_DNS_ADDR"
assert_not_contains "and drops the dead one" "$(cat "$RC_FILE")" "192.0.2.77"
run_cap d6 claude-termux dns reset
assert_eq "reset gives the original file back" "$(cat "$RC_FILE")" "$orig"
check_not "no backup left" test -e "$RC_FILE.pre-claude-code-termux"
run_cap d7 claude-termux dns reset
assert_contains "a second reset" "$OUT" "nothing to restore"
unset CLAUDE_TERMUX_DNS_PORT

section "self-update --check"
V=$(head -n1 "$LIBEXEC/VERSION")
export CLAUDE_TERMUX_INSTALLER_URL=$CCT_MIRROR/install.sh
run_cap c1 claude-termux self-update --check
assert_rc "exit 0" 0
assert_contains "up to date" "$OUT" "claude-code-termux $V is up to date"
sed "s/^CCT_VERSION='.*'/CCT_VERSION='99.10.0'/" /repo/install.sh >"$HOME/newer.sh"
export CLAUDE_TERMUX_INSTALLER_URL=file://$HOME/newer.sh
run_cap c2 claude-termux self-update --check
assert_contains "a newer release" "$OUT" "claude-code-termux 99.10.0 is available (this is $V); update with: claude-termux self-update"
run_cap c3 claude-termux doctor
assert_contains "doctor mentions it" "$OUT" "note  claude-code-termux 99.10.0 is available"
sed "s/^CCT_VERSION='.*'/CCT_VERSION='0.1.0'/" /repo/install.sh >"$HOME/newer.sh"
run_cap c4 claude-termux self-update --check
assert_contains "an older one is not an update" "$OUT" "is up to date"
export CLAUDE_TERMUX_INSTALLER_URL=file://$HOME/none.sh
run_cap c5 claude-termux self-update --check
assert_rc "unreachable: exit 1" 1
assert_eq "nothing was installed" "$(head -n1 "$LIBEXEC/VERSION")" "$V"

section "report"
run_cap rep claude-termux report
show "$LASTLOG" 12
assert_contains "device details and the doctor's result" "$SOUT" "android:  14 (API 34)" "page size 4096" "Result: "
assert_not_contains "without the home directory" "$SOUT" "$HOME"
assert_eq "the report is a code block" "$(grep -c '^```$' <<<"$SOUT")" 2
finish
