#!/data/data/com.termux/files/usr/bin/bash
# SessionStart hook: keeps the Claude process that runs it alive until the file $CCT_HOLD_RELEASE exists (max
# $CCT_HOLD_MAX s). Writes the pid of that process to $CCT_HOLD_READY first.
echo "$PPID" >"$CCT_HOLD_READY"
end=$((SECONDS + ${CCT_HOLD_MAX:-180}))
while [ ! -e "$CCT_HOLD_RELEASE" ] && [ "$SECONDS" -lt "$end" ]; do sleep 0.2; done
