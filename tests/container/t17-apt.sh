#!/data/data/com.termux/files/usr/bin/bash
# T17, second container (PRISTINE image: no glibc yet, so the installer has to use apt): the package step.
#  - INS-7 (A9): apt gives up on the package lock that another pkg/apt holds -> the installer says exactly that,
#    not "check the network". apt itself waits 5 minutes for the lock, so the lock failure is played by a stand-in
#    `apt-get` in front of the real one that fails `install` with apt's own lock messages.
#  - INS-5 (A10): every source in sources.list is dead. `apt-get update` exits 0 all the same; the installer has
#    to notice, let `pkg update` pick a live mirror, and install the runtime.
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
finish
