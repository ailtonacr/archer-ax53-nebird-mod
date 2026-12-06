#!/bin/sh
set -eu
umask 077
LIB=/usr/lib/ax53-gateway-control
DATA=/etc/ax53-gateway-control
. "$LIB/health-auth.sh"
. "$LIB/control-profile.sh"
. "$LIB/control-runtime.sh"
. "$LIB/platform-l3.sh"
gf_control_load "$DATA/board.conf" || exit 1
gf_l3_load "$DATA/platform.conf" || exit 1
. "$LIB/health-handler.sh"
gf_owrt_health_handle "$DATA/control.key"
