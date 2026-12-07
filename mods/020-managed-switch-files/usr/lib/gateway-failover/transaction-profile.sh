# Durable transaction ownership. Caller holds the network lock and has
# independently verified journal, physical fencing and resource ownership.
# A matching seal proves a completed profile snapshot, not hardware state.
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
    set -o pipefail || return 1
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
# Remove only canonical staging leftovers from an interrupted publish (the
# EXIT trap cannot run on power loss/SIGKILL). Caller holds the network lock,
# so no live writer owns them. Anything non-canonical is kept and refused.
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
    # Preserve ambiguous existing seals. A valid previous generation can be
    # superseded even if its profiles differ from the new configuration.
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
    # Invalidate previous seal before publishing ANY replacement. A crash
    # at any intermediate point leaves the snapshot unusable for recovery.
    sync && rm -f "$d/transaction.seal" && sync || return 1
    for f in profile board managed; do
        mv "$stage/transaction.$f" "$d/transaction.$f" || return 1
    done
    gf_boot_id_record "$d/transaction.boot" &&
        gf_txn_inputs_match "$d" "$d" && sync &&
        mv "$stage/transaction.seal" "$d/transaction.seal" &&
        sync && gf_transaction_matches "$d"
)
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
        sync && mv "$tmp" "$file" && sync && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(cat "$file")" = "$journal $step" ]
    }
)
