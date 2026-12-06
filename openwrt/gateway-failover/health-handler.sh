# CGI request/response contract. This module has no configurable filesystem
# roots and performs no network writes. The fixed launcher loads profiles.
gf_owrt_health_handle() (
    local KEY="$1" nonce mac context expected state sig
    umask 077
    deny() { printf 'Status: 403 Forbidden\r\nContent-Type: text/plain\r\n\r\n'; exit 0; }
[ "${REQUEST_METHOD:-}" = GET ] && [ "${REMOTE_ADDR:-}" = "$GF_CONTROL_IP" ] || deny
case "${QUERY_STRING:-}" in nonce=*\&mac=*) ;; *) deny;; esac
nonce=${QUERY_STRING#nonce=};nonce=${nonce%%&*}
mac=${QUERY_STRING##*&mac=}
[ "$QUERY_STRING" = "nonce=$nonce&mac=$mac" ] || deny
gf_hex_valid "$nonce" 32 && gf_hex_valid "$mac" 64 || deny
context=$(gf_network_context) || deny
expected=$(gf_hmac "$KEY" "GF2 request $nonce $context") || deny
gf_hex_eq "$mac" "$expected" || deny
# Readiness is not proof of packet forwarding; WAN-test is separate.
gf_owrt_control_ready || deny
state=$(gf_owrt_primary_state) || exit 1
case "$state" in ready|healthy|upstream-down|not-ready) ;; *) exit 1;; esac
gf_owrt_control_ready || deny
[ "$(gf_network_context)" = "$context" ] || deny
sig=$(gf_hmac "$KEY" "GF2 response $nonce $state $context") || exit 1
printf 'Content-Type: text/plain\r\nCache-Control: no-store\r\n\r\nGF2 %s %s %s\n' "$nonce" "$state" "$sig"

)
