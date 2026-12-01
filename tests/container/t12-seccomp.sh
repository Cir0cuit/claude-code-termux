#!/data/data/com.termux/files/usr/bin/bash
# T12 (install part): runs under the emulated Android 14 app seccomp filter (arm64-equivalent syscall list on
# x86_64, default SIGSYS, link/linkat = EACCES). Install from the base snapshot, then basic commands.
. /t/container/lib.sh
section "seccomp filter active"
assert_eq "/proc/self/status Seccomp" "$(awk '/^Seccomp:/{print $2}' /proc/self/status)" 2
touch "$HOME/.cct-l1"
check_not "hard links denied (SELinux emulation)" ln "$HOME/.cct-l1" "$HOME/.cct-l2"
rm -f "$HOME/.cct-l1" "$HOME/.cct-l2"

section "install.sh $CCT_OLD"
install_product install "$CCT_OLD"
show "$LASTLOG" 15
assert_rc "install.sh exits 0" 0
run_cap version claude --version
assert_rc "claude --version exits 0" 0
assert_contains "claude --version" "$SOUT" "$CCT_OLD (Claude Code)"
assert_not_contains "no seccomp trap in the gate/launcher" "$OUT" "Bad system call"
run_cap doctor timeout 180 claude doctor
show "$LASTLOG" 25
assert_contains "claude doctor: Running: native" "$OUT" "Running: native"
# as the Bash tool does it: from a bionic shell that carries the launcher's dual preload (G6/G7)
run_cap rg env LD_PRELOAD="$LIBEXEC/preload/\$LIB/libtermux-exec.so" bash -c 'exec -a rg "$1" --version' _ "$RT/$CCT_OLD"
assert_contains "multicall rg (exec -a) works under the filter" "$SOUT" "ripgrep"
run_cap status claude-termux status
assert_rc "claude-termux status exits 0" 0
finish
