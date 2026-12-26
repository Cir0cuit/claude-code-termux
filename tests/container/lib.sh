# shellcheck shell=bash
# Sourced by every in-container test script (runs inside Termux as uid 1000, or as root for refusal tests).
# Provides: env (from /out/env.sh, written by the host), phone env, assertion helpers, product helpers.
# Output protocol (parsed by humans and by run.sh): "  ok   - ...", "  FAIL - ...", "  .... note", "# section".
set -u
# shellcheck disable=SC1091
. /out/env.sh
P=${PREFIX:-/data/data/com.termux/files/usr}
LIBEXEC=$P/libexec/claude-code-termux
VERS=${XDG_DATA_HOME:-$HOME/.local/share}/claude/versions
RT=$VERS/termux
OUTD=/out
export PATH=${PATH:-$P/bin}

# Sandbox-only: a TLS-intercepting proxy needs its CA for apt/curl/Bun (not needed on real phones).
if [ "${CCT_CA:-0}" = 1 ]; then export NODE_EXTRA_CA_CERTS=/ca-bundle.crt SSL_CERT_FILE=/ca-bundle.crt; fi
[ -n "${CCT_MIRROR:-}" ] && export CLAUDE_TERMUX_DOWNLOAD_BASE=$CCT_MIRROR

# What the Termux app exports on a phone (the container has neither): TERMUX_VERSION and termux-exec's LD_PRELOAD.
phone_env() {
	export TERMUX_VERSION=0.118.3 TERMUX_APP__PACKAGE_NAME=com.termux TERMUX__PREFIX=$P
	if [ -f "$P/lib/libtermux-exec-ld-preload.so" ]; then
		export LD_PRELOAD=$P/lib/libtermux-exec-ld-preload.so
	elif [ -f "$P/lib/libtermux-exec.so" ]; then
		export LD_PRELOAD=$P/lib/libtermux-exec.so
	fi
}
no_phone_env() { unset TERMUX_VERSION TERMUX_APP__PACKAGE_NAME TERMUX__PREFIX LD_PRELOAD; }
[ "${CCT_PHONE_ENV:-1}" = 1 ] && phone_env

# ---- assertions -------------------------------------------------------------------------------------------------
FAILS=0
NCHECK=0
section() { printf '# %s\n' "$*"; }
note() { printf '  .... %s\n' "$*"; }
ok() { NCHECK=$((NCHECK + 1)); printf '  ok   - %s\n' "$*"; }
bad() { NCHECK=$((NCHECK + 1)); FAILS=$((FAILS + 1)); printf '  FAIL - %s\n' "$*"; }
# check DESC CMD... : ok if CMD succeeds (CMD output suppressed)
# skip DESC: a sub-check that cannot run in this environment (qemu, missing compiler...): visible, counted by run.sh
skip() { printf '  SKIP - %s\n' "$*"; }
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
check_not() { local d=$1; shift; if "$@" >/dev/null 2>&1; then bad "$d"; else ok "$d"; fi; }
has() { [[ $1 == *"$2"* ]]; }
# assert_contains DESC HAYSTACK NEEDLE...
assert_contains() {
	local d=$1 h=$2 n
	shift 2
	for n in "$@"; do has "$h" "$n" || { bad "$d (missing: '$n')"; return 1; }; done
	ok "$d"
}
assert_not_contains() {
	local d=$1 h=$2 n
	shift 2
	for n in "$@"; do has "$h" "$n" && { bad "$d (unexpected: '$n')"; return 1; }; done
	ok "$d"
}
assert_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
assert_ne() { if [ "$2" != "$3" ]; then ok "$1"; else bad "$1 (both '$2')"; fi; }
assert_rc() { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1 (rc=$RC, want $2; see $LASTLOG)"; fi; }
assert_rc_nonzero() { if [ "$RC" != 0 ]; then ok "$1"; else bad "$1 (rc=0, want non-zero; see $LASTLOG)"; fi; }
assert_lt() { if awk -v a="$2" -v b="$3" 'BEGIN{exit !(a<b)}'; then ok "$1 ($2 < $3)"; else bad "$1 ($2 >= $3)"; fi; }
finish() {
	printf '# %d checks, %d failed\n' "$NCHECK" "$FAILS"
	[ "$FAILS" = 0 ] && [ "$NCHECK" -gt 0 ]
	exit $?
}
strip_ansi() { sed 's/\x1b\[[0-9;?]*[a-zA-Z]//g; s/\r//g'; }
now() { date +%s.%N; }

# run_cap NAME CMD... : run with stdin </dev/null, stdout+stderr -> /out/NAME.log (also NAME.out / NAME.err).
# Sets RC, OUT (combined, ANSI stripped), SOUT (stdout), SERR (stderr), DUR (seconds), LASTLOG.
run_cap() {
	local n=$1 t0 t1
	shift
	LASTLOG=$OUTD/$n.log
	t0=$(now)
	"$@" </dev/null >"$OUTD/$n.out" 2>"$OUTD/$n.err"
	RC=$?
	t1=$(now)
	DUR=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.2f", b-a}')
	SOUT=$(strip_ansi <"$OUTD/$n.out")
	SERR=$(strip_ansi <"$OUTD/$n.err")
	{ printf '$ %s\n' "$*"; cat "$OUTD/$n.out"; printf -- '--- stderr\n'; cat "$OUTD/$n.err"; printf -- '--- rc=%s dur=%ss\n' "$RC" "$DUR"; } >"$LASTLOG"
	OUT=$(printf '%s\n%s' "$SOUT" "$SERR")
	note "[$n] rc=$RC ${DUR}s ($*)"
}
# show the tail of the last captured log (for diagnosis in the test log)
show() { sed 's/^/      | /' "${1:-$LASTLOG}" | tail -n "${2:-25}"; }

# ---- environment detection ----------------------------------------------------------------------------------------
# qemu-user (arm64 image on an x86_64 host): /proc/<pid>/exe of every guest process is the qemu binary and
# ptrace/strace is not implemented, so in-use detection by exe path and strace-based checks cannot work there.
CCT_QEMU=0
case $(readlink "/proc/$$/exe" 2>/dev/null) in *qemu*) CCT_QEMU=1 ;; esac
is_qemu() { [ "$CCT_QEMU" = 1 ]; }
QEMU_WHY="qemu-user emulation: /proc/<pid>/exe is the qemu binary and ptrace is not implemented"
have_strace() { ! is_qemu && command -v strace >/dev/null 2>&1; }
# sig_ignored N: signal N was already ignored when this script started (bash cannot trap such a signal, and
# neither can anything started from here). termux-docker's entrypoint does that to some signals when the container
# has no terminal.
sig_ignored() {
	local m
	m=$(sed -n 's/^SigIgn:[[:space:]]*//p' "/proc/$$/status" 2>/dev/null)
	[ -n "$m" ] && [ $(((16#$m >> ($1 - 1)) & 1)) = 1 ]
}

# ---- fake "Claude" binaries (tests/fixtures/fake.c, built on the host, mounted at /fakes) -------------------------
#   good-<ver> (MODE 4) for 90.0.1-90.0.4, 91.0.1-91.0.3, 92.0.1-92.0.3, 93.0.1-93.0.3; segv 99.0.8; initcrash 99.0.4;
#   rgsigsys 99.0.3; wrongver 99.0.9; hang 99.0.6; spawncrash 99.0.5 (crashes when a hook makes it start a child);
#   selfkill 99.0.7 (--version dies of SIGKILL at once); good-99.0.6 (a good build of the version `hang` claims)
have_fakes() { [ -n "${CCT_FAKES:-}" ] && [ -x "$CCT_FAKES/good-90.0.1" ]; }
# stage_fake NAME VERSION [MTIME-EPOCH]: put a fake into VERS/VERSION the way Claude's updater does (temp + rename)
stage_fake() {
	local tmp=$VERS/$2.tmp.$$.fake
	mkdir -p "$VERS"
	cp "$CCT_FAKES/$1" "$tmp" && chmod 755 "$tmp" || return 1
	[ -z "${3:-}" ] || touch -d "@$3" "$tmp"
	mv -f "$tmp" "$VERS/$2"
}
# gate_running VERSION: a step of the start-up check of VERSION runs right now - the `timeout` that adopt starts
# for the checked copy exists, so adopt is past copying and waits for the binary. (Matching only the name of the
# temp copy would also catch cp, chmod and set-interp, which end by themselves.)
gate_running() { pgrep -f "timeout -s KILL [0-9]+ [^ ]*/\\.${1//./\\.}\\.tmp\\.[0-9]+" >/dev/null 2>&1; }
# wait_gate VERSION [SECONDS]: wait until gate_running (default 90 s: under qemu adopt needs a while to get there)
wait_gate() {
	local end=$((SECONDS + ${2:-90}))
	while [ "$SECONDS" -lt "$end" ]; do
		gate_running "$1" && return 0
		sleep 0.1
	done
	return 1
}
# bad_field VERSION KEY: a field of RT/VERSION.bad
bad_field() { sed -n "s/^$2=//p" "$RT/$1.bad" 2>/dev/null | head -n1; }

# ---- product / Termux helpers ------------------------------------------------------------------------------------
STUB_MARKER='# claude-code-termux launcher stub'
is_our_stub() { [ -f "$1" ] && [ ! -L "$1" ] && grep -q "^$STUB_MARKER" "$1" 2>/dev/null; }
selected() { head -n1 "$RT/.selected" 2>/dev/null; }
# selected version, else whatever `claude --version` runs (for images without .selected, e.g. a prototype)
current_version() { selected || true; [ -s "$RT/.selected" ] || claude_version; }
mtime() { stat -c %Y "$1" 2>/dev/null; }
mode() { stat -c %a "$1" 2>/dev/null; }
first_version() { grep -oE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$1" | head -n1; }
claude_version() { claude --version </dev/null 2>/dev/null | head -n1 | grep -oE '^[0-9]+\.[0-9]+\.[0-9]+'; }
# newest pristine version file in $VERS (as Claude's updater names them)
newest_pristine() {
	local f
	for f in $(ls -t "$VERS" 2>/dev/null); do
		[[ $f =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.+_-]+)?$ ]] || continue
		[[ $f == *.tmp.* ]] && continue
		[ -f "$VERS/$f" ] && { echo "$f"; return 0; }
	done
	return 1
}
leftover_tmp() { ls -a "$RT" "$VERS" 2>/dev/null | grep -E '\.tmp\.' || true; }
mirror_binary_gets() { curl -fsS --max-time 10 "$CCT_MIRROR/__stats" 2>/dev/null | sed -n 's/.*"binary_gets": *\([0-9]*\).*/\1/p'; }
# mirror_stat KEY: a counter of the mirror's /__stats (binary_gets zst_gets plain_gets range_gets faults_fired)
mirror_stat() { curl -fsS --max-time 10 "$CCT_MIRROR/__stats" 2>/dev/null | sed -n "s/.*\"$1\": *\([0-9]*\).*/\1/p"; }
# mirror_fault MATCH MODE ARG [COUNT]: arm a fault (drop|flip|slow|status) for GETs whose path ends with MATCH
mirror_fault() { curl -fsS --max-time 10 "$CCT_MIRROR/__fault?match=$1&mode=$2&arg=$3&count=${4:-1}" >/dev/null; }
mirror_fault_clear() { curl -fsS --max-time 10 "$CCT_MIRROR/__fault?clear=1" >/dev/null; }
# the mirror serves the compressed artefact of VERSION for this platform
mirror_has_zst() { curl -fsS --max-time 10 "$CCT_MIRROR/$1/manifest.zst.json" 2>/dev/null | grep -q "\"$CCT_PLATFORM_T\""; }
manifest_checksum() { # version platform
	curl -fsS --max-time 20 "$CCT_MIRROR/$1/manifest.json" | tr -d '\n ' |
		sed -n "s/.*\"$2\":{[^}]*\"checksum\":\"\([0-9a-f]\{64\}\)\".*/\1/p"
}
# Simulate Claude's updater installing a new version: write versions/<v> atomically (temp + rename), mtime = now.
stage_version() { # version
	local v=$1 tmp
	mkdir -p "$VERS"
	tmp=$VERS/$v.tmp.$$.stage
	curl -fsS -o "$tmp" "$CCT_MIRROR/$v/$CCT_PLATFORM_T/claude" && chmod 755 "$tmp" && mv -f "$tmp" "$VERS/$v"
}
install_product() { run_cap "${1:-install}" bash /repo/install.sh "${@:2}"; }
bootstrap_second_stage() { bash -l -c true >/dev/null 2>&1; }
# load the installed wrapper config (CCT_LDSO etc.) into C_* variables, without polluting this shell
load_config() {
	C_LDSO=$(bash -c '. "$1" 2>/dev/null; printf %s "${CCT_LDSO:-}"' _ "$LIBEXEC/config")
	C_ARCH=$(bash -c '. "$1" 2>/dev/null; printf %s "${CCT_ARCH:-}"' _ "$LIBEXEC/config")
}
# run_hook NAME PROBE [env arguments...]: `claude --init-only` with container/probes/PROBE.sh as a SessionStart hook (F17,
# F18: Bun preload scripts, which did this before, are ignored since Claude Code 2.1.339). SOUT = what the probe
# wrote to $CCT_PROBE_OUT; it `exec`s, so that its $PPID is the Claude process.
hook_settings() { printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","timeout":300,"command":"exec %s/bin/bash /t/container/probes/%s.sh"}]}]}}' "$P" "$1"; }
run_hook() {
	local n=$1 probe=$2
	shift 2
	rm -f "$OUTD/$n.probe"
	run_cap "$n" env "$@" CCT_PROBE_OUT="$OUTD/$n.probe" claude --settings "$(hook_settings "$probe")" --init-only
	SOUT=$(cat "$OUTD/$n.probe" 2>/dev/null)
}
probe_env() { # NAME [env arguments...]
	local n=$1
	shift
	run_hook "$n" env "$@"
}
probe_get() { sed -n "s/^CCT_ENV $1=//p" <<<"$SOUT" | head -n1; }
