#!/data/data/com.termux/files/usr/bin/bash
# SessionStart hook (lib.sh, run_hook): prints the environment the launcher handed to the Claude process, plus its
# execPath, to $CCT_PROBE_OUT. Read from /proc, so it is exactly what the launcher exec'ed Claude with, not what
# Claude passes on to its children. Lines: "CCT_ENV <key>=<value>".
declare -A env=()
while IFS= read -r -d '' kv; do env[${kv%%=*}]=${kv#*=}; done <"/proc/$PPID/environ"
for k in LD_PRELOAD TERMUX_VERSION PREFIX TMPDIR USER TZ BROWSER BUN_FEATURE_FLAG_DISABLE_EPOLL_PWAIT2 PATH HOME \
	LD_LIBRARY_PATH ARGV0 CCT_NO_PIN_NOTE; do
	printf 'CCT_ENV %s=%s\n' "$k" "${env[$k]-<unset>}"
done >"$CCT_PROBE_OUT"
printf 'CCT_ENV execPath=%s\n' "$(readlink "/proc/$PPID/exe")" >>"$CCT_PROBE_OUT"
