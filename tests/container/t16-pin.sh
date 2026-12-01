#!/data/data/com.termux/files/usr/bin/bash
# T16: `claude-termux use VERSION` is an explicit, visible hard pin (FIXES A7, UPD-1/2/6, TST-5).
# Fake version binaries (tests/fixtures/fake.c) stand in for releases, so nothing is downloaded except the last
# section (install.sh OLD from the local mirror).
#   A = 91.0.1 (pinned)   B = 91.0.2 (downloaded later, waits)   C = 91.0.3 (newer still)
#   D = 92.0.1 / E = 92.0.2: the UPD-2 sequence (pinned version exists only as a runnable copy in use)
#   P1 = 93.0.1 (pinned) / W1 = 93.0.2, W2 = 93.0.3 (waiting): final fix round - the pinned version's own file is
#   written again (NEW-5), a damaged pin marker (NEW-4), concurrent starts while pinned (NEW-3); then a marker that
#   is a directory, and the installer (`install.sh --force` from a file:// release directory) with an emptied marker
. /t/container/lib.sh
if ! have_fakes; then
	skip "all pin checks need the fake binaries: ${CCT_FAKES_NOTE:-no fakes}"
	printf '# 0 checks, 0 failed\n'
	exit 3
fi
use_msg() { printf "claude-termux: now using Claude Code %s (pinned). Claude's updater may still download newer versions; they are not used until you run: claude-termux unpin" "$1"; }
pin_note() { printf 'claude: note: Claude Code is pinned to %s (claude-termux use); updates are downloaded but not used until you run: claude-termux unpin' "$1"; }
pinned() { head -n1 "$RT/.pinned" 2>/dev/null; }
fast_path() { # DESC: the launcher does not call adopt
	run_cap "trace-$1" bash -x "$LIBEXEC/launcher" --version
	if grep -qE '/adopt( |$)' "$OUTD/trace-$1.err"; then bad "$1: launcher invoked adopt (see trace-$1.log)"; else ok "$1: launcher fast path (adopt not invoked)"; fi
}
t=$(date +%s)
A=91.0.1 B=91.0.2 C=91.0.3

section "setup: $A selected"
# everything already on disk is older than the fakes staged below (past mtimes only: a future one is a clock error)
touch -d "@$((t - 1000))" "$VERS"/[0-9]* "$RT/.selected"
stage_fake "good-$A" "$A" "$((t - 300))"
run_cap s0 claude --version
assert_contains "runs $A" "$SOUT" "$A (Claude Code)"
assert_eq ".selected = $A" "$(selected)" "$A"
check_not "not pinned yet" test -e "$RT/.pinned"

section "$B downloaded by Claude's updater, then: claude-termux use $A"
stage_fake "good-$B" "$B" "$((t - 200))"
run_cap use claude-termux use "$A"
show "$LASTLOG" 6
assert_rc "use $A exits 0" 0
assert_contains "use prints the pin message" "$SOUT" "$(use_msg "$A")"
assert_eq ".pinned = $A" "$(pinned)" "$A"
assert_eq ".selected = $A" "$(selected)" "$A"
check "pristine $A kept" test -f "$VERS/$A"
check "pristine $B kept (waiting)" test -f "$VERS/$B"
for i in 1 2; do
	run_cap "p$i" claude --version
	assert_contains "start $i runs $A" "$SOUT" "$A (Claude Code)"
done
assert_eq "no adoption messages" "$SERR" ""
check_not "$B was not made runnable" test -e "$RT/$B"
fast_path pinned
run_cap status claude-termux status
show "$LASTLOG" 14
assert_contains "status: Claude Code: $A (pinned)" "$OUT" "Claude Code: $A (pinned)"
if grep -qE "^ *$B, pristine [0-9]+ MiB, waiting \(pinned to $A; claude-termux unpin\)" <<<"$SOUT"; then
	ok "status lists $B as waiting (pinned to $A)"
else bad "status does not list '$B, pristine N MiB, waiting (pinned to $A; claude-termux unpin)'"; fi
assert_not_contains "status no longer says 'not adopted yet'" "$OUT" "not adopted yet"
run_cap doctor claude-termux doctor
assert_contains "doctor notes the pin" "$OUT" "note  pinned to $A by 'claude-termux use'; newer versions are not used until: claude-termux unpin"

section "$C arrives while pinned: still $A, only the newest waiting version is kept"
stage_fake "good-$C" "$C" "$((t - 100))"
run_cap c1 claude --version
show "$LASTLOG" 4
assert_rc "start exits 0" 0
assert_contains "still runs $A" "$SOUT" "$A (Claude Code)"
assert_eq ".selected = $A" "$(selected)" "$A"
assert_eq ".pinned = $A" "$(pinned)" "$A"
check "pristine $A kept" test -f "$VERS/$A"
check_not "middle version $B pruned" test -e "$VERS/$B"
check "newest waiting version $C kept" test -f "$VERS/$C"
check_not "$C not made runnable" test -e "$RT/$C"
check_not "$C not marked bad" test -e "$RT/$C.bad"
fast_path pinned-c

section "Claude's own update commands while pinned print the pin note"
for cmd in update "install $C"; do
	# shellcheck disable=SC2086 # cmd is "update" or "install <v>"
	run_cap "note-${cmd%% *}" claude $cmd
	assert_contains "'claude $cmd' runs the pinned binary" "$SOUT" "fake claude $A args: $cmd"
	assert_contains "'claude $cmd' prints the pin note" "$SERR" "$(pin_note "$A")"
done
run_cap note-none claude --version
assert_not_contains "no pin note for other commands" "$SERR" "is pinned"

section "use of a version that is not on the device"
run_cap use-missing claude-termux use 9.9.9
assert_rc "use 9.9.9 exits 1" 1
assert_contains "use 9.9.9 explains how to install it" "$OUT" \
	"claude: Claude Code 9.9.9 is not on this device - install it first with: claude install 9.9.9   (or: bash install.sh 9.9.9)"
assert_eq "pin unchanged" "$(pinned)" "$A"
assert_eq "selection unchanged" "$(selected)" "$A"

section "claude-termux unpin: the newest waiting version is adopted"
run_cap unpin claude-termux unpin
show "$LASTLOG" 4
assert_rc "unpin exits 0" 0
assert_contains "unpin message" "$SOUT" "claude-termux: unpinned; now using Claude Code $C"
check_not ".pinned removed" test -e "$RT/.pinned"
assert_eq ".selected = $C" "$(selected)" "$C"
run_cap u1 claude --version
assert_contains "start runs $C" "$SOUT" "$C (Claude Code)"
run_cap unpin2 claude-termux unpin
assert_rc "unpin when not pinned exits 0" 0
assert_contains "unpin when not pinned" "$SOUT" "claude-termux: not pinned"

section "UPD-2: use of a version that exists only as a runnable copy (in use) keeps the newer pristine file"
D=92.0.1 E=92.0.2
if is_qemu; then
	skip "UPD-2 sequence needs in-use protection of the old copy ($QEMU_WHY)"
else
	stage_fake "good-$D" "$D" "$((t - 50))"
	run_cap d0 claude --version
	assert_contains "runs $D" "$SOUT" "$D (Claude Code)"
	claude --sleep 120 </dev/null >/dev/null 2>&1 &
	HPID=$!
	for _ in $(seq 50); do [ "$(readlink "/proc/$HPID/exe" 2>/dev/null)" = "$RT/$D" ] && break; sleep 0.1; done
	assert_eq "a live process runs $RT/$D" "$(readlink "/proc/$HPID/exe" 2>/dev/null)" "$RT/$D"
	stage_fake "good-$E" "$E" "$((t - 40))"
	run_cap e0 claude --version
	assert_contains "update: runs $E" "$SOUT" "$E (Claude Code)"
	check_not "pristine $D pruned (older)" test -e "$VERS/$D"
	check "runnable $D kept (in use)" test -x "$RT/$D"
	m0=$(mtime "$VERS/$E")
	run_cap use-d claude-termux use "$D"
	show "$LASTLOG" 4
	assert_rc "use $D exits 0" 0
	assert_eq ".selected = $D" "$(selected)" "$D"
	assert_eq ".pinned = $D" "$(pinned)" "$D"
	check "pristine $E survives (Claude would download it again otherwise)" test -f "$VERS/$E"
	assert_eq "pristine $E unchanged" "$(mtime "$VERS/$E")" "$m0"
	run_cap d1 claude --version
	assert_contains "start runs $D" "$SOUT" "$D (Claude Code)"
	check "pristine $E still there after a start" test -f "$VERS/$E"
	# UPD-2 applies without a pin too: a plain selection (adopt --select, as `install.sh VERSION` calls it) of a
	# version that has no pristine file prunes only files STRICTLY older than .selected
	run_cap sel-d "$LIBEXEC/adopt" --select "$D"
	assert_rc "adopt --select $D (no --pin) exits 0" 0
	check_not "a selection without --pin removes the pin" test -e "$RT/.pinned"
	assert_eq ".selected = $D" "$(selected)" "$D"
	check "pristine $E survives a selection without a pin as well" test -f "$VERS/$E"
	run_cap d2 claude --version
	assert_contains "start still runs $D (the choice holds until something new is downloaded)" "$SOUT" "$D (Claude Code)"
	check "pristine $E still there" test -f "$VERS/$E"
	kill "$HPID" 2>/dev/null
	wait "$HPID" 2>/dev/null
fi

# ---- final fix round: NEW-5, NEW-4, NEW-3. Fresh fake versions, newer than everything above.
P1=93.0.1 W1=93.0.2 W2=93.0.3
t2=$(date +%s)
pin_warn() { printf 'claude: warning: the pin marker %s was damaged; Claude Code %s stays pinned - to end the pin run: claude-termux unpin' "$RT/.pinned" "$1"; }

section "the pinned version's own file is written again: the waiting version is not deleted (NEW-5)"
stage_fake "good-$P1" "$P1" "$((t2 - 30))"
run_cap n5-0 claude --version
assert_contains "runs $P1" "$SOUT" "$P1 (Claude Code)"
run_cap n5-use claude-termux use "$P1"
assert_rc "use $P1 exits 0" 0
stage_fake "good-$W1" "$W1" "$((t2 - 20))"
run_cap n5-1 claude --version
assert_contains "still runs $P1" "$SOUT" "$P1 (Claude Code)"
check "$W1 waits" test -f "$VERS/$W1"
# the same version is downloaded again (claude install $P1, install.sh --force): its file is now the newest
stage_fake "good-$P1" "$P1" "$((t2 - 10))"
run_cap n5-2 claude --version
show "$LASTLOG" 4
assert_contains "still runs $P1" "$SOUT" "$P1 (Claude Code)"
assert_eq "nothing on stderr" "$SERR" ""
check "the waiting $W1 is still on disk (Claude would have to download it again)" test -f "$VERS/$W1"
assert_eq ".pinned = $P1" "$(pinned)" "$P1"
fast_path n5

section "a damaged pin marker fails closed: the selected version stays pinned (NEW-4)"
: >"$RT/.pinned" # what a power loss right after 'claude-termux use' could leave: the marker exists, empty
stage_fake "good-$W1" "$W1" "$((t2 - 5))" # and then Claude's updater downloads something
run_cap n4-1 claude --version
show "$LASTLOG" 4
assert_contains "still runs $P1, not the newer $W1" "$SOUT" "$P1 (Claude Code)"
assert_contains "one warning says what happened" "$SERR" "$(pin_warn "$P1")"
assert_eq "the marker is written again" "$(pinned)" "$P1"
check "$W1 still waits" test -f "$VERS/$W1"
check_not "$W1 was not made runnable" test -e "$RT/$W1"
run_cap n4-2 claude --version
assert_eq "the next start is silent" "$SERR" ""
run_cap n4-status claude-termux status
assert_contains "status: $P1 (pinned)" "$OUT" "Claude Code: $P1 (pinned)"
# garbage instead of a version, and nothing new arrives: the launcher notices at the next start, and never prints
# what the marker holds (here an escape sequence) on the terminal
printf 'x y\033[31m\n' >"$RT/.pinned"
run_cap n4-3 claude update
show "$LASTLOG" 4
assert_contains "'claude update' runs the pinned binary" "$SOUT" "fake claude $P1 args: update"
if grep -q $'\033' "$OUTD/n4-3.err" || has "$SERR" "pinned to x"; then
	bad "the content of the damaged marker is printed (see n4-3.log)"
else ok "the content of the damaged marker is not printed"; fi
assert_contains "the damage is reported" "$SERR" "$(pin_warn "$P1")"
assert_contains "the pin note names the version that stays pinned" "$SERR" "$(pin_note "$P1")"
assert_eq "the marker is written again" "$(pinned)" "$P1"
fast_path n4

# NEW-3: with a pin every start that sees a new file runs a short adopt under the lock. A start that found the lock
# taken and then gone (released in between) said "cannot take the lock", and reads of files that had just vanished
# printed bash's own error lines. A race: several rounds (the old code showed it in about one round of four).
if is_qemu; then N3_ROUNDS=6; else N3_ROUNDS=25; fi
N3_PAR=8
section "concurrent starts while pinned and new versions keep arriving: no lock warning, no shell error (NEW-3)"
: >"$OUTD/n3.out"
: >"$OUTD/n3.err"
for r in $(seq "$N3_ROUNDS"); do
	if [ $((r % 2)) = 0 ]; then stage_fake "good-$W1" "$W1"; else stage_fake "good-$W2" "$W2"; fi
	n3pids=()
	for i in $(seq "$N3_PAR"); do
		claude --version </dev/null >"$OUTD/n3-$i.out" 2>"$OUTD/n3-$i.err" &
		n3pids+=($!)
	done
	wait "${n3pids[@]}"
	cat "$OUTD"/n3-[0-9]*.out >>"$OUTD/n3.out"
	cat "$OUTD"/n3-[0-9]*.err >>"$OUTD/n3.err"
done
assert_eq "all $((N3_ROUNDS * N3_PAR)) starts ran the pinned $P1" "$(sort "$OUTD/n3.out" | uniq -c | sed 's/^ *//')" \
	"$((N3_ROUNDS * N3_PAR)) $P1 (Claude Code)"
assert_eq "none of them printed anything on stderr" "$(sort "$OUTD/n3.err" | uniq -c | head -n 6)" ""
assert_eq ".selected = $P1" "$(selected)" "$P1"
assert_eq ".pinned = $P1" "$(pinned)" "$P1"
check_not "no adoption lock left" test -e "$RT/.lock"
assert_eq "no temp files left" "$(leftover_tmp)" ""

# A marker that is a directory (nothing of ours creates one, but the repair of NEW-4 expects it): `use` moved the
# new marker INTO it and `unpin` could not remove it, and both said they had done what was asked.
section "a pin marker that is a directory: use and unpin do what they say"
rm -rf "$RT/.pinned"
mkdir "$RT/.pinned"
run_cap dir-use claude-termux use "$P1"
show "$LASTLOG" 4
assert_rc "use $P1 exits 0" 0
assert_contains "use prints the pin message" "$SOUT" "$(use_msg "$P1")"
assert_eq "the marker is a file that holds $P1" "$([ -f "$RT/.pinned" ] && pinned)" "$P1"
run_cap dir-status claude-termux status
assert_contains "status: $P1 (pinned)" "$OUT" "Claude Code: $P1 (pinned)"
rm -rf "$RT/.pinned"
mkdir "$RT/.pinned"
run_cap dir-unpin claude-termux unpin
show "$LASTLOG" 4
assert_rc "unpin exits 0" 0
assert_eq "unpin prints nothing on stderr" "$SERR" ""
assert_contains "unpin message names the selected version" "$SOUT" "claude-termux: unpinned; now using Claude Code $(selected)"
check_not "the marker is gone" test -e "$RT/.pinned"
run_cap dir-start claude --version
assert_eq "the next start is silent" "$SERR" ""
check_not "and does not bring the pin back" test -e "$RT/.pinned"
# a dangling symlink is a damaged marker as well: `unpin` answered "not pinned", and the marker stayed for adopt
# to turn back into a pin when the next version arrived
ln -s /nonexistent/pin "$RT/.pinned"
run_cap link-unpin claude-termux unpin
assert_rc "unpin with a dangling symlink as marker exits 0" 0
assert_contains "unpin with a dangling symlink as marker: unpinned" "$SOUT" "claude-termux: unpinned; now using Claude Code $(selected)"
check_not "the dangling marker is gone" test -L "$RT/.pinned"
run_cap link-start claude --version
assert_eq "the next start is silent (no marker to repair)" "$SERR" ""
check_not "and no pin comes back" test -e "$RT/.pinned"

# The installer's side of NEW-4. `install.sh --force` without a version downloads the head of the channel; a pin
# stays in force then. With a marker that a power loss had emptied the installer took the device for unpinned:
# it selected the downloaded version and removed the marker without a word. The "release server" is a directory
# (file://) whose channel head is a fake newer than everything on the device.
section "install.sh --force (no version) with a damaged pin marker: the pin stays"
SELV=$(selected)
LV=99.0.6
REL=$HOME/t16-release
mkdir -p "$REL/$LV/$CCT_PLATFORM_T"
cp "$CCT_FAKES/good-$LV" "$REL/$LV/$CCT_PLATFORM_T/claude"
printf '{"version": "%s", "platforms": {"%s": {"checksum": "%s", "size": %s}}}\n' "$LV" "$CCT_PLATFORM_T" \
	"$(sha256sum <"$REL/$LV/$CCT_PLATFORM_T/claude" | cut -d' ' -f1)" "$(stat -c %s "$REL/$LV/$CCT_PLATFORM_T/claude")" >"$REL/$LV/manifest.json"
echo "$LV" | tee "$REL/latest" >"$REL/stable" # whichever channel Claude's settings name
run_cap force-use claude-termux use "$SELV"
assert_rc "use $SELV exits 0" 0
: >"$RT/.pinned"
run_cap force env CLAUDE_TERMUX_DOWNLOAD_BASE="file://$REL" bash /repo/install.sh --force
show "$LASTLOG" 14
assert_rc "install.sh --force exits 0" 0
assert_contains "the channel head $LV was downloaded" "$SOUT" "claude-termux: Claude Code $LV downloaded and verified"
assert_eq "still pinned to $SELV: the marker is written again" "$(pinned)" "$SELV"
assert_eq ".selected = $SELV" "$(selected)" "$SELV"
assert_contains "the damage is reported" "$SERR" "$(pin_warn "$SELV")"
assert_contains "the installer says that $LV waits" "$SOUT" \
	"claude-termux: note: Claude Code is pinned to $SELV (claude-termux use); $LV was downloaded but is not used until you run: claude-termux unpin"
assert_contains "the summary names the pinned version" "$SOUT" "claude-termux: Claude Code $SELV is installed" \
	"claude-termux:   pinned:   Claude Code $SELV stays in use until you run: claude-termux unpin"
check "$LV waits on disk" test -f "$VERS/$LV"
check_not "$LV was not made runnable" test -e "$RT/$LV"
run_cap force-v claude --version
assert_contains "start runs $SELV" "$SOUT" "$SELV (Claude Code)"
rm -rf "$REL"

section "install.sh VERSION is a new explicit choice: it removes the pin"
if [ ! -e "$RT/.pinned" ]; then
	run_cap repin claude-termux use "$(selected)"
	assert_rc "re-pin exits 0" 0
fi
PV=$(pinned)
install_product install "$CCT_OLD"
show "$LASTLOG" 15
assert_rc "install.sh $CCT_OLD exits 0" 0
assert_contains "installer says the pin was removed" "$OUT" "claude-termux: note: the pin on $PV was removed"
check_not ".pinned removed" test -e "$RT/.pinned"
assert_eq ".selected = $CCT_OLD" "$(selected)" "$CCT_OLD"
run_cap i1 claude --version
assert_contains "runs $CCT_OLD" "$SOUT" "$CCT_OLD (Claude Code)"
finish
