#!/bin/bash
# Synthetic files only, no reboot, UCI, module or service execution.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
. "$LIB/offload-boot.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/run" GF_LIB_ROOT="$LIB"
d="$GF_DATA_ROOT/gateway-failover"
mkdir -p "$d" "$GF_DATA_ROOT/managed-switch"
f="$d/offload-boot.conf"
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
[ "$(gf_offload_boot_read "$f")" = stock ]
gf_offload_stock_allowed
reject sh "$CLI" set-offload-boot-policy software-only --confirmed-local-lab
cat > "$GF_DATA_ROOT/managed-switch/config" <<'PROFILE'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports=2 3 4
cpu_lan=1
cpu_wan=0
PROFILE
reject sh "$CLI" set-offload-boot-policy software-only
touch "$d/commissioned.digest" "$d/lab-return.digest"
sh "$CLI" set-offload-boot-policy software-only --confirmed-local-lab
[ "$(sh "$CLI" offload-boot-policy)" = software-only ]
[ "$(stat -c %a "$f")" = 600 ]
[ ! -e "$d/commissioned.digest" ] && [ ! -e "$d/lab-return.digest" ]
reject gf_offload_stock_allowed
touch "$d/control.profile"
reject sh "$CLI" set-offload-boot-policy stock --confirmed-local-lab
rm "$d/control.profile"
sh "$CLI" set-offload-boot-policy stock --confirmed-local-lab
[ ! -e "$f" ]
gf_offload_stock_allowed
printf 'mode=software-only\nextra\n' > "$f"
reject gf_offload_boot_read "$f"
reject gf_offload_stock_allowed
reject sh "$CLI" set-offload-boot-policy stock --confirmed-local-lab
rm "$f"
ln -s "$tmp/missing" "$f"
reject gf_offload_boot_read "$f"
reject sh "$CLI" set-offload-boot-policy software-only --confirmed-local-lab
rm "$f"
printf 'pending:takeover\n' > "$d/journal"
reject sh "$CLI" set-offload-boot-policy software-only --confirmed-local-lab
printf 'stable:NORMAL\n' > "$d/journal"
sed -i 's/mode=disabled/mode=observe/' "$d/config"
reject sh "$CLI" set-offload-boot-policy software-only --confirmed-local-lab
echo 'OK: opt-in offload boot policy, stock rollback intent, invalid record and live owner refusal'
