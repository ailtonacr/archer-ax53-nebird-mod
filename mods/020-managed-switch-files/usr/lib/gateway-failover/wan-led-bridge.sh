# Candidate integration with the stock switch_led daemon.
# Never touches other LEDs; the native ledctrl service remains the renderer.
# A missing or invalid observation delegates to native stock LED policy.
gf_led_bridge_policy() {
    [ ! -L "$1" ] || return 1
    if [ ! -e "$1" ]; then echo stock; return 0; fi
    gf_led_bridge_enabled "$1" || return 1
    echo managed
}
# One canonical line from a volatile state file. Retain byte-count
# verification so embedded NULs, trailing records and missing newlines
# cannot be accepted by the shell read builtin.
gf_led_read_line() (
    local file="$1" value bytes
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    # Pin the same inode across the byte count and record read, since the
    # publisher can replace the state file while switch_led is running.
    exec 7<"$file" || return 1
    [ -f /proc/self/fd/7 ] || return 1
    bytes=$(wc -c < /proc/self/fd/7) || return 1
    [ "$bytes" -gt 0 ] && [ "$bytes" -le 128 ] || return 1
    IFS= read -r value <&7 || return 1
    [ "$bytes" -eq $((${#value}+1)) ] || return 1
    printf '%s\n' "$value"
)

gf_led_bridge_enabled() {
    local value
    value=$(gf_led_read_line "$1") || return 1
    [ "$value" = enabled ]
}

# Shared canonical record parser for both publication and consumption.
# A valid observation is strictly bound to a kernel UUID, journal phase,
# integer monotonic timestamp and one of the two stock WAN colors.
gf_led_record_parse() {
    local record="$1" id phase stamp color extra h='[0-9a-f]' h4 h8 h12
    IFS=' ' read -r id phase stamp color extra <<EOF
$record
EOF
    [ -z "$extra" ] && [ "$record" = "$id $phase $stamp $color" ] || return 1
    h4=$h$h$h$h h8=$h$h$h$h$h$h$h$h h12=$h8$h4
    case "$id" in $h8-$h4-$h4-$h4-$h12) ;; *) return 1;; esac
    case "$phase" in none|stable:NORMAL|stable:FAILOVER|pending:takeover) ;; *) return 1;; esac
    case "$color" in green|orange) ;; *) return 1;; esac
    case "$stamp" in ''|0[0-9]*|*[!0-9]*) return 1;; esac
    [ "${#stamp}" -le 9 ] || return 1
    printf '%s\n' "$record"
}

gf_led_observation() {
    local file="$1" journal="$2" boot="$3" now="$4" record id phase stamp color
    record=$(gf_led_read_line "$file") || return 1
    record=$(gf_led_record_parse "$record") || return 1
    IFS=' ' read -r id phase stamp color <<EOF
$record
EOF
    [ "$id" = "$boot" ] && [ "$phase" = "$journal" ] || return 1
    case "$now" in ''|0[0-9]*|*[!0-9]*) return 1;; esac
    [ "${#now}" -le 9 ] || return 1
    [ "$now" -ge "$stamp" ] && [ $((now-stamp)) -le 15 ] || return 1
    printf '%s\n' "$color"
}

gf_led_publish() (
    umask 077
    local f="$1" boot="$2" phase="$3" stamp="$4" color="$5" tmp=""
    [ ! -L "$f" ] && { [ ! -e "$f" ] || [ -f "$f" ]; } || return 1
    local record
    record=$(gf_led_record_parse "$boot $phase $stamp $color") || return 1
    tmp=$(mktemp "$f.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$record" > "$tmp" &&
        gf_led_observation "$tmp" "$phase" "$boot" "$stamp" >/dev/null &&
        mv "$tmp" "$f" && {
        tmp=""
        trap - EXIT HUP INT TERM
    }
)
gf_led_render() {
    # Turn off the opposite color first. If that fails, do not turn on
    # another color. Use the existing vendor renderer and no GPIO writes.
    case "$1" in
        green) gf_led_native WAN0_OFF && gf_led_native WAN1_ON;;
        orange) gf_led_native WAN1_OFF && gf_led_native WAN0_ON;;
        *) return 1;;
    esac
}

# Require the real vendor process with the private PATH inherited from the
# patched service. No process is stopped, signaled or modified.
gf_led_daemon_uses_shim() {
    local pid start
    [ -f /var/run/switch_led ] && [ ! -L /var/run/switch_led ] || return 1
    pid=$(gf_led_read_line /var/run/switch_led) || return 1
    case "$pid" in ''|0*|*[!0-9]*) return 1;; esac
    [ "${#pid}" -le 10 ] && [ "$pid" -gt 1 ] && [ "$pid" -le 2147483647 ] || return 1
    start=$(gf_proc_start "$pid") || return 1
    [ "$(readlink "/proc/$pid/exe")" = /usr/bin/switch_led ] || return 1
    [ -r "/proc/$pid/environ" ] || return 1
    tr '\000' '\n' < "/proc/$pid/environ" | grep -q '^PATH=/usr/lib/gateway-failover/led-shim:' || return 1
    [ "$(gf_proc_start "$pid")" = "$start" ] &&
        [ "$(gf_led_read_line /var/run/switch_led)" = "$pid" ]
}
