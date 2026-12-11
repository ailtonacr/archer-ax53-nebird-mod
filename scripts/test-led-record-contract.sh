#!/bin/sh
# Pure record parser and private file fixtures; no LED or router operations.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/wan-led-bridge.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
boot=12345678-1234-1234-1234-123456789abc
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
f="$tmp/record"
gf_led_publish "$f" "$boot" stable:FAILOVER 100 green
[ "$(gf_led_observation "$f" stable:FAILOVER "$boot" 115)" = green ]
for phase in none stable:NORMAL stable:FAILOVER pending:takeover; do
    for color in green orange; do
        gf_led_record_parse "$boot $phase 0 $color" >/dev/null
    done
done
reject gf_led_record_parse "bad stable:NORMAL 100 green"
reject gf_led_record_parse "$boot stable:NORMAL 0100 green"
reject gf_led_record_parse "$boot stable:NORMAL 1000000000 green"
reject gf_led_record_parse "$boot pending:return 100 green"
reject gf_led_record_parse "$boot stable:NORMAL 100 blue"
reject gf_led_record_parse "$boot  stable:NORMAL 100 green"
reject gf_led_publish "$f" bad stable:FAILOVER 100 orange
[ "$(gf_led_observation "$f" stable:FAILOVER "$boot" 100)" = green ]
reject gf_led_observation "$f" stable:FAILOVER "$boot" 116
reject gf_led_observation "$f" stable:FAILOVER "$boot" 99
reject gf_led_observation "$f" stable:FAILOVER "$boot" 0100
echo 'OK: canonical WAN LED record and publication contract'
