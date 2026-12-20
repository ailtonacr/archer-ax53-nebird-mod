#!/bin/sh
set -eu
if [ "$$" -eq 1 ]; then
    echo "FAIL: run test-gateway-failover.sh below a container init; PID 1 is valid supervisor authority" >&2
    exit 1
fi
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
. "$LIB/core.sh"
assert() {
    expected=$1; shift
    actual=$(fo_step "$@")
    [ "$actual" = "$expected" ] || { echo "FAIL expected $expected got $actual" >&2; exit 1; }
}
[ "$(fo_sample_period_ms auto 1 NORMAL 0)" = 500 ]
[ "$(fo_sample_period_ms auto 1 SUSPECT 0)" = 500 ]
[ "$(fo_sample_period_ms auto 1 SUSPECT 1)" = 100 ]
[ "$(fo_sample_period_ms auto 1 RECOVERY 1)" = 1000 ]
[ "$(fo_sample_period_ms observe 1 SUSPECT 1)" = 1000 ]
[ "$(fo_sample_period_ms auto 5 SUSPECT 1)" = 5000 ]
[ "$(fo_failure_window_ms auto 1 3)" = 200 ]
[ "$(fo_failure_window_ms auto 1 5)" = 400 ]
[ "$(fo_failure_window_ms auto 5 6)" = 30000 ]
assert 'NORMAL 0 none' NORMAL 0 healthy 6 24 0
assert 'NORMAL 0 none' SUSPECT 0 local-reachable 6 24 0
assert 'SUSPECT 1 none' NORMAL 0 down 6 24 0
assert 'SUSPECT 5 none' SUSPECT 4 down 6 24 0
assert 'SUSPECT 6 takeover' SUSPECT 5 down 6 24 0
assert 'SUSPECT 0 none' SUSPECT 5 upstream-down 6 24 0
assert 'NORMAL 0 none' SUSPECT 5 degraded 6 24 1
assert 'NORMAL 0 none' NORMAL 0 degraded 6 24 1
assert 'SUSPECT 0 none' SUSPECT 5 local-unreachable 6 24 0
assert 'NORMAL 0 none' SUSPECT 5 healthy 6 24 0
assert 'RECOVERY 24 none' RECOVERY 23 ready 6 24 0
assert 'RECOVERY 24 return' RECOVERY 23 ready 6 24 1
assert 'FAILOVER 0 none' RECOVERY 23 down 6 24 1
assert 'FAILOVER 0 none' RECOVERY 23 healthy 6 24 1
assert 'SUSPECT 0 none' SUSPECT 5 ready 6 24 1
for tuple in 'primary healthy 0 healthy' 'primary healthy 1 down' 'primary healthy 2 unknown' 'primary ready 0 unknown' 'primary upstream-down 0 upstream-down' 'primary not-ready 0 unknown' 'fallback healthy 0 ready' 'fallback ready 0 ready' 'fallback upstream-down 0 ready' 'fallback not-ready 0 unknown' 'fenced healthy 0 ready' 'unknown healthy 0 unknown' 'wan-test healthy 0 unknown'; do
    set -- $tuple
    [ "$(fo_peer_health_classify "$1" "$2" "$3")" = "$4" ] || exit 1
done
assert 'SUSPECT 0 none' SUSPECT 5 "$(fo_peer_health_classify primary not-ready 0)" 6 24 1
assert 'SUSPECT 0 none' SUSPECT 5 "$(fo_peer_health_classify primary healthy 2)" 6 24 1
assert 'ERROR 0 none' ERROR 0 healthy 6 24 1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT INT TERM
export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/run" GF_LIB_ROOT="$tmp/lib"
export GF_CLOCK_FILE="$tmp/clock"
echo 100 > "$GF_CLOCK_FILE"
advance() {
    awk 'NR==1{t=$1} END{printf "%.2f\n",t+5}' "$GF_CLOCK_FILE" > "$tmp/clock.next"
    mv "$tmp/clock.next" "$GF_CLOCK_FILE"
}
advance_fast() {
    awk 'NR==1{t=$1} END{printf "%.2f\n",t+0.10}' "$GF_CLOCK_FILE" > "$tmp/clock.next"
    mv "$tmp/clock.next" "$GF_CLOCK_FILE"
}
tick() { advance; sh "$CLI" tick; }
mkdir -p "$GF_LIB_ROOT"
cp -R "$LIB/"* "$GF_LIB_ROOT/"
chmod +x "$GF_LIB_ROOT/board-adapter"
sh "$CLI" init
sed -e 's/^interval=1$/interval=5/' \
    -e 's/^fail_samples=3$/fail_samples=6/' \
    -e 's/^recovery_samples=30$/recovery_samples=24/' \
    "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/config"
mv "$tmp/config" "$GF_DATA_ROOT/gateway-failover/config"
sh "$CLI" status | grep -qx 'mode=disabled'
sh "$CLI" tick
[ ! -f "$GF_RUN_ROOT/gateway-failover.state" ]
# Observer policy can only be selected with an existing managed profile.
if sh "$CLI" set-observe; then echo "observation accepted without managed profile" >&2; exit 1; fi
mkdir -p "$GF_DATA_ROOT/managed-switch"
printf 'enabled=1\n' > "$GF_DATA_ROOT/managed-switch/config"
sh "$CLI" set-observe
sh "$CLI" status | grep -qx 'mode=observe'
# A request is not evidence of a running supervisor. This test never launches
# a real PID1 service; verify policy and request lifecycle only.
sh "$CLI" request-monitor observe
grep -qx observe "$GF_RUN_ROOT/gateway-failover.monitor-request"
sh "$CLI" status | grep -qx running=no
sh "$CLI" stop-monitor
[ ! -e "$GF_RUN_ROOT/gateway-failover.monitor-request" ]
supervisor_probe="$tmp/supervisor-refusal.log"
supervisor_rc=0
timeout -k 2 5 sh -c 'sh "$1" supervise; rc=$?; exit "$rc"' ax53-supervisor-probe "$CLI" \
    > "$supervisor_probe" 2>&1 || supervisor_rc=$?
case "$supervisor_rc" in
    0)
        echo "FAIL supervise unexpectedly succeeded outside init" >&2
        cat "$supervisor_probe" >&2
        exit 1;;
    124|137)
        echo "FAIL supervise refusal timed out (rc=$supervisor_rc)" >&2
        cat "$supervisor_probe" >&2
        exit 1;;
    *)
        grep -q 'supervisor must be launched by init' "$supervisor_probe" || {
            echo "FAIL supervise refused for an unexpected reason (rc=$supervisor_rc)" >&2
            cat "$supervisor_probe" >&2
            exit 1
        };;
esac
touch "$GF_DATA_ROOT/managed-switch/transition.pending"
sh "$CLI" set-disabled
[ -f "$GF_DATA_ROOT/managed-switch/transition.pending" ]
rm "$GF_DATA_ROOT/managed-switch/transition.pending"
sh "$CLI" status | grep -qx 'mode=disabled'
sed 's/mode=disabled/mode=auto/' "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/c"
mv "$tmp/c" "$GF_DATA_ROOT/gateway-failover/config"
if sh "$CLI" tick; then echo "FAIL unqualified auto" >&2; exit 1; fi
[ ! -f "$GF_DATA_ROOT/gateway-failover/journal" ]
# Mock adapter: no real hardware commands.
cat > "$GF_LIB_ROOT/board-adapter" <<'EOF'
#!/bin/sh
case "$1" in
 preflight)
     if [ -e "$GF_DATA_ROOT/track-status-preflight" ]; then
         n=$(cat "$GF_DATA_ROOT/status-preflight-count" 2>/dev/null || echo 0)
         printf '%s\n' "$((n+1))" > "$GF_DATA_ROOT/status-preflight-count"
     fi
     [ ! -e "$GF_DATA_ROOT/adapter-unqualified" ];;
 takeover|verify-takeover|verify-return|verify-writers-quiescent|prepare-ecm|verify-offload-off|prepare-control-linux|remove-control-linux|recover-control-linux|restore-control-boot|cleanup-control-boot) exit 0;;
 verify-fallback-boot) exit 1;;
 rebuild-fallback-reset)
     [ -e "$GF_DATA_ROOT/allow-fallback-reset-fixture" ] || exit 1
     printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
     printf 'reset\n' >> "$GF_DATA_ROOT/fallback-reset-order"
     exit 0;;
 rebuild-fallback-l3)
     grep -qx reset "$GF_DATA_ROOT/fallback-reset-order" || exit 1
     [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = pending:takeover ] || exit 1
     printf 'l3\n' >> "$GF_DATA_ROOT/fallback-reset-order"
     exit 0;;
 return) [ ! -f "$GF_DATA_ROOT/compensated-return" ] || exit 42; exit 0;;
 recover-isolated) [ ! -e "$GF_DATA_ROOT/recovery-fail" ] && : > "$GF_DATA_ROOT/isolated";;
 verify-isolated) [ -f "$GF_DATA_ROOT/isolated" ];;
 recover-primary) [ -f "$GF_DATA_ROOT/isolated" ] && : > "$GF_DATA_ROOT/recovered-primary";;
 commission-token) printf "%064d\n" 0;;
  probe-primary)
      if [ -f "$GF_DATA_ROOT/probe-delay" ]; then
          delay=$(cat "$GF_DATA_ROOT/probe-delay")
          awk -v delay="$delay" 'NR==1{printf "%.2f\n",$1+delay}' "$GF_CLOCK_FILE" > "$GF_CLOCK_FILE.next"
          mv "$GF_CLOCK_FILE.next" "$GF_CLOCK_FILE"
          rm -f "$GF_DATA_ROOT/probe-delay"
      fi
      printf "probe\n" >> "$GF_DATA_ROOT/probe-calls"
      if [ -f "$GF_DATA_ROOT/probe-return-after" ]; then
          checks=$(cat "$GF_DATA_ROOT/probe-return-count" 2>/dev/null || echo 0)
          checks=$((checks+1))
          printf '%s\n' "$checks" > "$GF_DATA_ROOT/probe-return-count"
          if [ "$checks" -ge "$(cat "$GF_DATA_ROOT/probe-return-after")" ]; then
              cat "$GF_DATA_ROOT/probe-return-health"
              exit 0
          fi
      fi
      cat "$GF_DATA_ROOT/probe";;
 wan-indicator) printf "wan\n" >> "$GF_DATA_ROOT/wan-calls"; cat "$GF_DATA_ROOT/wan-color";;
 *) exit 1;;
esac
EOF
chmod +x "$GF_LIB_ROOT/board-adapter"
# A valid persisted policy arms directly: neither manual lab cycles nor
# commissioned/lab-return receipt files participate in automatic readiness.
sed -e 's/^mode=.*/mode=disabled/' -e 's/^interval=.*/interval=1/' \
    -e 's/^fail_samples=.*/fail_samples=3/' -e 's/^recovery_samples=.*/recovery_samples=30/' \
    "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/c"
mv "$tmp/c" "$GF_DATA_ROOT/gateway-failover/config"
echo healthy > "$GF_DATA_ROOT/probe"
[ ! -e "$GF_DATA_ROOT/gateway-failover/commissioned.digest" ]
[ ! -e "$GF_DATA_ROOT/gateway-failover/lab-return.digest" ]
sh "$CLI" set-auto
grep -qx 'mode=auto' "$GF_DATA_ROOT/gateway-failover/config"
sh "$CLI" status --verify | grep -qx 'auto_ready=yes'
[ "$(grep -c '^adapter=qualified$' "$GF_RUN_ROOT/gateway-failover.qualification")" -eq 1 ]
[ "$(grep -c '^auto_ready=yes$' "$GF_RUN_ROOT/gateway-failover.qualification")" -eq 1 ]
[ ! -e "$GF_DATA_ROOT/gateway-failover/commissioned.digest" ]
[ ! -e "$GF_DATA_ROOT/gateway-failover/lab-return.digest" ]

# Status readiness is one live conjunction: policy cannot pass without the
# same snapshot's adapter preflight, and adapter success cannot rescue policy.
touch "$GF_DATA_ROOT/track-status-preflight" "$GF_DATA_ROOT/adapter-unqualified"
: > "$GF_DATA_ROOT/status-preflight-count"
sh "$CLI" status --verify > "$tmp/status-adapter-unqualified"
grep -qx 'adapter=unqualified' "$tmp/status-adapter-unqualified"
grep -qx 'auto_ready=no' "$tmp/status-adapter-unqualified"
[ "$(cat "$GF_DATA_ROOT/status-preflight-count")" -eq 1 ]
rm "$GF_DATA_ROOT/adapter-unqualified"
sed 's/^interval=1$/interval=5/' "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/invalid-auto-policy"
mv "$tmp/invalid-auto-policy" "$GF_DATA_ROOT/gateway-failover/config"
: > "$GF_DATA_ROOT/status-preflight-count"
sh "$CLI" status --verify > "$tmp/status-invalid-policy"
grep -qx 'adapter=qualified' "$tmp/status-invalid-policy"
grep -qx 'auto_ready=no' "$tmp/status-invalid-policy"
[ "$(cat "$GF_DATA_ROOT/status-preflight-count")" -eq 1 ]
sed 's/^interval=5$/interval=1/' "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/valid-auto-policy"
mv "$tmp/valid-auto-policy" "$GF_DATA_ROOT/gateway-failover/config"
: > "$GF_DATA_ROOT/status-preflight-count"
sh "$CLI" status --verify > "$tmp/status-ready"
grep -qx 'adapter=qualified' "$tmp/status-ready"
grep -qx 'auto_ready=yes' "$tmp/status-ready"
[ "$(cat "$GF_DATA_ROOT/status-preflight-count")" -eq 1 ]

# Reproduce policy change after status starts but before it owns the network
# lock. A verified snapshot must reload policy after acquisition.
awk '$0=="gf_lock_acquire() {" {$0="gf_lock_acquire_original() {"} {print}' \
    "$GF_LIB_ROOT/process-lock.sh" > "$tmp/process-lock-status-race.sh"
grep -q '^gf_lock_acquire_original() {' "$tmp/process-lock-status-race.sh" ||
    { echo "FAIL could not stage status lock race fixture" >&2; exit 1; }
cat >> "$tmp/process-lock-status-race.sh" <<'LOCKRACE'
gf_lock_acquire() {
    if [ "${GF_TEST_STATUS_POLICY_UPDATE:-0}" = 1 ] &&
        [ "${1:-}" = "$GF_RUN_ROOT/ax53-network.lock" ]; then
        config_file="$GF_DATA_ROOT/gateway-failover/config"
        sed 's/^interval=1$/interval=5/' "$config_file" > "$config_file.race"
        mv "$config_file.race" "$config_file"
    fi
    gf_lock_acquire_original "$@"
}
LOCKRACE
mv "$tmp/process-lock-status-race.sh" "$GF_LIB_ROOT/process-lock.sh"
: > "$GF_DATA_ROOT/status-preflight-count"
GF_TEST_STATUS_POLICY_UPDATE=1 sh "$CLI" status --verify > "$tmp/status-policy-race"
grep -qx 'monitor_interval_s=5' "$tmp/status-policy-race"
grep -qx 'adapter=qualified' "$tmp/status-policy-race"
grep -qx 'auto_ready=no' "$tmp/status-policy-race"
[ "$(cat "$GF_DATA_ROOT/status-preflight-count")" -eq 1 ]
sed 's/^interval=5$/interval=1/' "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/status-policy-stable"
mv "$tmp/status-policy-stable" "$GF_DATA_ROOT/gateway-failover/config"

# An unverified snapshot must ignore a stale positive qualification cache.
printf 'adapter=qualified\nauto_ready=yes\n' > "$GF_RUN_ROOT/gateway-failover.qualification"
: > "$GF_DATA_ROOT/status-preflight-count"
sh "$CLI" status > "$tmp/status-unverified"
grep -qx 'adapter=unverified' "$tmp/status-unverified"
grep -qx 'auto_ready=no' "$tmp/status-unverified"
[ ! -s "$GF_DATA_ROOT/status-preflight-count" ]

# The server independently blocks enabling auto-return when the adapter fails;
# OFF remains available at a legacy cadence without changing other policy.
sh "$CLI" set-auto-return 1
touch "$GF_DATA_ROOT/adapter-unqualified"
cp "$GF_DATA_ROOT/gateway-failover/config" "$tmp/auto-return-before-unqualified-on"
if sh "$CLI" set-auto-return 1; then
    echo "FAIL auto-return enabled with unqualified adapter" >&2
    exit 1
fi
cmp -s "$tmp/auto-return-before-unqualified-on" "$GF_DATA_ROOT/gateway-failover/config" ||
    { echo "FAIL unqualified ON changed the saved policy" >&2; exit 1; }
rm "$GF_DATA_ROOT/adapter-unqualified"
sed 's/^interval=1$/interval=5/' "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/legacy-auto-return-policy"
mv "$tmp/legacy-auto-return-policy" "$GF_DATA_ROOT/gateway-failover/config"
cp "$GF_DATA_ROOT/gateway-failover/config" "$tmp/auto-return-before-legacy-on"
if sh "$CLI" set-auto-return 1; then
    echo "FAIL auto-return enabled with legacy cadence" >&2
    exit 1
fi
cmp -s "$tmp/auto-return-before-legacy-on" "$GF_DATA_ROOT/gateway-failover/config" ||
    { echo "FAIL legacy-cadence ON changed the saved policy" >&2; exit 1; }
touch "$GF_DATA_ROOT/adapter-unqualified"
sh "$CLI" set-auto-return 0
grep -qx 'mode=auto' "$GF_DATA_ROOT/gateway-failover/config"
grep -qx 'interval=5' "$GF_DATA_ROOT/gateway-failover/config"
grep -qx 'auto_return=0' "$GF_DATA_ROOT/gateway-failover/config"
rm "$GF_DATA_ROOT/adapter-unqualified"

# OFF still preserves mode, stable-journal and control-boot-intent guards.
cp "$GF_DATA_ROOT/gateway-failover/config" "$tmp/auto-return-before-journal-reject"
printf 'pending:return\n' > "$GF_DATA_ROOT/gateway-failover/journal"
if sh "$CLI" set-auto-return 0; then
    echo "FAIL auto-return OFF accepted a pending journal" >&2
    exit 1
fi
cmp -s "$tmp/auto-return-before-journal-reject" "$GF_DATA_ROOT/gateway-failover/config" ||
    { echo "FAIL journal-rejected OFF changed the saved policy" >&2; exit 1; }
printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
control_intent="$GF_DATA_ROOT/gateway-failover/control-boot.intent"
cp "$GF_DATA_ROOT/gateway-failover/config" "$tmp/auto-return-before-intent-reject"
: > "$control_intent"
if sh "$CLI" set-auto-return 0; then
    echo "FAIL auto-return OFF accepted a pending control intent" >&2
    exit 1
fi
cmp -s "$tmp/auto-return-before-intent-reject" "$GF_DATA_ROOT/gateway-failover/config" ||
    { echo "FAIL intent-rejected OFF changed the saved policy" >&2; exit 1; }
rm "$control_intent"
ln -s "$tmp/missing-control-intent" "$control_intent"
if sh "$CLI" set-auto-return 0; then
    echo "FAIL auto-return OFF accepted a control-intent symlink" >&2
    exit 1
fi
[ -L "$control_intent" ] &&
    cmp -s "$tmp/auto-return-before-intent-reject" "$GF_DATA_ROOT/gateway-failover/config" ||
    { echo "FAIL symlink-intent rejection changed policy or link" >&2; exit 1; }
rm "$control_intent"
sed 's/^interval=5$/interval=1/' "$GF_DATA_ROOT/gateway-failover/config" > "$tmp/auto-return-safe-policy"
mv "$tmp/auto-return-safe-policy" "$GF_DATA_ROOT/gateway-failover/config"
rm "$GF_DATA_ROOT/track-status-preflight"
sh "$CLI" set-disabled
grep -qx 'mode=disabled' "$GF_DATA_ROOT/gateway-failover/config"
if sh "$CLI" set-auto-return 0; then
    echo "FAIL auto-return OFF accepted a disabled mode" >&2
    exit 1
fi
rm -f "$GF_DATA_ROOT/gateway-failover/journal"
if sh "$CLI" authorize-auto --validated-local-lab; then exit 1; fi
if sh "$CLI" prepare-ecm; then exit 1; fi
sh "$CLI" prepare-ecm --confirmed-local-lab
# Full diagnostic guard checks only: never invoke the hardware collector.
for budget in 0 301 01 bad; do
    if sh "$CLI" diagnose-full-layout --confirmed-local-lab "$budget"; then exit 1; fi
done
if sh "$CLI" diagnose-full-layout 30; then exit 1; fi
ln -s "$tmp/missing" "$GF_RUN_ROOT/gateway-failover.arm.pending"
if sh "$CLI" prepare-control-linux --confirmed-local-lab; then exit 1; fi
[ -L "$GF_RUN_ROOT/gateway-failover.arm.pending" ]
rm "$GF_RUN_ROOT/gateway-failover.arm.pending"
if sh "$CLI" prepare-control-linux; then exit 1; fi
sh "$CLI" prepare-control-linux --confirmed-local-lab
sh "$CLI" remove-control-linux --confirmed-local-lab
sh "$CLI" recover-control-linux --confirmed-local-lab
if sh "$CLI" restore-control-boot --confirmed-local-lab; then exit 1; fi
sh "$CLI" set-lab --confirmed-local-lab
if sh "$CLI" set-monitor-policy 1 2 30; then exit 1; fi
sh "$CLI" set-monitor-policy 1 3 30
advance() {
    awk 'NR==1{t=$1} END{printf "%.2f\n",t+1}' "$GF_CLOCK_FILE" > "$tmp/clock.next"
    mv "$tmp/clock.next" "$GF_CLOCK_FILE"
}
if sh "$CLI" restore-control-boot; then exit 1; fi
sh "$CLI" restore-control-boot --confirmed-local-lab
sh "$CLI" cleanup-control-boot --confirmed-local-lab
if sh "$CLI" prepare-ecm --confirmed-local-lab; then exit 1; fi
if sh "$CLI" prepare-control-linux --confirmed-local-lab; then exit 1; fi
if sh "$CLI" remove-control-linux --confirmed-local-lab; then exit 1; fi
if sh "$CLI" recover-control-linux --confirmed-local-lab; then exit 1; fi
if sh "$CLI" authorize-auto --validated-local-lab; then exit 1; fi
echo down > "$GF_DATA_ROOT/probe"
for n in 1 2 3 4 5 6 7; do tick; done
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
sh "$CLI" manual-takeover --confirmed-local-lab
grep -qx stable:FAILOVER "$GF_DATA_ROOT/gateway-failover/journal"
if sh "$CLI" restore-fallback-boot; then exit 1; fi
# A real adapter must verify boot ID, exact profile, fencing and lease wait.
# This fake adapter has no verify-fallback-boot operation, so it refuses.
if sh "$CLI" restore-fallback-boot --confirmed-local-lab; then exit 1; fi
grep -qx stable:FAILOVER "$GF_DATA_ROOT/gateway-failover/journal"
touch "$GF_DATA_ROOT/allow-fallback-reset-fixture"
sh "$CLI" restore-fallback-boot --confirmed-local-lab
[ "$(cat "$GF_DATA_ROOT/fallback-reset-order")" = "$(printf 'reset\nl3')" ]
grep -qx stable:FAILOVER "$GF_DATA_ROOT/gateway-failover/journal"
if sh "$CLI" set-disabled; then exit 1; fi
echo healthy > "$GF_DATA_ROOT/probe"
if sh "$CLI" manual-return --confirmed-local-lab; then exit 1; fi
echo ready > "$GF_DATA_ROOT/probe"
if sh "$CLI" manual-return; then exit 1; fi
: > "$GF_DATA_ROOT/compensated-return"
rc=0
sh "$CLI" manual-return --confirmed-local-lab || rc=$?
[ "$rc" -eq 42 ]
grep -qx stable:FAILOVER "$GF_DATA_ROOT/gateway-failover/journal"
rm "$GF_DATA_ROOT/compensated-return"
sh "$CLI" manual-return --confirmed-local-lab
echo healthy > "$GF_DATA_ROOT/probe"
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
# Changing monitoring timings must invalidate a previously completed lab cycle.
sh "$CLI" set-monitor-policy 1 4 30
[ ! -e "$GF_DATA_ROOT/gateway-failover/lab-return.digest" ]
[ ! -e "$GF_DATA_ROOT/gateway-failover/commissioned.digest" ]
if sh "$CLI" authorize-auto --validated-local-lab; then exit 1; fi
sh "$CLI" set-monitor-policy 1 3 30
sh "$CLI" manual-takeover --confirmed-local-lab
echo ready > "$GF_DATA_ROOT/probe"
sh "$CLI" manual-return --confirmed-local-lab
echo healthy > "$GF_DATA_ROOT/probe"
sh "$CLI" authorize-auto --validated-local-lab
sh "$CLI" set-auto
sh "$CLI" status --verify | grep -qx 'auto_ready=yes'
# A peer recovery at the takeover decision boundary cancels the transition.
: > "$GF_RUN_ROOT/gateway-failover.telemetry"
echo down > "$GF_DATA_ROOT/probe"
printf '4\n' > "$GF_DATA_ROOT/probe-return-after"
rm -f "$GF_DATA_ROOT/probe-return-count"
for n in 1 2 3 4; do tick; done
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
grep -q 'reason=takeover-recheck' "$GF_RUN_ROOT/gateway-failover.telemetry"
rm -f "$GF_DATA_ROOT/probe-return-after" "$GF_DATA_ROOT/probe-return-count"
# Long healthy observation is read-only; intermittent failures reset rather
# than accumulate across a valid healthy sample.
echo healthy > "$GF_DATA_ROOT/probe"
for n in $(seq 1 30); do tick; done
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
grep -q '^NORMAL 0 healthy none ' "$GF_RUN_ROOT/gateway-failover.state"
echo down > "$GF_DATA_ROOT/probe"
tick
tick
grep -q '^SUSPECT 2 down none ' "$GF_RUN_ROOT/gateway-failover.state"
echo healthy > "$GF_DATA_ROOT/probe"
tick
grep -q '^NORMAL 0 healthy none ' "$GF_RUN_ROOT/gateway-failover.state"
# Reproduce slow Build16 probes: seven seconds of query execution must not be
# mistaken for scheduler delay or reset the consecutive-down counter.
: > "$GF_RUN_ROOT/gateway-failover.telemetry"
echo down > "$GF_DATA_ROOT/probe"
for n in 1 2; do
    echo 7 > "$GF_DATA_ROOT/probe-delay"
    tick
    [ "$(awk 'NR==1{print $2}' "$GF_RUN_ROOT/gateway-failover.state")" -eq "$n" ] ||
        { echo "FAIL slow probe reset consecutive count at sample $n" >&2; exit 1; }
done
echo 7 > "$GF_DATA_ROOT/probe-delay"
tick
grep -qx stable:FAILOVER "$GF_DATA_ROOT/gateway-failover/journal"
grep -q 'reason=deadline-gap' "$GF_RUN_ROOT/gateway-failover.telemetry" && {
    echo "FAIL slow probe recorded a scheduler-gap reset" >&2; exit 1;
}
echo ready > "$GF_DATA_ROOT/probe"
for n in $(seq 1 31); do tick; done
sh "$CLI" manual-return
echo healthy > "$GF_DATA_ROOT/probe"
# Exercise SUSPECT retries at 100ms and verify an intervening healthy result
# breaks the consecutive-failure sequence without takeover.
echo down > "$GF_DATA_ROOT/probe"
tick
advance_fast; sh "$CLI" tick
[ "$(awk 'NR==1{print $2}' "$GF_RUN_ROOT/gateway-failover.state")" -eq 2 ]
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
echo healthy > "$GF_DATA_ROOT/probe"
advance_fast; sh "$CLI" tick
grep -q '^NORMAL 0 healthy none ' "$GF_RUN_ROOT/gateway-failover.state"

# A real scheduling gap beyond the confirmation window resets continuity and
# keeps the current down sample as sample one.
: > "$GF_RUN_ROOT/gateway-failover.telemetry"
echo down > "$GF_DATA_ROOT/probe"
tick
awk 'NR==1{printf "%.2f\n",$1+4}' "$GF_CLOCK_FILE" > "$tmp/clock.next"
mv "$tmp/clock.next" "$GF_CLOCK_FILE"
sh "$CLI" tick
grep -q 'reason=deadline-gap' "$GF_RUN_ROOT/gateway-failover.telemetry"
grep -q '^SUSPECT 1 down none ' "$GF_RUN_ROOT/gateway-failover.state"
echo healthy > "$GF_DATA_ROOT/probe"
tick
grep -q '^NORMAL 0 healthy none ' "$GF_RUN_ROOT/gateway-failover.state"
# Only fixture copies of the LED renderer/daemon identity are substituted.
# The real policy runner must reuse exactly one qualified probe.
cat >> "$GF_LIB_ROOT/wan-led-bridge.sh" <<'EOF'
gf_led_daemon_uses_shim() { return 0; }
EOF
cat > "$GF_LIB_ROOT/led-shim/ledcli" <<'EOF'
#!/bin/sh
[ "$1" = --refresh ] || exit 1
printf 'render\n' >> "$GF_DATA_ROOT/led-calls"
[ ! -e "$GF_DATA_ROOT/led-fail" ]
EOF
chmod +x "$GF_LIB_ROOT/led-shim/ledcli"
printf 'enabled\n' > "$GF_DATA_ROOT/gateway-failover/wan-led.conf"
sh "$CLI" request-monitor auto
led_state="$GF_RUN_ROOT/ax53-wan-led.state"
: > "$GF_DATA_ROOT/probe-calls"
echo healthy > "$GF_DATA_ROOT/probe"
advance; sh "$CLI" tick-auto supervised
grep -q ' stable:NORMAL [0-9]* green$' "$led_state"
[ "$(wc -l < "$GF_DATA_ROOT/probe-calls")" -eq 1 ]
[ "$(wc -l < "$GF_DATA_ROOT/led-calls")" -eq 1 ]
echo upstream-down > "$GF_DATA_ROOT/probe"
advance; sh "$CLI" tick-auto supervised
grep -q ' orange$' "$led_state"
echo degraded > "$GF_DATA_ROOT/probe"
for n in 1 2 3 4; do advance; sh "$CLI" tick-auto supervised; done
grep -q ' orange$' "$led_state"
grep -q '^NORMAL 0 degraded none ' "$GF_RUN_ROOT/gateway-failover.state"
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
echo unknown > "$GF_DATA_ROOT/probe"
advance; sh "$CLI" tick-auto supervised
[ ! -e "$led_state" ]
[ "$(wc -l < "$GF_DATA_ROOT/led-calls")" -eq 6 ]
echo healthy > "$GF_DATA_ROOT/probe"
touch "$GF_DATA_ROOT/led-fail"
advance; sh "$CLI" tick-auto supervised
[ ! -e "$led_state" ]
grep -q '^NORMAL 0 healthy none ' "$GF_RUN_ROOT/gateway-failover.state"
rm "$GF_DATA_ROOT/led-fail"
sh "$CLI" manual-takeover --confirmed-local-lab
echo ready > "$GF_DATA_ROOT/probe"
echo unknown > "$GF_DATA_ROOT/wan-color"
advance; sh "$CLI" tick-auto supervised
[ ! -e "$led_state" ]
[ "$(wc -l < "$GF_DATA_ROOT/led-calls")" -eq 7 ]
[ ! -e "$GF_DATA_ROOT/wan-calls" ]
# Readiness is not WAN health: only the independent qualified adapter
# result can publish a fallback observation, and no extra primary probe.
: > "$GF_DATA_ROOT/probe-calls"
echo green > "$GF_DATA_ROOT/wan-color"
advance; sh "$CLI" wan-led-refresh supervised
grep -q ' stable:FAILOVER [0-9]* green$' "$led_state"
[ "$(wc -l < "$GF_DATA_ROOT/wan-calls")" -eq 1 ]
[ ! -s "$GF_DATA_ROOT/probe-calls" ]
echo orange > "$GF_DATA_ROOT/wan-color"
advance; sh "$CLI" wan-led-refresh supervised
grep -q ' stable:FAILOVER [0-9]* orange$' "$led_state"
rm "$GF_DATA_ROOT/wan-color"
advance; sh "$CLI" wan-led-refresh supervised || :
[ -f "$led_state" ]
printf '192.00 16.00\n' > "$GF_CLOCK_FILE"
(
    . "$GF_LIB_ROOT/process-lock.sh"
    . "$GF_LIB_ROOT/wan-led-bridge.sh"
    if gf_led_observation "$led_state" stable:FAILOVER "$(gf_boot_id_current)" 192; then exit 1; fi
)
printf '192\n' > "$GF_CLOCK_FILE"
grep -q '^RECOVERY .* ready ' "$GF_RUN_ROOT/gateway-failover.state"
# Return to the original test baseline through the real recovery policy.
for n in $(seq 1 31); do tick; done
sh "$CLI" manual-return
echo healthy > "$GF_DATA_ROOT/probe"
advance; sh "$CLI" tick-auto supervised
[ -e "$led_state" ]
sh "$CLI" stop-monitor
[ ! -e "$led_state" ]
rm "$GF_DATA_ROOT/gateway-failover/wan-led.conf"
sh "$CLI" set-auto-return 0
echo down > "$GF_DATA_ROOT/probe"
if sh "$CLI" manual-return; then echo "FAIL premature manual return" >&2; exit 1; fi
tick
# Repeated immediate ticks must not advance the hysteresis.
for n in 1 2 3 4 5 6 7; do sh "$CLI" tick; done
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
grep -q '^SUSPECT 1 ' "$GF_RUN_ROOT/gateway-failover.state"
tick
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
tick
tick
grep -qx 'stable:FAILOVER' "$GF_DATA_ROOT/gateway-failover/journal"
echo ready > "$GF_DATA_ROOT/probe"
for n in $(seq 1 31); do tick; done
grep -qx 'stable:FAILOVER' "$GF_DATA_ROOT/gateway-failover/journal"
sh "$CLI" manual-return
grep -qx 'stable:NORMAL' "$GF_DATA_ROOT/gateway-failover/journal"
echo down > "$GF_DATA_ROOT/probe"
for n in 1 2 3 4 5 6 7; do tick; done
echo ready > "$GF_DATA_ROOT/probe"
for n in $(seq 1 31); do tick; done
sh "$CLI" set-auto-return 1
for n in $(seq 1 31); do tick; done
grep -qx 'stable:NORMAL' "$GF_DATA_ROOT/gateway-failover/journal"
# Distinct result 42 is committed only as a verified fallback.
sh "$CLI" manual-takeover --confirmed-local-lab
grep -qx 'stable:FAILOVER' "$GF_DATA_ROOT/gateway-failover/journal"
: > "$GF_DATA_ROOT/compensated-return"
for n in $(seq 1 31); do tick; done
grep -qx 'stable:FAILOVER' "$GF_DATA_ROOT/gateway-failover/journal"
grep -q '^FAILOVER 0 ' "$GF_RUN_ROOT/gateway-failover.state"
rm "$GF_DATA_ROOT/compensated-return"
for n in $(seq 1 31); do tick; done
grep -qx 'stable:NORMAL' "$GF_DATA_ROOT/gateway-failover/journal"
echo healthy > "$GF_DATA_ROOT/probe"
# An old runtime phase must not win over a verified durable journal.
printf 'FAILOVER 0 unknown none 0 0 auto:5:6:24:1\n' > "$GF_RUN_ROOT/gateway-failover.state"
tick
grep -q '^NORMAL ' "$GF_RUN_ROOT/gateway-failover.state"
# Three samples at 100ms cadence meet the 200ms minimum window.
echo down > "$GF_DATA_ROOT/probe"
tick
advance_fast; sh "$CLI" tick
grep -q '^SUSPECT 2 down none ' "$GF_RUN_ROOT/gateway-failover.state"
advance_fast; sh "$CLI" tick
grep -qx stable:FAILOVER "$GF_DATA_ROOT/gateway-failover/journal"
echo ready > "$GF_DATA_ROOT/probe"
for n in $(seq 1 31); do tick; done
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
echo healthy > "$GF_DATA_ROOT/probe"
tick
# A long scheduling pause resets continuity, but the current down sample is
# retained as the first sample of a fresh confirmation window.
echo down > "$GF_DATA_ROOT/probe"
tick
awk 'NR==1{printf "%.2f\n",$1+4}' "$GF_CLOCK_FILE" > "$tmp/clock.next"
mv "$tmp/clock.next" "$GF_CLOCK_FILE"
sh "$CLI" tick
grep -q 'reason=deadline-gap' "$GF_RUN_ROOT/gateway-failover.telemetry"
grep -q '^SUSPECT 1 down none ' "$GF_RUN_ROOT/gateway-failover.state"
echo healthy > "$GF_DATA_ROOT/probe"
tick
grep -q '^NORMAL 0 healthy none ' "$GF_RUN_ROOT/gateway-failover.state"
mkdir "$GF_RUN_ROOT/ax53-network.lock"
if sh "$CLI" tick; then echo "FAIL concurrent tick" >&2; exit 1; fi
rmdir "$GF_RUN_ROOT/ax53-network.lock"
# A dead recorded owner may be recovered only with explicit quiescence.
mkdir "$GF_RUN_ROOT/ax53-network.lock"
printf '2147483647 1\n' > "$GF_RUN_ROOT/ax53-network.lock/owner"
sh "$CLI" lock-status | grep -qx 'network=stale'
if sh "$CLI" recover-normal --confirmed-local-lab; then
    echo "FAIL recovered stale owner without checking children" >&2; exit 1
fi
[ -f "$GF_RUN_ROOT/ax53-network.lock/owner" ]
if sh "$CLI" recover-locks; then exit 1; fi
sh "$CLI" recover-locks --confirmed-quiescent
[ ! -e "$GF_RUN_ROOT/ax53-network.lock" ]
# Malformed freeze must preserve every other recoverable lock.
lock="$GF_RUN_ROOT/ax53-network.lock"
arm="$GF_RUN_ROOT/gateway-failover.arm.pending"
mkdir "$lock"
printf '2147483647 1\n' > "$lock/owner"
for bad in '2147483647 1\nextra\n' '2147483647 1' '02147483647 1\n' '2147483648 1\n'; do
    printf '%b' "$bad" > "$arm"
    if sh "$CLI" recover-locks --confirmed-quiescent; then exit 1; fi
    [ "$(cat "$lock/owner")" = '2147483647 1' ]
    rm "$arm"
done
ln -s "$tmp/missing" "$arm"
if sh "$CLI" recover-locks --confirmed-quiescent; then exit 1; fi
[ -L "$arm" ] && [ -f "$lock/owner" ]
rm "$arm"
mkfifo "$arm"
if sh "$CLI" recover-locks --confirmed-quiescent; then exit 1; fi
[ -p "$arm" ] && [ -f "$lock/owner" ]
rm "$arm"
printf '%s %s\n' "$$" "$(awk '{print $22}' /proc/$$/stat)" > "$arm"
if sh "$CLI" recover-locks --confirmed-quiescent; then exit 1; fi
[ -f "$lock/owner" ]
rm "$arm"
# Unexpected lock-directory contents must not be discarded.
: > "$lock/.evidence"
if sh "$CLI" recover-locks --confirmed-quiescent; then exit 1; fi
[ -f "$lock/owner" ] && [ -f "$lock/.evidence" ]
rm "$lock/.evidence"
printf '2147483647 1\n' > "$GF_RUN_ROOT/gateway-failover.arm.pending"
sh "$CLI" recover-locks --confirmed-quiescent
[ ! -e "$GF_RUN_ROOT/gateway-failover.arm.pending" ]
grep -qx stable:NORMAL "$GF_DATA_ROOT/gateway-failover/journal"
# A conflicting journal must block mutations, even with a valid line.
printf 'stable:NORMAL\npending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
if sh "$CLI" set-disabled; then exit 1; fi
if sh "$CLI" tick; then exit 1; fi
[ "$(wc -l < "$GF_DATA_ROOT/gateway-failover/journal")" -eq 2 ]
printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
sh "$CLI" reconcile-normal
# A boot-created observe runner cannot execute a tick under auto policy.
sh "$CLI" tick-observe
echo pending:takeover > "$GF_DATA_ROOT/gateway-failover/journal"
if sh "$CLI" tick; then echo "FAIL pending journal accepted" >&2; exit 1; fi
grep -q '^ERROR ' "$GF_RUN_ROOT/gateway-failover.state"
if sh "$CLI" recover-primary; then exit 1; fi
: > "$GF_DATA_ROOT/recovery-fail"
if sh "$CLI" recover-isolated; then exit 1; fi
grep -qx 'pending:takeover' "$GF_DATA_ROOT/gateway-failover/journal"
rm "$GF_DATA_ROOT/recovery-fail"
sh "$CLI" recover-isolated
grep -qx 'pending:takeover' "$GF_DATA_ROOT/gateway-failover/journal"
[ ! -f "$GF_DATA_ROOT/recovered-primary" ]
sh "$CLI" recover-primary
grep -qx 'stable:NORMAL' "$GF_DATA_ROOT/gateway-failover/journal"
[ -f "$GF_DATA_ROOT/recovered-primary" ]
# Live owner cannot be cleared even with the explicit maintenance argument.
. "$LIB/process-lock.sh"
gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/ax53-lock-recovery.lock"
sh -c '. "$1"; gf_lock_owned_by_ancestor "$2"' sh "$LIB/process-lock.sh" "$GF_RUN_ROOT/ax53-network.lock"
if sh "$CLI" recover-locks --confirmed-quiescent; then exit 1; fi
gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"
echo "OK: policy, qualified mock transitions, hysteresis, recovery and fail-closed journal"
sh "$ROOT/scripts/test-gateway-transition.sh"
sh "$ROOT/scripts/test-gateway-l3.sh"
# Source the read-only guard in the fake data root, without touching stock.
. "$LIB/vendor-guard.sh"
rm -f "$GF_DATA_ROOT/gateway-failover/journal"
printf 'mode=disabled\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
ax53_vendor_allowed
: > "$GF_DATA_ROOT/gateway-failover/control.profile"
if ax53_vendor_vlan_allowed; then exit 1; fi
rm "$GF_DATA_ROOT/gateway-failover/control.profile"
: > "$GF_DATA_ROOT/gateway-failover/control.pending"
if ax53_vendor_allowed; then exit 1; fi
rm "$GF_DATA_ROOT/gateway-failover/control.pending"
printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
if ax53_vendor_allowed; then echo "vendor writer allowed with pending journal" >&2; exit 1; fi
printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
printf 'mode=auto\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
if ax53_vendor_allowed; then echo "vendor writer allowed in auto" >&2; exit 1; fi

# WAN trial polling uses simulated samples, not hardware or real sleeps.
(
    . "$LIB/core.sh"
    attempts=0; expected=3
    sleep() { [ "$1" = 2 ]; }
    fo_wan_trial_sample() { attempts=$((attempts+1)); [ "$attempts" -eq "$expected" ]; }
    fo_wait_wan_trial
    [ "$attempts" -eq 3 ]
    attempts=0; expected=9
    if fo_wait_wan_trial; then exit 1; fi
    [ "$attempts" -eq 5 ]
    attempts=0
    fo_wan_trial_sample() { attempts=$((attempts+1)); return 2; }
    if fo_wait_wan_trial; then exit 1; fi
    [ "$attempts" -eq 1 ]
)

# Native LED command plan is a pure policy; never operate actual LEDs here.
for tuple in 'primary healthy green' 'primary down orange' 'primary degraded orange' 'primary upstream-down orange' 'primary ready unknown' 'primary local-reachable unknown' 'fallback healthy green' 'fallback upstream-down orange' 'fallback ready unknown' 'fallback unknown unknown'; do
    set -- $tuple
    [ "$(fo_wan_indicator "$1" "$2")" = "$3" ] || exit 1
done
[ "$(fo_led_actions green)" = "$(printf '%s\n' WAN0_OFF WAN1_ON)" ]
[ "$(fo_led_actions orange)" = "$(printf '%s\n' WAN1_OFF WAN0_ON)" ]
if fo_led_actions unknown; then exit 1; fi
# Init script stop() must wait until monitor-active disappears or time out.
(
    . "$ROOT/mods/020-managed-switch-files/etc/init.d/gateway-failover"
    CLI="$tmp/mock-cli"
    cat > "$CLI" <<'MOCK'
#!/bin/sh
case "$1" in
    stop-monitor|observer-stop) exit 0;;
    *) exit 1;;
esac
MOCK
    chmod +x "$CLI"
    : > "$GF_RUN_ROOT/gateway-failover.monitor-active"
    sleeps=0
    sleep() {
        sleeps=$((sleeps+1))
        if [ "$sleeps" -eq 2 ]; then rm -f "$GF_RUN_ROOT/gateway-failover.monitor-active"; fi
    }
    stop
    [ "$sleeps" -eq 2 ]
    ln -s "$tmp/missing" "$GF_RUN_ROOT/gateway-failover.monitor-active"
    sleeps=0
    sleep() { sleeps=$((sleeps+1)); }
    if stop; then exit 1; fi
    [ "$sleeps" -eq 20 ]
    rm "$GF_RUN_ROOT/gateway-failover.monitor-active"
)

# Decoupled L2 observe mode: supervised tick publishes WAN LED health from
# wan-indicator (GF2/Internet) without auto_allowed, commissioning receipt,
# or network mutations, and tolerates LED renderer failures.
rm -f "$GF_DATA_ROOT/gateway-failover/journal" \
    "$GF_DATA_ROOT/gateway-failover/commissioned.digest" \
    "$GF_DATA_ROOT/gateway-failover/lab-return.digest" \
    "$GF_RUN_ROOT/ax53-wan-led.state" \
    "$GF_RUN_ROOT/gateway-failover.state"
cat > "$GF_DATA_ROOT/gateway-failover/config" <<'CONF'
mode=disabled
interval=5
fail_samples=6
recovery_samples=24
auto_return=0
CONF
printf 'enabled=1\n' > "$GF_DATA_ROOT/managed-switch/config"
: > "$GF_DATA_ROOT/wan-calls"
: > "$GF_DATA_ROOT/led-calls"
echo local-reachable > "$GF_DATA_ROOT/probe"
echo green > "$GF_DATA_ROOT/wan-color"
printf 'enabled\n' > "$GF_DATA_ROOT/gateway-failover/wan-led.conf"
sh "$CLI" set-observe
sh "$CLI" request-monitor observe
advance; sh "$CLI" tick-observe supervised
grep -q ' none [0-9]* green$' "$GF_RUN_ROOT/ax53-wan-led.state"
[ "$(wc -l < "$GF_DATA_ROOT/wan-calls")" -eq 1 ]
[ "$(wc -l < "$GF_DATA_ROOT/led-calls")" -eq 1 ]
[ ! -e "$GF_DATA_ROOT/gateway-failover/journal" ]
echo orange > "$GF_DATA_ROOT/wan-color"
advance; sh "$CLI" tick-observe supervised
grep -q ' none [0-9]* orange$' "$GF_RUN_ROOT/ax53-wan-led.state"
touch "$GF_DATA_ROOT/led-fail"
advance; sh "$CLI" tick-observe supervised
[ ! -e "$GF_RUN_ROOT/ax53-wan-led.state" ]
rm "$GF_DATA_ROOT/led-fail"
sh "$CLI" stop-monitor
sh "$CLI" set-disabled
