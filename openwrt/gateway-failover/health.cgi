#!/bin/sh
set -eu
umask 077
LIB=/usr/lib/ax53-gateway-control
DATA=/etc/ax53-gateway-control
. "$LIB/health-auth.sh"
. "$LIB/control-profile.sh"
. "$LIB/control-runtime.sh"
. "$LIB/platform-l3.sh"
gf_control_load "$DATA/board.conf" || exit 1
gf_l3_load "$DATA/platform.conf" || exit 1
KEY="$DATA/control.key"
deny() { printf 'Status: 403 Forbidden\r\nContent-Type: text/plain\r\n\r\n'; exit 0; }
[ "${REQUEST_METHOD:-}" = GET ] && [ "${REMOTE_ADDR:-}" = "$GF_CONTROL_IP" ] || deny
case "${QUERY_STRING:-}" in nonce=*\&mac=*) ;; *) deny;; esac
nonce=${QUERY_STRING#nonce=};nonce=${nonce%%&*}
mac=${QUERY_STRING##*&mac=}
[ "$QUERY_STRING" = "nonce=$nonce&mac=$mac" ] || deny
gf_hex_valid "$nonce" 32 && gf_hex_valid "$mac" 64 || deny
context=$(gf_network_context) || deny
expected=$(gf_hmac "$KEY" "GF2 request $nonce $context") || deny
[ "$mac" = "$expected" ] || deny
# Readiness is not proof of packet forwarding; WAN-test is separate.
gf_owrt_control_ready || deny
state=$(gf_owrt_primary_state) || exit 1
case "$state" in ready|healthy|upstream-down|not-ready) ;; *) exit 1;; esac
sig=$(gf_hmac "$KEY" "GF2 response $nonce $state $context") || exit 1
printf 'Content-Type: text/plain\r\nCache-Control: no-store\r\n\r\nGF2 %s %s %s\n' "$nonce" "$state" "$sig"
