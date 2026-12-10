#!/bin/bash -e
#
# Install the managed-switch layer. The shipped configuration is disabled by
# default; flashing this firmware does not alter the active switch table until
# the operator explicitly applies it.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [ -z "${ROOTFS_DIR:-}" ]; then
  if [ -d "$PROJECT_ROOT/rootfs" ]; then ROOTFS_DIR="$PROJECT_ROOT/rootfs"
  elif [ -d "$PROJECT_ROOT/squashfs-root" ]; then ROOTFS_DIR="$PROJECT_ROOT/squashfs-root"
  else echo "Error: no rootfs dir" >&2; exit 1; fi
else
  case "$ROOTFS_DIR" in
    /*) ;;
    *) ROOTFS_DIR="$PROJECT_ROOT/$ROOTFS_DIR" ;;
  esac
fi

FILES="$SCRIPT_DIR/020-managed-switch-files"
R="$ROOTFS_DIR"
PATCH_MENU="$PROJECT_ROOT/scripts/patch-managed-switch-menu.py"
SPA_SOURCE="$PROJECT_ROOT/src/web/ManagedSwitchPage-AX.js"

echo "### Managed switch layer ###"
echo "    rootfs: $R"

[ -f "$PATCH_MENU" ] || { echo "Error: missing SPA integration patcher: $PATCH_MENU" >&2; exit 1; }
[ -f "$SPA_SOURCE" ] || { echo "Error: missing managed-switch SPA module: $SPA_SOURCE" >&2; exit 1; }

mkdir -p \
  "$R/usr/lib/managed-switch" \
  "$R/etc/managed-switch" \
  "$R/etc/init.d" \
  "$R/etc/hotplug.d/switch" \
  "$R/etc/rc.d" \
  "$R/usr/sbin" \
  "$R/usr/lib/lua/luci/controller/admin" \
  "$R/www/webpages/js"

cp "$FILES/etc/managed-switch/default.conf" "$R/etc/managed-switch/default.conf"
cp "$FILES/etc/init.d/managed-switch" "$R/etc/init.d/managed-switch"
cp "$FILES/etc/hotplug.d/switch/99-managed-switch" "$R/etc/hotplug.d/switch/99-managed-switch"
cp "$FILES/usr/sbin/ax53-switch" "$R/usr/sbin/ax53-switch"
cp "$FILES/usr/lib/managed-switch/rtl-readback" "$R/usr/lib/managed-switch/rtl-readback"
cp "$FILES/usr/lib/managed-switch/rtl-log.awk" "$R/usr/lib/managed-switch/rtl-log.awk"
chmod 0755 "$R/usr/lib/managed-switch/rtl-readback"
chmod 0644 "$R/usr/lib/managed-switch/rtl-log.awk"
cp "$FILES/usr/lib/lua/luci/controller/admin/managed_switch.lua" "$R/usr/lib/lua/luci/controller/admin/managed_switch.lua"

chmod 0644 "$R/etc/managed-switch/default.conf"
chmod 0755 "$R/etc/init.d/managed-switch"
chmod 0755 "$R/etc/hotplug.d/switch/99-managed-switch"
chmod 0755 "$R/usr/sbin/ax53-switch"
chmod 0644 "$R/usr/lib/lua/luci/controller/admin/managed_switch.lua"

ln -sfn "../init.d/managed-switch" "$R/etc/rc.d/S99managed-switch"
cp "$FILES/etc/init.d/ax53-control-recovery" "$R/etc/init.d/ax53-control-recovery"
chmod 0755 "$R/etc/init.d/ax53-control-recovery"
ln -sfn "../init.d/ax53-control-recovery" "$R/etc/rc.d/S20ax53-control-recovery"

# Follow the proven native frontend pattern: authored module inside TP-Link's
# SPA imports the already-initialized update-store client, while the backend
# uses luci.model.controller._index(dispatch) for stock encrypted transport.
python3 "$PATCH_MENU" "$R"

grep -Fxq 'enabled=0' "$R/etc/managed-switch/default.conf" || {
  echo "Error: managed switch must be disabled by default" >&2
  exit 1
}
grep -Fxq 'wan_vid=4094' "$R/etc/managed-switch/default.conf" || exit 1
grep -Fxq 'lan_vid=2' "$R/etc/managed-switch/default.conf" || exit 1

grep -Fq 'entry({"admin", "managed_switch"}, call("_index")' "$R/usr/lib/lua/luci/controller/admin/managed_switch.lua" || {
  echo "Error: stock managed-switch LuCI route missing" >&2
  exit 1
}
grep -Fq 'controller._index(dispatch)' "$R/usr/lib/lua/luci/controller/admin/managed_switch.lua" || {
  echo "Error: managed-switch backend must use TP-Link stock controller transport" >&2
  exit 1
}
[ -f "$R/www/webpages/js/ManagedSwitchPage-AX.js.gz" ] || {
  echo "Error: managed-switch SPA module not installed" >&2
  exit 1
}
if [ -e "$R/www/webpages/managed-switch.html" ]; then
  echo "Error: legacy standalone managed-switch page must not be packaged" >&2
  exit 1
fi
python3 "$PATCH_MENU" "$R" >/dev/null

# Read-only observer at boot if explicitly selected; auto is not started.
mkdir -p "$R/etc/gateway-failover" "$R/usr/lib/gateway-failover"
cp "$FILES/etc/gateway-failover/default.conf" "$R/etc/gateway-failover/default.conf"
cp "$FILES/etc/init.d/gateway-failover" "$R/etc/init.d/gateway-failover"
cp "$FILES/usr/sbin/ax53-failover" "$R/usr/sbin/ax53-failover"
for file in board-adapter qualified-platform board-qualification rtl-readback rtl-ownership rtl-readback.awk rtl-getter-probe rtl-getter.awk rtl-log-delta.awk control-profile.sh control-contract.sh gf-health health-client.sh telemetry.sh core.sh layout.sh rtl8367s.sh vid1-transition.sh transition.sh vendor-guard.sh platform-l3.sh primary-probe.sh process-lock.sh transaction-profile.sh offload-policy.sh offload-boot.sh offload-ecm.sh native-l3-boot.sh wan-led-bridge.sh managed-profile.sh commission-profile.sh disarmed-boot.sh control-autostart.sh wan-dhcp.script; do
  cp "$FILES/usr/lib/gateway-failover/$file" "$R/usr/lib/gateway-failover/$file"
done
mkdir -p "$R/usr/lib/gateway-failover/led-shim"
cp "$FILES/usr/lib/gateway-failover/led-shim/ledcli" "$R/usr/lib/gateway-failover/led-shim/ledcli"
chmod 0755 "$R/usr/lib/gateway-failover/led-shim/ledcli"
# Stage the complete diagnostic reader from its single canonical source.
# It is never invoked by the watchdog or treated as production authority.
cp "$PROJECT_ROOT/scripts/collect-rtl-vlan-batch.sh" "$R/usr/lib/gateway-failover/rtl-full-diagnostic"
cp "$PROJECT_ROOT/scripts/rtl-vlan-batch.awk" "$R/usr/lib/gateway-failover/rtl-vlan-batch.awk"
cp "$PROJECT_ROOT/scripts/rtl-snapshot.awk" "$R/usr/lib/gateway-failover/rtl-snapshot.awk"
chmod 0755 "$R/usr/lib/gateway-failover/rtl-full-diagnostic"
chmod 0644 "$R/usr/lib/gateway-failover/rtl-vlan-batch.awk" "$R/usr/lib/gateway-failover/rtl-snapshot.awk"
python3 "$PROJECT_ROOT/scripts/patch-gateway-vendor-guards.py" "$R"
chmod 0755 "$R/etc/init.d/gateway-failover" "$R/usr/sbin/ax53-failover" "$R/usr/lib/gateway-failover/board-adapter" "$R/usr/lib/gateway-failover/qualified-platform" "$R/usr/lib/gateway-failover/wan-dhcp.script"
cp "$FILES/etc/gateway-failover/platform.conf.example" "$R/etc/gateway-failover/platform.conf.example"
chmod 0644 "$R/etc/gateway-failover/platform.conf.example"
cp "$FILES/etc/gateway-failover/board.conf.example" "$R/etc/gateway-failover/board.conf.example"
chmod 0644 "$R/etc/gateway-failover/board.conf.example" "$R/usr/lib/gateway-failover/rtl-readback.awk"
chmod 0755 "$R/usr/lib/gateway-failover/board-qualification" "$R/usr/lib/gateway-failover/rtl-readback" "$R/usr/lib/gateway-failover/rtl-ownership" "$R/usr/lib/gateway-failover/rtl-getter-probe"
chmod 0644 "$R/usr/lib/gateway-failover/rtl-getter.awk" "$R/usr/lib/gateway-failover/rtl-log-delta.awk"
[ ! -e "$R/etc/gateway-failover/board.conf" ] && [ ! -e "$R/etc/gateway-failover/control.key" ] || exit 1
chmod 0644 "$R/usr/lib/gateway-failover/"*.sh "$R/etc/gateway-failover/default.conf"
grep -Fxq 'mode=disabled' "$R/etc/gateway-failover/default.conf" || exit 1
ln -sfn "../init.d/gateway-failover" "$R/etc/rc.d/S99zzgateway-failover"
ln -sfn "../init.d/gateway-failover" "$R/etc/rc.d/K04gateway-failover"
# Stock BusyBox init supports respawn and is the owner of the foreground
# supervisor. Install idempotently only against the known boot contract.
grep -Fxq '::sysinit:/etc/init.d/rcS S boot' "$R/etc/inittab" || exit 1
grep -Fxq '::shutdown:/etc/init.d/rcS K shutdown' "$R/etc/inittab" || exit 1
entry='::respawn:/usr/sbin/ax53-failover supervise'
if ! grep -Fxq "$entry" "$R/etc/inittab"; then
    printf '\n%s\n' "$entry" >> "$R/etc/inittab"
fi
[ "$(grep -Fxc "$entry" "$R/etc/inittab")" -eq 1 ] || exit 1
echo "### Managed switch installed (disabled by default, stock SPA/API integration) ###"
