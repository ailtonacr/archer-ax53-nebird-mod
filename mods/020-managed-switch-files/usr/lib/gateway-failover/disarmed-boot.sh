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
    local data="$1" run="$2" pending current owner backup
    [ -f "$data/config" ] && [ ! -L "$data/config" ] || return 1
    awk -F= '
        /^#/ || /^$/ {next}
        NF!=2 || $1!~/^(mode|interval|fail_samples|recovery_samples|auto_return)$/ || seen[$1]++ {bad=1;next}
        {v[$1]=$2;n++}
        END {
            if(bad || n!=5 || v["mode"]!="disabled" || v["auto_return"]!~/^[01]$/)exit 1
            for(i in v) if(i!="mode" && i!="auto_return" &&
                (v[i]!~/^[1-9][0-9]*$/ || length(v[i])>4 || v[i]<2 || v[i]>3600))exit 1
        }' "$data/config" || return 1
    gf_journal_normal_or_absent "$data/journal" || return 1
    for pending in "$data/vid1.pending" "$data/control.pending" \
        "$run/gateway-failover.monitor-active" "$run/gateway-failover.monitor-request"; do
        gf_boot_absent "$pending" || return 1
    done
    [ "$(gf_lock_state "$run/gateway-failover.runner")" = absent ] || return 1
    gf_managed_profile_matches "$data/../managed-switch/config" || return 1
    gf_control_load "$data/board.conf" || return 1
    boot_digest=$(gf_vid1_profile_digest "$data") || return 1
    boot_intent=$(gf_boot_pending_read "$data/../managed-switch/transition.pending") || return 1
    owner="$data/vid1.owner"
    boot_owner_present=yes
    if gf_boot_absent "$owner"; then
        boot_owner_present=no
        [ "$boot_intent" != none ] && gf_boot_absent "$data/control.profile" || return 1
        backup="$data/recovery-boot-$boot_intent"
        [ -d "$backup" ] && [ ! -L "$backup" ] || return 1
        owner="$backup/vid1.owner"
        gf_txn_regular "$backup/board.conf" && cmp -s "$backup/board.conf" "$data/board.conf" || return 1
        gf_txn_regular "$backup/managed.conf" && cmp -s "$backup/managed.conf" "$data/../managed-switch/config" || return 1
    fi
    gf_vid1_owner_matches "$owner" "$GF_CONTROL_VID" "$boot_digest" || return 1
    boot_record=$(gf_vid1_intent_read "$owner") || return 1
    boot_previous=${boot_record##* }
    current=$(gf_boot_id_current) || return 1
    [ "$boot_previous" != "$current" ] || return 1
    [ "$boot_intent" = none ] || [ "$boot_intent" = "$boot_previous" ] || return 1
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
    for f in vid1.owner control.profile board.conf managed.conf; do
        source="$data/$f"
        [ "$f" != managed.conf ] || source="$data/../managed-switch/config"
        if gf_boot_absent "$source"; then
            [ "$f" = control.profile ] || return 1
            continue
        fi
        gf_txn_regular "$source" || return 1
        if gf_boot_absent "$backup/$f"; then
            # A truncated temp after power loss is never accepted as backup.
            tmp=$(mktemp "$backup/$f.tmp.XXXXXX") || return 1
            cp "$source" "$tmp" && chmod 600 "$tmp" && sync && mv "$tmp" "$backup/$f" || return 1
        fi
        gf_txn_regular "$backup/$f" && cmp -s "$source" "$backup/$f" || return 1
    done
    sync || return 1
    # Old authorization cannot cross a boot recovery.
    for f in commissioned.digest lab-return.digest; do
        gf_boot_absent "$data/$f" || gf_txn_regular "$data/$f" || return 1
    done
    rm -f "$data/commissioned.digest" "$data/lab-return.digest" && sync || return 1
    rm -f "$data/control.profile" && sync || return 1
    rm -f "$data/vid1.owner" && sync
}
