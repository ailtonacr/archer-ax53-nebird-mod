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
gf_boot_layout_apply_prefix() {
    local control="$1" step="$2"
    case "$step" in 1|2|3|4|5|6|7) ;; *) return 1;; esac
    awk -F'|' -v control="$control" -v step="$step" '
        $1=="vlan" {
            if(NF!=4 || $2!~/^[1-9][0-9]*$/ || $3!~/^(0|[1-9][0-9]*)$/ ||
                $4!~/^(0|[1-9][0-9]*)$/ || seen["v" $2]++)bad=1
            m=0;u=0
            if($2==1){m=196639;u=196639}
            else if($2==4094&&step>=4){m=3;u=1}
            else if($2!=2 && $2!=3 && $2!=4 && $2!=5 && $2!=control)bad=1
            if($3!=m||$4!=u)bad=1
            nv++;next
        }
        $1=="port" {
            if(NF!=5||$2!~/^(0|1|2|3|4|16|17)$/||$3!~/^[1-9][0-9]*$/||
                $4!="0"||$5!~/^[012]$/||seen["p" $2]++)bad=1
            pvid=1;ptype=0
            if($2==0&&step>=3)pvid=4094
            else if($2==1&&step>=2)pvid=2
            else if($2==2&&step>=5)pvid=2
            else if($2==3&&step>=6)pvid=2
            else if($2==4&&step>=7)pvid=2
            if($2==16&&step>=1)ptype=1
            if($3!=pvid||$5!=ptype)bad=1
            np++;next
        }
        $1=="ingress" {
            if(NF!=3||$2!=1961||$3!=223||ni++)bad=1
            next
        }
        {bad=1}
        END{exit !(nv==7&&np==7&&ni==1&&!bad)}'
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
    local data="$1" run="$2" pending current owner backup intent record runner_state
    gf_controller_policy_read "$data/config" disarmed >/dev/null || {
        echo "boot recovery refused: policy must be valid disabled/observe, including 1s monitor cadence" >&2
        return 1
    }
    gf_journal_normal_or_absent "$data/journal" || {
        echo "boot recovery refused: journal is not absent or stable:NORMAL" >&2
        return 1
    }
    for pending in "$run/gateway-failover.monitor-active" "$run/gateway-failover.monitor-request"; do
        gf_boot_absent "$pending" || { echo "boot recovery refused: monitor marker present: ${pending##*/}" >&2; return 1; }
    done
    runner_state=$(gf_lock_state "$run/gateway-failover.runner")
    case "$runner_state" in
        absent) ;;
        live) echo "boot recovery refused: failover runner is still live" >&2; return 1;;
        stale) echo "boot recovery refused: stale runner lock retained; descendants are not proven quiescent" >&2; return 1;;
        *) echo "boot recovery refused: failover runner lock is malformed or unverifiable" >&2; return 1;;
    esac
    gf_managed_profile_matches "$data/../managed-switch/config" || {
        echo "boot recovery refused: managed-switch profile is invalid or changed" >&2
        return 1
    }
    gf_control_load "$data/board.conf" || {
        echo "boot recovery refused: control board profile is invalid" >&2
        return 1
    }
    boot_digest=$(gf_vid1_profile_digest "$data") || {
        echo "boot recovery refused: cannot hash the persisted control profile" >&2
        return 1
    }
    boot_intent=$(gf_boot_pending_read "$data/../managed-switch/transition.pending") || {
        echo "boot recovery refused: switch transition record is malformed or unrelated" >&2
        return 1
    }
    current=$(gf_boot_id_current) || {
        echo "boot recovery refused: kernel boot ID is unavailable" >&2
        return 1
    }
    owner="$data/vid1.owner"
    intent=$(gf_control_boot_intent_read "$data/control-boot.intent") || {
        echo "boot recovery refused: control boot intent is malformed" >&2
        return 1
    }
    boot_owner_present=no
    boot_auto_interrupted=no
    boot_previous=
    if ! gf_boot_absent "$owner"; then
        gf_vid1_owner_matches "$owner" "$GF_CONTROL_VID" "$boot_digest" || {
            echo "boot recovery refused: vid1.owner is malformed or belongs to another profile" >&2
            return 1
        }
        record=$(gf_vid1_intent_read "$owner") || {
            echo "boot recovery refused: vid1.owner intent is malformed" >&2
            return 1
        }
        boot_previous=${record##* }
        boot_owner_present=yes
    fi
    if [ "$intent" != none ]; then
        gf_control_boot_intent_matches "$data" "$intent" "${intent##* }" || {
            echo "boot recovery refused: control boot intent does not match persisted profiles" >&2
            return 1
        }
        [ -z "$boot_previous" ] || [ "$boot_previous" = "${intent##* }" ] || {
            echo "boot recovery refused: vid1.owner and control boot intent disagree" >&2
            return 1
        }
        boot_previous=${intent##* }
        boot_auto_interrupted=yes
    fi
    # If archive already completed, recover only from the exact durable
    # intent and its private backup of old ownership/configuration.
    if [ -z "$boot_previous" ]; then
        [ "$boot_intent" != none ] && gf_boot_absent "$data/control.profile" || {
            echo "boot recovery refused: archived ownership has no matching boot-reconcile intent" >&2
            return 1
        }
        backup="$data/recovery-boot-$boot_intent"
        [ -d "$backup" ] && [ ! -L "$backup" ] || {
            echo "boot recovery refused: expected private ownership backup is missing" >&2
            return 1
        }
        gf_txn_regular "$backup/board.conf" && cmp -s "$backup/board.conf" "$data/board.conf" || {
            echo "boot recovery refused: backed-up board profile differs" >&2
            return 1
        }
        gf_txn_regular "$backup/managed.conf" && cmp -s "$backup/managed.conf" "$data/../managed-switch/config" || {
            echo "boot recovery refused: backed-up managed-switch profile differs" >&2
            return 1
        }
        if ! gf_boot_absent "$backup/control-boot.intent"; then
            record=$(gf_control_boot_intent_read "$backup/control-boot.intent") || {
                echo "boot recovery refused: archived control boot intent is malformed" >&2
                return 1
            }
            gf_control_boot_intent_matches "$data" "$record" "$boot_intent" || {
                echo "boot recovery refused: archived control boot intent does not match" >&2
                return 1
            }
        fi
        if ! gf_boot_absent "$backup/vid1.owner"; then
            gf_vid1_owner_matches "$backup/vid1.owner" "$GF_CONTROL_VID" "$boot_digest" || {
                echo "boot recovery refused: archived vid1.owner belongs to another profile" >&2
                return 1
            }
            record=$(gf_vid1_intent_read "$backup/vid1.owner") || {
                echo "boot recovery refused: archived vid1.owner intent is malformed" >&2
                return 1
            }
            boot_previous=${record##* }
        else
            [ -n "${record:-}" ] && gf_control_boot_intent_matches "$data" "$record" "$boot_intent" || {
                echo "boot recovery refused: backup contains no matching control owner" >&2
                return 1
            }
            boot_previous=$boot_intent
        fi
    fi
    [ "$boot_previous" != "$current" ] || {
        echo "boot recovery refused: persisted owner belongs to this boot, not a stale boot" >&2
        return 1
    }
    [ "$boot_intent" = none ] || [ "$boot_intent" = "$boot_previous" ] || {
        echo "boot recovery refused: switch intent and previous owner boot ID differ" >&2
        return 1
    }
    # Only an automatic, same-profile installation from that previous
    # boot may have left partial native/Linux intent. Manual/foreign stays.
    record=$(gf_vid1_intent_read "$data/vid1.pending") || {
        echo "boot recovery refused: vid1.pending is malformed" >&2
        return 1
    }
    if [ "$record" != none ]; then
        [ "$boot_auto_interrupted" = yes ] || {
            echo "boot recovery refused: VID1 operation is not an interrupted automatic install" >&2
            return 1
        }
        set -- $record
        [ "$1" = "$GF_CONTROL_VID" ] && [ "$2" = install ] &&
            [ "$4" = "$boot_digest" ] && [ "$5" = "$boot_previous" ] || {
                echo "boot recovery refused: interrupted VID1 install differs from persisted owner" >&2
                return 1
            }
    fi
    if ! gf_boot_absent "$data/control.pending"; then
        [ "$boot_auto_interrupted" = yes ] && gf_txn_regular "$data/control.pending" &&
            [ "$(wc -c < "$data/control.pending")" -eq 8 ] &&
            [ "$(cat "$data/control.pending")" = install ] || {
                echo "boot recovery refused: control.pending is not an interrupted install" >&2
                return 1
            }
        [ "$boot_owner_present" = yes ] || {
            echo "boot recovery refused: control.pending has no matching VID1 owner" >&2
            return 1
        }
    fi
    if ! gf_boot_absent "$data/control.profile"; then
        gf_txn_regular "$data/control.profile" && cmp -s "$data/control.profile" "$data/board.conf" || {
            echo "boot recovery refused: control.profile differs from board.conf" >&2
            return 1
        }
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
        local mode
        mode=$(gf_controller_policy_mode "$data/config") || return 1
        case "$mode" in disabled|observe) ;; *) return 1;; esac
    fi
    record=$(gf_boot_apply_read "$managed/transition.pending") || return 1
    current=$(gf_boot_id_current) && digest=$(gf_txn_hash "$managed/config") || return 1
    [ "${record%% *}" != "$current" ] && [ "${record#* }" = "$digest" ]
}
