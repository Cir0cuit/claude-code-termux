#!/data/data/com.termux/files/usr/bin/bash
# A stand-in for curl (T17, INS-3). The test copies it as "curl" into a directory that it puts first in PATH.
# Everything is passed to the real curl, except the downloads of the release file (a URL that contains
# $CCT_SHIM_MATCH): the n-th of those does what the n-th word of $CCT_SHIM_PLAN says (default: real).
#   real   the real curl
#   kill   dies of SIGKILL at once: what the installer sees when Android kills its curl (status 137)
#   <N>    lets the real curl run for up to 2 seconds, then exits with status N like a curl error would
# The number of release-file downloads so far is kept in the file "calls" next to this script.
real=${PREFIX:-/data/data/com.termux/files/usr}/bin/curl
if [ -n "${CCT_SHIM_MATCH:-}" ]; then
	case "$*" in
	*"$CCT_SHIM_MATCH"*)
		calls=${BASH_SOURCE[0]%/*}/calls
		n=0
		[ -r "$calls" ] && read -r n <"$calls"
		n=$((n + 1))
		echo "$n" >"$calls"
		read -r -a plan <<<"${CCT_SHIM_PLAN:-}"
		act=${plan[n - 1]:-real}
		case $act in
		real) ;;
		kill) kill -KILL $$ ;;
		*)
			timeout 2 "$real" "$@" 2>/dev/null
			echo "curl: ($act) simulated by the test" >&2
			exit "$act"
			;;
		esac
		;;
	esac
fi
exec "$real" "$@"
