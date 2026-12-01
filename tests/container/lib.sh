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
# Run claude with a Bun preload probe script (F7: BUN_OPTIONS --preload is honoured by the standalone binary)
probe_env() { # NAME [extra env assignments...]
	local n=$1
	shift
	run_cap "$n" env "$@" BUN_OPTIONS="--preload /t/container/js/env-probe.js" claude --version
}
probe_get() { sed -n "s/^CCT_ENV $1=//p" <<<"$SOUT" | head -n1; }
