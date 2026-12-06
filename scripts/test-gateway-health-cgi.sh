#!/bin/bash
# Real staged GF2 handler and client HMAC, synthetic read-only readiness.
# No live OpenWrt, AX53, network listener or secret.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir "$fixture/stage"
sh "$ROOT/openwrt/gateway-failover/install-files.sh" "$fixture/stage"
peer="$fixture/stage/usr/lib/ax53-gateway-control"
cmp "$peer/health-handler.sh" "$ROOT/openwrt/gateway-failover/health-handler.sh"
. "$LIB/health-auth.sh"
. "$LIB/platform-l3.sh"
umask 077
printf '%s\n' '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f' > "$fixture/key"
cat > "$fixture/profile" <<'PROFILE'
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
PROFILE
gf_l3_load "$fixture/profile"
context=$(gf_network_context)
nonce=00112233445566778899aabbccddeeff
mac=$(gf_hmac "$fixture/key" "GF2 request $nonce $context")
# Independent reference HMAC uses the fixture key, not any deployed secret.
ref=$(python3 - "$nonce" "$context" <<'PY'
import hashlib, hmac, sys
print(hmac.new(bytes(range(32)), ("GF2 request "+sys.argv[1]+" "+sys.argv[2]).encode(), hashlib.sha256).hexdigest())
PY
)
[ "$ref" = "$mac" ]
# Launch the exact staged request handler, loading its own profile and HMAC.
# Replace only the readiness observations, not the parser or authentication.
serve() (
    . "$peer/health-auth.sh"
    . "$peer/platform-l3.sh"
    . "$peer/health-handler.sh"
    gf_l3_load "$fixture/peer-profile" || exit 1
    GF_CONTROL_IP=192.168.250.1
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
    gf_owrt_health_handle "$fixture/key"
)
cp "$fixture/profile" "$fixture/peer-profile"
export REQUEST_METHOD=GET REMOTE_ADDR=192.168.250.1 QUERY_STRING="nonce=$nonce&mac=$mac"
body() { awk 'seen{print} /^\r?$/{seen=1}' "$1"; }
deny() {
    serve > "$fixture/response"
    grep -q '^Status: 403 Forbidden' "$fixture/response"
    [ -z "$(body "$fixture/response")" ]
}
for STATE in healthy ready upstream-down not-ready; do
    serve > "$fixture/response"
    line=$(body "$fixture/response")
    [ "$(gf_health_reply "$line" "$nonce" "$fixture/key" "$context")" = "$STATE" ]
    ref=$(python3 - "$nonce" "$STATE" "$context" <<'PY'
import hashlib, hmac, sys
print(hmac.new(bytes(range(32)), ("GF2 response "+" ".join(sys.argv[1:])).encode(), hashlib.sha256).hexdigest())
PY
)
    [ "$line" = "GF2 $nonce $STATE $ref" ]
done
STATE=healthy
REQUEST_METHOD=POST deny
REMOTE_ADDR=192.168.250.3 deny
QUERY_STRING="nonce=$nonce&mac=$mac&extra=1" deny
QUERY_STRING="nonce=$nonce&mac=$(printf '%064d' 0)" deny
QUERY_STRING="nonce=$nonce&nonce=$nonce&mac=$mac" deny
QUERY_STRING="nonce=$nonce&mac=$mac%0a" deny
CONTROL=bad deny
CONTROL=drift deny
sed 's/^dns2=.*/dns2=9.9.9.9/' "$fixture/profile" > "$fixture/peer-profile"
deny
cp "$fixture/profile" "$fixture/peer-profile"
STATE=unsupported
if serve > "$fixture/response"; then exit 1; fi
STATE=healthy
# Actual client fetch contract against exact CGI handler over a fake wget
# transport; no socket or router access. Verify client-issued MAC on server.
(
    timeout() { shift 4; "$@"; }
    wget() {
        [ "$1 $2 $3 $4" = "-Y off -q -O" ] || return 1
        local output="$5"
        # Remove the literal URL query separator.
        QUERY_STRING=${6#*\?}
        serve > "$fixture/cgi" || return 1
        grep -q '^Content-Type: text/plain' "$fixture/cgi" || return 1
        if grep -q '^Status:' "$fixture/cgi"; then return 1; fi
        body "$fixture/cgi" > "$output"
    }
    [ "$(gf_health_fetch "$fixture/key" 192.168.250.2 "$context")" = healthy ]
)
echo 'OK: staged GF2 handler/client, independent HMAC reference, invalid requests, profile mismatch and control drift'
