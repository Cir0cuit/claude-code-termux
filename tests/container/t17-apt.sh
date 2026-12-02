#!/data/data/com.termux/files/usr/bin/bash
# T17, second container (PRISTINE image: no glibc yet, so the installer has to use apt): the package step.
#  - INS-7 (A9): apt gives up on the package lock that another pkg/apt holds -> the installer says exactly that,
#    not "check the network". apt itself waits 5 minutes for the lock, so the lock failure is played by a stand-in
#    `apt-get` in front of the real one that fails `install` with apt's own lock messages.
#  - INS-5 (A10): every source in sources.list is dead. `apt-get update` exits 0 all the same; the installer has
#    to notice, let `pkg update` pick a live mirror, and install the runtime.
#  - INS-5, mirror rotation: `pkg update` keeps a mirror that answers its availability check even while that mirror
#    is in the middle of a sync ("Mirror sync in progress?"), and exits 0. Played deterministically by stand-ins
#    `apt-get` and `pkg` (shim directory first in PATH) that log their calls and follow a plan, one action per
#    update call: a mid-sync main mirror rotated away from with `pkg --check-mirror update`; three bad picks in a
#    row; a failing third-party source (no rotation); a lock reported by `apt-get update` (no pkg call at all);
#    a pkg that does not know --check-mirror (one call, no more); a pkg that may not pick another mirror (the failed
#    mirror is the single mirror, or the only one of a group, chosen with termux-change-repo; TERMUX_PKG_NO_MIRROR_SELECT):
#    no --check-mirror call; a single chosen mirror (or group of one) other than the failed one: one call, no more.
#    Mirror groups are made as termux-change-repo makes them: chosen_mirrors is a symlink to the group directory.
#    Every plan except the mid-sync one (which needs the real update at its end) is padded with failing actions:
#    an extra call of a regressed product fails in place instead of running the real update (which would install
#    the runtime and break every later section).
. /t/container/lib.sh
bootstrap_second_stage
check_not "pristine: no Termux glibc yet" test -e "$P/glibc/lib/libc.so.6"

section "another pkg/apt holds the package lock (INS-7)"
mkdir -p "$HOME/shim"
cat >"$HOME/shim/apt-get" <<EOT
#!$P/bin/bash
# stand-in for an apt-get that waited for the dpkg lock of another process and gave up
for a; do
	if [ "\$a" = install ]; then
		echo "E: Could not get lock $P/var/lib/dpkg/lock-frontend. It is held by process 4242 (apt)" >&2
		echo "E: Unable to acquire the dpkg frontend lock ($P/var/lib/dpkg/lock-frontend), is another process using it?" >&2
		exit 100
	fi
done
exec "$P/bin/apt-get" "\$@"
EOT
chmod 755 "$HOME/shim/apt-get"
run_cap aptlock env PATH="$HOME/shim:$PATH" bash /repo/install.sh --wrapper-only
show "$LASTLOG" 8
assert_rc "install.sh exits 1" 1
assert_contains "the installer names the cause" "$SERR" \
	"claude-termux: another pkg/apt process is running (it holds the package lock). Wait for it to finish, then run the installer again."
assert_not_contains "and does not blame the network" "$SERR" "Check the network connection"
check_not "nothing installed (libexec)" test -e "$LIBEXEC"
check_not "nothing installed (\$PREFIX/bin/claude)" test -e "$P/bin/claude"
rm -rf "$HOME/shim"

# ---- stand-ins for the mirror-rotation sections ----
SH=$HOME/shim
cp "$P/etc/apt/sources.list" "$HOME/sources.list.pristine"
# shim_setup ACTION...: one action per update call (apt-get update, pkg update, pkg --check-mirror update), in order;
# after the last one every call runs the real thing. Actions:
#   sync [HOST]  print apt's messages for a main mirror in the middle of a sync and exit 0 (as apt and pkg do);
#                with HOST (pkg only) first "pick" https://HOST/... the way pkg does: rewrite sources.list
#   real         apt-get: the real apt-get; pkg: back to the image's own mirror, then the real `apt update`
#   third        the main mirror is fine, a third-party source fails (exit 0)
#   lock         another apt holds the lists lock (apt's messages, exit 100)
#   unknown      a pkg that does not know --check-mirror (exit 1)
# With $SH/install-lock, `apt-get install` fails with apt's dpkg-lock messages.
shim_setup() {
	rm -rf "$SH"
	mkdir -p "$SH"
	printf '%s\n' "$@" >"$SH/plan"
	cp "$HOME/sources.list.pristine" "$P/etc/apt/sources.list"
	rm -rf "$P"/var/lib/apt/lists/* 2>/dev/null # no index of an earlier update
	{
		printf '#!%s/bin/bash\nP=%q\nSH=%q\nPRISTINE=%q\n' "$P" "$P" "$SH" "$HOME/sources.list.pristine"
		cat <<'EOT'
me=${0##*/}
upd=0 call=
if [ "$me" = pkg ]; then
	upd=1 call="pkg $*"
else
	for a; do
		case $a in
			update) upd=1 call="apt-get update" ;;
			install) call="apt-get install" ;;
		esac
	done
fi
echo "${call:-$me $*}" >>"$SH/calls"
if [ "$upd" = 0 ]; then
	if [ -e "$SH/install-lock" ] && [ "$call" = "apt-get install" ]; then
		echo "E: Could not get lock $P/var/lib/dpkg/lock-frontend. It is held by process 4242 (apt)" >&2
		echo "E: Unable to acquire the dpkg frontend lock ($P/var/lib/dpkg/lock-frontend), is another process using it?" >&2
		exit 100
	fi
	exec "$P/bin/$me" "$@"
fi
n=$(($(cat "$SH/n" 2>/dev/null || echo 0) + 1))
echo "$n" >"$SH/n"
act=$(sed -n "${n}p" "$SH/plan")
arch=$(dpkg --print-architecture 2>/dev/null || uname -m)
main_url() { grep -m1 -E '^[[:space:]]*deb[[:space:]]' "$P/etc/apt/sources.list" | grep -oE 'https?://[^ ]+' | head -n1; }
case $act in
	'' | real)
		if [ "$me" = pkg ]; then
			echo "Picking mirror: (0) the image's own"
			cp "$PRISTINE" "$P/etc/apt/sources.list"
			exec "$P/bin/apt" update
		fi
		exec "$P/bin/apt-get" "$@"
		;;
	sync*)
		host=${act#sync}
		host=${host# }
		if [ "$me" = pkg ] && [ -n "$host" ]; then
			echo "Testing the available mirrors:"
			echo "[*] (10) https://$host/termux/apt/termux-main: ok"
			echo "Picking mirror: (0) $P/etc/termux/mirrors/test/$host"
			echo "deb https://$host/termux/apt/termux-main stable main" >"$P/etc/apt/sources.list"
		fi
		u=$(main_url)
		u=${u%/}
		# apt's own words, from a real run against a mirror that was being synchronised
		echo "Get:1 $u stable InRelease [14.0 kB]"
		echo "Get:2 $u stable/main $arch Packages [591 kB]"
		echo "Err:2 $u stable/main $arch Packages"
		echo "  File has unexpected size (590928 != 591430). Mirror sync in progress? [IP: 192.0.2.1 443]"
		echo "  Hashes of expected file:"
		echo "   - Filesize:591430 [weak]"
		echo "Fetched 14.0 kB in 1s (9982 B/s)"
		echo "Reading package lists..."
		echo "E: Failed to fetch $u/dists/stable/main/binary-$arch/Packages.bz2  File has unexpected size (590928 != 591430). Mirror sync in progress? [IP: 192.0.2.1 443]" >&2
		echo "   Hashes of expected file:" >&2
		echo "    - Filesize:591430 [weak]" >&2
		echo "E: Some index files failed to download. They have been ignored, or old ones used instead." >&2
		exit 0
		;;
	third)
		u=$(main_url)
		t=https://third-party.example.invalid/apt
		echo "Hit:1 $u stable InRelease"
		echo "Err:2 $t stable InRelease"
		echo "  Could not resolve 'third-party.example.invalid'"
		echo "Reading package lists..."
		echo "W: Failed to fetch $t/dists/stable/InRelease  Could not resolve 'third-party.example.invalid'" >&2
		echo "W: Some index files failed to download. They have been ignored, or old ones used instead." >&2
		exit 0
		;;
	lock)
		echo "Reading package lists..."
		echo "E: Could not get lock $P/var/lib/apt/lists/lock. It is held by process 4242 (apt)" >&2
		echo "E: Unable to lock directory $P/var/lib/apt/lists/" >&2
		exit 100
		;;
	unknown)
		echo "Unknown command: '$1' (run 'pkg help' for usage information)"
		exit 1
		;;
esac
echo "shim: unknown action '$act'" >&2
exit 99
EOT
	} >"$SH/apt-get"
	chmod 755 "$SH/apt-get"
	cp "$SH/apt-get" "$SH/pkg"
}
# shim_calls [all]: the update calls in order, joined with "|" (with "all": also `apt-get install` calls)
shim_calls() {
	if [ "${1:-}" = all ]; then cat "$SH/calls"; else grep -v '^apt-get install' "$SH/calls"; fi 2>/dev/null | tr '\n' '|' | sed 's/|$//'
}
nothing_installed() {
	check_not "nothing installed (Termux glibc)" test -e "$P/glibc/lib/libc.so.6"
	check_not "nothing installed (libexec)" test -e "$LIBEXEC"
	check_not "nothing installed (\$PREFIX/bin/claude)" test -e "$P/bin/claude"
}
ROT="did not deliver its package lists (it may be synchronising); asking pkg to pick a mirror again"
# termux-change-repo's choice: a link to one mirror file or to a group directory; absent in the image (all mirrors)
CHOSEN=$P/etc/termux/chosen_mirrors
mkdir -p "$P/etc/termux"
# mirror A: the URL the stand-in pkg writes when it "picks" one.mirror.invalid (sync HOST), so that the product sees
# A in sources.list after such a pick
ONE_URL=https://one.mirror.invalid/termux/apt/termux-main
printf '# sourced by pkg\nWEIGHT=1\nMAIN="%s"\n' "$ONE_URL" >"$HOME/one-mirror"
G=$HOME/mirror-groups # group directories live elsewhere; chosen_mirrors links to one (as termux-change-repo does)
mkdir -p "$G/several/sub" "$G/one"
cp "$HOME/one-mirror" "$G/several/one"
cp "$HOME/one-mirror" "$G/several/sub/two" # pkg counts with find, subdirectories included
# a group of one: pkg's find skips dpkg's and editors' leftovers (counted, they would make it a group of two);
# its file is written the other ways pkg's `source` reads: single quotes, trailing /, the last assignment wins
printf "WEIGHT=1\nMAIN=https://old.mirror.invalid/x\nMAIN='%s/'\n" "$ONE_URL" >"$G/one/one"
for f in one.dpkg-old one.dpkg-new one~; do
	printf 'WEIGHT=1\nMAIN="https://%s.mirror.invalid/termux-main"\n' "${f//[.~]/-}" >"$G/one/$f"
done
FINAL1="claude-termux: could not install the required Termux packages (glibc-repo, glibc, termux-exec-glibc)."
FINAL2="claude-termux: Check the network connection, run 'pkg update' and then this installer again."
HINT="termux-change-repo"

section "mirror rotation: apt-get update reports a package lock (INS-7 path, no pkg call)"
shim_setup lock lock lock lock lock lock
touch "$SH/install-lock"
run_cap rot-lock env PATH="$SH:$PATH" bash /repo/install.sh --wrapper-only
show "$LASTLOG" 8
assert_rc "install.sh exits 1" 1
assert_contains "the installer names the lock" "$SERR" \
	"claude-termux: another pkg/apt process is running (it holds the package lock). Wait for it to finish, then run the installer again."
assert_not_contains "and does not blame the network" "$SERR" "Check the network connection"
assert_eq "no pkg call and no install attempt: the only call is apt-get update" "$(shim_calls all)" "apt-get update"
assert_not_contains "no mirror rotation" "$SOUT" "$ROT"
nothing_installed

section "mirror rotation: three bad picks in a row (INS-5)"
shim_setup sync "sync bad-0.mirror.invalid" "sync bad-1.mirror.invalid" "sync bad-2.mirror.invalid" "sync bad-3.mirror.invalid" "sync bad-4.mirror.invalid"
run_cap rot-3bad env PATH="$SH:$PATH" bash /repo/install.sh --wrapper-only
show "$LASTLOG" 14
assert_rc "install.sh exits 1" 1
assert_contains "one progress line per pick, naming the mirror that failed" "$SOUT" \
	"claude-termux: the package mirror bad-0.mirror.invalid $ROT (1/3)..." \
	"claude-termux: the package mirror bad-1.mirror.invalid $ROT (2/3)..." \
	"claude-termux: the package mirror bad-2.mirror.invalid $ROT (3/3)..."
assert_not_contains "no fourth pick" "$SOUT" "(4/3)"
assert_eq "calls: apt-get update, pkg update, exactly three pkg --check-mirror update" "$(shim_calls)" \
	"apt-get update|pkg update -y|pkg --check-mirror update|pkg --check-mirror update|pkg --check-mirror update"
assert_contains "the final message keeps what it said and names termux-change-repo" "$SERR" "$FINAL1" "$FINAL2" "$HINT"
assert_contains "pkg's output went to the installer's log" "$(cat "${TMPDIR:-$P/tmp}/claude-code-termux.log" 2>/dev/null)" \
	"Picking mirror: (0) $P/etc/termux/mirrors/test/bad-3.mirror.invalid" "Mirror sync in progress?"
nothing_installed

section "mirror rotation: a third-party source fails, the main mirror is fine (no rotation)"
shim_setup third third third third third third
run_cap rot-third env PATH="$SH:$PATH" bash /repo/install.sh --wrapper-only
show "$LASTLOG" 8
assert_eq "calls: apt-get update and pkg update only, no pkg --check-mirror" "$(shim_calls)" "apt-get update|pkg update -y"
assert_not_contains "no mirror rotation" "$SOUT" "$ROT"
nothing_installed

section "mirror rotation: a pkg that does not know --check-mirror (one call, no more)"
# also: a chosen mirror group (a link to a directory) with several mirrors, one of them in a subdirectory, rotates
ln -s "$G/several" "$CHOSEN"
shim_setup sync "sync bad-0.mirror.invalid" unknown unknown unknown unknown
run_cap rot-unknown env PATH="$SH:$PATH" bash /repo/install.sh --wrapper-only
show "$LASTLOG" 10
assert_rc "install.sh exits 1" 1
assert_eq "calls: exactly one pkg --check-mirror update" "$(shim_calls)" \
	"apt-get update|pkg update -y|pkg --check-mirror update"
assert_contains "the one attempt is announced" "$SOUT" "claude-termux: the package mirror bad-0.mirror.invalid $ROT (1/3)..."
assert_not_contains "no second attempt" "$SOUT" "(2/3)"
assert_contains "the final message names termux-change-repo" "$SERR" "$FINAL1" "$HINT"
nothing_installed
rm -f "$CHOSEN"

# pkg's select_mirror keeps the current mirror when it may not choose: then a --check-mirror call cannot help.
# With one chosen mirror pkg may only move to it, so these cases hold only while sources.list names that very mirror
# (A) when the installer looks: no_pick_case puts A there (the stand-ins' plain `sync` leaves sources.list alone).
no_pick_case() { # NAME [env assignments...]: run the installer on a mid-sync main mirror A; expect no rotation
	local name=$1
	shift
	shim_setup sync sync sync sync sync # extra calls (the old product made three more) fail the same way
	echo "deb $ONE_URL stable main" >"$P/etc/apt/sources.list"
	run_cap "rot-nopick-$name" env "$@" PATH="$SH:$PATH" bash /repo/install.sh --wrapper-only
	show "$LASTLOG" 8
	assert_rc "install.sh exits 1" 1
	assert_eq "calls: apt-get update and pkg update only, no pkg --check-mirror" "$(shim_calls)" "apt-get update|pkg update -y"
	assert_not_contains "no announced pick" "$SOUT" "did not deliver its package lists"
	assert_contains "the final message names termux-change-repo" "$SERR" "$FINAL1" "$HINT"
	nothing_installed
}
# pkg moves to the one chosen mirror A when another mirror B failed: one announced call, then A is the current mirror
one_pick_case() { # NAME
	shim_setup sync "sync b.mirror.invalid" "sync one.mirror.invalid" sync sync sync
	run_cap "rot-onepick-$1" env PATH="$SH:$PATH" bash /repo/install.sh --wrapper-only
	show "$LASTLOG" 10
	assert_rc "install.sh exits 1" 1
	assert_eq "calls: exactly one pkg --check-mirror update (it moves to A, which fails too)" "$(shim_calls)" \
		"apt-get update|pkg update -y|pkg --check-mirror update"
	assert_contains "the one call is announced, naming the failed mirror B" "$SOUT" "claude-termux: the package mirror b.mirror.invalid $ROT (1/3)..."
	assert_not_contains "no second call: the one chosen mirror is now the current one" "$SOUT" "(2/3)"
	assert_contains "the final message names termux-change-repo" "$SERR" "$FINAL1" "$HINT"
	nothing_installed
}
section "mirror rotation: the single chosen mirror is the one that failed (no --check-mirror call)"
ln -s "$HOME/one-mirror" "$CHOSEN"
no_pick_case single
section "mirror rotation: a single mirror A is chosen, sources.list names another mirror B (one call)"
one_pick_case single
rm -f "$CHOSEN"
section "mirror rotation: the only mirror of the chosen group is the one that failed (no --check-mirror call)"
ln -s "$G/one" "$CHOSEN"
no_pick_case group1
section "mirror rotation: a group of one mirror A is chosen, sources.list names another mirror B (one call)"
one_pick_case group1
rm -f "$CHOSEN"
section "mirror rotation: TERMUX_PKG_NO_MIRROR_SELECT is set (no --check-mirror call)"
no_pick_case noselect TERMUX_PKG_NO_MIRROR_SELECT=1
rm -rf "$SH"
cp "$HOME/sources.list.pristine" "$P/etc/apt/sources.list"

section "dead apt mirror in sources.list (INS-5, A10)"
cp "$P/etc/apt/sources.list" "$HOME/sources.list.orig"
echo 'deb http://127.0.0.1:9/termux-main stable main' >"$P/etc/apt/sources.list"
rm -rf "$P"/var/lib/apt/lists/* 2>/dev/null # no index of an earlier, working update
run_cap aptdead-control bash -c 'apt-get -y -q update 2>&1; echo "apt-rc=$?"'
assert_contains "control: apt-get update exits 0 although every source failed" "$OUT" "apt-rc=0" "Failed to fetch"
run_cap deadmirror bash /repo/install.sh --wrapper-only
show "$LASTLOG" 12
if [ "$RC" != 0 ]; then sed 's/^/      | /' "${TMPDIR:-$P/tmp}/claude-code-termux.log" 2>/dev/null | tail -n 25; fi
assert_rc "install.sh --wrapper-only exits 0" 0
load_config
check "the Termux glibc runtime is installed" test -x "${C_LDSO:-/nonexistent}"
check "termux-exec-glibc is installed" test -e "$P/glibc/lib/libtermux-exec.so"
if grep -v '^[[:space:]]*#' "$P/etc/apt/sources.list" | grep -q '127\.0\.0\.1:9'; then
	bad "sources.list still points at the dead mirror"
else
	ok "sources.list was moved to a live mirror by pkg update ($(grep -v '^[[:space:]]*#' "$P/etc/apt/sources.list" | grep -m1 . | cut -c1-70))"
fi
run_cap status claude-termux status
assert_rc "claude-termux status exits 0" 0
assert_contains "status: the runtime packages are there" "$OUT" "packages: glibc "
assert_not_contains "status: no runtime package is missing" "$OUT" "MISSING"

section "mirror rotation: a main mirror in the middle of a sync (INS-5)"
# back to a Termux without the glibc runtime (the section above installed it)
run_cap purge-runtime env DEBIAN_FRONTEND=noninteractive apt-get -y -q --allow-remove-essential purge --autoremove termux-exec-glibc glibc glibc-repo
check_not "fixture: the Termux glibc runtime is gone again" test -e "$P/glibc/lib/libc.so.6"
shim_setup sync "sync sync-0.mirror.invalid" "sync sync-1.mirror.invalid" real
run_cap rot-midsync env PATH="$SH:$PATH" bash /repo/install.sh --wrapper-only
show "$LASTLOG" 14
if [ "$RC" != 0 ]; then sed 's/^/      | /' "${TMPDIR:-$P/tmp}/claude-code-termux.log" 2>/dev/null | tail -n 25; fi
assert_rc "install.sh --wrapper-only exits 0" 0
assert_contains "two progress lines, each naming the mirror that failed" "$SOUT" \
	"claude-termux: the package mirror sync-0.mirror.invalid $ROT (1/3)..." \
	"claude-termux: the package mirror sync-1.mirror.invalid $ROT (2/3)..."
assert_not_contains "no third pick" "$SOUT" "(3/3)"
assert_eq "calls: apt-get update, pkg update, two pkg --check-mirror update, then apt-get update for glibc-repo" "$(shim_calls)" \
	"apt-get update|pkg update -y|pkg --check-mirror update|pkg --check-mirror update|apt-get update"
load_config
check "the Termux glibc runtime is installed" test -x "${C_LDSO:-/nonexistent}"
check "termux-exec-glibc is installed" test -e "$P/glibc/lib/libtermux-exec.so"
rm -rf "$SH"
finish
