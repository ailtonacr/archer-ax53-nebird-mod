#!/bin/bash
# Synthetic files only; verifies persistent reversible native L3 boot policy,
# patched monit/sysctl/dnsmasq/IPv6 hotplug guards, and diagnostic refusals.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
. "$LIB/native-l3-boot.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc"
export GF_DATA_ROOT="$tmp/data"
export GF_RUN_ROOT="$tmp/run"
export GF_LIB_ROOT="$LIB"
export GF_INITD_ROOT="$tmp/init.d"
export GF_SYSCTL_ROOT="$tmp/proc_sys"

d="$GF_DATA_ROOT/gateway-failover"
mkdir -p "$d" "$GF_DATA_ROOT/managed-switch" "$GF_RUN_ROOT" "$GF_INITD_ROOT" \
    "$GF_SYSCTL_ROOT/net/ipv4" "$GF_SYSCTL_ROOT/net/ipv6/conf/all" "$GF_SYSCTL_ROOT/net/ipv6/conf/default"

reject() { if "$@"; then echo "unexpected success: $*" >&2; exit 1; fi; }
f="$d/native-l3-boot.conf"

# 1. Policy file read/write contract & refusal guards
[ "$(gf_native_l3_boot_read "$f")" = stock ]
gf_native_l3_stock_allowed
reject sh "$CLI" set-native-l3-boot-policy l2-only --confirmed-local-lab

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

reject sh "$CLI" set-native-l3-boot-policy l2-only

# Synthetic init.d & sysctl runtime nodes
: > "$tmp/runtime.log"
cat > "$GF_INITD_ROOT/dnsmasq" <<EOF
#!/bin/sh
echo "dnsmasq:\$1" >> "$tmp/runtime.log"
exit 0
EOF
cat > "$GF_INITD_ROOT/radvd" <<EOF
#!/bin/sh
echo "radvd:\$1" >> "$tmp/runtime.log"
# service_stop returns 1 when daemon is not running; apply_runtime must tolerate this.
[ "\$1" = stop ] && exit 1
exit 0
EOF
cat > "$GF_INITD_ROOT/dhcp6s" <<EOF
#!/bin/sh
echo "dhcp6s:\$1" >> "$tmp/runtime.log"
[ "\$1" = stop ] && exit 1
exit 0
EOF
cat > "$GF_INITD_ROOT/sysctl" <<EOF
#!/bin/sh
echo "sysctl:\$1" >> "$tmp/runtime.log"
printf '1\n' > "$GF_SYSCTL_ROOT/net/ipv4/ip_forward"
printf '1\n' > "$GF_SYSCTL_ROOT/net/ipv6/conf/all/forwarding"
printf '1\n' > "$GF_SYSCTL_ROOT/net/ipv6/conf/default/forwarding"
exit 0
EOF
chmod 0755 "$GF_INITD_ROOT"/*
printf '1\n' > "$GF_SYSCTL_ROOT/net/ipv4/ip_forward"
printf '1\n' > "$GF_SYSCTL_ROOT/net/ipv6/conf/all/forwarding"
printf '1\n' > "$GF_SYSCTL_ROOT/net/ipv6/conf/default/forwarding"

touch "$d/commissioned.digest" "$d/lab-return.digest"
sh "$CLI" set-native-l3-boot-policy l2-only --confirmed-local-lab >/dev/null
[ "$(sh "$CLI" native-l3-boot-policy)" = l2-only ]
[ "$(stat -c %a "$f")" = 600 ]
[ ! -e "$d/commissioned.digest" ] && [ ! -e "$d/lab-return.digest" ]
reject gf_native_l3_stock_allowed
[ "$(cat "$GF_SYSCTL_ROOT/net/ipv4/ip_forward")" = 0 ]
[ "$(cat "$GF_SYSCTL_ROOT/net/ipv6/conf/all/forwarding")" = 0 ]
[ "$(cat "$GF_SYSCTL_ROOT/net/ipv6/conf/default/forwarding")" = 0 ]
grep -Fxq "dnsmasq:stop" "$tmp/runtime.log"
grep -Fxq "radvd:stop" "$tmp/runtime.log"
grep -Fxq "dhcp6s:stop" "$tmp/runtime.log"

# Refuse stock rollback while VID1 owner or control profile exists
touch "$d/vid1.owner"
reject sh "$CLI" set-native-l3-boot-policy stock --confirmed-local-lab
rm "$d/vid1.owner"
touch "$d/control.profile"
reject sh "$CLI" set-native-l3-boot-policy stock --confirmed-local-lab
rm "$d/control.profile"

# Rollback to stock removes marker and restarts stock sysctl + dnsmasq
: > "$tmp/runtime.log"
sh "$CLI" set-native-l3-boot-policy stock --confirmed-local-lab >/dev/null
[ ! -e "$f" ]
gf_native_l3_stock_allowed
[ "$(cat "$GF_SYSCTL_ROOT/net/ipv4/ip_forward")" = 1 ]
grep -Fxq "sysctl:start" "$tmp/runtime.log"
grep -Fxq "dnsmasq:start" "$tmp/runtime.log"

# Invalid records and symlinks fail closed
printf 'mode=l2-only\nextra\n' > "$f"
reject gf_native_l3_boot_read "$f"
reject gf_native_l3_stock_allowed
reject sh "$CLI" set-native-l3-boot-policy stock --confirmed-local-lab
rm "$f"
ln -s "$tmp/missing" "$f"
reject gf_native_l3_boot_read "$f"
reject sh "$CLI" set-native-l3-boot-policy l2-only --confirmed-local-lab
rm "$f"
printf 'pending:takeover\n' > "$d/journal"
reject sh "$CLI" set-native-l3-boot-policy l2-only --confirmed-local-lab
printf 'stable:NORMAL\n' > "$d/journal"
sed -i 's/mode=disabled/mode=observe/' "$d/config"
reject sh "$CLI" set-native-l3-boot-policy l2-only --confirmed-local-lab
sed -i 's/mode=observe/mode=disabled/' "$d/config"

# 2. Patched vendor anchors: monit, sysctl, dnsmasq, radvd, dhcp6s, 01-ipv6, 03-lanv6
patch_root="$tmp/patch_root"
mkdir -p "$patch_root/etc/init.d" "$patch_root/etc/rc.d" "$patch_root/etc/hotplug.d/switch" "$patch_root/etc/hotplug.d/iface" \
    "$patch_root/lib/iptv" "$patch_root/lib/wifi" "$patch_root/lib/netifd/proto" "$patch_root/usr/share/udhcpc" "$patch_root/sbin" "$patch_root/usr/sbin"
for stock_file in \
    etc/hotplug.d/switch/65-iptv \
    etc/init.d/switch \
    lib/iptv/iptv_core.sh \
    lib/iptv/iptv_arch.sh \
    etc/init.d/firewall \
    etc/init.d/nat \
    etc/init.d/network \
    etc/init.d/networkx \
    etc/init.d/phyport \
    etc/init.d/boot \
    etc/init.d/qca-nss-ecm \
    etc/init.d/shortcut-fe \
    etc/rc.d/S90nf-shortcut \
    etc/hotplug.d/iface/20-firewall \
    etc/hotplug.d/iface/20-nat \
    etc/hotplug.d/iface/65-iptv \
    etc/hotplug.d/iface/08-switch_lut \
    etc/hotplug.d/iface/25-dnsproxy \
    etc/hotplug.d/iface/99-set_vlanid \
    lib/netifd/proto/dhcp.sh \
    lib/netifd/dhcp.script \
    usr/share/udhcpc/default.script \
    lib/netifd/proto/dhcp6c.sh \
    lib/netifd/dhcp6c.script \
    sbin/giga_lite sbin/jumbo_frame sbin/switch_link_up sbin/switch_link_down sbin/portset sbin/portspeed usr/sbin/port_flow_control \
    lib/wifi/tplink.sh lib/wifi/qcawificfg80211.sh \
    etc/init.d/switch_led \
    etc/init.d/dnsmasq etc/init.d/radvd etc/init.d/dhcp6s \
    etc/hotplug.d/iface/01-ipv6 etc/hotplug.d/iface/03-lanv6 \
    etc/init.d/sysctl usr/sbin/monit; do
    if [ -f "$ROOT/rootfs/$stock_file" ]; then
        cp "$ROOT/rootfs/$stock_file" "$patch_root/$stock_file"
    fi
done

# Provide exact stock anchor fixtures for files omitted from sparse checkouts.
[ -f "$patch_root/sbin/giga_lite" ] || for h in sbin/giga_lite sbin/jumbo_frame sbin/switch_link_up sbin/switch_link_down sbin/portset usr/sbin/port_flow_control; do
    printf '#!/bin/sh\nexit 0\n' > "$patch_root/$h"
done
[ -f "$patch_root/etc/rc.d/S90nf-shortcut" ] || printf '#!/bin/sh\n\nstart() {\n\tinsmod nf_sc\n}\n' > "$patch_root/etc/rc.d/S90nf-shortcut"
[ -f "$patch_root/lib/wifi/tplink.sh" ] || printf '#!/bin/sh\n\t\t\t### config mscs\n\t\t\tif [ "$wireless_qos_support" = "yes" ]; then\n\t\t\t\t:\n\t\t\tfi\n' > "$patch_root/lib/wifi/tplink.sh"
if [ ! -f "$patch_root/lib/wifi/qcawificfg80211.sh" ]; then
    cat > "$patch_root/lib/wifi/qcawificfg80211.sh" <<'QCA'
#!/bin/sh
		config_get hlos_tidoverride "$vif" hlos_tidoverride
		if [ "$hlos_tidoverride" -eq 1 ]; then
			insmod qca-nss-mscs
		fi

		[ -n "$hlos_tidoverride" ] && "$device_if" "$ifname" hlos_tidoverride "$hlos_tidoverride"

		config_get mscs "$vif" mscs 0
		if [ "$mscs" -eq 1 ]; then
			insmod qca-nss-mscs
		fi
		[ -n "$mscs" ] && "$device_if" "$ifname" mscs "$mscs"
QCA
fi
if [ ! -f "$patch_root/usr/sbin/monit" ]; then
    cat > "$patch_root/usr/sbin/monit" <<'MONIT'
#!/bin/sh
check_proc() {
	local proc_name=$1
	local init_file=$2
	local pid_file=$3
	[ -f "$pid_file" ] && return
	/etc/init.d/$init_file restart
}
MONIT
fi
cat > "$patch_root/usr/sbin/monit_driver" <<'DRV'
#!/bin/sh
# Minimal driver test stub reusing the patched check_proc function
DRV

mkdir -p "$patch_root/lib/switch"
cp "$ROOT/rootfs/lib/switch/core_phy.sh" "$patch_root/lib/switch/core_phy.sh"
python3 "$ROOT/scripts/patch-gateway-vendor-guards.py" "$patch_root"
for check_file in usr/sbin/monit etc/init.d/sysctl etc/init.d/dnsmasq etc/init.d/radvd etc/init.d/dhcp6s etc/hotplug.d/iface/01-ipv6 etc/hotplug.d/iface/03-lanv6; do
    grep -Fq AX53_NATIVE_L3_BOOT_POLICY "$patch_root/$check_file"
    sh -n "$patch_root/$check_file"
done

# Rewrite paths in patched copies to run purely inside $tmp/sim (never host /etc or /proc)
sim="$tmp/sim"
mkdir -p "$sim/etc/init.d" "$sim/proc/sys/net/ipv4" "$sim/proc/sys/net/ipv6/conf/all" "$sim/proc/sys/net/ipv6/conf/default" "$sim/var/run"
: > "$sim/events.log"
cat > "$sim/etc/init.d/dnsmasq" <<EOF
#!/bin/sh
echo "sim-init-dnsmasq:\$1" >> "$sim/events.log"
EOF
cat > "$sim/etc/init.d/uhttpd" <<EOF
#!/bin/sh
echo "sim-init-uhttpd:\$1" >> "$sim/events.log"
EOF
chmod 0755 "$sim/etc/init.d/dnsmasq" "$sim/etc/init.d/uhttpd"

sed -e "s#/usr/lib/gateway-failover#$LIB#g" \
    -e "s#/etc/init.d/#$sim/etc/init.d/#g" \
    -e "s#/var/run/#$sim/var/run/#g" \
    "$patch_root/usr/sbin/monit" > "$sim/monit.sh"

# Test monit check_proc in l2-only vs stock (skipping dnsmasq in l2-only, keeping uhttpd)
printf 'mode=l2-only\n' > "$f"
cat > "$sim/run_monit.sh" <<EOF
#!/bin/sh
find_pid() { echo -1; }
check_proc_special() { :; }
mproclist=""
$(sed -n '/^check_proc()/,/^}/p' "$sim/monit.sh")
check_proc dnsmasq dnsmasq "$sim/var/run/dnsmasq.pid"
check_proc uhttpd uhttpd "$sim/var/run/uhttpd.pid"
EOF
sh "$sim/run_monit.sh"
! grep -Fq "sim-init-dnsmasq:restart" "$sim/events.log"
grep -Fxq "sim-init-uhttpd:restart" "$sim/events.log"

: > "$sim/events.log"
rm -f "$f"
sh "$sim/run_monit.sh"
grep -Fxq "sim-init-dnsmasq:restart" "$sim/events.log"
grep -Fxq "sim-init-uhttpd:restart" "$sim/events.log"

# Test patched sysctl start zeroes forwarding in l2-only
printf 'mode=l2-only\n' > "$f"
cat > "$sim/sysctl.conf" <<'SYSCTL'
# stub
SYSCTL
sed -e "s#/usr/lib/gateway-failover#$LIB#g" \
    -e "s#/etc/sysctl.conf#$sim/sysctl.conf#g" \
    -e "s#/etc/sysctl.d#$sim/sysctl.d#g" \
    -e "s#/proc/sys/#$sim/proc/sys/#g" \
    "$patch_root/etc/init.d/sysctl" > "$sim/sysctl_init.sh"
cat > "$sim/run_sysctl.sh" <<EOF
#!/bin/sh
sysctl() {
    printf '1\n' > "$sim/proc/sys/net/ipv4/ip_forward"
    printf '1\n' > "$sim/proc/sys/net/ipv6/conf/all/forwarding"
    printf '1\n' > "$sim/proc/sys/net/ipv6/conf/default/forwarding"
}
$(sed -n '/^start()/,/^}/p' "$sim/sysctl_init.sh")
start
EOF
sh "$sim/run_sysctl.sh"
[ "$(cat "$sim/proc/sys/net/ipv4/ip_forward")" = 0 ]
[ "$(cat "$sim/proc/sys/net/ipv6/conf/all/forwarding")" = 0 ]
[ "$(cat "$sim/proc/sys/net/ipv6/conf/default/forwarding")" = 0 ]

# Test patched dnsmasq start/restart blocked in l2-only while stop works
cat > "$sim/run_dnsmasq_init.sh" <<EOF
#!/bin/sh
action="\$1"
service_start() { echo "STARTED:\$*" >> "$sim/events.log"; }
service_stop() { echo "STOPPED:\$*" >> "$sim/events.log"; }
include() { :; }
scan_interfaces() { echo "SCAN_CALLED" >> "$sim/events.log"; }
$(sed -n '/^start()/,/^}/p' "$patch_root/etc/init.d/dnsmasq" | sed "s#/usr/lib/gateway-failover#$LIB#g")
$(sed -n '/^stop()/,/^}/p' "$patch_root/etc/init.d/dnsmasq" | sed "s#/usr/lib/gateway-failover#$LIB#g")
$(sed -n '/^restart()/,/^}/p' "$patch_root/etc/init.d/dnsmasq" | sed "s#/usr/lib/gateway-failover#$LIB#g")
case "\$action" in
    start) start ;;
    stop) stop ;;
    restart) restart ;;
esac
EOF
: > "$sim/events.log"
sh "$sim/run_dnsmasq_init.sh" start
sh "$sim/run_dnsmasq_init.sh" restart
! grep -Fq "STARTED" "$sim/events.log"
! grep -Fq "SCAN_CALLED" "$sim/events.log"
sh "$sim/run_dnsmasq_init.sh" stop
grep -Fq "STOPPED:/usr/sbin/dnsmasq" "$sim/events.log"

# Test patched 01-ipv6 exits 0 immediately in l2-only
sed -e "s#/usr/lib/gateway-failover#$LIB#g" "$patch_root/etc/hotplug.d/iface/01-ipv6" > "$sim/01-ipv6.sh"
sed -i 's/^include \/lib\/network$/echo REACHED_HOTPLUG_BODY/' "$sim/01-ipv6.sh"
out=$(sh "$sim/01-ipv6.sh")
[ -z "$out" ]

# 3. Diagnostic refusal messages in board-qualification (with mocked /proc + PATH)
diag_root="$tmp/diag"
mkdir -p "$diag_root/bin" "$diag_root/lib"
cp "$LIB/"* "$diag_root/lib/" 2>/dev/null || true
cp -r "$LIB/led-shim" "$diag_root/lib/"
cat > "$d/board.conf" <<'BOARD'
control_vid=99
control_ip=192.168.250.1
peer_ip=192.168.250.2
firmware_sha256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
BOARD
cat > "$d/platform.conf" <<'PLAT'
wan_ip=192.168.0.250
wan_prefix=24
upstream_gateway=192.168.0.1
primary_wan_observed=192.168.0.21
primary_dhcp_start=172.24.0.100
primary_dhcp_end=172.24.0.249
dhcp_start=172.24.0.60
dhcp_end=172.24.0.89
dns1=1.1.1.1
dns2=8.8.8.8
legacy_dns_alias=none
PLAT

# Test diagnostics output fields without requiring real /proc/modules or ip mutations
(
    export PATH="$diag_root/bin:$PATH"
    export GF_LIB_ROOT="$diag_root/lib"
    # Provide stub shims for ip/cat only inside a sub-check on native_off via helper script
    cat > "$diag_root/check_native.sh" <<'EOF'
#!/bin/sh
set -eu
LIB="$GF_LIB_ROOT"
DATA="$GF_DATA_ROOT/gateway-failover"
. "$LIB/core.sh"
. "$LIB/control-profile.sh"
. "$LIB/platform-l3.sh"
. "$LIB/native-l3-boot.sh"
reject() { echo "board qualification: $*" >&2; return 1; }
gf_l3_dns_pid() { return 1; }
offload_off() { return 0; }
EOF
    sed -n '/^native_off()/,/^}/p' "$LIB/board-qualification" | \
        sed -e "s|/proc/\\[0-9\\]\\*/comm|$GF_RUN_ROOT/fakeproc/[0-9]*/comm|g" \
            -e "s|\${f#/proc/}|\${f#$GF_RUN_ROOT/fakeproc/}|g" >> "$diag_root/check_native.sh"
    cat >> "$diag_root/check_native.sh" <<'EOF'
mkdir -p "$GF_RUN_ROOT/fakeproc/1960"
printf '1\n' > "$GF_RUN_ROOT/fake_fwd6"
printf 'dnsmasq\n' > "$GF_RUN_ROOT/fakeproc/1960/comm"
cat() {
    case "$1" in
        /proc/sys/net/ipv6/conf/all/forwarding) command cat "$GF_RUN_ROOT/fake_fwd6";;
        *) command cat "$@";;
    esac
}
# Test ipv6 forwarding=1 diagnostic
if native_off 2>"$GF_RUN_ROOT/diag.err"; then exit 1; fi
grep -Fq "ipv6 all.forwarding=1" "$GF_RUN_ROOT/diag.err"
# Test unauthorized dnsmasq diagnostic
printf '0\n' > "$GF_RUN_ROOT/fake_fwd6"
if native_off 2>"$GF_RUN_ROOT/diag.err"; then exit 1; fi
grep -Fq "unauthorized dnsmasq process running (pid=1960)" "$GF_RUN_ROOT/diag.err"
EOF
    sh "$diag_root/check_native.sh"
)

# Verify diagnostics prints offload_boot and native_l3_boot fields
printf 'mode=software-only\n' > "$d/offload-boot.conf"
printf 'mode=l2-only\n' > "$d/native-l3-boot.conf"
cat > "$diag_root/bin/ip" <<'MOCKIP'
#!/bin/sh
exit 1
MOCKIP
chmod 0755 "$diag_root/bin/ip"
diag_out=$(PATH="$diag_root/bin:$PATH" "$LIB/board-qualification" diagnostics 2>/dev/null)
printf '%s\n' "$diag_out" | grep -Fxq "offload_boot=software-only"
printf '%s\n' "$diag_out" | grep -Fxq "native_l3_boot=l2-only"

echo 'OK: native-l3-boot policy, patched monit/sysctl/dnsmasq/ipv6 guards, and gate diagnostics'
