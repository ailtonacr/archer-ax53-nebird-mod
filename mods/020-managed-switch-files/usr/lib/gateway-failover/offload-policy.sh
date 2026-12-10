# One inventory contract for normal admission, stock stop planning and ECM
# observations. No writes, no loading/unloading, no hardware drain claim.
gf_offload_module_names() {
    printf '%s\n' 'shortcut_fe_cm fast_classifier ecm_ovs ecm qca_nss_mscs shortcut_fe shortcut_fe_ipv6 shortcut_fe_drv qca_nss_ecm sfe nf_sc qca_nss_ppe ppe_drv'
}

gf_offload_inventory_snapshot() (
    local snapshot="$1" root="$2" names loaded result="" mod present listed
    [ -d "$root" ] && [ ! -L "$root" ] || return 1
    names=$(gf_offload_module_names) || return 1
    loaded=$(printf '%s\n' "$snapshot" | LC_ALL=C awk -v names="$names" '
        BEGIN {n=split(names,ordered," ");for(i=1;i<=n;i++)known[ordered[i]]=1}
        tolower($1) in known {
            if($1!=tolower($1) || NF<3 || seen[$1]++) bad=1
        }
        END {
            if(bad)exit 1
            for(i=1;i<=n;i++)if(seen[ordered[i]])print ordered[i]
        }') || return 1
    loaded=$(printf '%s' "$loaded" | tr '\n' ' ') || return 1
    for mod in $names; do
        present=0; listed=0
        if [ -e "$root/$mod" ] || [ -L "$root/$mod" ]; then
            [ -d "$root/$mod" ] && [ ! -L "$root/$mod" ] || return 1
            present=1
        fi
        case " $loaded " in *" $mod "*) listed=1;; esac
        [ "$listed" = "$present" ] || { echo "offload: inconsistent or built-in $mod" >&2; return 1; }
        if [ "$listed" = 1 ]; then result="$result $mod"; fi
    done
    if [ -n "$result" ]; then printf '%s\n' "${result# }"; fi
)

gf_offload_inventory() (
    local modules="$1" root="$2" before after first second
    before=$(cat "$modules") || return 1
    first=$(gf_offload_inventory_snapshot "$before" "$root") || return 1
    after=$(cat "$modules") || return 1
    # Unrelated Wi-Fi/kernel module reference counts can vary. Admission
    # compares the relevant acceleration inventory, not unrelated modules.
    # Stop planning below still requires the full unchanged snapshot.
    second=$(gf_offload_inventory_snapshot "$after" "$root") || return 1
    [ "$first" = "$second" ] || return 1
    if [ -n "$first" ]; then printf '%s\n' "$first"; fi
)

# Strict existing software-only policy. Missing modules alone do not prove
# that a previously active ECM datapath has drained; do not use this as
# a substitute for physical qualification of managed acceleration.
gf_offload_absent() {
    local active
    active=$(gf_offload_inventory "$1" "$2") || return 1
    [ -z "$active" ] || { printf 'offload: active modules: %s\n' "$active" >&2; return 1; }
}

# Lifecycle policy is deliberately separate from observed ECM counters.
# This is the candidate's build-bound admission policy, not a user flag.
# Do not change it until the exact native ABI and external datapath drain
# have been qualified on hardware. No persisted receipt can enable it.
gf_ecm_runtime_policy() {
    printf '%s\n' software-only
}

# Single runtime admission for L3/ASIC mutation. The current qualified
# backend only accepts software-only operation with absent optional engines.
# Future managed acceleration must supply a distinct, physically qualified
# admission contract here; neither debugfs zero counters nor a lab log suffice.
gf_offload_mutation_allowed() {
    local modules="$1" sys="$2" policy
    policy=$(gf_ecm_runtime_policy) || return 1
    case "$policy" in
        software-only) gf_offload_absent "$modules" "$sys";;
        *) echo "offload: runtime policy not qualified" >&2; return 1;;
    esac
}

# Read-only planner for the exact documented vendor stop order. No module
# unloads or service commands here. Unknown holders/refcounts and residual
# datapaths cannot be made safe by partially stopping connection managers.
gf_offload_stop_plan() (
    local modules="$1" root="$2" snapshot final mod inventory verified ref count h holder order target sfe=0 ecm=0
    snapshot=$(cat "$modules") || return 1
    inventory=$(gf_offload_inventory_snapshot "$snapshot" "$root") || return 1
    for mod in $inventory; do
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
    verified=$(gf_offload_inventory_snapshot "$final" "$root") || return 1
    [ "$final" = "$snapshot" ] && [ "$verified" = "$inventory" ] || {
        echo "offload: module inventory changed" >&2; return 1; }
    if [ "$sfe" = 1 ]; then printf '%s\n' stop-shortcut-fe; fi
    if [ "$ecm" = 1 ]; then printf '%s\n' stop-qca-nss-ecm; fi
    return 0
)
