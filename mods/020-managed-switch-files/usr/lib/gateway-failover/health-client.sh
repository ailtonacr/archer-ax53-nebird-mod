# Native UDP probe: one exec, no wget/CGI or shell timeout.
gf_health_fetch_simple() {
    [ "$1" = 192.168.250.2 ] || return 11
    [ -x "$LIB/gf-health" ] || return 13
    "$LIB/gf-health" probe 192.168.250.1 "$1" 18765
}

# Map only explicit peer states to controller states. Unknown and invalid data
# are never evidence of failure; upstream-only failure never triggers takeover.
gf_health_probe_classify() {
    case "${1:-}" in
        HEALTHY) echo healthy;;
        DEGRADED) echo degraded;;
        READY) echo ready;;
        UPSTREAM_DOWN) echo upstream-down;;
        NOT_READY) echo unknown;;
        TIMEOUT|CONNECTION_REFUSED|COMM_FAILURE) echo comm-failure;;
        INVALID_RESPONSE|*) echo unknown;;
    esac
}
