#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/mods/020-managed-switch-files/usr/lib/gateway-failover/health-auth.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
umask 077
key="$tmp/key"
fixture=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f
printf '%s\n' "$fixture" > "$key"
gf_hmac_selftest
# Independent Python reference, all 256 repeated-byte keys. Includes NUL
# in the pads and inner hash, not just printable ASCII.
python3 - "$tmp" <<'PYV'
import hashlib, hmac, pathlib, sys
p = pathlib.Path(sys.argv[1]) / "vectors"
p.write_text("".join(f"{(bytes([b])*32).hex()} {hmac.new(bytes([b])*32, b'GF2 diagnostic key check', hashlib.sha256).hexdigest()}\n" for b in range(256)))
PYV
while read -r vector digest; do
    printf '%s\n' "$vector" > "$key"
    [ "$(gf_hmac "$key" 'GF2 diagnostic key check')" = "$digest" ]
done < "$tmp/vectors"
printf '%s\n' "$fixture" > "$key"
expected=a14355ea35517f700449d671620036445c207ef92e83a7ab9514f388287b935c
[ "$(gf_hmac "$key" 'GF1 selftest')" = "$expected" ]
printf '%s' "$fixture" > "$key"
[ "$(gf_hmac "$key" 'GF1 selftest')" = "$expected" ]
for suffix in '\n\n' '\nextra\n' '\000'; do
    printf '%s' "$fixture" > "$key"
    printf '%b' "$suffix" >> "$key"
    if gf_health_key_ok "$key"; then exit 1; fi
done
printf '%s\n' "$fixture" > "$key"
chmod 0644 "$key"
if gf_health_key_ok "$key"; then exit 1; fi
chmod 0600 "$key"
ln -s "$key" "$tmp/link"
if gf_health_key_ok "$tmp/link"; then exit 1; fi
# Simulate producer failures while leaving the final sha256sum functional.
(
    gf_hmac_pad() { printf partial; return 1; }
    if result=$(gf_hmac "$key" 'GF1 selftest'); then exit 1; fi
    [ -z "$result" ]
)
(
    gf_hex_bytes() { printf partial; return 1; }
    if result=$(gf_hmac "$key" 'GF1 selftest'); then exit 1; fi
    [ -z "$result" ]
)
(
    sha256sum() { printf '%064d  -\n' 0; return 1; }
    if result=$(gf_hmac "$key" 'GF1 selftest'); then exit 1; fi
    [ -z "$result" ]
)
# A single validated key snapshot feeds both hash pads. Do not reread it.
(
    gf_health_key_read() { printf '%s\n' "$fixture"; rm -f "$1"; }
    [ "$(gf_hmac "$key" 'GF1 selftest')" = "$expected" ]
    [ ! -e "$key" ]
)
gf_hex_eq "$expected" "$expected"
if gf_hex_eq "$expected" "f${expected#?}"; then exit 1; fi
if gf_hex_eq "$expected" "${expected%?}f"; then exit 1; fi
if gf_hex_eq "$expected" "${expected%?}"; then exit 1; fi
echo 'OK: HMAC known vector, malformed inputs, producer failures and one validated key snapshot'
