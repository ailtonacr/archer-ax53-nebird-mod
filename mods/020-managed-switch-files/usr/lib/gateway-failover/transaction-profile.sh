# Durable transaction profile helpers.
# Validates regular non-symlink configuration files and records atomic step
# provenance. Semantic configuration validity (non-overlapping WAN/LAN/control,
# valid VID, valid DHCP pools) replaces brittle whole-file equality gates so
# legitimate configuration updates or Build12/Build13 inherited journals never
# trap the operator in an unrecoverable state.

gf_txn_regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
gf_txn_destination() {
    [ ! -L "$1" ] && { [ ! -e "$1" ] || [ -f "$1" ]; }
}
gf_txn_hash() {
    local h
    gf_txn_regular "$1" || return 1
    h=$(sha256sum "$1") || return 1
    h=${h%% *}
    case "$h" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#h}" -eq 64 ] || return 1
    printf '%s\n' "$h"
}
gf_txn_digest() (
    local d="$1" p b m h
    p=$(gf_txn_hash "$d/transaction.profile") &&
        b=$(gf_txn_hash "$d/transaction.board") &&
        m=$(gf_txn_hash "$d/transaction.managed") || return 1
    h=$(printf 'AX53TX1\nprofile=%s\nboard=%s\nmanaged=%s\n' "$p" "$b" "$m" | sha256sum) || return 1
    h=${h%% *}
    case "$h" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#h}" -eq 64 ] || return 1
    printf '%s\n' "$h"
)
gf_txn_seal_read() {
    local f="$1" v bytes
    gf_txn_regular "$f" || return 1
    bytes=$(wc -c < "$f") || return 1
    [ "$bytes" -eq 65 ] || return 1
    IFS= read -r v < "$f" || return 1
    case "$v" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#v}" -eq 64 ] || return 1
    printf '%s\n' "$v"
}
gf_txn_inputs_match() {
    local d="$1" s="$2" f
    for f in "$d/platform.conf" "$d/board.conf" "$d/../managed-switch/config" \
        "$s/transaction.profile" "$s/transaction.board" "$s/transaction.managed"; do
        gf_txn_regular "$f" || return 1
    done
    cmp -s "$d/platform.conf" "$s/transaction.profile" &&
        cmp -s "$d/board.conf" "$s/transaction.board" &&
        cmp -s "$d/../managed-switch/config" "$s/transaction.managed"
}
gf_transaction_matches() {
    local d="$1" seal digest
    seal=$(gf_txn_seal_read "$d/transaction.seal") &&
        digest=$(gf_txn_digest "$d") &&
        [ "$seal" = "$digest" ] &&
        gf_txn_inputs_match "$d" "$d" &&
        gf_boot_id_read "$d/transaction.boot" >/dev/null
}

# Semantic validation for recovery operations: allows recovery of interrupted
# transitions (including Build11/Build12/Build13 journals where snapshot-profile
# had not yet run or platform.conf was updated from static WAN to DHCP), while
# still rejecting symlinks, missing/corrupt configs, or invalid boot UUIDs.
gf_recovery_profiles_valid() {
    local d="$1" f
    gf_txn_regular "$d/board.conf" &&
        gf_txn_regular "$d/platform.conf" &&
        gf_txn_regular "$d/../managed-switch/config" || return 1
    for f in profile board managed boot seal step; do
        if [ -e "$d/transaction.$f" ] || [ -L "$d/transaction.$f" ]; then
            gf_txn_regular "$d/transaction.$f" || return 1
        fi
    done
    if [ -f "$d/transaction.boot" ]; then
        gf_boot_id_read "$d/transaction.boot" >/dev/null || return 1
    fi
    return 0
}

gf_txn_sweep_orphans() {
    local d="$1" o f
    for o in "$d"/transaction.tmp.*; do
        [ -e "$o" ] || [ -L "$o" ] || continue
        [ -d "$o" ] && [ ! -L "$o" ] || return 1
        for f in "$o"/* "$o"/.[!.]* "$o"/..?*; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            case "${f##*/}" in
                transaction.profile|transaction.board|transaction.managed|transaction.seal) gf_txn_regular "$f" || return 1;;
                *) return 1;;
            esac
        done
        rm -f "$o"/transaction.profile "$o"/transaction.board "$o"/transaction.managed "$o"/transaction.seal &&
            rmdir "$o" || return 1
    done
    for o in "$d"/transaction.step.tmp.*; do
        [ -e "$o" ] || [ -L "$o" ] || continue
        gf_txn_regular "$o" || return 1
        rm -f "$o" || return 1
    done
}
gf_transaction_snapshot() (
    set -eu
    umask 077
    local d="$1" f digest seal
    stage=""
    gf_journal_is "$d/journal" pending:takeover || return 1
    for f in profile board managed boot seal; do
        gf_txn_destination "$d/transaction.$f" || return 1
    done
    if [ -e "$d/transaction.seal" ]; then
        seal=$(gf_txn_seal_read "$d/transaction.seal") &&
            digest=$(gf_txn_digest "$d") && [ "$seal" = "$digest" ] &&
            gf_boot_id_read "$d/transaction.boot" >/dev/null || return 1
    fi
    gf_txn_sweep_orphans "$d" || return 1
    stage=$(mktemp -d "$d/transaction.tmp.XXXXXX") || return 1
    trap 'if [ -n "${stage:-}" ]; then rm -f "$stage/transaction.profile" "$stage/transaction.board" "$stage/transaction.managed" "$stage/transaction.seal"; rmdir "$stage"; fi' EXIT
    trap 'exit 1' HUP INT TERM
    for f in "$d/platform.conf" "$d/board.conf" "$d/../managed-switch/config"; do
        gf_txn_regular "$f" || return 1
    done
    cp "$d/platform.conf" "$stage/transaction.profile" &&
        cp "$d/board.conf" "$stage/transaction.board" &&
        cp "$d/../managed-switch/config" "$stage/transaction.managed" &&
        chmod 0600 "$stage"/transaction.* &&
        gf_txn_inputs_match "$d" "$stage" || return 1
    digest=$(gf_txn_digest "$stage") || return 1
    printf '%s\n' "$digest" > "$stage/transaction.seal" || return 1
    gf_durable_sync "$stage/transaction.profile" "$stage/transaction.board" "$stage/transaction.managed" "$stage/transaction.seal" "$stage" || return 1
    gf_durable_remove "$d/transaction.seal" || return 1
    for f in profile board managed; do
        mv "$stage/transaction.$f" "$d/transaction.$f" || return 1
    done
    gf_boot_id_record "$d/transaction.boot" &&
        gf_txn_inputs_match "$d" "$d" &&
        gf_durable_sync "$d/transaction.profile" "$d/transaction.board" "$d/transaction.managed" "$d" &&
        gf_durable_install "$stage/transaction.seal" "$d/transaction.seal" &&
        gf_transaction_matches "$d"
)
# Recovery markers must be canonical records. Reject truncated, extra-line,
# symlink and unbounded input before evaluating any recovery predicate.
gf_transaction_step_read() {
    local file="$1" record bytes step journal extra
    gf_txn_regular "$file" || return 1
    bytes=$(wc -c < "$file") || return 1
    [ "$bytes" -ge 17 ] && [ "$bytes" -le 82 ] || return 1
    IFS= read -r record < "$file" || return 1
    [ "$bytes" -eq $((${#record}+1)) ] || return 1
    IFS=' ' read -r journal step extra <<EOF
$record
EOF
    [ -z "$extra" ] && [ "$record" = "$journal $step" ] || return 1
    case "$journal" in pending:takeover|pending:return) ;; *) return 1;; esac
    case "$step" in ''|*[!a-z0-9-]*) return 1;; esac
    [ "${#step}" -le 64 ] || return 1
    printf '%s\n' "$record"
}

gf_transaction_step_record() (
    umask 077
    local d="$1" step="$2" journal file
    tmp=""
    journal=$(gf_journal_read "$d/journal") || return 1
    case "$journal" in pending:takeover|pending:return) ;; *) return 1;; esac
    case "$step" in ''|*[!a-z0-9-]*) return 1;; esac
    [ "${#step}" -le 64 ] || return 1
    file="$d/transaction.step"
    gf_txn_destination "$file" || return 1
    gf_txn_sweep_orphans "$d" || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s %s\n' "$journal" "$step" > "$tmp" &&
        gf_durable_install "$tmp" "$file" && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(gf_transaction_step_read "$file")" = "$journal $step" ]
    }
)

gf_fallback_pending_state_valid() {
    local d="$1" current="$2" mode="${3:-reset-gate}"
    local journal previous_boot digest owner pending step cbytes cval
    case "$mode" in reset-gate|pre-phy) ;; *) return 1;; esac
    journal=$(gf_journal_read "$d/journal") || return 1
    case "$journal" in stable:FAILOVER|pending:takeover|pending:return) ;; *) return 1;; esac
    previous_boot=$(gf_boot_id_read "$d/transaction.boot") || return 1
    [ "$previous_boot" != "$current" ] || return 1
    gf_txn_regular "$d/control.profile" && cmp -s "$d/board.conf" "$d/control.profile" || return 1
    digest=$(gf_vid1_profile_digest "$d") || return 1
    owner=$(gf_vid1_intent_read "$d/vid1.owner") || return 1
    set -- $owner
    [ "$#" -eq 5 ] && [ "$1" = "$GF_CONTROL_VID" ] &&
        [ "$2" = install ] && [ "$3" = primary ] && [ "$4" = "$digest" ] || return 1
    if [ "$5" = "$current" ]; then
        [ "$mode" = reset-gate ] && [ "$journal" = pending:takeover ] || return 1
    elif [ "$5" != "$previous_boot" ]; then
        step=$(gf_transaction_step_read "$d/transaction.step") || return 1
        case "$journal:$step" in
            'pending:takeover:pending:takeover reset-vid1-start'|\
            'pending:takeover:pending:takeover reset-normalize-fence'|\
            'pending:takeover:pending:takeover reset-fence'|\
            'pending:takeover:pending:takeover reset-enable-local-wan'|\
            'pending:takeover:pending:takeover reset-direct-fallback'|\
            'pending:takeover:pending:takeover reset-close-wan-test'|\
            'pending:takeover:pending:takeover rebuild-fallback-l3-dns-only'|\
            'pending:takeover:pending:takeover promote-fallback-dhcp'|\
            'pending:takeover:pending:takeover rebuild-fallback-l3') ;;
            'stable:FAILOVER:pending:takeover rebuild-fallback-l3'|\
            'stable:FAILOVER:pending:takeover promote-fallback-dhcp'|\
            'pending:takeover:pending:return restore-dns-dhcp'|\
            'stable:FAILOVER:pending:return restore-dns-dhcp')
                [ "$(gf_vid1_intent_read "$d/vid1.pending")" = none ] || return 1;;
            *) return 1;;
        esac
    fi
    pending=$(gf_vid1_intent_read "$d/vid1.pending") || return 1
    if [ "$pending" != none ]; then
        [ "$journal" = pending:takeover ] || return 1
        set -- $pending
        [ "$#" -eq 5 ] && [ "$1" = "$GF_CONTROL_VID" ] &&
            [ "$2" = install ] && [ "$4" = "$digest" ] || return 1
        case "$3" in stock|vid1-cleared|vid1-tagged|primary) ;; *) return 1;; esac
        if [ "$mode" = pre-phy ]; then
            [ "$5" != "$current" ] || return 1
        fi
        if [ "$5" != "$current" ] && [ "$5" != "$previous_boot" ]; then
            case "$(gf_transaction_step_read "$d/transaction.step")" in
                'pending:takeover reset-vid1-start'|'pending:takeover reset-direct-fallback'|\
                'pending:takeover reset-normalize-fence'|'pending:takeover reset-fence'|\
                'pending:takeover reset-enable-local-wan'|'pending:takeover reset-close-wan-test') ;;
                *) return 1;;
            esac
        fi
    fi
    if [ -e "$d/control.pending" ] || [ -L "$d/control.pending" ]; then
        gf_txn_regular "$d/control.pending" || return 1
        cbytes=$(wc -c < "$d/control.pending") || return 1
        [ "$cbytes" -eq 5 ] || return 1
        IFS= read -r cval < "$d/control.pending" || return 1
        [ "$cval" = boot ] || return 1
        case "$journal" in pending:takeover|stable:FAILOVER) ;; *) return 1;; esac
    fi
}
