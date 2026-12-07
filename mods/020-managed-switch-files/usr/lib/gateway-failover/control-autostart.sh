# Persistent desired control policy. Never print the authentication key.
gf_control_autostart_read() {
    local f="$1" value
    [ ! -L "$f" ] || return 1
    [ -e "$f" ] || { echo legacy; return 0; }
    [ -f "$f" ] && IFS= read -r value < "$f" || return 1
    [ "$(wc -c < "$f")" -eq $((${#value}+1)) ] || return 1
    case "$value" in managed|manual) printf '%s\n' "$value";; *) return 1;; esac
}
gf_control_autostart_write() (
    umask 077
    local f="$1" mode="$2" tmp
    case "$mode" in managed|manual) ;; *) return 1;; esac
    gf_control_autostart_read "$f" >/dev/null || return 1
    tmp=$(mktemp "$f.tmp.XXXXXX") || return 1
    trap 'rm -f "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$mode" > "$tmp" && sync && mv "$tmp" "$f" && sync &&
        [ "$(gf_control_autostart_read "$f")" = "$mode" ]
)
gf_control_enrollment_ok() {
    local data="$1"
    [ -d "$data" ] && [ ! -L "$data" ] &&
        gf_managed_profile_matches "$data/../managed-switch/config" &&
        gf_control_load "$data/board.conf" &&
        gf_l3_load "$data/platform.conf" &&
        gf_health_key_ok "$data/control.key" &&
        [ "$(gf_native_l3_boot_read "$data/native-l3-boot.conf")" = l2-only ] &&
        [ "$(gf_offload_boot_read "$data/offload-boot.conf")" = software-only ]
}
# Upgrade an already enrolled legacy board profile only while no live
# ownership references its digest. The immutable legacy copy is retained.
# The peer's network profile, address, key and HMAC contract do not change.
gf_control_migrate_board_abi() (
    umask 077
    local data="$1" file="$1/board.conf" backup="$1/board.conf.legacy" tmp f
    gf_control_load "$file" || return 1
    [ -z "$GF_BOARD_ABI" ] || return 0
    for f in vid1.owner vid1.pending control.profile control.pending; do
        [ ! -e "$data/$f" ] && [ ! -L "$data/$f" ] || return 1
    done
    gf_board_runtime_abi_ok || return 1
    if [ ! -e "$backup" ] && [ ! -L "$backup" ]; then
        tmp=$(mktemp "$backup.tmp.XXXXXX") || return 1
        cp "$file" "$tmp" && chmod 600 "$tmp" && sync && mv "$tmp" "$backup" && sync || return 1
    fi
    [ -f "$backup" ] && [ ! -L "$backup" ] && cmp -s "$backup" "$file" || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    sed 's/^firmware_sha256=.*/board_abi=ax53-v1-rtl8367s-1/' "$file" > "$tmp" &&
        gf_control_load "$tmp" && [ "$GF_BOARD_ABI" = ax53-v1-rtl8367s-1 ] &&
        sync && mv "$tmp" "$file" && sync
)
gf_board_runtime_abi_ok() {
    local digest
    grep -Eq '^soft_ver:1\.7\.1.*(20260213|switch mod)' /etc/partition_config/soft-version || return 1
    digest=$(sha256sum /lib/modules/4.4.60/qca-ssdk.ko) || return 1
    [ "${digest%% *}" = f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428 ]
}
gf_control_boot_ready() {
    local run="$1" current
    current=$(gf_boot_id_current) || return 1
    [ "$(gf_boot_id_read "$run/ax53-managed-switch.boot-ready")" = "$current" ] &&
        [ "$(gf_boot_id_read "$run/ax53-phy.boot-ready")" = "$current" ]
}

# Automatic enrollment recovery must bind the entire desired topology,
# not just the narrower ASIC ownership identity. Never emit the key or its
# standalone hash; only the composite digest is returned.
gf_control_boot_digest() (
    local d="$1" f h digest inputs
    inputs=$(
        {
            printf '%s\n' AX53-CONTROL-BOOT-V2
            for f in board.conf platform.conf config native-l3-boot.conf offload-boot.conf control-autostart.conf control.key ../managed-switch/config; do
                h=$(gf_txn_hash "$d/$f") || exit 1
                printf '%s=%s\n' "$f" "$h"
            done
            f=wan-led.conf
            if [ -e "$d/$f" ] || [ -L "$d/$f" ]; then
                h=$(gf_txn_hash "$d/$f") || exit 1
                printf '%s=%s\n' "$f" "$h"
            else
                printf '%s=stock\n' "$f"
            fi
        }
    ) || return 1
    digest=$(printf '%s\n' "$inputs" | sha256sum) || return 1
    digest=${digest%% *}
    case "$digest" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#digest}" -eq 64 ] || return 1
    printf '%s\n' "$digest"
)
gf_control_boot_intent_read() {
    local file="$1" digest boot extra
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then echo none; return 0; fi
    [ -f "$file" ] && [ ! -L "$file" ] && [ "$(wc -c < "$file")" -eq 102 ] || return 1
    read -r digest boot extra < "$file" || return 1
    [ -z "$extra" ] && gf_vid1_context_valid 99 install stock "$digest" "$boot" &&
        [ "$(cat "$file")" = "$digest $boot" ] || return 1
    printf '%s %s\n' "$digest" "$boot"
}
gf_control_boot_intent_write() (
    umask 077
    local file="$1" digest="$2" boot="$3" tmp
    [ "$(gf_control_boot_intent_read "$file")" = none ] || return 1
    gf_vid1_context_valid 99 install stock "$digest" "$boot" || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s %s\n' "$digest" "$boot" > "$tmp" &&
        sync && mv "$tmp" "$file" && sync &&
        [ "$(gf_control_boot_intent_read "$file")" = "$digest $boot" ]
)
