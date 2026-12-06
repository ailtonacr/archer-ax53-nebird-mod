# Read-only planner for the exact documented vendor stop order. No module
# unloads or service commands here. Unknown holders/refcounts and residual
# datapaths cannot be made safe by partially stopping connection managers.
gf_offload_stop_plan() (
    local modules="$1" root="$2" snapshot final mod loaded present ref count h holder order target sfe=0 ecm=0
    [ -r "$modules" ] && [ -d "$root" ] || return 1
    snapshot=$(cat "$modules") || return 1
    for mod in shortcut_fe_cm fast_classifier ecm_ovs ecm qca_nss_mscs shortcut_fe shortcut_fe_ipv6 shortcut_fe_drv qca_nss_ecm sfe nf_sc qca_nss_ppe ppe_drv; do
        loaded=0; present=0
        if printf '%s\n' "$snapshot" | grep -Eq "^$mod[[:space:]]"; then loaded=1; fi
        if [ -d "$root/$mod" ]; then present=1; fi
        [ "$loaded" = "$present" ] || { echo "offload: inconsistent or built-in $mod" >&2; return 1; }
        [ "$loaded" = 1 ] || continue
        # These modules are not removed by the known stock stop scripts.
        case "$mod" in
            shortcut_fe_cm) order=1; sfe=1;;
            fast_classifier) order=2; sfe=1;;
            ecm_ovs) order=3; ecm=1;;
            ecm) order=4; ecm=1;;
            *) echo "offload: residual datapath $mod requires independent qualification" >&2; return 1;;
        esac
        [ -r "$root/$mod/refcnt" ] && [ -d "$root/$mod/holders" ] || return 1
        ref=$(cat "$root/$mod/refcnt") || return 1
        case "$ref" in ''|*[!0-9]*) return 1;; esac
        [ "${#ref}" -le 6 ] || return 1
        count=0
        for h in "$root/$mod/holders/"*; do
            [ -e "$h" ] || [ -L "$h" ] || continue
            holder=${h##*/}
            case "$holder" in
                shortcut_fe_cm) target=1;;
                fast_classifier) target=2;;
                ecm_ovs) target=3;;
                ecm) target=4;;
                *) echo "offload: external holder $holder of $mod" >&2; return 1;;
            esac
            [ "$target" -lt "$order" ] && [ -d "$root/$holder" ] &&
                printf '%s\n' "$snapshot" | grep -Eq "^$holder[[:space:]]" || {
                echo "offload: unsupported dependency $holder -> $mod" >&2; return 1;
            }
            count=$((count+1))
        done
        [ "$count" -eq "$ref" ] || { echo "offload: unaccounted references to $mod" >&2; return 1; }
    done
    # Stock ECM stop returns early if ecm itself is not present.
    [ ! -d "$root/ecm_ovs" ] || [ -d "$root/ecm" ] || return 1
    final=$(cat "$modules") || return 1
    [ "$final" = "$snapshot" ] || { echo "offload: module inventory changed" >&2; return 1; }
    if [ "$sfe" = 1 ]; then printf '%s\n' stop-shortcut-fe; fi
    if [ "$ecm" = 1 ]; then printf '%s\n' stop-qca-nss-ecm; fi
    return 0
)
