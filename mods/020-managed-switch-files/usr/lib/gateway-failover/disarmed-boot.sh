# Source-only disarmed boot recovery. Called under network lock + writer freeze.
# Scoped readback is not a full VLAN inventory or PHY qualification.
gf_boot_layout() {
    awk -F'|' -v control="$1" -v layout="$2" '
        $1=="vlan" {
            if(NF!=4 || $2!~/^[1-9][0-9]*$/ || $3!~/^(0|[1-9][0-9]*)$/ ||
                $4!~/^(0|[1-9][0-9]*)$/ || seen["v" $2]++) bad=1
            m=0; u=0
            if($2==1) {m=196639; u=196639}
            else if($2==2) {if(layout=="baseline"){m=65566;u=28}}
            else if($2==4094) {if(layout=="baseline"){m=3;u=1}}
            else if($2!=3 && $2!=4 && $2!=5 && $2!=control) bad=1
            if($3!=m || $4!=u) bad=1
            nv++; next
        }
        $1=="port" {
            # Native reader emits port|logical_port|pvid|priority|ptype.
            # The measured AX53 reset and baseline both have priority zero.
            if(NF!=5 || $2!~/^(0|1|2|3|4|16|17)$/ || $3!~/^[1-9][0-9]*$/ ||
                $4!="0" || $5!~/^[012]$/ || seen["p" $2]++) bad=1
            pvid=1; ptype=0
            if(layout=="baseline") {
                if($2==0) pvid=4094
                else if($2>=1 && $2<=4) pvid=2
                else if($2==16) ptype=1
            }
            if($3!=pvid || $5!=ptype) bad=1
            np++; next
        }
        $1=="ingress" {
            if(NF!=3 || $2!=1961 || $3!=223 || ni++) bad=1
            next
        }
        {bad=1}
        END{exit !(nv==7 && np==7 && ni==1 && !bad && (layout=="reset" || layout=="baseline"))}'
}
gf_boot_absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
gf_boot_pending_read() {
    local file="$1" record
    gf_boot_absent "$file" && { echo none; return 0; }
    gf_txn_regular "$file" && [ "$(wc -c < "$file")" -eq 52 ] || return 1
    IFS= read -r record < "$file" || return 1
    case "$record" in boot-reconcile:*) ;; *) return 1;; esac
    printf '%s\n' "${record#boot-reconcile:}" | LC_ALL=C awk '
        length($0)==36 && $0~/^[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+$/ {
            split($0,a,"-");if(length(a[1])==8&&length(a[2])==4&&length(a[3])==4&&length(a[4])==4&&length(a[5])==12){print;ok=1}
        } END{exit !ok||NR!=1}'
}
gf_boot_disarmed_gate() {
    local data="$1" run="$2" pending current owner backup intent record control_pending
    [ -f "$data/config" ] && [ ! -L "$data/config" ] || return 1
    awk -F= '
        /^#/ || /^$/ {next}
        NF!=2 || $1!~/^(mode|interval|fail_samples|recovery_samples|auto_return)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2;n++}
        END {
            if(bad || n!=5 || v["mode"]!~/^(disabled|observe)$/ || v["auto_return"]!~/^[01]$/)exit 1
            for(i in v) if(i!="mode" && i!="auto_return" &&
                (v[i]!~/^[1-9][0-9]*$/ || length(v[i])>4 || v[i]<2 || v[i]>3600))exit 1
        }' "$data/config" || return 1
    gf_journal_normal_or_absent "$data/journal" || return 1
    for pending in "$run/gateway-failover.monitor-active" "$run/gateway-failover.monitor-request"; do
        gf_boot_absent "$pending" || return 1
    done
    [ "$(gf_lock_state "$run/gateway-failover.runner")" = absent ] || return 1
    gf_managed_profile_matches "$data/../managed-switch/config" || return 1
    gf_control_load "$data/board.conf" || return 1
    boot_digest=$(gf_vid1_profile_digest "$data") || return 1
    boot_intent=$(gf_boot_pending_read "$data/../managed-switch/transition.pending") || return 1
    current=$(gf_boot_id_current) || return 1
    owner="$data/vid1.owner"
    intent=$(gf_control_boot_intent_read "$data/control-boot.intent") || return 1
    boot_owner_present=no
    boot_auto_interrupted=no
    boot_previous=
    if ! gf_boot_absent "$owner"; then
        gf_vid1_owner_matches "$owner" "$GF_CONTROL_VID" "$boot_digest" || return 1
        record=$(gf_vid1_intent_read "$owner") || return 1
        boot_previous=${record##* }
        boot_owner_present=yes
    fi
    if [ "$intent" != none ]; then
        gf_control_boot_intent_matches "$data" "$intent" "${intent##* }" || return 1
        [ -z "$boot_previous" ] || [ "$boot_previous" = "${intent##* }" ] || return 1
        boot_previous=${intent##* }
        boot_auto_interrupted=yes
    fi
    # If archive already completed, recover only from the exact durable
    # intent and its private backup of old ownership/configuration.
    if [ -z "$boot_previous" ]; then
        [ "$boot_intent" != none ] && gf_boot_absent "$data/control.profile" || return 1
        backup="$data/recovery-boot-$boot_intent"
        [ -d "$backup" ] && [ ! -L "$backup" ] || return 1
        gf_txn_regular "$backup/board.conf" && cmp -s "$backup/board.conf" "$data/board.conf" || return 1
        gf_txn_regular "$backup/managed.conf" && cmp -s "$backup/managed.conf" "$data/../managed-switch/config" || return 1
        if ! gf_boot_absent "$backup/control-boot.intent"; then
            record=$(gf_control_boot_intent_read "$backup/control-boot.intent") || return 1
            gf_control_boot_intent_matches "$data" "$record" "$boot_intent" || return 1
        fi
        if ! gf_boot_absent "$backup/vid1.owner"; then
            gf_vid1_owner_matches "$backup/vid1.owner" "$GF_CONTROL_VID" "$boot_digest" || return 1
            record=$(gf_vid1_intent_read "$backup/vid1.owner") || return 1
            boot_previous=${record##* }
        else
            [ ! -z "${record:-}" ] && gf_control_boot_intent_matches "$data" "$record" "$boot_intent" || return 1
            boot_previous=$boot_intent
        fi
    fi
    [ "$boot_previous" != "$current" ] || return 1
    [ "$boot_intent" = none ] || [ "$boot_intent" = "$boot_previous" ] || return 1
    # Only an automatic, same-profile installation from that previous
    # boot may have left partial native/Linux intent. Manual/foreign stays.
    record=$(gf_vid1_intent_read "$data/vid1.pending") || return 1
    if [ "$record" != none ]; then
        [ "$boot_auto_interrupted" = yes ] || return 1
        set -- $record
        [ "$1" = "$GF_CONTROL_VID" ] && [ "$2" = install ] &&
            [ "$4" = "$boot_digest" ] && [ "$5" = "$boot_previous" ] || return 1
    fi
    if ! gf_boot_absent "$data/control.pending"; then
        [ "$boot_auto_interrupted" = yes ] && gf_txn_regular "$data/control.pending" &&
            [ "$(wc -c < "$data/control.pending")" -eq 8 ] &&
            [ "$(cat "$data/control.pending")" = install ] || return 1
        [ "$boot_owner_present" = yes ] || return 1
    fi
    if ! gf_boot_absent "$data/control.profile"; then
        gf_txn_regular "$data/control.profile" && cmp -s "$data/control.profile" "$data/board.conf" || return 1
    fi
}
# Copy, verify and sync before unlinking. Owner is removed LAST so an
# interrupted archive never unguards a half-removed control profile.
gf_boot_archive_disarmed() {
    local data="$1" backup="$1/recovery-boot-$boot_previous" f source tmp
    [ ! -L "$backup" ] || return 1
    if gf_boot_absent "$backup"; then mkdir -m 700 "$backup" || return 1; fi
    [ -d "$backup" ] && [ ! -L "$backup" ] || return 1
    for f in vid1.owner control.profile board.conf managed.conf control-boot.intent vid1.pending control.pending commissioned.digest lab-return.digest; do
        source="$data/$f"
        [ "$f" != managed.conf ] || source="$data/../managed-switch/config"
        if gf_boot_absent "$source"; then
            case "$f" in board.conf|managed.conf) return 1;; *) :;; esac
            continue
        fi
        gf_txn_regular "$source" || return 1
        if gf_boot_absent "$backup/$f"; then
            # A truncated temp after power loss is never accepted as backup.
            tmp=$(mktemp "$backup/$f.tmp.XXXXXX") || return 1
            if ! { cp "$source" "$tmp" && chmod 600 "$tmp" && sync && mv "$tmp" "$backup/$f"; }; then
                rm -f "$tmp"
                return 1
            fi
        fi
        gf_txn_regular "$backup/$f" && cmp -s "$source" "$backup/$f" || return 1
    done
    sync || return 1
    # Preserve qualification receipts. They are never trusted on presence:
    # arming still requires exact current digest and live qualification.
    rm -f "$data/control.pending" "$data/vid1.pending" "$data/control.profile" && sync || return 1
    # Keep at least one source of durable provenance until after all
    # dependent state is archived. The switch intent remains throughout.
    rm -f "$data/vid1.owner" && sync || return 1
    rm -f "$data/control-boot.intent" && sync
}

# Bounded retention for disarmed recovery backups in /tp_data.
# Never deletes symlinks, non-canonical names, the active/protected backup,
# or any directory containing unrecognized evidence. Uses ls -dt (no stat).
gf_boot_backup_name_valid() {
    printf '%s\n' "$1" | LC_ALL=C awk '
        /^recovery-boot-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+-[0-9a-f]+$/ && length($0)==50 {
            u=substr($0,15)
            split(u,a,"-")
            if(length(a[1])==8 && length(a[2])==4 && length(a[3])==4 &&
               length(a[4])==4 && length(a[5])==12) ok=1
        }
        END { exit !(NR==1 && ok) }'
}
gf_boot_prune_backups() {
    local data="$1" keep="${2:-5}" protected="${3:-}" active_intent="" count=0 dir name entry base safe
    case "$keep" in ''|0*|*[!0-9]*) return 1;; esac
    [ "$keep" -ge 1 ] && [ "$keep" -le 50 ] || return 1
    [ -d "$data" ] && [ ! -L "$data" ] || return 1
    if [ -f "$data/../managed-switch/transition.pending" ] && [ ! -L "$data/../managed-switch/transition.pending" ]; then
        active_intent=$(gf_boot_pending_read "$data/../managed-switch/transition.pending" 2>/dev/null) || active_intent=""
        [ "$active_intent" != none ] || active_intent=""
    fi
    # List newest first; preserve the most recent $keep valid backups plus
    # any active or explicitly protected backup.
    for dir in $(ls -dt "$data"/recovery-boot-* 2>/dev/null); do
        [ -d "$dir" ] && [ ! -L "$dir" ] || continue
        name=${dir##*/}
        gf_boot_backup_name_valid "$name" || continue
        if [ -n "$protected" ] && [ "$name" = "recovery-boot-$protected" ]; then
            count=$((count + 1))
            continue
        fi
        if [ -n "$active_intent" ] && [ "$name" = "recovery-boot-$active_intent" ]; then
            count=$((count + 1))
            continue
        fi
        count=$((count + 1))
        [ "$count" -gt "$keep" ] || continue
        safe=yes
        for entry in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            base=${entry##*/}
            if [ ! -f "$entry" ] || [ -L "$entry" ]; then
                safe=no; break
            fi
            case "$base" in
                vid1.owner|control.profile|board.conf|managed.conf|control-boot.intent|vid1.pending|control.pending|commissioned.digest|lab-return.digest|*.tmp.*) ;;
                *) safe=no; break;;
            esac
        done
        [ "$safe" = yes ] || continue
        for entry in "$dir"/*; do
            [ -f "$entry" ] && [ ! -L "$entry" ] || continue
            rm -f "$entry" || { safe=no; break; }
        done
        [ "$safe" = yes ] && rmdir "$dir" 2>/dev/null || :
    done
    sync
}

# Journal for canonical L2 application at boot, distinct from an ordinary
# runtime apply or an operation that installed failover ownership.
gf_boot_apply_record() {
    local managed="$1" boot digest
    gf_managed_profile_matches "$managed/config" || return 1
    boot=$(gf_boot_id_current) && digest=$(gf_txn_hash "$managed/config") || return 1
    printf 'apply-boot:%s:%s\n' "$boot" "$digest"
}
gf_boot_apply_read() {
    local file="$1" record
    gf_txn_regular "$file" && [ "$(wc -c < "$file")" -eq 113 ] || return 1
    IFS= read -r record < "$file" || return 1
    printf '%s\n' "$record" | LC_ALL=C awk -F: '
        NF==3 && $1=="apply-boot" && length($2)==36 &&
        $2~/^[a-f0-9]+-[a-f0-9]+-[a-f0-9]+-[a-f0-9]+-[a-f0-9]+$/ &&
        length($3)==64 && $3~/^[a-f0-9]+$/ {
            split($2,a,"-")
            if(length(a[1])==8 && length(a[2])==4 && length(a[3])==4 &&
               length(a[4])==4 && length(a[5])==12){print $2, $3;ok=1}
        } END{exit !(NR==1 && ok)}'
}
gf_boot_apply_gate() {
    local managed="$1" data="$2" run="$3" record current digest file
    gf_managed_profile_matches "$managed/config" || return 1
    gf_journal_normal_or_absent "$data/journal" || return 1
    for file in "$data/vid1.owner" "$data/vid1.pending" "$data/control.profile" \
        "$data/control.pending" "$data/control-boot.intent" \
        "$run/gateway-failover.monitor-request" "$run/gateway-failover.monitor-active"; do
        gf_boot_absent "$file" || return 1
    done
    [ "$(gf_lock_state "$run/gateway-failover.runner")" = absent ] || return 1
    if ! gf_boot_absent "$data/config"; then
        gf_txn_regular "$data/config" || return 1
        [ "$(sed -n 's/^mode=//p' "$data/config")" = disabled ] ||
            [ "$(sed -n 's/^mode=//p' "$data/config")" = observe ] || return 1
    fi
    record=$(gf_boot_apply_read "$managed/transition.pending") || return 1
    current=$(gf_boot_id_current) && digest=$(gf_txn_hash "$managed/config") || return 1
    [ "${record%% *}" != "$current" ] && [ "${record#* }" = "$digest" ]
}
