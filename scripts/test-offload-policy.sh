#!/bin/sh
# Synthetic module inventories only; never execute vendor service scripts.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/offload-policy.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
modules="$tmp/modules"; sys="$tmp/sys"
mkdir "$sys"; : > "$modules"
module() {
    mkdir -p "$sys/$1/holders"
    printf '%s\n' "$2" > "$sys/$1/refcnt"
    printf '%s 1000 %s - Live 0x0\n' "$1" "$2" >> "$modules"
}
reject() {
    rc=0; output=$(gf_offload_stop_plan "$modules" "$sys" 2>/dev/null) || rc=$?
    [ "$rc" -ne 0 ] && [ -z "$output" ]
}
[ -z "$(gf_offload_stop_plan "$modules" "$sys")" ]
module shortcut_fe_cm 0
module ecm_ovs 0
module ecm 1
ln -s "$sys/ecm_ovs" "$sys/ecm/holders/ecm_ovs"
[ "$(gf_offload_stop_plan "$modules" "$sys")" = "$(printf '%s\n' stop-shortcut-fe stop-qca-nss-ecm)" ]
printf '2\n' > "$sys/ecm/refcnt"
reject
printf '1\n' > "$sys/ecm/refcnt"
rm "$sys/ecm/holders/ecm_ovs"
ln -s "$sys/unknown" "$sys/ecm/holders/qca_nss_mscs"
reject
rm "$sys/ecm/holders/qca_nss_mscs"
ln -s "$sys/ecm_ovs" "$sys/ecm/holders/ecm_ovs"
module shortcut_fe 0
reject
sed -i '/^shortcut_fe /d' "$modules"
reject
rmdir "$sys/shortcut_fe/holders"
rm "$sys/shortcut_fe/refcnt"
rmdir "$sys/shortcut_fe"
printf '0\n' > "$sys/ecm_ovs/refcnt"
ln -s "$sys/ecm" "$sys/ecm_ovs/holders/ecm"
reject
rm "$sys/ecm_ovs/holders/ecm"
[ "$(gf_offload_stop_plan "$modules" "$sys")" = "$(printf '%s\n' stop-shortcut-fe stop-qca-nss-ecm)" ]
module nf_sc 0
reject
sed -i '/^nf_sc /d' "$modules"
rmdir "$sys/nf_sc/holders"
rm "$sys/nf_sc/refcnt"
rmdir "$sys/nf_sc"
[ "$(gf_offload_stop_plan "$modules" "$sys")" = "$(printf '%s\n' stop-shortcut-fe stop-qca-nss-ecm)" ]
echo 'OK: offload planner rejects residual/built-in modules, external holders, wrong dependency order and extra references before service stop'
