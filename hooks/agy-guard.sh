#!/bin/sh
# Antigravity permits a tool when a hook crashes or exceeds its timeout.
# Keep the shell in charge of the answer even before Python starts.
deny() {
    printf '%s\n' '{"decision":"deny","reason":"Delamain agy shell guard failed before returning a decision"}'
}

output=$(/usr/bin/mktemp) || { deny; exit 0; }
cleanup() {
    [ -z "${watchdog:-}" ] || kill -TERM "$watchdog" 2>/dev/null || :
    /bin/rm "$output"
}
timed_out() {
    kill -KILL "$handler" 2>/dev/null || :
    deny
    exit 0
}
trap cleanup 0
trap timed_out ALRM

exec 3<&0
"$HUB_BIN/run-python" "$HUB_BIN/../hooks/agy_guard.py" agy <&3 3<&- >"$output" &
handler=$!
(
    /bin/sleep 8 &
    timer=$!
    trap 'kill -TERM "$timer" 2>/dev/null; exit 0' TERM
    wait "$timer" && kill -ALRM "$$"
) </dev/null >/dev/null 2>&1 &
watchdog=$!
exec 3<&-

if ! wait "$handler"; then
    deny
    exit 0
fi
answer=$(/bin/cat "$output")
# Accept only the adapter's single JSON decision. A deny reason is a JSON string.
case "$answer" in
    '{"decision": "allow"}') printf '%s\n' "$answer" ;;
    *'
'*) deny ;;
    *)
        if printf '%s\n' "$answer" | LC_ALL=C /usr/bin/grep -Eq '^\{"decision": "deny", "reason": "([^"\\[:cntrl:]]|\\(["\\/bfnrt]|u[0-9a-fA-F]{4}))*"\}$'; then
            printf '%s\n' "$answer"
        else
            deny
        fi
        ;;
esac
