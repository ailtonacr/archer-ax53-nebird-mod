#!/bin/sh
set -eu
umask 077
LIB=/usr/lib/ax53-gateway-control
DATA=/etc/ax53-gateway-control
. "$LIB/health-auth.sh"
. "$LIB/control-profile.sh"
. "$LIB/control-runtime.sh"
gf_control_load "$DATA/board.conf" || exit 1
# Optional legacy platform.conf loaded ONLY if present for GF2 rolling-upgrade compatibility.
if [ -f "$DATA/platform.conf" ] && [ ! -L "$DATA/platform.conf" ] && [ -f "$LIB/platform-l3.sh" ]; then
    . "$LIB/platform-l3.sh"
    gf_l3_load "$DATA/platform.conf" 2>/dev/null || :
fi
. "$LIB/health-legacy-handler.sh"
gf_owrt_health_handle "$DATA/control.key"
