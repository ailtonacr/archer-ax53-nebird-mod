# Reversible VID1 migration engine. The caller supplies four qualified
# callbacks: vid1_read CONTROL (exact state), vid1_gate CONTROL (exclusive
# ownership and local lab), vid1_record CONTROL DIRECTION STATE (durable
# intent before writes), vid1_write CONTROL OBJECT TARGET (typed setter).
# vid1_record must bind to gf_vid1_intent_record; caller binds the intent to
# the exact profile digest and boot ID. Physical callbacks must remain
# gated by the independently qualified reader and board maintenance checks.
# No direct driver access, no automatic rollback on unknown hardware.
# Never bind these callbacks to the temporal diagnostic collector.
_vid1_durable_sync() {
    if command -v gf_durable_sync >/dev/null 2>&1; then gf_durable_sync "$@"; else sync; fi
}
_vid1_durable_install() {
    if command -v gf_durable_install >/dev/null 2>&1; then gf_durable_install "$1" "$2"; else sync && mv "$1" "$2" && sync; fi
}
_vid1_durable_remove() {
    if command -v gf_durable_remove >/dev/null 2>&1; then gf_durable_remove "$1"; else rm -f "$1" && sync; fi
}
gf_vid1_next() {
    case "$1:$2" in
        install:stock) echo 'vid1-cleared vlan1 empty';;
        install:vid1-cleared) echo 'vid1-tagged lan1 tagged';;
        install:vid1-tagged) echo 'primary control present';;
        remove:primary) echo 'vid1-tagged control absent';;
        remove:vid1-tagged) echo 'vid1-cleared lan1 all';;
        remove:vid1-cleared) echo 'stock vlan1 stock';;
        *) return 1;;
    esac
}
gf_vid1_migrate() {
    local direction="$1" control="$2" current expected object target step n=0
    case "$direction" in install|remove) ;; *) return 1;; esac
    case "$control" in ''|0*|*[!0-9]*) return 1;; esac
    [ "${#control}" -le 4 ] && [ "$control" -ge 6 ] && [ "$control" -le 4093 ] || return 1
    vid1_gate "$control" || return 1
    current=$(vid1_read "$control") || return 1
    while [ "$n" -le 3 ]; do
        case "$direction:$current" in
            install:primary|remove:stock)
                # Completion requires independently verified physical state.
                vid1_record "$control" "$direction" "$current" || return 1
                return 0;;
        esac
        [ "$n" -lt 3 ] || return 1
        step=$(gf_vid1_next "$direction" "$current") || return 1
        read -r expected object target <<EOF
$step
EOF
        # Persist intent BEFORE any mutation. A failed or interrupted setter
        # leaves the durable intent and must be reclassified explicitly.
        vid1_record "$control" "$direction" "$current" || return 1
        vid1_write "$control" "$object" "$target" || return 1
        vid1_gate "$control" && [ "$(vid1_read "$control")" = "$expected" ] || return 1
        current=$expected
        n=$((n+1))
    done
    return 1
}

# Exact single-record migration journal. Its presence is a stop point, not
# a qualification receipt. Never accept an unrelated profile or kernel boot.
gf_vid1_context_valid() {
    case "$1" in ''|0*|*[!0-9]*) return 1;; esac
    [ "${#1}" -le 4 ] && [ "$1" -ge 6 ] && [ "$1" -le 4093 ] || return 1
    case "$2" in install|remove) ;; *) return 1;; esac
    case "$3" in stock|vid1-cleared|vid1-tagged|primary) ;; *) return 1;; esac
    case "$4" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#4}" -eq 64 ] || return 1
    printf '%s\n' "$5" | LC_ALL=C awk '
        length($0)==36 && $0~/^[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+$/ {
            split($0,a,"-");if(length(a[1])==8&&length(a[2])==4&&length(a[3])==4&&length(a[4])==4&&length(a[5])==12)ok=1
        } END{exit !ok||NR!=1}'
}
gf_vid1_intent_read() {
    local file="$1" v d state digest boot extra size
    [ -e "$file" ] || [ -L "$file" ] || { echo none; return 0; }
    [ -f "$file" ] && [ ! -L "$file" ] || return 1
    size=$(wc -c < "$file") || return 1
    [ "$size" -le 150 ] || return 1
    read -r v d state digest boot extra < "$file" || return 1
    [ -z "$extra" ] && gf_vid1_context_valid "$v" "$d" "$state" "$digest" "$boot" || return 1
    [ "$size" -eq $(printf '%s %s %s %s %s\n' "$v" "$d" "$state" "$digest" "$boot" | wc -c) ] &&
        [ "$(cat "$file")" = "$v $d $state $digest $boot" ] || return 1
    printf '%s %s %s %s %s\n' "$v" "$d" "$state" "$digest" "$boot"
}
gf_vid1_intent_record() (
    umask 077
    local file="$1" v="$2" direction="$3" state="$4" digest="$5" boot="$6" old step next
    tmp=""
    gf_vid1_context_valid "$v" "$direction" "$state" "$digest" "$boot" || return 1
    old=$(gf_vid1_intent_read "$file") || return 1
    if [ "$old" = none ]; then
        case "$direction:$state" in install:stock|remove:primary) ;; *) return 1;; esac
    else
        set -- $old
        [ "$#" -eq 5 ] && [ "$1" = "$v" ] && [ "$2" = "$direction" ] &&
            [ "$4" = "$digest" ] && [ "$5" = "$boot" ] || return 1
        if [ "$3" != "$state" ]; then
            step=$(gf_vid1_next "$direction" "$3") || return 1
            next=${step%% *}
            [ "$next" = "$state" ] || return 1
        fi
    fi
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s %s %s %s %s\n' "$v" "$direction" "$state" "$digest" "$boot" > "$tmp" &&
        _vid1_durable_install "$tmp" "$file" && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(gf_vid1_intent_read "$file")" = "$v $direction $state $digest $boot" ]
    }
)
# Explicit cross-boot resume for a reset-recovery transaction only. Caller
# must hold the ownership gate and have freshly classified the complete
# reset-recovery inventory; this helper itself proves only a contiguous
# journal step and changes the boot binding, never the ASIC.
gf_vid1_intent_rebind_boot() (
    umask 077
    local file="$1" v="$2" direction="$3" observed="$4" digest="$5" boot="$6"
    local old step next oldboot
    tmp=""
    gf_vid1_context_valid "$v" "$direction" "$observed" "$digest" "$boot" || return 1
    [ "$direction" = install ] || return 1
    old=$(gf_vid1_intent_read "$file") || return 1
    [ "$old" != none ] || return 1
    set -- $old
    [ "$#" -eq 5 ] && [ "$1" = "$v" ] && [ "$2" = "$direction" ] &&
        [ "$4" = "$digest" ] || return 1
    oldboot=$5
    [ "$oldboot" != "$boot" ] || return 1
    if [ "$3" != "$observed" ]; then
        step=$(gf_vid1_next "$direction" "$3") || return 1
        next=${step%% *}
        [ "$next" = "$observed" ] || return 1
    fi
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s %s %s %s %s\n' "$v" "$direction" "$observed" "$digest" "$boot" > "$tmp" &&
        _vid1_durable_install "$tmp" "$file" && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(gf_vid1_intent_read "$file")" = "$v $direction $observed $digest $boot" ]
    }
)
gf_vid1_intent_finish() {
    local file="$1" v="$2" direction="$3" state="$4" digest="$5" boot="$6"
    case "$direction:$state" in install:primary|remove:stock) ;; *) return 1;; esac
    [ "$(gf_vid1_intent_read "$file")" = "$v $direction $state $digest $boot" ] || return 1
    # Caller still owns the exclusive maintenance lock and has freshly
    # verified the terminal physical state before clearing the intent.
    _vid1_durable_remove "$file" && [ "$(gf_vid1_intent_read "$file")" = none ]
}

# Stable ASIC ownership persists across the gap between physical migration
# and Linux control provisioning, and across a reboot. It is NOT a readback.
gf_vid1_owner_matches() {
    local record
    record=$(gf_vid1_intent_read "$1") || return 1
    set -- "$2" "$3" $record
    [ "$#" -eq 7 ] && [ "$1" = "$3" ] &&
        [ "$4" = install ] && [ "$5" = primary ] && [ "$2" = "$6" ]
}
# Ownership is durable, not proof of the current hardware generation.
# Normal operational admission must reject a previous kernel boot.
gf_vid1_owner_current() {
    local boot
    boot=$(gf_boot_id_current) || return 1
    gf_vid1_owner_matches "$1" "$2" "$3" &&
        [ "$(gf_vid1_intent_read "$1")" = "$2 install primary $3 $boot" ]
}
gf_vid1_publish_owner() {
    local pending="$1" owner="$2" v="$3" digest="$4" boot="$5" dir
    [ "$(gf_vid1_intent_read "$pending")" = "$v install primary $digest $boot" ] || return 1
    [ ! -L "$owner" ] || return 1
    if [ -e "$owner" ]; then gf_vid1_owner_matches "$owner" "$v" "$digest" || return 1; fi
    # Rename the terminal journal into the persistent owner atomically.
    # At every point either the pending or owner guard excludes writers.
    dir=${owner%/*}
    [ "$dir" != "$owner" ] || dir=.
    mv "$pending" "$owner" && _vid1_durable_sync "$owner" "$dir" &&
        [ "$(gf_vid1_intent_read "$owner")" = "$v install primary $digest $boot" ]
}
gf_vid1_release_owner() {
    local pending="$1" owner="$2" v="$3" digest="$4" boot="$5"
    [ "$(gf_vid1_intent_read "$pending")" = "$v remove stock $digest $boot" ] || return 1
    if [ -e "$owner" ] || [ -L "$owner" ]; then
        gf_vid1_owner_matches "$owner" "$v" "$digest" || return 1
        _vid1_durable_remove "$owner" || return 1
    fi
    gf_vid1_intent_finish "$pending" "$v" remove stock "$digest" "$boot"
}
# Rebind the installed VID1 ownership after a different kernel boot.
# Caller has freshly verified the expected primary or retained fenced
# fallback layout under the maintenance freeze; record means installed,
# not a claim about current ASIC mode.
gf_vid1_rebind_owner() (
    umask 077
    local pending="$1" owner="$2" v="$3" digest="$4" boot="$5" old
    tmp=""
    [ "$(gf_vid1_intent_read "$pending")" = none ] || return 1
    gf_vid1_context_valid "$v" install primary "$digest" "$boot" &&
        gf_vid1_owner_matches "$owner" "$v" "$digest" || return 1
    old=$(gf_vid1_intent_read "$owner") || return 1
    [ "$old" != "$v install primary $digest $boot" ] || return 1
    tmp=$(mktemp "$owner.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s %s %s %s %s\n' "$v" install primary "$digest" "$boot" > "$tmp" &&
        _vid1_durable_install "$tmp" "$owner" && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(gf_vid1_intent_read "$owner")" = "$v install primary $digest $boot" ]
    }
)
gf_vid1_profile_digest() {
    local board managed hash
    board=$(gf_txn_hash "$1/board.conf") &&
        managed=$(gf_txn_hash "$1/../managed-switch/config") || return 1
    hash=$(printf 'AX53-VID1-OWNER-V1\nboard=%s\nmanaged=%s\n' "$board" "$managed" | sha256sum) || return 1
    hash=${hash%% *}
    case "$hash" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#hash}" -eq 64 ] || return 1
    printf '%s\n' "$hash"
}
