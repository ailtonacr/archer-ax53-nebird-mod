#!/bin/bash
# Tests never execute ledcli, touch GPIO, launch switch_led or change network.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
. "$LIB/wan-led-bridge.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/run" GF_LIB_ROOT="$LIB"
d="$GF_DATA_ROOT/gateway-failover"
reject(){ if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
[ "$(sh "$CLI" wan-led-policy)" = stock ]
reject sh "$CLI" set-wan-led-policy managed
[ "$(sh "$CLI" set-wan-led-policy managed --confirmed-local-lab)" = managed ]
gf_led_bridge_enabled "$d/wan-led.conf"
[ "$(stat -c %a "$d/wan-led.conf")" = 600 ]
# Still disabled: refresh must not run adapter or renderer.
sh "$CLI" wan-led-refresh
[ ! -e "$GF_RUN_ROOT/ax53-wan-led.state" ]
[ "$(sh "$CLI" set-wan-led-policy stock --confirmed-local-lab)" = stock ]
[ ! -e "$d/wan-led.conf" ]
boot=12345678-1234-1234-1234-123456789abc
f="$tmp/observation"
gf_led_publish "$f" "$boot" stable:NORMAL 100 green
[ "$(gf_led_observation "$f" stable:NORMAL "$boot" 115)" = green ]
reject gf_led_observation "$f" stable:NORMAL "$boot" 116
reject gf_led_observation "$f" stable:NORMAL "$boot" 99
reject gf_led_observation "$f" stable:FAILOVER "$boot" 100
reject gf_led_observation "$f" pending:return "$boot" 100
reject gf_led_observation "$f" stable:NORMAL wrong-boot 100
reject gf_led_publish "$f" "$boot" stable:NORMAL 100 unknown
printf 'extra\n' >> "$f"
reject gf_led_observation "$f" stable:NORMAL "$boot" 100
gf_led_publish "$f" "$boot" stable:FAILOVER 101 orange
[ "$(gf_led_observation "$f" stable:FAILOVER "$boot" 101)" = orange ]
gf_led_native(){ printf '%s\n' "$1"; }
[ "$(gf_led_render green)" = "$(printf '%s\n' WAN0_OFF WAN1_ON)" ]
[ "$(gf_led_render orange)" = "$(printf '%s\n' WAN1_OFF WAN0_ON)" ]
gf_led_native(){ printf '%s\n' "$1"; return 1; }
rc=0; result=$(gf_led_render green) || rc=$?
[ "$rc" -ne 0 ] && [ "$result" = WAN0_OFF ]
printf 'stable:FAILOVER\n' > "$d/journal"
reject sh "$CLI" set-wan-led-policy managed --confirmed-local-lab
echo 'OK: opt-in LED bridge policy, fresh same-boot/phase observation, native action order and no renderer on failure'
