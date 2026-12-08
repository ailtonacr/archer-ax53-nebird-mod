#!/bin/sh
# Real private processes exercise the production queue functions. No network
# or ASIC operations are invoked; only the worker command and init identity
# are adapted to the isolated fixture.
set -eu
umask 077
if [ -z "${GF_QUEUE_FIXTURE:-}" ]; then
    GF_TEST_ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
    GF_QUEUE_FIXTURE=$(mktemp -d)
    export GF_TEST_ROOT GF_QUEUE_FIXTURE
    trap 'rm -rf "$GF_QUEUE_FIXTURE"' EXIT
    cp "$0" "$GF_QUEUE_FIXTURE/worker"
    chmod 700 "$GF_QUEUE_FIXTURE/worker"
    "$GF_QUEUE_FIXTURE/worker"
    exit $?
fi
RUN="$GF_QUEUE_FIXTURE/run"
LOCK="$RUN/ax53-network.lock"
LIB="$GF_TEST_ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$GF_TEST_ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
mkdir -p "$RUN"
. "$LIB/process-lock.sh"
awk '/^controller_command\(\) \{/{inside=1} /^supervise\(\) \{/{inside=0} inside{print}' "$CLI" > "$GF_QUEUE_FIXTURE/queue.sh.tmp.$$"
mv "$GF_QUEUE_FIXTURE/queue.sh.tmp.$$" "$GF_QUEUE_FIXTURE/queue.sh"
. "$GF_QUEUE_FIXTURE/queue.sh"
controller_identity() {
    [ "$(gf_owner_state "$RUN/gateway-failover.controller")" = live ] || return 1
    cat "$RUN/gateway-failover.controller"
}
die() { printf '%s\n' "$*" >&2; exit 1; }
case "${1:-}" in
    process-dhcp-events)
        printf 'service\n' >> "$RUN/service-trace"
        exit 0;;
    set-test)
        printf 'arg:%s\n' "$2" "$3" "$4"
        printf 'worker-error\n' >&2
        printf 'executed\n' >> "$RUN/trace"
        exit 42;;
    submit)
        shift
        controller_submit "$@"
        exit $?;;
    admit)
        shift
        controller_admit "$@"
        printf 'direct-worker\n'
        exit 0;;
esac
controller_epoch=$(gf_identity "$$")
printf '%s\n' "$controller_epoch" > "$RUN/gateway-failover.controller"
# Synchronous supervisor child is admitted without re-queueing.
"$0" admit set-test > "$RUN/direct"
[ "$(cat "$RUN/direct")" = direct-worker ]
# A non-worker submits to the actual queue; the worker preserves argv and RC.
"$0" submit "$controller_epoch" set-test 'a b' '$literal' '' > "$RUN/out" 2> "$RUN/err" &
caller=$!
n=0
until controller_has_requests; do
    [ "$n" -lt 5 ] || exit 1
    n=$((n+1)); sleep 1
done
controller_dispatch_one "$controller_epoch"
rc=0
wait "$caller" || rc=$?
[ "$rc" -eq 42 ]
[ "$(cat "$RUN/out")" = "$(printf 'arg:a b\narg:$literal\narg:')" ]
[ "$(cat "$RUN/err")" = worker-error ]
[ "$(cat "$RUN/trace")" = executed ]
# An obsolete epoch is not replayed even if its caller is still alive.
job="$RUN/gateway-failover.queue/request.old"
mkdir "$job"
gf_identity "$$" > "$job/caller"
printf '1 1\n' > "$job/controller"
printf 'set-test\nwrong\nwrong\nwrong\n' > "$job/argv"
if controller_has_requests || controller_dispatch_one "$controller_epoch"; then exit 1; fi
[ ! -e "$job" ]
[ "$(cat "$RUN/trace")" = executed ]
# Loss of the supervisor generation is an indeterminate result, never
# interpreted as success or replayed under the new owner.
"$0" submit "$controller_epoch" set-test 'no' 'no' 'no' > "$RUN/lost-out" 2> "$RUN/lost-err" &
caller=$!
n=0
until controller_has_requests; do
    [ "$n" -lt 5 ] || exit 1
    n=$((n+1)); sleep 1
done
printf '1 1\n' > "$RUN/gateway-failover.controller"
rc=0
wait "$caller" || rc=$?
[ "$rc" -eq 75 ]
grep -q 'controller restarted' "$RUN/lost-err"
if controller_dispatch_one "$controller_epoch"; then exit 1; fi
[ "$(cat "$RUN/trace")" = executed ]
echo 'OK: actual controller queue, argument transport, return code and stale epoch'

# A series of short pauses must not indefinitely postpone WAN lease work.
# The fixture clock advances deterministically without wall-clock sleeps.
JOURNAL="$RUN/journal"
printf 'stable:FAILOVER\n' > "$JOURNAL"
gf_journal_is() { [ "$(cat "$1")" = "$2" ]; }
monotonic_now() { cat "$RUN/clock"; }
sleep() { printf '%s\n' "$(( $(cat "$RUN/clock") + $1 ))" > "$RUN/clock"; }
printf '1\n' > "$RUN/clock"
dhcp_last_service=0
for n in 1 2 3 4 5 6 7 8 9 10; do controller_pause 1; done
[ "$(cat "$RUN/service-trace")" = "$(printf 'service\nservice')" ]
echo 'OK: repeated short supervisor pauses drain DHCP on a persistent schedule'

