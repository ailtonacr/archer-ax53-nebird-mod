# Persistent, explicit opt-in to keep native stock L3 services (dnsmasq,
# radvd, dhcp6s, IPv4/IPv6 forwarding) disabled during normal L2 AP/switch
# operation. Missing marker preserves stock. Invalid/ambiguous marker fails
# closed (blocks native L3 starts without affecting L2, Wi-Fi, SSH or UI).
gf_native_l3_boot_read() {
    local file="$1" size value
    [ ! -L "$file" ] || return 1
    if [ ! -e "$file" ]; then echo stock; return 0; fi
    [ -f "$file" ] || return 1
    size=$(wc -c < "$file") || return 1
    [ "$size" -eq 13 ] || return 1
    IFS= read -r value < "$file" || return 1
    [ "$value" = mode=l2-only ] || return 1
    echo l2-only
}
gf_native_l3_stock_allowed() {
    [ "$(gf_native_l3_boot_read "${GF_DATA_ROOT:-/tp_data}/gateway-failover/native-l3-boot.conf")" = stock ]
}
gf_native_l3_boot_write() (
    umask 077
    local file="$1" mode="$2" current
    tmp=""
    current=$(gf_native_l3_boot_read "$file") || return 1
    case "$mode" in
        stock)
            if [ "$current" != stock ]; then
                if command -v gf_durable_remove >/dev/null 2>&1; then gf_durable_remove "$file" || return 1
                else rm "$file" && sync || return 1; fi
            fi
            ;;
        l2-only)
            if [ "$current" != l2-only ]; then
                tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
                trap 'rm -f "${tmp:-}"' EXIT
                trap 'exit 1' HUP INT TERM
                printf '%s\n' mode=l2-only > "$tmp" &&
                    if command -v gf_durable_install >/dev/null 2>&1; then gf_durable_install "$tmp" "$file"; else sync && mv "$tmp" "$file" && sync; fi || return 1
                tmp=""
                trap - EXIT HUP INT TERM
            fi
            ;;
        *) return 1;;
    esac
    [ "$(gf_native_l3_boot_read "$file")" = "$mode" ]
)
gf_native_l3_apply_runtime() {
    local mode="$1" initd="${GF_INITD_ROOT:-/etc/init.d}" sysctl_root="${GF_SYSCTL_ROOT:-/proc/sys}" svc node
    case "$mode" in
        l2-only)
            for svc in dnsmasq radvd dhcp6s; do
                if [ -x "$initd/$svc" ]; then
                    "$initd/$svc" stop >/dev/null 2>&1 || :
                fi
            done
            # Stop stock WAN DHCP clients bound to eth1.4094/dhcp6c if running.
            for pidfile in /var/run/udhcpc-eth1.4094.pid /tmp/dhcp6c/dhcp6c.pid; do
                if [ -f "$pidfile" ] && [ ! -L "$pidfile" ]; then
                    pid=$(cat "$pidfile" 2>/dev/null) || pid=""
                    case "$pid" in ''|*[!0-9]*) pid="";; esac
                    if [ -n "$pid" ] && [ -r "/proc/$pid/comm" ]; then
                        case "$(cat "/proc/$pid/comm" 2>/dev/null)" in
                            udhcpc|dhcp6c) kill "$pid" 2>/dev/null || :;;
                        esac
                    fi
                fi
            done
            for node in net/ipv4/ip_forward net/ipv6/conf/all/forwarding net/ipv6/conf/default/forwarding; do
                if [ -w "$sysctl_root/$node" ]; then
                    printf '0\n' > "$sysctl_root/$node" || return 1
                fi
            done
            ;;
        stock)
            if [ -x "$initd/sysctl" ]; then
                "$initd/sysctl" start || return 1
            fi
            if [ -x "$initd/dnsmasq" ]; then
                "$initd/dnsmasq" start || return 1
            fi
            ;;
        *) return 1;;
    esac
}
