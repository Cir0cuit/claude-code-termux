#!/usr/bin/env bash
# claude-code-termux docker test suite (SPEC sections 9 and 11). See tests/README.md.
#
# usage: tests/run.sh [--arch x86_64|aarch64] [--keep] [--list] [--rebuild-base] [test-id ...]
#   test-id: T01..T14 (also t1, 1, T4 ...). Default: every test marked "default" (all but T13).
#   --arch      architecture of the Termux images for the selected tests (default x86_64; T13 is always aarch64)
#   --keep      keep containers and the per-run installed snapshot image for inspection
#   --list      list tests and exit
#   --rebuild-base  rebuild the cached base snapshot image(s)
# Exit: 0 all selected tests passed, 1 a test failed, 2 harness/usage error.
set -uo pipefail
TESTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_DIR=$(cd "$TESTS_DIR/.." && pwd)
export TESTS_DIR REPO_DIR
# shellcheck source=lib/host.sh
. "$TESTS_DIR/lib/host.sh"

declare -a TEST_IDS=()
declare -A TEST_DESC=() TEST_DEFAULT=()
register() { TEST_IDS+=("$1"); TEST_DESC[$1]=$2; TEST_DEFAULT[$1]=$3; }
for f in "$TESTS_DIR"/cases/t[0-9][0-9]-*.sh; do
	# shellcheck disable=SC1090
	. "$f"
done

ARCH=x86_64 KEEP=0 LIST=0 REBUILD_BASE=0
declare -a WANT=()
while [ $# -gt 0 ]; do
	case $1 in
	--arch) ARCH=${2:-}; shift 2 ;;
	--arch=*) ARCH=${1#*=}; shift ;;
	--keep) KEEP=1; shift ;;
	--list) LIST=1; shift ;;
	--rebuild-base) REBUILD_BASE=1; shift ;;
	-h | --help) sed -n '2,10p' "$0"; exit 0 ;;
	-*) die "unknown option $1" ;;
	*)
		n=${1#[Tt]}
		[[ $n =~ ^[0-9]+$ ]] || die "bad test id '$1'"
		id=$(printf 'T%02d' "$((10#$n))")
		[ -n "${TEST_DESC[$id]:-}" ] || die "unknown test $1 (see --list)"
		WANT+=("$id"); shift ;;
	esac
done
case $ARCH in x86_64 | aarch64) ;; *) die "--arch must be x86_64 or aarch64" ;; esac
export ARCH KEEP REBUILD_BASE

if [ "$LIST" = 1 ]; then
	for id in "${TEST_IDS[@]}"; do printf '%s  %-8s %s\n' "$id" "${TEST_DEFAULT[$id]}" "${TEST_DESC[$id]}"; done
	exit 0
fi
if [ ${#WANT[@]} = 0 ]; then
	for id in "${TEST_IDS[@]}"; do [ "${TEST_DEFAULT[$id]}" = default ] && WANT+=("$id"); done
fi

run_setup
trap 'run_cleanup' EXIT
trap 'exit 130' INT TERM
resolve_versions
say "run $RUN_ID  arch=$ARCH  versions: OLD=$OLD NEW=$NEW (upstream latest: ${UPSTREAM_LATEST:-unknown})"
say "image base: $IMAGE_BASE  phone fs fixture: $PHONE_FS  phone env: $PHONE_ENV  CA bundle: ${CCT_TEST_CA_BUNDLE:-none}"
say "logs: $RUN_OUT"
arches=("$ARCH")
for id in "${WANT[@]}"; do [ "$id" = T13 ] && [ "$ARCH" != aarch64 ] && arches+=(aarch64); done
mirror_prepare "${arches[@]}" || die "cannot prepare the local release mirror (set CCT_TEST_CACHE or allow downloads)"
[ -f "$REPO_DIR/install.sh" ] && cp "$REPO_DIR/install.sh" "$MIRROR_DIR/install.sh"
mirror_start
say "local mirror: $MIRROR_URL ($MIRROR_DIR)"

declare -A RESULT=() TIME=()
for id in "${WANT[@]}"; do
	CUR_TEST=$id
	T_OUT=$RUN_OUT/$id
	mkdir -p "$T_OUT"
	export CUR_TEST T_OUT
	printf '\n=== %s %s\n' "$id" "${TEST_DESC[$id]}"
	t0=$(date +%s)
	(
		H_FAILS=0
		"test_$id"
		rc=$?
		[ "$rc" = 0 ] && [ "$H_FAILS" != 0 ] && rc=1
		exit "$rc"
	) >"$RUN_OUT/$id.log" 2>&1 &
	tpid=$!
	# live progress: section headers and failures
	tail -n +1 -F --pid="$tpid" "$RUN_OUT/$id.log" 2>/dev/null | grep --line-buffered -E '^(#|## |  FAIL|WARN|SKIP)' &
	wait "$tpid"
	rc=$?
	sleep 0.3
	TIME[$id]=$(($(date +%s) - t0))
	case $rc in 0) RESULT[$id]=PASS ;; 3) RESULT[$id]=SKIP ;; *) RESULT[$id]=FAIL ;; esac
	printf '%s %s (%ss)  log: %s\n' "${RESULT[$id]}" "$id" "${TIME[$id]}" "$RUN_OUT/$id.log"
done

printf '\n==== summary (run %s, arch %s)\n' "$RUN_ID" "$ARCH"
fail=0
for id in "${WANT[@]}"; do
	printf '%-4s %-5s %5ss  %s\n' "$id" "${RESULT[$id]}" "${TIME[$id]}" "${TEST_DESC[$id]}"
	[ "${RESULT[$id]}" = FAIL ] && fail=1
done
printf 'logs: %s\n' "$RUN_OUT"
exit $fail
