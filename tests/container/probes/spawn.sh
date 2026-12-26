#!/data/data/com.termux/files/usr/bin/bash
# SessionStart hook: that it runs at all proves that Claude started `/bin/sh -c`, and that shell a bionic bash. Then it
# reports as "CCT_SPAWN <case> ok|fail <detail>" to $CCT_PROBE_OUT whether other bionic programs start with the
# environment Claude hands down (no dangling LD_PRELOAD, G9).
t() {
	local n=$1 o
	shift
	if o=$("$@" 2>&1); then echo "CCT_SPAWN $n ok ${o%%$'\n'*}"; else echo "CCT_SPAWN $n fail rc=$? ${o%%$'\n'*}"; fi
}
{
	echo "CCT_SPAWN hook-shell ok"
	t bash "$PREFIX/bin/bash" -c 'echo bionic-child-ok'
	t coreutils "$PREFIX/bin/ls" -d "$PREFIX"
	t bash-grandchild "$PREFIX/bin/bash" -c "$PREFIX/bin/date +%Y"
	[ -z "${CCT_SPAWN_SCRIPT:-}" ] || t env-shebang "$CCT_SPAWN_SCRIPT"
} >"$CCT_PROBE_OUT"
