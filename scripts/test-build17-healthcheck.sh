#!/bin/bash
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
OWRT="$ROOT/openwrt/gateway-failover"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

. "$LIB/health-client.sh"
. "$LIB/core.sh"

timeout() {
    [ "$1 $2 $3 $4" = "--foreground -k 0.02 0.08" ] || return 99
    shift 4
    "$@"
}
# Native transport is tested separately with real UDP sockets.
if gf_health_fetch_simple 192.168.250.3 >/dev/null 2>&1; then exit 1; fi
for pair in \
    "HEALTHY healthy" \
    "DEGRADED degraded" \
    "UPSTREAM_DOWN upstream-down" \
    "READY ready" \
    "NOT_READY unknown" \
    "TIMEOUT comm-failure" \
    "CONNECTION_REFUSED comm-failure" \
    "INVALID_RESPONSE unknown"; do
    set -- $pair
    [ "$(gf_health_probe_classify "$1")" = "$2" ]
done
[ "$(fo_peer_health_classify primary upstream-down 0)" = upstream-down ]
[ "$(fo_step NORMAL 2 down 3 30 1)" = "SUSPECT 3 takeover" ]
[ "$(fo_step SUSPECT 2 healthy 3 30 1)" = "NORMAL 0 none" ]
[ "$(fo_step SUSPECT 2 degraded 3 30 1)" = "NORMAL 0 none" ]
[ "$(fo_step NORMAL 0 degraded 3 30 1)" = "NORMAL 0 none" ]
[ "$(fo_wan_indicator primary degraded)" = orange ]
[ "$(fo_step SUSPECT 2 upstream-down 3 30 1)" = "SUSPECT 0 none" ]

stage="$tmp/stage"
backup="$tmp/private-backup"
mkdir -p "$stage/etc/config" "$stage/etc/ax53-gateway-control" "$stage/usr/lib/ax53-gateway-control/www/cgi-bin"
printf 'network-before-update\n' > "$stage/etc/config/network"
printf 'firewall-before-update\n' > "$stage/etc/config/firewall"
cat > "$stage/etc/ax53-gateway-control/board.conf" <<'BOARD'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
BOARD
printf 'legacy-endpoint-before-update\n' > "$stage/usr/lib/ax53-gateway-control/www/cgi-bin/health"
sh "$OWRT/prepare-update.sh" "$stage" "$backup"
peer="$stage/usr/lib/ax53-gateway-control"
data="$tmp/data"
run="$tmp/run"
monitor_lib="$tmp/monitor-lib"
mkdir -p "$data" "$run"
cp -R "$peer" "$monitor_lib"
cat > "$monitor_lib/control-runtime.sh" <<'RUNTIME'
gf_owrt_monotonic_ms() {
    awk '{split($1,t,"."); printf "%.0f\n", t[1]*1000+substr(t[2] "000",1,3)}' "$GF_OWRT_CLOCK_FILE"
}
gf_owrt_health_profile_load() { [ -f "$GF_HEALTH_DATA/health-profile.conf" ]; }
gf_owrt_control_ready() { [ "$MOCK_CONTROL" = 1 ]; }
gf_owrt_primary_state() { printf '%s\n' "$MOCK_STATE"; }
RUNTIME
cat > "$data/board.conf" <<'BOARD'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
BOARD
printf '10.000\n' > "$tmp/uptime"
export GF_HEALTH_LIB="$monitor_lib" GF_HEALTH_DATA="$data" GF_HEALTH_RUN="$run"
export GF_OWRT_CLOCK_FILE="$tmp/uptime" GF_HEALTH_ONCE=1 MOCK_CONTROL=1 MOCK_STATE=healthy
sh "$peer/health-monitor.sh"
[ "$(cat "$run/health")" = "NOT_READY 10000" ]
cp "$stage/etc/ax53-gateway-control/health-profile.conf.example" "$data/health-profile.conf"
sh "$peer/health-monitor.sh"
[ "$(cat "$run/health")" = "HEALTHY 10000" ]
# The server update is staged only, preserves the legacy GF3 endpoint for
# Build16 rollback, and installs the new monitor and plain-text endpoint.
[ -x "$peer/health-monitor.sh" ]
[ -x "$peer/gf-health" ]
[ ! -e "$peer/www/cgi-bin/health-simple" ]
[ ! -e "$stage/etc/ax53-gateway-control/health-profile.conf" ]
[ -f "$stage/etc/ax53-gateway-control/health-profile.conf.example" ]
[ -f "$peer/health-legacy-handler.sh" ]
grep -q 'GF3' "$peer/health-legacy-handler.sh"
grep -q 'health-legacy-handler.sh' "$peer/www/cgi-bin/health"
grep -q -- '-t 8 -T 8' "$stage/etc/init.d/ax53-gateway-control"
grep -q 'gf-health serve' "$stage/etc/init.d/ax53-gateway-control"
[ "$(cat "$backup/.gateway-failover-backup/etc/config/network")" = network-before-update ]
[ "$(cat "$backup/.gateway-failover-backup/usr/lib/ax53-gateway-control/www/cgi-bin/health")" = legacy-endpoint-before-update ]
before=$(sha256sum "$backup/.gateway-failover-backup/etc/config/network")
sh "$OWRT/prepare-update.sh" "$stage" "$backup"
[ "$(sha256sum "$backup/.gateway-failover-backup/etc/config/network")" = "$before" ]
mkdir -p "$tmp/other-stage"
if sh "$OWRT/prepare-update.sh" "$tmp/other-stage" "$backup" >/dev/null 2>&1; then exit 1; fi

# Exercise the real health() and probe-primary policy entrypoints with
# transport outcomes injected only at the UDP boundary.
qual_data="$tmp/qual-data/gateway-failover"
mkdir -p "$qual_data" "$tmp/qual-run"
cp "$data/board.conf" "$qual_data/board.conf"
cp "$tmp/uptime" "$tmp/qual-clock"
export GF_LIB_ROOT="$LIB" GF_DATA_ROOT="$tmp/qual-data" GF_RUN_ROOT="$tmp/qual-run"
export GF_CLOCK_FILE="$tmp/qual-clock" GF_TELEMETRY_DISABLED=1 GF_BOARD_QUAL_SOURCE=1
export GF_BQ_MONITOR=1
. "$LIB/board-qualification"
gf_control_load "$qual_data/board.conf"
control_matches() { return 0; }
primary_trunk_carrier() { [ "$MOCK_CARRIER" != down ]; }
gf_health_fetch_simple() {
    [ "$MOCK_FETCH_RC" -eq 0 ] || return "$MOCK_FETCH_RC"
    printf '%s\n' "$MOCK_STATE"
}
MOCK_CARRIER=up MOCK_FETCH_RC=0 MOCK_STATE=HEALTHY
printf 'stable:NORMAL\n' > "$qual_data/journal"
export MOCK_CARRIER MOCK_FETCH_RC MOCK_STATE
[ "$(bq_dispatch probe-primary)" = healthy ]
ip() {
    [ "$*" = "-4 route get 172.24.0.1 from 172.24.0.2" ] || return 2
    [ "${MOCK_ROUTE:-direct}" = direct ] || { echo "172.24.0.1 via 192.168.250.2 dev eth1.99"; return 0; }
    echo "172.24.0.1 from 172.24.0.2 dev br-lan"
}
ping() {
    [ "$*" = "-I 172.24.0.2 -c 1 -W 1 172.24.0.1" ] || return 2
    [ "$MOCK_PING_RC" != 1 ] || printf '%s\n' "${MOCK_PING_OUTPUT:-1 packets transmitted, 0 packets received, 100% packet loss}"
    return "$MOCK_PING_RC"
}
# The timeout mock also handles the independent LAN probe.
MOCK_PING_RC=1
MOCK_FETCH_RC=12
[ "$(bq_dispatch probe-primary)" = down ]
MOCK_PING_OUTPUT='ping: sendto: Network is unreachable'
[ "$(bq_dispatch probe-primary)" = unknown ]
unset MOCK_PING_OUTPUT
MOCK_ROUTE=wrong
[ "$(bq_dispatch probe-primary)" = unknown ]
unset MOCK_ROUTE
MOCK_PING_RC=124
[ "$(bq_dispatch probe-primary)" = down ]
MOCK_PING_RC=0
[ "$(bq_dispatch probe-primary)" = degraded ]
MOCK_PING_RC=2
[ "$(bq_dispatch probe-primary)" = unknown ]
MOCK_FETCH_RC=11
[ "$(bq_dispatch probe-primary)" = unknown ]
MOCK_FETCH_RC=13
[ "$(bq_dispatch probe-primary)" = unknown ]
MOCK_FETCH_RC=0 MOCK_STATE=UPSTREAM_DOWN
[ "$(bq_dispatch probe-primary)" = upstream-down ]
MOCK_STATE=DEGRADED
[ "$(bq_dispatch probe-primary)" = degraded ]
MOCK_STATE=READY
[ "$(bq_dispatch probe-primary)" = unknown ]
MOCK_CARRIER=down MOCK_STATE=HEALTHY
[ "$(bq_dispatch probe-primary)" = healthy ]
MOCK_FETCH_RC=12 MOCK_PING_RC=0
[ "$(bq_dispatch probe-primary)" = degraded ]
MOCK_PING_RC=124
[ "$(bq_dispatch probe-primary)" = down ]
MOCK_FETCH_RC=0
printf 'stable:FAILOVER\n' > "$qual_data/journal"
MOCK_CARRIER=up MOCK_STATE=UPSTREAM_DOWN
[ "$(bq_dispatch probe-primary)" = ready ]

qp_lib="$tmp/qp-lib"
qp_data="$tmp/qp-data"
mkdir -p "$qp_lib" "$qp_data/gateway-failover" "$qp_data/managed-switch" "$tmp/qp-run"
cp -R "$LIB/"* "$qp_lib/"
cat > "$qp_lib/board-qualification" <<'QUAL'
#!/bin/sh
# AX53-QUAL-SOURCEABLE-V1
:
bq_dispatch() {
    case "$1" in
        control-vid) printf '%s\n' "$GF_CONTROL_VID";;
        probe-primary) echo healthy;;
        preflight-classify)
            printf 'full-preflight\n' >> "$GF_DATA_ROOT/full-preflight"
            echo fallback;;
        *) return 1;;
    esac
}
QUAL
chmod +x "$qp_lib/board-qualification"
cp "$data/board.conf" "$qp_data/gateway-failover/board.conf"
cat > "$qp_data/gateway-failover/platform.conf" <<'PLATFORM'
wan_ip=192.168.0.250
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
PLATFORM
cat > "$qp_data/managed-switch/config" <<'MANAGED'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
MANAGED
printf 'stable:NORMAL\n' > "$qp_data/gateway-failover/journal"
export GF_LIB_ROOT="$qp_lib" GF_DATA_ROOT="$qp_data" GF_RUN_ROOT="$tmp/qp-run"
[ "$(GF_BQ_MONITOR=1 sh "$qp_lib/qualified-platform" probe-primary)" = healthy ]
[ ! -e "$qp_data/full-preflight" ]
printf 'pending:takeover\n' > "$qp_data/gateway-failover/journal"
if GF_BQ_MONITOR=0 sh "$qp_lib/qualified-platform" probe-primary >/dev/null 2>&1; then exit 1; fi
grep -qx full-preflight "$qp_data/full-preflight"

echo 'OK: Build17 simple health contract, failure classes, cache TTL and staged GF3 compatibility'
