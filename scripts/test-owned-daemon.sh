#!/bin/sh
# Unit test with simulated identity, clock, process exit and signal adapter.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
. "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/platform-l3.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
GF_RUN="$tmp/run"
mkdir "$GF_RUN"
pid=12345
id="$pid 999"
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
printf '%s\n' /usr/sbin/dnsmasq -C "$GF_RUN/dnsmasq.conf" | gf_dns_cmdline_matches
if printf '%s\n' other -C "$GF_RUN/dnsmasq.conf" | gf_dns_cmdline_matches; then exit 1; fi
if printf '%s\n' dnsmasq "$GF_RUN/dnsmasq.conf" | gf_dns_cmdline_matches; then exit 1; fi
if printf '%s\n' dnsmasq -C "$GF_RUN/dnsmasq.conf" -C "$GF_RUN/dnsmasq.conf" | gf_dns_cmdline_matches; then exit 1; fi
# No process signals leave this fixture.
gf_l3_poll_now() { echo 1.00; }
gf_l3_poll_expired() { return 0; }
gf_l3_sleep_ms() { :; }
fixture_exited() { [ -f "$tmp/exited" ]; }
fixture_matches() { [ "$1 $2" = "$pid $id" ] && [ ! -f "$tmp/foreign" ]; }
kill() {
    printf '%s\n' "$*" >> "$tmp/signals"
    case "$*" in
        "$pid") [ ! -f "$tmp/exit-on-term" ] || : > "$tmp/exited";;
        "-9 $pid") : > "$tmp/exited";;
        *) return 99;;
    esac
    [ ! -f "$tmp/reuse-after-term" ] || : > "$tmp/foreign"
}
: > "$tmp/signals"; : > "$tmp/foreign"
reject gf_owned_process_stop "$pid" "$id" fixture_exited fixture_matches
[ ! -s "$tmp/signals" ]
rm "$tmp/foreign"; : > "$tmp/exit-on-term"
gf_owned_process_stop "$pid" "$id" fixture_exited fixture_matches
[ "$(cat "$tmp/signals")" = "$pid" ]
rm "$tmp/exited" "$tmp/exit-on-term"; : > "$tmp/signals"
gf_owned_process_stop "$pid" "$id" fixture_exited fixture_matches
[ "$(cat "$tmp/signals")" = "$(printf '%s\n' "$pid" "-9 $pid")" ]
rm "$tmp/exited"; : > "$tmp/reuse-after-term"; : > "$tmp/signals"
reject gf_owned_process_stop "$pid" "$id" fixture_exited fixture_matches
[ "$(cat "$tmp/signals")" = "$pid" ]
# The DNS cleanup contract must retain its records if an orphan cannot stop.
printf '%s\n' "$pid" > "$GF_RUN/dnsmasq.pid"
printf '%s\n' "$id" > "$GF_RUN/dnsmasq.identity"
gf_dns_record_identity() { return 1; }
gf_dns_owned_processes() { printf '%s\n' "$id"; }
gf_owned_process_stop() { return 1; }
reject gf_l3_stop_dns
[ -f "$GF_RUN/dnsmasq.pid" ] && [ -f "$GF_RUN/dnsmasq.identity" ]
gf_owned_process_stop() { return 0; }
reject gf_l3_stop_dns
[ -f "$GF_RUN/dnsmasq.pid" ]
gf_dns_owned_processes() { return 0; }
gf_l3_stop_dns
[ ! -e "$GF_RUN/dnsmasq.pid" ] && [ ! -e "$GF_RUN/dnsmasq.identity" ]
echo 'OK: daemon identity, TERM/KILL revalidation and retained recovery records'
