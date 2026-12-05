#!/bin/sh
set -eu
umask 077
LIB=/usr/lib/ax53-gateway-control
DATA=/etc/ax53-gateway-control
. "$LIB/health-auth.sh"
. "$LIB/control-profile.sh"
gf_control_load "$DATA/board.conf" || exit 1
KEY="$DATA/control.key"
deny() { printf 'Status: 403 Forbidden\r\nContent-Type: text/plain\r\n\r\n'; exit 0; }
[ "${REQUEST_METHOD:-}" = GET ] && [ "${REMOTE_ADDR:-}" = "$GF_CONTROL_IP" ] || deny
case "${QUERY_STRING:-}" in nonce=*\&mac=*) ;; *) deny;; esac
nonce=${QUERY_STRING#nonce=};nonce=${nonce%%&*}
mac=${QUERY_STRING##*&mac=}
[ "$QUERY_STRING" = "nonce=$nonce&mac=$mac" ] || deny
gf_hex_valid "$nonce" 32 && gf_hex_valid "$mac" 64 || deny
expected=$(gf_hmac "$KEY" "GF1 request $nonce") || deny
[ "$mac" = "$expected" ] || deny
# Readiness is not proof of packet forwarding; WAN-test is a separate phase.
state=not-ready
if [ "$(cat /proc/sys/net/ipv4/ip_forward)" = 1 ] &&
    ip -4 addr show | awk '$1=="inet" && $2=="172.24.0.1/24"{found=1}END{exit !found}' &&
    ip -4 addr show | awk '$1=="inet" && $2=="192.168.0.3/24"{found=1}END{exit !found}' &&
    ip -4 route show default | grep -Eq '^default via 192\.168\.0\.1([[:space:]]|$)' &&
    { command -v nft >/dev/null && nft list table inet fw4 >/dev/null 2>&1 ||
      command -v iptables >/dev/null && iptables -t nat -S >/dev/null 2>&1; }; then
    state=upstream-down
    if ping -I 192.168.0.3 -c 1 -W 1 192.168.0.1 >/dev/null 2>&1; then
        if ping -I 192.168.0.3 -c 1 -W 1 1.1.1.1 >/dev/null 2>&1 ||
           ping -I 192.168.0.3 -c 1 -W 1 8.8.8.8 >/dev/null 2>&1; then
            state=healthy
        fi
    fi
fi
sig=$(gf_hmac "$KEY" "GF1 response $nonce $state") || exit 1
printf 'Content-Type: text/plain\r\nCache-Control: no-store\r\n\r\nGF1 %s %s %s\n' "$nonce" "$state" "$sig"
