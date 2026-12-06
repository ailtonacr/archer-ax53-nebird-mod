#!/bin/sh
# Host or target contract test. No network/ASIC writes, no daemonized fixture.
# Run inside an isolated test environment, never during a live transition.
set -eu
export LC_ALL=C
candidate=$(command -v "${1:-timeout}") || { echo 'timeout missing' >&2; exit 1; }
[ -f "$candidate" ] && [ -x "$candidate" ] || exit 1
before=$(sha256sum "$candidate") || exit 1
before=${before%% *}
command -v sh >/dev/null 2>&1
umask 077
tmp=$(mktemp -d)
trap 'rm -f "$tmp/child"; rmdir "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
fail() { echo "FAIL timeout contract: $*" >&2; exit 1; }
now() {
    awk 'NR==1 && $1~/^[0-9]+\.[0-9]+$/{sub(/\..*/, "", $1); print $1;ok=1} END{exit !ok}' /proc/uptime
}
assert_duration() {
    end=$(now) || fail 'monotonic clock unavailable'
    elapsed=$((end-start))
    [ "$elapsed" -ge "$1" ] && [ "$elapsed" -le "$2" ] || fail "duration ${elapsed}s outside $1..$2"
}
[ "$("$candidate" -k 1 3 sh -c 'printf %s success')" = success ] || fail 'normal stdout/status'
rc=0
"$candidate" -k 1 3 sh -c 'exit 42' || rc=$?
[ "$rc" -eq 42 ] || fail 'application status not preserved'
start=$(now) || fail 'monotonic clock unavailable'
rc=0
"$candidate" -k 1 1 sh -c 'sleep 8' || rc=$?
[ "$rc" -eq 124 ] || fail "TERM deadline status $rc"
assert_duration 1 4
# Both shell and child inherit ignored TERM; hard-kill must reach the group.
start=$(now) || fail 'monotonic clock unavailable'
rc=0
"$candidate" -k 1 1 sh -c '
    trap "" TERM
    sleep 8 &
    child=$!
    line=$(cat "/proc/$child/stat") || exit 1
    line=${line##*) }
    birth=$(printf "%s\n" "$line" | awk "{print \$20}") || exit 1
    printf "%s %s\n" "$child" "$birth" > "$1"
    wait "$child"
' sh "$tmp/child" || rc=$?
[ "$rc" -eq 137 ] || fail "KILL deadline status $rc"
assert_duration 2 5
read -r pid birth extra < "$tmp/child" || fail 'missing child identity'
case "$pid" in ''|*[!0-9]*) fail 'invalid child PID';; esac
case "$birth" in ''|*[!0-9]*) fail 'invalid child birth';; esac
[ -z "$extra" ] || fail 'invalid child identity'
# Allow a killed process to be reaped. A zombie cannot execute writes.
child_inert() {
    [ -d "/proc/$pid" ] || return 0
    line=$(cat "/proc/$pid/stat" 2>/dev/null) || { [ ! -d "/proc/$pid" ]; return $?; }
    line=${line##*) }
    printf '%s\n' "$line" | awk -v birth="$birth" 'NF>=20 && ($20!=birth || $1=="Z" || $1=="X"){ok=1}END{exit !ok}'
}
n=0
until child_inert; do
    [ "$n" -lt 2 ] || fail 'live descendant after hard deadline'
    n=$((n+1)); sleep 1
done
# Inner foreground timeout must not escape the outer adapter group.
rc=0
"$candidate" --foreground -k 1 1 sh -c 'exec sleep 8' || rc=$?
[ "$rc" -eq 124 ] || fail "foreground deadline status $rc"
start=$(now) || fail 'monotonic clock unavailable'
rm -f "$tmp/child"
rc=0
"$candidate" -k 1 1 sh -c 'trap "" TERM; "$1" --foreground -k 1 8 sh -c '"'"'
    trap "" TERM
    line=$(cat /proc/$$/stat) || exit 1
    line=${line##*) }
    birth=$(printf "%s\n" "$line" | awk "{print \$20}") || exit 1
    printf "%s %s\n" "$$" "$birth" > "$1"
    exec sleep 8
'"'"' sh "$2"' sh "$candidate" "$tmp/child" || rc=$?
[ "$rc" -eq 137 ] || fail "nested outer deadline status $rc"
assert_duration 2 5
read -r pid birth extra < "$tmp/child" || fail 'missing nested child identity'
case "$pid" in ''|*[!0-9]*) fail 'invalid nested PID';; esac
case "$birth" in ''|*[!0-9]*) fail 'invalid nested birth';; esac
[ -z "$extra" ] || fail 'invalid nested identity'
n=0
until child_inert; do
    [ "$n" -lt 2 ] || fail 'live nested child after outer deadline'
    n=$((n+1)); sleep 1
done
printf '%s\n' 'OK: timeout preserves status/output, TERM deadline, KILL grace and descendant group termination'
after=$(sha256sum "$candidate") || exit 1
[ "${after%% *}" = "$before" ] || fail 'candidate changed during test'
printf 'timeout_contract=2\nmachine=%s\ntimeout_sha256=%s\n' "$(uname -m)" "$before"
