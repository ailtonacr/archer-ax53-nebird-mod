# Persistent, explicit opt-in for a cold boot without optional ECM/SFE/MSCS.
# This never unloads a module, changes Wi-Fi settings or restarts a service.
# Missing marker preserves stock. Invalid/ambiguous marker blocks optional
# acceleration starts, not the rest of the AP boot.
gf_offload_boot_read() {
    local file="$1" size value
    [ ! -L "$file" ] || return 1
    if [ ! -e "$file" ]; then echo stock; return 0; fi
    [ -f "$file" ] || return 1
    size=$(wc -c < "$file") || return 1
    [ "$size" -eq 19 ] || return 1
    IFS= read -r value < "$file" || return 1
    [ "$value" = mode=software-only ] || return 1
    echo software-only
}
gf_offload_stock_allowed() {
    [ "$(gf_offload_boot_read "${GF_DATA_ROOT:-/tp_data}/gateway-failover/offload-boot.conf")" = stock ]
}
gf_offload_boot_write() (
    umask 077
    local file="$1" mode="$2" current
    tmp=""
    current=$(gf_offload_boot_read "$file") || return 1
    case "$mode" in
        stock)
            if [ "$current" != stock ]; then
                if command -v gf_durable_remove >/dev/null 2>&1; then gf_durable_remove "$file" || return 1
                else rm "$file" && sync || return 1; fi
            fi
            ;;
        software-only)
            if [ "$current" != software-only ]; then
                tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
                trap 'rm -f "${tmp:-}"' EXIT
                trap 'exit 1' HUP INT TERM
                printf '%s\n' mode=software-only > "$tmp" &&
                    if command -v gf_durable_install >/dev/null 2>&1; then gf_durable_install "$tmp" "$file"; else sync && mv "$tmp" "$file" && sync; fi || return 1
                tmp=""
                trap - EXIT HUP INT TERM
            fi
            ;;
        *) return 1;;
    esac
    [ "$(gf_offload_boot_read "$file")" = "$mode" ]
)
