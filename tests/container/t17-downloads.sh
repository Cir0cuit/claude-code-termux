#!/data/data/com.termux/files/usr/bin/bash
# T17: the installer's download step against the local mirror with injected faults (mirror_server.py /__fault),
# FIXES A2, A9, A11 and B T-ZST / T-INSTALLER (TST-4, TST-6, INS-1..4, INS-6):
#   low storage on a small tmpfs HOME with Termux's real df; corrupt claude.zst -> plain fallback; bad checksum of
#   the plain file -> refusal, nothing left; a live installer lock; a dropped connection resumed within the run;
#   a stalled connection is cut and resumed; five failed attempts keep the partial file for the next run;
#   a SIGKILLed installer leaves a .part that the next run resumes; stale partial files are cleaned up;
#   a bare install honours autoUpdatesChannel=stable. Also LAU-7 (orphaned temp copy vs free-space check), which
#   needs the small tmpfs. The package step (apt lock, dead apt mirror) is t17-apt.sh, in a pristine container.
# Final fix round (INS-3 rest, NEW-1, NEW-2): a curl that ends with a status outside the list of network errors
#   (92) or is killed (137) is resumed like any other interruption, on the compressed and on the uncompressed file;
#   SIGHUP to the installer's process group removes lock and stage directory and keeps the partial file; a
#   signalled installer leaves no curl behind; the curl of a SIGKILLed installer is ended by the next run.
#   A hang-up while the installer runs its last step, `claude install`, ends that command and the installer at once.
. /t/container/lib.sh
V=$CCT_OLD
DL=$HOME/.claude/downloads
PLAT=$CCT_PLATFORM_T
SUM=$(manifest_checksum "$V" "$PLAT")
HAVE_ZST=0
command -v zstd >/dev/null 2>&1 && mirror_has_zst "$V" && HAVE_ZST=1
# the artefact a download test faults (F: suffix of its URL) and the partial file an interrupted run leaves
if [ "$HAVE_ZST" = 1 ]; then F=claude.zst PART=$DL/cct-$V-$PLAT.zst.part; else F=/claude PART=$DL/cct-$V-$PLAT.bin.part; fi
# partial or temporary downloads of ours (the lock dir cct.lock is not a partial download)
partials() { ls -A "$DL" 2>/dev/null | grep -E '^(cct-.*\.part|claude-[0-9].*)$' || true; }
purge() { run_cap "purge-$1" claude-termux uninstall --purge; mirror_fault_clear; }
installed_ok() { # NAME: VERS/V present with the release checksum, selected, no partials
	check "$1: pristine $V present" test -f "$VERS/$V"
	assert_eq "$1: pristine $V has the release checksum" "$(sha256sum "$VERS/$V" 2>/dev/null | cut -d' ' -f1)" "$SUM"
	assert_eq "$1: $V selected" "$(selected)" "$V"
	assert_eq "$1: no partial downloads left in ~/.claude/downloads" "$(partials)" ""
	assert_eq "$1: no temp files in versions/" "$(leftover_tmp)" ""
}
mirror_fault_clear
TMPB=${TMPDIR:-$P/tmp}
stage_dirs() { ls -d "$TMPB"/claude-code-termux.?????? 2>/dev/null; }
# a process that downloads from the mirror (the installer's curl; under qemu its command line starts with qemu)
dl_procs() { pgrep -f "$CCT_MIRROR/" 2>/dev/null; }
# wait_part FILE BYTES [SECONDS]: until FILE is larger than BYTES (the installer needs a while to get there under qemu)
wait_part() {
	local end=$((SECONDS + ${3:-240}))
	while [ "$SECONDS" -lt "$end" ]; do
		[ -f "$1" ] && [ "$(stat -c %s "$1" 2>/dev/null || echo 0)" -gt "$2" ] && return 0
		sleep 0.2
	done
	return 1
}
# The stand-in for curl (curl-shim.sh), first in PATH: the n-th download of the release file does what the n-th
# word of the plan says (real | kill = dies of SIGKILL | <N> = a curl error with exit status N).
SHIM=$HOME/t17-shim
mkdir -p "$SHIM"
cp /t/container/curl-shim.sh "$SHIM/curl" && chmod 755 "$SHIM/curl"
# shim_run NAME PLAN MATCH CMD...: run_cap CMD with the stand-in curl in front of the real one
shim_run() {
	local n=$1 plan=$2 match=$3
	shift 3
	rm -f "$SHIM/calls"
	run_cap "$n" env PATH="$SHIM:$PATH" CCT_SHIM_PLAN="$plan" CCT_SHIM_MATCH="$match" "$@"
}

section "low storage: HOME on a 200 MB tmpfs, Termux's own df (A2, INS-1)"
assert_eq "df is Termux's (no test shim)" "$(command -v df)" "$P/bin/df"
if [ -d /small ] && [ -w /small ]; then
	mkdir -p /small/home
	run_cap small env HOME=/small/home bash /repo/install.sh "$V"
	show "$LASTLOG" 6
	assert_rc "install.sh refuses (exit 1)" 1
	assert_contains "refusal: not enough free storage" "$OUT" "not enough free storage"
	assert_not_contains "no download was attempted" "$OUT" "Downloading Claude Code"
	if [ -e "$LIBEXEC" ]; then
		bad "nothing installed (libexec exists)"
		env HOME=/small/home bash /repo/install.sh --uninstall --purge >/dev/null 2>&1
	else ok "nothing installed (libexec)"; fi
	rm -rf /small/home
else
	skip "low-storage refusal on a small tmpfs HOME: /small is not mounted (container runner without --tmpfs)"
fi

section "corrupt claude.zst -> warning + uncompressed fallback (T-ZST)"
if [ "$HAVE_ZST" = 1 ]; then
	mirror_fault claude.zst flip 1000 1
	p0=$(mirror_stat plain_gets)
	install_product zcorrupt "$V"
	show "$LASTLOG" 12
	assert_rc "install.sh exits 0" 0
	assert_contains "fallback warning" "$OUT" "the compressed download could not be verified; downloading the uncompressed file instead"
	assert_eq "the uncompressed file was downloaded once" "$(($(mirror_stat plain_gets) - p0))" 1
	installed_ok zcorrupt
	purge zcorrupt
else
	skip "corrupt claude.zst fallback: no zstd in Termux or no claude.zst in the mirror"
fi

section "the uncompressed file does not match the manifest checksum (TST-6)"
mirror_fault manifest.zst.json status 404 -1
mirror_fault /claude flip 4096 -1
install_product badsum "$V"
show "$LASTLOG" 8
assert_rc_nonzero "install.sh fails"
assert_contains "explains the checksum mismatch" "$OUT" "does not match the checksum"
check_not "no pristine $V installed" test -e "$VERS/$V"
check_not "no runnable copy installed" test -e "$RT/$V"
assert_eq "no partial downloads left" "$(partials)" ""
assert_eq "no temp files in versions/" "$(leftover_tmp)" ""
purge badsum

section "another installer holds the download lock (A9)"
mkdir -p "$DL/cct.lock"
sleep 600 &
SPID=$!
echo "$SPID" >"$DL/cct.lock/pid"
install_product locked "$V"
show "$LASTLOG" 5
assert_rc_nonzero "install.sh refuses while the lock holder lives"
assert_contains "names the live installer" "$OUT" "another claude-code-termux installer is running (process $SPID)"
check_not "nothing downloaded" test -e "$VERS/$V"
kill "$SPID" 2>/dev/null
wait "$SPID" 2>/dev/null
rm -rf "$DL/cct.lock"
[ -e "$VERS/$V" ] && purge locked

# One run, three interruptions of the same download: the mirror drops the connection (a curl "network" error), then
# curl ends with a status outside that list (92, an HTTP/2 stream error), then curl is killed (status 137: on
# Android 12+ the phantom-process killer does that to single processes). Each time the partial file is resumed.
section "connection dropped, curl error 92, curl killed: each resumed within the same run (A9, INS-3)"
mirror_fault "$F" drop 20000000 1
mirror_fault "$F" slow 3000000 1 # the second attempt (the one that ends with 92) gets a few more bytes first
r0=$(mirror_stat range_gets) z0=$(mirror_stat zst_gets) p0=$(mirror_stat plain_gets)
shim_run dropped "real 92 kill real" "$PLAT/${F#/}" bash /repo/install.sh "$V"
show "$LASTLOG" 14
assert_rc "install.sh exits 0" 0
assert_contains "reports the interruption" "$OUT" "claude-termux: download interrupted (curl "
assert_contains "a curl status that is not in the list of network errors is resumed as well (curl 92)" "$OUT" \
	"claude-termux: download interrupted (curl 92); resuming (3/5)..."
assert_contains "and so is a curl that was killed (status 137)" "$OUT" \
	"claude-termux: download interrupted (curl 137); resuming (4/5)..."
assert_not_contains "no shell job message about the killed curl" "$OUT" "Killed"
assert_not_contains "no fallback to the uncompressed file because curl failed" "$OUT" "downloading the uncompressed file instead"
assert_eq "four download attempts in all" "$(cat "$SHIM/calls" 2>/dev/null)" 4
# "(<n>/5)": FIXES A9 does not say whether n counts attempts (2-5) or retries (1-4); both are accepted
if grep -qE 'claude-termux: download interrupted \(curl [0-9]+\); resuming \([1-5]/5\)\.\.\.' <<<"$OUT"; then
	ok "and resumes: 'download interrupted (curl N); resuming (n/5)...'"
else bad "no 'download interrupted (curl N); resuming (n/5)...' line"; fi
check "the mirror saw a resumed (range) request" test "$(($(mirror_stat range_gets) - r0))" -ge 1
assert_not_contains "no fallback because of a network error" "$OUT" "could not be verified"
if [ "$HAVE_ZST" = 1 ]; then
	assert_eq "stayed on the compressed download" "$(($(mirror_stat plain_gets) - p0))" 0
	note "claude.zst requests: $(($(mirror_stat zst_gets) - z0))"
fi
installed_ok dropped
purge dropped

# The same on the uncompressed file, with the tiny fake release (it has no claude.zst): before the fix a curl that
# was killed there ended the installer ("the download failed (curl 137)") and deleted the partial file.
section "curl killed / curl error 16 during the uncompressed download: resumed, not 'the download failed' (INS-3)"
if [ -z "${CCT_FAKE_RELEASE:-}" ]; then
	skip "killed curl on the uncompressed file: no fake release in the mirror (${CCT_FAKES_NOTE:-no fake binaries})"
else
	FR=$CCT_FAKE_RELEASE
	shim_run plainkill "kill 16 real" "$FR/$PLAT/claude" bash /repo/install.sh "$FR"
	show "$LASTLOG" 12
	assert_rc "install.sh $FR exits 0" 0
	assert_contains "killed curl: resumed" "$OUT" "claude-termux: download interrupted (curl 137); resuming (2/5)..."
	assert_contains "curl 16: resumed" "$OUT" "claude-termux: download interrupted (curl 16); resuming (3/5)..."
	assert_not_contains "never 'the download failed'" "$OUT" "the download failed"
	assert_contains "the release is installed" "$OUT" "Claude Code $FR is installed"
	assert_eq "$FR selected" "$(selected)" "$FR"
	assert_eq "no partial downloads left" "$(partials)" ""
	purge plainkill
fi

section "a stalled connection (under 1 KiB/s) is cut by the stall limit and resumed (A9, INS-2)"
# the mirror sends 400 bytes per second on the first request; CLAUDE_TERMUX_STALL_TIMEOUT shortens the 60 s limit.
# The outer timeout only matters for an installer without a stall limit: it would sit there for days.
mirror_fault "$F" slow 400 1
r0=$(mirror_stat range_gets)
run_cap stalled env CLAUDE_TERMUX_STALL_TIMEOUT=4 timeout -s KILL 900 bash /repo/install.sh "$V"
show "$LASTLOG" 12
assert_rc "install.sh exits 0" 0
assert_contains "the stall ends the attempt (curl 28) and the download is resumed" "$OUT" \
	"claude-termux: download interrupted (curl 28); resuming (2/5)..."
check "the mirror saw a resumed (range) request" test "$(($(mirror_stat range_gets) - r0))" -ge 1
assert_not_contains "no fallback because of a stall" "$OUT" "could not be verified"
installed_ok stalled
purge stalled

section "the connection drops on every attempt: five attempts, then the partial file is kept for the next run (A9, INS-3)"
mirror_fault "$F" drop 10000000 5
run_cap dropped5 bash /repo/install.sh "$V"
show "$LASTLOG" 12
assert_rc "install.sh exits 1" 1
assert_contains "the last attempt is announced" "$OUT" "resuming (5/5)..."
assert_contains "the installer says how to go on" "$OUT" "claude-termux: the download was interrupted. Run the installer again to resume it."
assert_not_contains "a network error never triggers the fallback to the larger file" "$OUT" "downloading the uncompressed file instead"
check "the partial download is kept ($(basename "$PART"))" test -s "$PART"
check_not "the download lock is released" test -e "$DL/cct.lock"
check_not "no pristine $V installed" test -e "$VERS/$V"
assert_eq "no temp files in versions/" "$(leftover_tmp)" ""
mirror_fault_clear
r0=$(mirror_stat range_gets)
install_product resumed5 "$V"
show "$LASTLOG" 12
assert_rc "the next install.sh exits 0" 0
if grep -qE '^claude-termux: resuming at [0-9]+ MiB$' <<<"$SOUT"; then ok "it says where it resumes ('resuming at N MiB')"; else bad "no 'claude-termux: resuming at N MiB' line"; fi
check "the download was resumed (range request)" test "$(($(mirror_stat range_gets) - r0))" -ge 1
installed_ok resumed5
purge resumed5

# NEW-2: closing the Termux session sends SIGHUP to the installer's process group. bash usually skipped its EXIT
# trap when that happened while it waited in a command substitution - then for the curl of the download, still
# for the small requests (release manifest): lock and stage directory stayed behind. Several trials, because the
# old behaviour was a race (it left them behind in 4 to 8 of 10 trials).
section "SIGHUP to the installer's process group: lock and stage directory removed, partial download kept (NEW-2)"
# A signal that is ignored when a shell starts cannot be trapped by it. Container runtimes sometimes start a
# container with SIGHUP ignored: env --default-signal gives the installer the disposition a Termux session has.
DEFSIG=()
if env --default-signal=HUP true 2>/dev/null; then DEFSIG=(env --default-signal=HUP); fi
if [ "${#DEFSIG[@]}" = 0 ] && sig_ignored 1; then
	skip "SIGHUP to the installer: SIGHUP is ignored in this container and env has no --default-signal"
else
	if is_qemu; then HUP_DL=2 HUP_REQ=1; else HUP_DL=6 HUP_REQ=2; fi
	rm -rf "${TMPB:?}"/claude-code-termux.??????
	# hup_start NAME: start the installer as the leader of a process group of its own (set -m), like the foreground
	# job of a terminal; output in NAME.out. Sets HPG.
	hup_start() {
		set -m
		"${DEFSIG[@]}" bash /repo/install.sh "$V" </dev/null >"$OUTD/$1.out" 2>&1 &
		HPG=$!
		set +m
	}
	# hup_state: send SIGHUP to that group - twice, as when a session is closed (the kernel signals the foreground
	# group, then the session's shell signals its jobs) - and wait for the installer; REPLY = what was left behind
	hup_state() {
		kill -HUP -- "-$HPG"
		kill -HUP -- "-$HPG" 2>/dev/null
		wait "$HPG" 2>/dev/null
		REPLY="exit=$?"
		sleep 0.3
		REPLY="$REPLY lock=$([ -e "$DL/cct.lock" ] && echo left || echo removed) stage-dirs=$(stage_dirs | wc -l) curl=$(dl_procs | wc -l)"
		pkill -KILL -f "$CCT_MIRROR/" 2>/dev/null
		rm -rf "${TMPB:?}"/claude-code-termux.??????
	}
	for i in $(seq "$HUP_DL"); do
		rm -rf "$DL"
		mirror_fault_clear
		mirror_fault "$F" slow 3000000 1
		hup_start "hup$i"
		if ! wait_part "$PART" 1000000; then
			bad "during the download, trial $i: the download did not start (see hup$i.out)"
			kill -KILL -- "-$HPG" 2>/dev/null
			wait "$HPG" 2>/dev/null
			continue
		fi
		hup_state
		assert_eq "during the download, trial $i: exit 129, lock and stage directory removed, no curl left" "$REPLY" \
			"exit=129 lock=removed stage-dirs=0 curl=0"
		check "during the download, trial $i: the partial file is kept" test -s "$PART"
	done
	# while the installer waits for the release manifest (a small request, still a command substitution): the
	# mirror sends it at 400 bytes per second, about 5 seconds
	for i in $(seq "$HUP_REQ"); do
		rm -rf "$DL"
		mirror_fault_clear
		f0=$(mirror_stat faults_fired)
		mirror_fault "$V/manifest.json" slow 400 1
		hup_start "hupreq$i"
		for _ in $(seq 1200); do
			[ "$(mirror_stat faults_fired)" != "$f0" ] && break
			sleep 0.2
		done
		sleep 0.5
		if [ "$(mirror_stat faults_fired)" = "$f0" ] || ! kill -0 "$HPG" 2>/dev/null; then
			bad "during the manifest request, trial $i: the installer did not get there (see hupreq$i.out)"
			kill -KILL -- "-$HPG" 2>/dev/null
			wait "$HPG" 2>/dev/null
			continue
		fi
		hup_state
		assert_eq "during the manifest request, trial $i: exit 129, stage directory removed, no curl left" "$REPLY" \
			"exit=129 lock=removed stage-dirs=0 curl=0"
	done
	# While the installer runs its last step, `claude install` (limit 600 s; Claude needs about 90 s for it when the
	# network hangs). That command ran in a process group of its own: the hang-up - or a Ctrl-C - never reached
	# it, and the installer noticed the signal only when the command was over (LAU-2). The fake release's `install`
	# takes 120 s here; after the hang-up the installer has to be gone at once, and its `claude install` with it.
	if [ -z "${CCT_FAKE_RELEASE:-}" ]; then
		skip "SIGHUP while 'claude install' runs: no fake release in the mirror (${CCT_FAKES_NOTE:-no fake binaries})"
	else
		FR=$CCT_FAKE_RELEASE
		reg_procs() { pgrep -f "/$FR install" 2>/dev/null; }
		rm -rf "$DL"
		mirror_fault_clear
		set -m
		CCT_FAKE_INSTALL_SLEEP=120 "${DEFSIG[@]}" bash /repo/install.sh "$FR" </dev/null >"$OUTD/hupreg.out" 2>&1 &
		HPG=$!
		set +m
		for _ in $(seq 1500); do
			reg_procs >/dev/null && break
			kill -0 "$HPG" 2>/dev/null || break
			sleep 0.2
		done
		if ! reg_procs >/dev/null; then
			bad "while 'claude install' runs: the installer did not get there (see hupreg.out)"
			kill -KILL -- "-$HPG" 2>/dev/null
			wait "$HPG" 2>/dev/null
		else
			sleep 0.5
			t0=$SECONDS
			hup_state
			assert_eq "while 'claude install' runs: exit 129, stage directory removed" "$REPLY" \
				"exit=129 lock=removed stage-dirs=0 curl=0"
			assert_lt "while 'claude install' runs: the installer ends at once, not when the command is over (seconds)" \
				"$((SECONDS - t0))" 30
			check_not "while 'claude install' runs: no 'claude install' is left behind" reg_procs
			assert_not_contains "no shell job message about the ended command" "$(cat "$OUTD/hupreg.out")" "Hangup" "Terminated"
			assert_eq "the release was installed before the hang-up" "$(selected)" "$FR"
		fi
		pkill -KILL -f "/$FR install" 2>/dev/null
		purge hupreg
	fi
fi

# NEW-1: a signal that reaches only the installer (kill PID) must not leave its curl running: the lock is gone
# then, and the next run would resume a partial file that the orphan still appends to.
section "SIGTERM to the installer alone during the download: its curl does not live on (NEW-1)"
rm -rf "$DL"
mirror_fault_clear
mirror_fault "$F" slow 3000000 1
bash /repo/install.sh "$V" </dev/null >"$OUTD/term.out" 2>&1 &
TPID=$!
if wait_part "$PART" 1000000; then
	check "the installer's curl is downloading" dl_procs
	kill -TERM "$TPID"
	wait "$TPID" 2>/dev/null
	assert_eq "the installer exits 143" "$?" 143
	sleep 0.5
	check_not "no curl is left behind" dl_procs
	s1=$(stat -c %s "$PART" 2>/dev/null)
	sleep 1
	assert_eq "the partial file is kept and does not grow any more" "$(stat -c %s "$PART" 2>/dev/null)" "$s1"
	check "the partial file is not empty" test -s "$PART"
	check_not "the download lock is released" test -e "$DL/cct.lock"
	assert_eq "no stage directory left" "$(stage_dirs)" ""
else
	bad "the download did not start (see term.out)"
	kill -KILL "$TPID" 2>/dev/null
	wait "$TPID" 2>/dev/null
fi
pkill -KILL -f "$CCT_MIRROR/" 2>/dev/null
rm -rf "$DL"
mirror_fault_clear

# Only the installer is killed - what Android's phantom-process killer does to a single process. Its curl lives on
# and keeps writing the partial file (the mirror sends 1 MB/s on that connection, so the orphan is still at work
# when the next run gets to its download, also under qemu). NEW-1: the next run has to end that curl before it
# resumes; two writers on one file gave a corrupt download, found only by the checksum at the very end.
section "installer SIGKILLed during the download: the next run ends its orphaned curl and resumes the .part (A9, INS-4, NEW-1)"
mirror_fault "$F" slow 1000000 1
bash /repo/install.sh "$V" </dev/null >"$OUTD/killed.out" 2>&1 &
IPID=$!
wait_part "$PART" 2000000 || note "the download did not get to 2 MB (see killed.out)"
note "downloads before the kill: $(find "$DL" -maxdepth 1 -type f -printf "%f %s, " 2>/dev/null)"
kill -KILL "$IPID" 2>/dev/null
wait "$IPID" 2>/dev/null
mirror_fault_clear
check "the killed installer's curl is still downloading (the orphan)" dl_procs
check "the partial download is kept under its stable name ($(basename "$PART"))" test -s "$PART"
r0=$(mirror_stat range_gets) p0=$(mirror_stat plain_gets)
install_product resumed "$V"
show "$LASTLOG" 12
assert_rc "the next install.sh exits 0" 0
assert_not_contains "the dead installer's lock does not block" "$OUT" "another claude-code-termux installer is running"
assert_contains "the next run ends the orphaned download before it resumes" "$OUT" \
	"claude-termux: an earlier installer run was killed and its download was still running; stopping it"
check_not "no orphaned curl is left" dl_procs
pkill -KILL -f "$CCT_MIRROR/" 2>/dev/null # (a product that left the orphan alone: do not let it disturb what follows)
assert_not_contains "the resumed file is intact (no 'could not be verified', no checksum failure)" "$OUT" \
	"could not be verified" "does not match the checksum"
assert_eq "no second download of the release (uncompressed fallback)" "$(($(mirror_stat plain_gets) - p0))" "$([ "$HAVE_ZST" = 1 ] && echo 0 || echo 1)"
check "the download was resumed (range request)" test "$(($(mirror_stat range_gets) - r0))" -ge 1
check_not "the .part is gone" test -e "$PART"
installed_ok resumed

# LAU-7: adopt removes the leftovers of a killed adopt BEFORE it checks the free space for the next copy
section "a temp copy orphaned by a killed adopt does not count against the free-space check (LAU-7)"
if [ ! -d /small ] || [ ! -w /small ]; then
	skip "orphaned temp copy vs free-space check: /small is not mounted (container runner without --tmpfs)"
elif ! have_fakes; then
	skip "orphaned temp copy vs free-space check: ${CCT_FAKES_NOTE:-no fake binaries}"
else
	X=/small/xdg # versions/ on the 200 MB tmpfs: the orphan leaves less than the 32 MiB a new copy asks for
	XV=$X/claude/versions
	mkdir -p "$XV/termux"
	head -c 180000000 /dev/zero >"$XV/termux/.90.0.2.tmp.999999" # in-flight copy of an adopt (pid 999999) that was killed
	cp "$CCT_FAKES/good-90.0.1" "$XV/90.0.1.tmp.$$.fake" && chmod 755 "$XV/90.0.1.tmp.$$.fake" && mv "$XV/90.0.1.tmp.$$.fake" "$XV/90.0.1"
	note "free on /small with the orphan: $(df -Pk /small | awk 'END{print int($4/1024)}') MiB"
	run_cap orphan env XDG_DATA_HOME="$X" claude --version
	show "$LASTLOG" 5
	assert_rc "claude --version exits 0" 0
	assert_contains "the pending version is adopted" "$SOUT" "90.0.1 (Claude Code)"
	assert_not_contains "no 'not enough free space'" "$SERR" "not enough free space"
	check_not "the orphaned temp copy is removed" test -e "$XV/termux/.90.0.2.tmp.999999"
	rm -rf "$X"
fi

section "stale partial files of ours are removed; uninstall removes cct-* (A9)"
mkdir -p "$DL/cct.lock"
echo 999999 >"$DL/cct.lock/pid"
touch "$DL/cct-1.2.3-$PLAT.zst.part" "$DL/official-other-file"
run_cap un1 claude-termux uninstall
assert_rc "uninstall exits 0" 0
check_not "uninstall removes cct-* partials" test -e "$DL/cct-1.2.3-$PLAT.zst.part"
check_not "uninstall removes the download lock cct.lock" test -e "$DL/cct.lock"
check "uninstall leaves other files in ~/.claude/downloads alone" test -e "$DL/official-other-file"
touch "$DL/claude-$V-$PLAT.999999.zst" "$DL/claude-$V-$PLAT.999999"
touch "$DL/cct-1.2.3-$PLAT.zst.part"
STAGE_OLD=$P/tmp/claude-code-termux.AbC123
mkdir -p "$STAGE_OLD"
touch -d '2 days ago' "$STAGE_OLD"
rm -f "$VERS/$V"
install_product restale "$V"
assert_rc "install.sh exits 0" 0
check_not "partial of another version removed" test -e "$DL/cct-1.2.3-$PLAT.zst.part"
check_not "legacy partial with a dead pid removed (.zst)" test -e "$DL/claude-$V-$PLAT.999999.zst"
check_not "legacy partial with a dead pid removed" test -e "$DL/claude-$V-$PLAT.999999"
check_not "stage dir older than a day removed" test -e "$STAGE_OLD"
check "files that are not ours are kept" test -e "$DL/official-other-file"
rm -f "$DL/official-other-file"

section "cct_free_kb with Termux's own df (A2, INS-1)"
fk=$(bash -c '. "$1/common.sh" && cct_free_kb "$HOME"' _ "$LIBEXEC" 2>&1)
if [[ $fk =~ ^[0-9]+$ ]]; then ok "cct_free_kb \$HOME prints a number of KiB ($fk)"; else bad "cct_free_kb \$HOME does not print a number (got '$fk')"; fi

section "bare install.sh honours autoUpdatesChannel=stable (A11, INS-6)"
# Claude's own `claude install` asks the real release server, so this only holds while upstream's stable is $V.
# Asked again here (the suite asked when it started): upstream publishes at any time, also in the middle of a run.
if [ -n "${CCT_UPSTREAM_STABLE:-}" ]; then
	stable_now=$(curl -fsS --max-time 20 https://downloads.claude.ai/claude-code-releases/stable 2>/dev/null) || stable_now=
	[[ $stable_now =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || stable_now=$CCT_UPSTREAM_STABLE
else
	stable_now= # the suite could not reach the release server when it started
fi
if [ -n "$stable_now" ] && [ "$stable_now" != "$V" ]; then
	skip "bare install with autoUpdatesChannel=stable: upstream stable is $stable_now, not $V (Claude's own 'claude install' would download it)"
else
	run_cap un4 claude-termux uninstall # keeps versions/$V: nothing to download
	mkdir -p "$HOME/.claude"
	[ -f "$HOME/.claude/settings.json" ] && cp "$HOME/.claude/settings.json" "$OUTD/settings.json.orig"
	printf '{\n  "autoUpdatesChannel": "stable"\n}\n' >"$HOME/.claude/settings.json"
	install_product bare
	show "$LASTLOG" 12
	assert_rc "bare install.sh exits 0" 0
	assert_contains "the summary names the stable version $V" "$OUT" "Claude Code $V is installed"
	assert_not_contains "latest ($CCT_NEW) is not mentioned as installed" "$OUT" "Claude Code $CCT_NEW is installed"
	check_not "latest ($CCT_NEW) was not downloaded" test -e "$VERS/$CCT_NEW"
	assert_eq "$V selected" "$(selected)" "$V"
	run_cap bare-v claude --version
	assert_contains "claude --version = $V" "$SOUT" "$V (Claude Code)"
fi
finish
