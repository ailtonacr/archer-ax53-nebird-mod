#!/bin/sh
# Stateful fake backend. Never write a device or claim physical authority.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/vid1-transition.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
vid1_gate() { [ "$1" = 99 ] && [ "${gate:-ok}" = ok ]; }
vid1_read() { cat "$tmp/state"; }
digest=$(printf '%064d' 1)
boot=01234567-89ab-cdef-0123-456789abcdef
sync() { :; } # test filesystem publication only
vid1_record() { [ "${record:-ok}" = ok ] || return 1; gf_vid1_intent_record "$tmp/intent" "$@" "$digest" "$boot"; }
vid1_write() {
    [ "$(cat "$tmp/intent")" = "$1 $direction $(cat "$tmp/state") $digest $boot" ] || return 1
    local n
    n=$((writes+1)); writes=$n
    printf '%s\n' "$*" >> "$tmp/writes"
    [ "${fail_before:-0}" -ne "$n" ] || return 1
    case "$2:$3" in
        vlan1:empty) next=vid1-cleared;;
        lan1:tagged) next=vid1-tagged;;
        control:present) next=primary;;
        control:absent) next=vid1-tagged;;
        lan1:all) next=vid1-cleared;;
        vlan1:stock) next=stock;;
        *) return 1;;
    esac
    printf '%s\n' "$next" > "$tmp/state"
    [ "${fail_after:-0}" -ne "$n" ]
}
reset() { printf '%s\n' "$1" > "$tmp/state"; : > "$tmp/writes"; rm -f "$tmp/intent"; writes=0; gate=ok; record=ok; fail_before=0; fail_after=0; }
reject() { if "$@"; then echo "unexpected success" >&2; exit 1; fi; }
for direction in install remove; do
    case "$direction" in install) start=stock; end=primary;; remove) start=primary; end=stock;; esac
    reset "$start"
    gf_vid1_migrate "$direction" 99
    [ "$(cat "$tmp/state")" = "$end" ] && [ "$writes" -eq 3 ]
    [ "$(cat "$tmp/intent")" = "99 $direction $end $digest $boot" ]
    gf_vid1_intent_finish "$tmp/intent" 99 "$direction" "$end" "$digest" "$boot"
    [ ! -e "$tmp/intent" ]
    for i in 1 2 3; do
        for failure in before after; do
            reset "$start"
            if [ "$failure" = before ]; then fail_before=$i; else fail_after=$i; fi
            reject gf_vid1_migrate "$direction" 99
            [ "$writes" -eq "$i" ] && [ -s "$tmp/intent" ]
            # Explicit resume reclassifies and never blindly replays a setter.
            fail_before=0; fail_after=0
            gf_vid1_migrate "$direction" 99
            [ "$(cat "$tmp/state")" = "$end" ]
        done
    done
    for state in unknown fallback fenced wan-test; do
        reset "$state"
        reject gf_vid1_migrate "$direction" 99
        [ "$writes" -eq 0 ]
    done
    reset "$start"; gate=blocked
    reject gf_vid1_migrate "$direction" 99
    [ "$writes" -eq 0 ]
    reset "$start"; record=blocked
    reject gf_vid1_migrate "$direction" 99
    [ "$writes" -eq 0 ]
done
reset stock
reject gf_vid1_migrate install 3
[ "$writes" -eq 0 ]
reset stock
gf_vid1_intent_record "$tmp/intent" 99 install stock "$digest" "$boot"
reject gf_vid1_intent_record "$tmp/intent" 99 install primary "$digest" "$boot"
reject gf_vid1_intent_record "$tmp/intent" 100 install stock "$digest" "$boot"
reject gf_vid1_intent_record "$tmp/intent" 99 remove primary "$digest" "$boot"
reject gf_vid1_intent_record "$tmp/intent" 99 install stock "$(printf '%064d' 2)" "$boot"
reject gf_vid1_intent_record "$tmp/intent" 99 install stock "$digest" 01234567-89ab-cdef-0123-456789abcdee
reject gf_vid1_intent_finish "$tmp/intent" 99 install primary "$digest" "$boot"
printf '\n' >> "$tmp/intent"
reject gf_vid1_intent_read "$tmp/intent"
rm "$tmp/intent"; ln -s "$tmp/missing" "$tmp/intent"
reject gf_vid1_intent_record "$tmp/intent" 99 install stock "$digest" "$boot"
rm "$tmp/intent"
gf_vid1_intent_record "$tmp/intent" 99 install stock "$digest" "$boot"
gf_vid1_intent_record "$tmp/intent" 99 install vid1-cleared "$digest" "$boot"
gf_vid1_intent_record "$tmp/intent" 99 install vid1-tagged "$digest" "$boot"
gf_vid1_intent_record "$tmp/intent" 99 install primary "$digest" "$boot"
gf_vid1_publish_owner "$tmp/intent" "$tmp/owner" 99 "$digest" "$boot"
[ ! -e "$tmp/intent" ]
gf_vid1_owner_matches "$tmp/owner" 99 "$digest"
# A durable owner from another boot is not current authority.
gf_boot_id_current() { printf '%s\n' "$boot"; }
gf_vid1_owner_current "$tmp/owner" 99 "$digest"
gf_boot_id_current() { printf '%s\n' 01234567-89ab-cdef-0123-456789abcdee; }
reject gf_vid1_owner_current "$tmp/owner" 99 "$digest"
gf_boot_id_current() { printf '%s\n' "$boot"; }
reject gf_vid1_owner_matches "$tmp/owner" 100 "$digest"
reject gf_vid1_owner_matches "$tmp/owner" 99 "$(printf '%064d' 2)"
# Explicit cross-boot resume accepts only the recorded state or its exact
# next state, and rebinds the journal to the current kernel boot.
new_boot=01234567-89ab-cdef-0123-456789abcdee
gf_vid1_intent_record "$tmp/intent" 99 install stock "$digest" "$boot"
gf_vid1_intent_rebind_boot "$tmp/intent" 99 install vid1-cleared "$digest" "$new_boot"
[ "$(cat "$tmp/intent")" = "99 install vid1-cleared $digest $new_boot" ]
rm -f "$tmp/intent"
gf_vid1_intent_record "$tmp/intent" 99 install stock "$digest" "$boot"
reject gf_vid1_intent_rebind_boot "$tmp/intent" 99 install primary "$digest" "$new_boot"
reject gf_vid1_intent_rebind_boot "$tmp/intent" 100 install vid1-cleared "$digest" "$new_boot"
rm -f "$tmp/intent"
gf_vid1_intent_record "$tmp/intent" 99 remove primary "$digest" "$boot"
gf_vid1_intent_record "$tmp/intent" 99 remove vid1-tagged "$digest" "$boot"
gf_vid1_intent_record "$tmp/intent" 99 remove vid1-cleared "$digest" "$boot"
gf_vid1_intent_record "$tmp/intent" 99 remove stock "$digest" "$boot"
gf_vid1_release_owner "$tmp/intent" "$tmp/owner" 99 "$digest" "$boot"
[ ! -e "$tmp/intent" ] && [ ! -e "$tmp/owner" ]
echo 'OK: VID1 typed transition, exact state, intent-before-write, explicit resume and reverse path; fake backend only'
