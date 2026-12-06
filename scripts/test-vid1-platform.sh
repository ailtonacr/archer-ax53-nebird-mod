#!/bin/sh
# Exercise the actual dispatcher with a synthetic reader/gate and only
# the hardware setter replaced in a private copy. No device access.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GF_LIB_ROOT="$tmp/lib" GF_DATA_ROOT="$tmp/data" GF_RUN_ROOT="$tmp/run"
d="$GF_DATA_ROOT/gateway-failover"
mkdir -p "$d" "$GF_DATA_ROOT/managed-switch" "$GF_LIB_ROOT" "$GF_RUN_ROOT"
cp -R "$LIB/"* "$GF_LIB_ROOT/"
printf 'fixture board\n' > "$d/board.conf"
printf 'fixture switch\n' > "$GF_DATA_ROOT/managed-switch/config"
# Replace ONLY the driver write function; exercise real typed mapping,
# dispatcher, context checks, journal and ownership publication.
python3 - "$GF_LIB_ROOT/qualified-platform" <<'PYCODE'
from pathlib import Path
import sys
p=Path(sys.argv[1]);s=p.read_text()
i=s.index("rtl_write() (");j=s.index("rtl_verify() {",i)
s=s[:i]+"""rtl_write() {
    local state
    printf '%s\\n' "$*" >> "$GF_DATA_ROOT/writes"
    state=$(cat "$GF_DATA_ROOT/state")
    case "$state:$*" in
        'stock:vlan set 1 0 0') state=vid1-cleared;;
        'vid1-cleared:port ptype set 1 1') state=vid1-tagged;;
        'vid1-tagged:vlan set 99 65538 0') state=primary;;
        'primary:vlan set 99 0 0') state=vid1-tagged;;
        'vid1-tagged:port ptype set 1 0') state=vid1-cleared;;
        'vid1-cleared:vlan set 1 196639 196639') state=stock;;
        *) return 1;;
    esac
    printf '%s\\n' "$state" > "$GF_DATA_ROOT/state"
}
"""+s[j:]
p.write_text(s)
PYCODE
cat > "$GF_LIB_ROOT/board-qualification" <<'MOCK'
#!/bin/sh
case "$1" in
    control-vid) echo 99;;
    vid1-maintenance-gate) [ ! -e "$GF_DATA_ROOT/blocked" ] && case "$2" in install|remove|restore-normal) exit 0;; esac; exit 1;;
    *) exit 1;;
esac
MOCK
cat > "$GF_LIB_ROOT/rtl-readback" <<'MOCK'
#!/bin/sh
[ "$1" = classify ] && [ "$2" = 99 ] && [ ! -e "$GF_DATA_ROOT/unreadable" ] || exit 1
cat "$GF_DATA_ROOT/state"
MOCK
chmod +x "$GF_LIB_ROOT/board-qualification" "$GF_LIB_ROOT/rtl-readback"
adapter="$GF_LIB_ROOT/board-adapter"
reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
printf 'stock\n' > "$GF_DATA_ROOT/state"
: > "$GF_DATA_ROOT/writes"
touch "$GF_DATA_ROOT/unreadable"
reject "$adapter" install-vid1
[ ! -s "$GF_DATA_ROOT/writes" ] && [ ! -e "$d/vid1.pending" ]
rm "$GF_DATA_ROOT/unreadable"
touch "$GF_DATA_ROOT/blocked"
reject "$adapter" install-vid1
[ ! -s "$GF_DATA_ROOT/writes" ]
rm "$GF_DATA_ROOT/blocked"
"$adapter" install-vid1
[ "$(cat "$GF_DATA_ROOT/state")" = primary ] && [ -f "$d/vid1.owner" ] && [ ! -e "$d/vid1.pending" ]
[ "$(wc -l < "$GF_DATA_ROOT/writes")" -eq 3 ]
"$adapter" install-vid1
[ "$(wc -l < "$GF_DATA_ROOT/writes")" -eq 3 ]
# Profile drift must not permit removal of the owned layout.
cp "$d/board.conf" "$tmp/board"
printf 'drift\n' > "$d/board.conf"
reject "$adapter" remove-vid1
[ "$(wc -l < "$GF_DATA_ROOT/writes")" -eq 3 ]
cp "$tmp/board" "$d/board.conf"
# Simulate a new boot with retained durable owner and an exact stock
# reset. No arbitrary layout is accepted.
sed 's/ [0-9a-f-]*$/ 01234567-89ab-cdef-0123-456789abcdef/' "$d/vid1.owner" > "$tmp/owner"
mv "$tmp/owner" "$d/vid1.owner"
# Exact retained primary can be rebound without any setter.
"$adapter" restore-vid1-normal-boot
[ "$(wc -l < "$GF_DATA_ROOT/writes")" -eq 3 ]
reject "$adapter" restore-vid1-normal-boot
sed 's/ [0-9a-f-]*$/ 01234567-89ab-cdef-0123-456789abcdef/' "$d/vid1.owner" > "$tmp/owner"
mv "$tmp/owner" "$d/vid1.owner"
printf 'fallback\n' > "$GF_DATA_ROOT/state"
reject "$adapter" restore-vid1-normal-boot
[ "$(wc -l < "$GF_DATA_ROOT/writes")" -eq 3 ]
printf 'stock\n' > "$GF_DATA_ROOT/state"
"$adapter" restore-vid1-normal-boot
[ "$(cat "$GF_DATA_ROOT/state")" = primary ] && [ "$(wc -l < "$GF_DATA_ROOT/writes")" -eq 6 ]
"$adapter" remove-vid1
[ "$(cat "$GF_DATA_ROOT/state")" = stock ] && [ ! -e "$d/vid1.pending" ] && [ ! -e "$d/vid1.owner" ]
[ "$(wc -l < "$GF_DATA_ROOT/writes")" -eq 9 ]
echo 'OK: integrated VID1 platform lifecycle, typed setters, owner, drift and NORMAL cold boot; synthetic backend only'
