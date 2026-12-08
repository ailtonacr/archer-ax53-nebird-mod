# CGI request/response contract for OpenWrt GF3/GF2 peer health service.
# Performs zero network writes. Authenticates via HMAC-SHA256 + fresh nonce +
# peer identity (GF3), while retaining authenticated GF2 compatibility when an
# un-upgraded AX53 client sends a GF2 request and optional platform.conf exists.

gf_owrt_health_handle() (
    local KEY="$1" proto="" nonce="" mac="" peer_id="" context="" expected="" state="" info="-" sig=""
    umask 077
    deny() { printf 'Status: 403 Forbidden\r\nContent-Type: text/plain\r\n\r\n'; exit 0; }
    unavailable() { printf 'Status: 503 Service Unavailable\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\n\r\n'; exit 0; }
    [ "${REQUEST_METHOD:-}" = GET ] && [ "${REMOTE_ADDR:-}" = "$GF_CONTROL_IP" ] || deny
    case "${QUERY_STRING:-}" in
        proto=GF3\&nonce=*\&mac=*)
            proto=GF3
            nonce=${QUERY_STRING#proto=GF3&nonce=}; nonce=${nonce%%&*}
            mac=${QUERY_STRING##*&mac=}
            [ "$QUERY_STRING" = "proto=GF3&nonce=$nonce&mac=$mac" ] || deny
            ;;
        nonce=*\&mac=*)
            proto=GF2
            nonce=${QUERY_STRING#nonce=}; nonce=${nonce%%&*}
            mac=${QUERY_STRING##*&mac=}
            [ "$QUERY_STRING" = "nonce=$nonce&mac=$mac" ] || deny
            ;;
        *) deny ;;
    esac
    gf_hex_valid "$nonce" 32 && gf_hex_valid "$mac" 64 || deny
    if [ "$proto" = GF3 ]; then
        peer_id=$(gf_peer_id_build) || deny
        expected=$(gf_hmac "$KEY" "GF3 request $nonce $peer_id") || deny
        gf_hex_eq "$mac" "$expected" || deny
    else
        # Rolling-upgrade compatibility ONLY for an un-upgraded GF2 AX53 peer:
        # still requires valid HMAC over nonce and existing platform.conf context.
        command -v gf_network_context >/dev/null 2>&1 || deny
        context=$(gf_network_context 2>/dev/null) || deny
        gf_hex_valid "$context" 64 || deny
        expected=$(gf_hmac "$KEY" "GF2 request $nonce $context") || deny
        gf_hex_eq "$mac" "$expected" || deny
    fi
    gf_owrt_control_ready || unavailable
    state=$(gf_owrt_primary_state_legacy) || unavailable
    case "$state" in ready|healthy|upstream-down|not-ready) ;; *) unavailable;; esac
    if [ "$proto" = GF3 ]; then
        info=$(gf_owrt_operational_info 2>/dev/null) || info="-"
        gf_health_info_valid "$info" || info="-"
    fi
    gf_owrt_control_ready || unavailable
    if [ "$proto" = GF3 ]; then
        sig=$(gf_hmac "$KEY" "GF3 response $nonce $peer_id $state $info") || exit 1
        printf 'Content-Type: text/plain\r\nCache-Control: no-store\r\n\r\nGF3 %s %s %s %s\n' "$nonce" "$state" "$info" "$sig"
    else
        [ "$(gf_network_context 2>/dev/null || :)" = "$context" ] || deny
        sig=$(gf_hmac "$KEY" "GF2 response $nonce $state $context") || exit 1
        printf 'Content-Type: text/plain\r\nCache-Control: no-store\r\n\r\nGF2 %s %s %s\n' "$nonce" "$state" "$sig"
    fi
)
