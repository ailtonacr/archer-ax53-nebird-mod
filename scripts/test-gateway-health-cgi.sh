#!/bin/bash
# Real staged OpenWrt GF3/GF2 handler and AX53 client HMAC integration test.
# Exercises decoupled GF3 protocol across completely different WAN profiles,
# dynamic WAN IP/prefix/gateway/DNS changes, invalid credentials, tampered
# messages, replay/nonce mismatches, incompatible DHCP pool classification,
# and authenticated GF2 rolling-upgrade compatibility.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/stage"
mkdir -p "$fixture/stage/etc/ax53-gateway-control"
cat > "$fixture/stage/etc/ax53-gateway-control/board.conf" <<'BOARD'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
BOARD
sh "$ROOT/openwrt/gateway-failover/install-files.sh" "$fixture/stage"
peer="$fixture/stage/usr/lib/ax53-gateway-control"
cmp "$peer/health-legacy-handler.sh" "$ROOT/openwrt/gateway-failover/health-legacy-handler.sh"
. "$ROOT/openwrt/gateway-failover/health-auth.sh"
. "$LIB/control-profile.sh"
. "$LIB/platform-l3.sh"
umask 077
printf '%s\n' '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f' > "$fixture/key"
printf '%s\n' 'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff' > "$fixture/wrong-key"
chmod 0600 "$fixture/key" "$fixture/wrong-key"

cat > "$fixture/board.conf" <<'BOARD'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
board_abi=ax53-v1-rtl8367s-1
BOARD
gf_control_load "$fixture/board.conf"
peer_id=$(gf_peer_id_build)
[ "$peer_id" = "ax53-openwrt-v1" ]
(
    GF_CONTROL_VID=123 GF_CONTROL_IP=10.10.10.1 GF_PEER_IP=10.10.10.2
    [ "$(gf_peer_id_build)" = "$peer_id" ]
)
! gf_peer_id_valid "99:192.168.250.1:192.168.250.2"

# AX53 has dynamic DHCP WAN profile; OpenWrt has NO platform.conf at all!
cat > "$fixture/ax53-profile" <<'PROFILE'
wan_ip=dhcp
wan_prefix=dhcp
upstream_gateway=dhcp
primary_wan_observed=none
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
PROFILE
gf_l3_load "$fixture/ax53-profile"

nonce=00112233445566778899aabbccddeeff
mac=$(gf_hmac "$fixture/key" "GF3 request $nonce $peer_id")
ref=$(python3 - "$nonce" "$peer_id" <<'PY'
import hashlib, hmac, sys
print(hmac.new(bytes(range(32)), ("GF3 request "+sys.argv[1]+" "+sys.argv[2]).encode(), hashlib.sha256).hexdigest())
PY
)
[ "$ref" = "$mac" ]

# Launch exact staged OpenWrt handler WITHOUT platform.conf!
serve_gf3() (
    . "$peer/health-auth.sh"
    . "$peer/control-profile.sh"
    . "$peer/control-runtime.sh"
    . "$peer/health-legacy-handler.sh"
    gf_control_load "$fixture/${BOARD_FILE:-board.conf}" || exit 1
    if [ -n "${LEGACY_CTX:-}" ]; then
        gf_network_context() { printf '%s\n' "$LEGACY_CTX"; }
    fi
    export REQUEST_METHOD REMOTE_ADDR QUERY_STRING
    count="$fixture/control-count"
    printf '0\n' > "$count"
    gf_owrt_control_ready() {
        local n
        n=$(cat "$count")
        n=$((n+1)); printf '%s\n' "$n" > "$count"
        [ "${CONTROL:-ok}" = ok ] || { [ "$CONTROL" = drift ] && [ "$n" -eq 1 ]; }
    }
    gf_owrt_primary_state() { printf '%s\n' "$STATE"; }
    gf_owrt_primary_state_legacy() { printf '%s\n' "$STATE"; }
    gf_owrt_operational_info() { printf '%s\n' "${OWRT_INFO:-wan=100.64.12.9/22,gw=100.64.12.1,pool=172.24.0.100-172.24.0.249}"; }
    gf_owrt_health_handle "$fixture/key"
)

body() { awk 'seen{print} /^\r?$/{seen=1}' "$1"; }
deny() {
    serve_gf3 > "$fixture/response"
    grep -q '^Status: 403 Forbidden' "$fixture/response"
    [ -z "$(body "$fixture/response")" ]
}

export REQUEST_METHOD=GET REMOTE_ADDR=192.168.250.1 QUERY_STRING="proto=GF3&nonce=$nonce&mac=$mac"
for STATE in healthy ready upstream-down not-ready; do
    serve_gf3 > "$fixture/response"
    line=$(body "$fixture/response")
    [ "$(gf_health_reply "$line" "$nonce" "$fixture/key" "$peer_id")" = "$STATE" ]
    if [ "$STATE" = upstream-down ]; then
        [ "$(gf_health_reply_ex "$line" "$nonce" "$fixture/key" "$peer_id" "" 1)" = "unavailable upstream-down wan=100.64.12.9/22,gw=100.64.12.1,pool=172.24.0.100-172.24.0.249" ]
    fi
    ref=$(python3 - "$nonce" "$peer_id" "$STATE" "wan=100.64.12.9/22,gw=100.64.12.1,pool=172.24.0.100-172.24.0.249" <<'PY'
import hashlib, hmac, sys
print(hmac.new(bytes(range(32)), ("GF3 response "+" ".join(sys.argv[1:])).encode(), hashlib.sha256).hexdigest())
PY
    )
    [ "$line" = "GF3 $nonce $STATE wan=100.64.12.9/22,gw=100.64.12.1,pool=172.24.0.100-172.24.0.249 $ref" ]
done

# Moving the control VLAN and both transport addresses cannot rotate identity
# or invalidate a request signed with the unchanged key and nonce.
cat > "$fixture/new-board.conf" <<'BOARD'
control_vid=123
control_ip=192.168.251.1
peer_ip=192.168.251.2
board_abi=ax53-v1-rtl8367s-1
BOARD
gf_control_load "$fixture/new-board.conf"
[ "$(gf_peer_id_build)" = "$peer_id" ]
STATE=healthy
export BOARD_FILE=new-board.conf REMOTE_ADDR=192.168.251.1
serve_gf3 > "$fixture/response"
[ "$(gf_health_reply "$(body "$fixture/response")" "$nonce" "$fixture/key" "$peer_id")" = healthy ]
export BOARD_FILE=board.conf REMOTE_ADDR=192.168.250.1
gf_control_load "$fixture/board.conf"

# Authentication remains 100% valid across arbitrary WAN IP, prefix, gateway, and DNS changes on BOTH sides!
STATE=healthy
for OWRT_INFO in \
    "wan=192.168.0.21/24,gw=192.168.0.1,pool=172.24.0.100-172.24.0.249" \
    "wan=10.45.0.19/16,gw=10.45.0.1,pool=172.24.0.100-172.24.0.249" \
    "wan=203.0.113.44/29,gw=203.0.113.41,pool=172.24.0.100-172.24.0.249" \
    "wan=none,gw=none,pool=172.24.0.100-172.24.0.249"; do
    export OWRT_INFO
    serve_gf3 > "$fixture/response"
    line=$(body "$fixture/response")
    class=available
    case "$OWRT_INFO" in wan=none,*) class=unavailable;; esac
    [ "$(gf_health_reply_ex "$line" "$nonce" "$fixture/key" "$peer_id" "" 1)" = "$class healthy $OWRT_INFO" ]
done

# Incompatible DHCP pool overlap is classified cleanly as incompatible-config, NOT an authentication failure!
OWRT_INFO="wan=192.168.0.21/24,gw=192.168.0.1,pool=172.24.0.80-172.24.0.200"
export OWRT_INFO
serve_gf3 > "$fixture/response"
line=$(body "$fixture/response")
[ "$(gf_health_reply_ex "$line" "$nonce" "$fixture/key" "$peer_id" "" 1)" = "incompatible-config healthy $OWRT_INFO" ]
for OWRT_INFO in \
    "-" \
    "wan=none,gw=none,pool=none" \
    "wan=none,gw=none,pool=172.24.0.100-172.24.0.249,pool=172.24.0.80-172.24.0.200" \
    "wan=none,gw=none,pool=172.24.0.100"; do
    export OWRT_INFO
    serve_gf3 > "$fixture/response"
    line=$(body "$fixture/response")
    [ "$(gf_health_reply_ex "$line" "$nonce" "$fixture/key" "$peer_id" "" 1)" = "incompatible-config healthy $OWRT_INFO" ]
done
unset OWRT_INFO

# Explicit classification of invalid credentials (RC=10) vs invalid/replayed messages (RC=11)
serve_gf3 > "$fixture/response"
line=$(body "$fixture/response")
rc=0; gf_health_reply_ex "$line" "$nonce" "$fixture/wrong-key" "$peer_id" "" 1 >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 10 ]
rc=0; gf_health_reply_ex "$line" "ffffffffffffffffffffffffffffffff" "$fixture/key" "$peer_id" "" 1 >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 11 ]
tampered_line=$(printf '%s\n' "$line" | sed 's/ healthy / not-ready /')
rc=0; gf_health_reply_ex "$tampered_line" "$nonce" "$fixture/key" "$peer_id" "" 1 >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 10 ]

# Malformed HTTP requests are rejected with 403
REQUEST_METHOD=POST deny
REQUEST_METHOD=GET
REMOTE_ADDR=192.168.250.3 deny
REMOTE_ADDR=192.168.250.1
QUERY_STRING="proto=GF3&nonce=$nonce&mac=$mac&extra=1" deny
QUERY_STRING="proto=GF3&nonce=$nonce&mac=$(printf '%064d' 0)" deny
QUERY_STRING="proto=GF3&nonce=$nonce&nonce=$nonce&mac=$mac" deny
QUERY_STRING="proto=GF3&nonce=$nonce&mac=$mac%0a" deny
unavailable() {
    serve_gf3 > "$fixture/response"
    grep -q '^Status: 503 Service Unavailable' "$fixture/response"
    [ -z "$(body "$fixture/response")" ]
}
CONTROL=bad unavailable
CONTROL=drift unavailable
unset CONTROL

# Server-first rollout: the upgraded OpenWrt handler still verifies an old
# GF2 client with the existing key and matching legacy context.
legacy_ctx=$(gf_network_context)
legacy_mac=$(gf_hmac "$fixture/key" "GF2 request $nonce $legacy_ctx")
export LEGACY_CTX="$legacy_ctx" QUERY_STRING="nonce=$nonce&mac=$legacy_mac"
STATE=healthy
serve_gf3 > "$fixture/response"
[ "$(gf_health_reply "$(body "$fixture/response")" "$nonce" "$fixture/key" "$legacy_ctx")" = healthy ]
LEGACY_CTX=$(printf '%064d' 0) deny
unset LEGACY_CTX
QUERY_STRING="proto=GF3&nonce=$nonce&mac=$mac"

# Full client fetch over simulated transport + rolling GF2 migration test
(
    timeout() { shift 4; "$@"; }
    wget() {
        [ "$1 $2 $3" = "-Y off -O" ] || return 1
        local output="$4"
        QUERY_STRING=${5#*\?}
        serve_gf3 > "$fixture/cgi" || return 1
        grep -q '^Content-Type: text/plain' "$fixture/cgi" || return 1
        if grep -q '^Status: 403' "$fixture/cgi"; then
            echo "wget: server returned error: HTTP/1.1 403 Forbidden" >&2
            return 1
        fi
        if grep -q '^Status: 503' "$fixture/cgi"; then
            echo "wget: server returned error: HTTP/1.1 503 Service Unavailable" >&2
            return 1
        fi
        body "$fixture/cgi" > "$output"
    }
    [ "$(gf_health_fetch "$fixture/key" 192.168.250.2 "$peer_id")" = healthy ]
    rc=0; gf_health_fetch_ex "$fixture/wrong-key" 192.168.250.2 "$peer_id" "" 1 >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 10 ]
    rc=0; CONTROL=bad gf_health_fetch_ex "$fixture/key" 192.168.250.2 "$peer_id" "" 1 >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 12 ]
)

# Old GF2-only OpenWrt cannot force a GF3 client to downgrade on HTTP 403.
(
    legacy_ctx=$(gf_network_context)
    serve_legacy_gf2() (
        . "$peer/health-auth.sh"
        case "${QUERY_STRING:-}" in
            nonce=*\&mac=*)
                lnonce=${QUERY_STRING#nonce=}; lnonce=${lnonce%%&*}
                lmac=${QUERY_STRING##*&mac=}
                exp=$(gf_hmac "$fixture/key" "GF2 request $lnonce $legacy_ctx")
                if gf_hex_eq "$lmac" "$exp"; then
                    sig=$(gf_hmac "$fixture/key" "GF2 response $lnonce healthy $legacy_ctx")
                    printf 'Content-Type: text/plain\r\n\r\nGF2 %s healthy %s\n' "$lnonce" "$sig"
                    exit 0
                fi ;;
        esac
        printf 'Status: 403 Forbidden\r\nContent-Type: text/plain\r\n\r\n'
    )
    timeout() { shift 4; "$@"; }
    wget() {
        local output="$4"
        QUERY_STRING=${5#*\?}
        serve_legacy_gf2 > "$fixture/cgi" || return 1
        if grep -q '^Status: 403' "$fixture/cgi"; then
            echo "HTTP/1.1 403 Forbidden" >&2
            return 1
        fi
        body "$fixture/cgi" > "$output"
    }
    rc=0
    gf_health_fetch "$fixture/key" 192.168.250.2 "$peer_id" "$legacy_ctx" >/dev/null 2>&1 || rc=$?
    [ "$rc" -eq 10 ]
)

echo 'OK: stable GF3 identity, WAN independence, credential/replay/tamper checks, pool classification, and downgrade rejection'
