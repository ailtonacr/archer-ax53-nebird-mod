# Persistent desired control policy. Control-VLAN reachability is not cryptographic identity.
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
    local f="$1" mode="$2"
    tmp=""
    case "$mode" in managed|manual) ;; *) return 1;; esac
    gf_control_autostart_read "$f" >/dev/null || return 1
    tmp=$(mktemp "$f.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$mode" > "$tmp" && gf_durable_install "$tmp" "$f" && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(gf_control_autostart_read "$f")" = "$mode" ]
    }
)
gf_control_topology_ok() {
    local data="$1"
    [ -d "$data" ] && [ ! -L "$data" ] &&
        gf_managed_profile_matches "$data/../managed-switch/config" &&
        gf_control_load "$data/board.conf" &&
        gf_l3_load "$data/platform.conf" &&
        [ "$(gf_native_l3_boot_read "$data/native-l3-boot.conf")" = l2-only ] &&
        [ "$(gf_offload_boot_read "$data/offload-boot.conf")" = software-only ]
}
# Enrollment is bounded by the control topology and existing physical qualification.
gf_control_enrollment_ok() {
    gf_control_topology_ok "$1"
}
# Upgrade an already enrolled legacy board profile only while no live
# ownership references its digest. The immutable legacy copy is retained.
# Legacy key material is not changed or used by the new healthcheck path.
gf_control_migrate_board_abi() (
    umask 077
    local data="$1" file="$1/board.conf" backup="$1/board.conf.legacy" f
    tmp=""
    gf_control_load "$file" || return 1
    [ -z "$GF_BOARD_ABI" ] || return 0
    for f in vid1.owner vid1.pending control.profile control.pending; do
        [ ! -e "$data/$f" ] && [ ! -L "$data/$f" ] || return 1
    done
    gf_board_runtime_abi_ok || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    if [ ! -e "$backup" ] && [ ! -L "$backup" ]; then
        tmp=$(mktemp "$backup.tmp.XXXXXX") || return 1
        cp "$file" "$tmp" && chmod 600 "$tmp" && gf_durable_install "$tmp" "$backup" || return 1
        tmp=""
    fi
    [ -f "$backup" ] && [ ! -L "$backup" ] && cmp -s "$backup" "$file" || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    sed 's/^firmware_sha256=.*/board_abi=ax53-v1-rtl8367s-1/' "$file" > "$tmp" &&
        gf_control_load "$tmp" && [ "$GF_BOARD_ABI" = ax53-v1-rtl8367s-1 ] &&
        gf_durable_install "$tmp" "$file" && {
        tmp=""
        trap - EXIT HUP INT TERM
    }
)
gf_board_runtime_abi_ok() {
    local run="${GF_RUN_ROOT:-/var/run}" cache current digest
    cache="$run/ax53-abi.verified"
    if [ -f "$cache" ] && [ ! -L "$cache" ] &&
        current=$(gf_boot_id_current 2>/dev/null) &&
        [ "$(gf_boot_id_read "$cache" 2>/dev/null || :)" = "$current" ]; then
        return 0
    fi
    grep -Eq '^soft_ver:1\.7\.1.*(20260213|switch mod)' /etc/partition_config/soft-version || return 1
    digest=$(sha256sum /lib/modules/4.4.60/qca-ssdk.ko) || return 1
    [ "${digest%% *}" = f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428 ] || return 1
    if [ -d "$run" ] && [ ! -L "$cache" ]; then
        gf_boot_id_record "$cache" 2>/dev/null || :
    fi
}
gf_control_baseline_ready() {
    local run="$1" current
    current=$(gf_boot_id_current) || return 1
    [ "$(gf_boot_id_read "$run/ax53-managed-switch.boot-ready")" = "$current" ]
}
gf_control_boot_ready() {
    local run="$1" current
    gf_control_baseline_ready "$run" || return 1
    current=$(gf_boot_id_current) || return 1
    [ "$(gf_boot_id_read "$run/ax53-phy.boot-ready")" = "$current" ]
}

# Automatic enrollment recovery must bind the entire desired topology,
# not just the narrower ASIC ownership identity. Authentication credentials
# are independent of physical topology; the intent must survive key rotation.
gf_control_boot_digest() (
    local d="$1" f h digest inputs version=AX53-CONTROL-BOOT-V4 key_file=""
    # Read compatibility only for a pending intent from older firmware.
    if [ "${2:-}" = legacy ]; then
        version=AX53-CONTROL-BOOT-V3
        key_file=control.key
    fi
    inputs=$(
        {
            printf '%s\n' "$version"
            for f in board.conf config native-l3-boot.conf offload-boot.conf control-autostart.conf $key_file ../managed-switch/config; do
                h=$(gf_txn_hash "$d/$f") || exit 1
                printf '%s=%s\n' "$f" "$h"
            done
        }
    ) || return 1
    digest=$(printf '%s\n' "$inputs" | sha256sum) || return 1
    digest=${digest%% *}
    case "$digest" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#digest}" -eq 64 ] || return 1
    printf '%s\n' "$digest"
)
# Compare an existing record without rewriting its historical evidence.
gf_control_boot_intent_matches() {
    local data="$1" record="$2" boot="$3" digest
    digest=$(gf_control_boot_digest "$data") || return 1
    [ "$record" = "$digest $boot" ] && return 0
    digest=$(gf_control_boot_digest "$data" legacy) || return 1
    [ "$record" = "$digest $boot" ]
}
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
    local file="$1" digest="$2" boot="$3"
    tmp=""
    [ "$(gf_control_boot_intent_read "$file")" = none ] || return 1
    gf_vid1_context_valid 99 install stock "$digest" "$boot" || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s %s\n' "$digest" "$boot" > "$tmp" &&
        gf_durable_install "$tmp" "$file" && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(gf_control_boot_intent_read "$file")" = "$digest $boot" ]
    }
)

# Original desired policy remains intact while NORMAL boot reconstructs L2.
# An old qualification receipt is not upgraded or manufactured here.
gf_normal_boot_policy_valid() {
    local f="$1"
    gf_txn_regular "$f" || return 1
    awk -F= '
        NF!=2 || $1!~/^(mode|interval|fail_samples|recovery_samples|auto_return)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2;n++}
        END {
            if(bad||n!=5||v["mode"]!~/^(auto|lab)$/||v["auto_return"]!~/^[01]$/)exit 1
            for(i in v)if(i!="mode"&&i!="auto_return"&&
                (v[i]!~/^[1-9][0-9]*$/||length(v[i])>4||v[i]<1||v[i]>3600))exit 1
            if(v["fail_samples"]<2||v["recovery_samples"]<2)exit 1
        }' "$f"
}
gf_normal_boot_policy_stage() (
    umask 077
    local d="$1" desired="$1/boot-desired.conf" current owner digest f
    tmp=""
    gf_normal_boot_policy_valid "$d/config" || return 1
    gf_journal_is "$d/journal" stable:NORMAL || return 1
    gf_control_load "$d/board.conf" &&
        gf_managed_profile_matches "$d/../managed-switch/config" || return 1
    digest=$(gf_vid1_profile_digest "$d") && current=$(gf_boot_id_current) || return 1
    gf_vid1_owner_matches "$d/vid1.owner" "$GF_CONTROL_VID" "$digest" || return 1
    owner=$(gf_vid1_intent_read "$d/vid1.owner") || return 1
    [ "${owner##* }" != "$current" ] || return 1
    gf_txn_regular "$d/control.profile" && cmp -s "$d/control.profile" "$d/board.conf" || return 1
    for f in vid1.pending control.pending control-boot.intent ../managed-switch/transition.pending; do
        [ ! -e "$d/$f" ] && [ ! -L "$d/$f" ] || return 1
    done
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    if [ -e "$desired" ] || [ -L "$desired" ]; then
        gf_normal_boot_policy_valid "$desired" && cmp -s "$desired" "$d/config" || return 1
    else
        tmp=$(mktemp "$desired.tmp.XXXXXX") || return 1
        cp "$d/config" "$tmp" && gf_durable_install "$tmp" "$desired" || return 1
        tmp=""
    fi
    gf_normal_boot_policy_valid "$desired" && cmp -s "$desired" "$d/config" || return 1
    tmp=$(mktemp "$d/config.tmp.XXXXXX") || return 1
    sed 's/^mode=.*/mode=observe/' "$desired" > "$tmp" &&
        gf_durable_install "$tmp" "$d/config" && {
        tmp=""
        trap - EXIT HUP INT TERM
    }
)
gf_normal_boot_policy_matches() {
    local desired="$1/boot-desired.conf" active="$1/config" expected actual
    gf_normal_boot_policy_valid "$desired" && gf_txn_regular "$active" || return 1
    expected=$(sed 's/^mode=.*/mode=observe/' "$desired") || return 1
    actual=$(cat "$active") || return 1
    [ "$expected" = "$actual" ]
}
