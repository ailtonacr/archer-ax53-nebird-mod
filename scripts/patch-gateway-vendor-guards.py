#!/usr/bin/env python3
"""Install exact-anchor guards in the extracted vendor root, not the Git stock snapshot."""
from pathlib import Path
import sys

root = Path(sys.argv[1])
marker = "# AX53_GATEWAY_VENDOR_GUARD_V1"
source = '. /usr/lib/gateway-failover/vendor-guard.sh'
guard = 'ax53_vendor_allowed || { logger -t ax53-switch "vendor writer blocked by gateway policy"; return 1; }'
exitguard = 'ax53_vendor_vlan_allowed || { lock -u /var/run/switch-set.lock; logger -t ax53-switch "vendor VLAN writer blocked"; exit 1; }'

planned = {}

def patch(path, edits):
    target = root / path
    text = planned.get(target, target.read_text())
    for anchor, replacement in edits:
        if replacement in text:
            continue
        if text.count(anchor) != 1:
            raise SystemExit("vendor guard anchor mismatch: " + path + ": " + repr(anchor))
        text = text.replace(anchor, replacement, 1)
    planned[target] = text

# This hook is called directly by IPTV as well as via hotplug-call.
# Do not run custom apply from here: it would nest the vendor lock.
# Block unguarded stock switch callers fast BEFORE blocking on switch-set.lock,
# while preserving the post-lock check for disabled/observe race safety.
pre_lock_vlan_guard = marker + "\n" + source + '\nax53_vendor_vlan_allowed || { logger -t ax53-switch "vendor VLAN writer blocked pre-lock"; exit 1; }\n'
patch("etc/hotplug.d/switch/65-iptv", [
    ("lock /var/run/switch-set.lock\n", pre_lock_vlan_guard + "lock /var/run/switch-set.lock\n" + marker + "\n" + source + "\n" + exitguard + "\n"),
    ("lock -u /var/run/switch-set.lock\t\n", "lock -u /var/run/switch-set.lock\t\n# AX53_REAPPLY_AFTER_VENDOR_UNLOCK\n/etc/hotplug.d/switch/99-managed-switch vendor-reapply || logger -t ax53-switch 'managed reapply requires attention'\n"),
])
vlan_guard = guard.replace("ax53_vendor_allowed", "ax53_vendor_vlan_allowed")
# Block the other observed entrypoints before mutation. These guards are not
# proof that all proprietary writers are covered; auto is still gated.
patch("etc/init.d/switch", [
    ("\nstart() {\n", "\nstart() {\n    " + marker + "\n    " + source + "\n    " + vlan_guard + "\n"),
    ("\nstop() {\n", "\nstop() {\n    " + marker + "\n    " + source + "\n    " + vlan_guard + "\n"),
])
patch("lib/iptv/iptv_core.sh", [
    (name + "()\n{\n", name + "()\n{\n    " + marker + "\n    " + source + "\n    " + vlan_guard + "\n")
    for name in ("iptv_start", "iptv_stop", "iptv_restart")
])

# Guard direct stock VLAN helpers as well as public service entrypoints.
patch("lib/iptv/iptv_arch.sh", [
    (name + "()\n{\n", name + "()\n{\n    " + marker + "\n    " + source + "\n    " + vlan_guard + "\n")
    for name in ("clear_switch_vlan", "set_switch_vlan")
])

# Native L3 writers observed in the stock snapshot. Guard the public init
# entrypoints, plus asynchronous iface callbacks, before they mutate state.
# This does not claim all binary/in-flight writers are covered. Qualification
# must independently prove quiescence and exact state before auto can run.
native_services = {
    "firewall": ("start", "stop", "restart", "reload"),
    "nat": ("start", "stop", "restart", "reload"),
    "network": ("start", "stop", "restart", "reload", "shutdown"),
    "networkx": ("boot", "start", "stop"),
    "dnsmasq": ("start", "stop", "restart"),
    "radvd": ("start", "stop"),
    "dhcp6s": ("start", "stop"),
    "qca-nss-ecm": ("start", "stop"),
    "shortcut-fe": ("start", "stop"),
    # This service sources core.sh -> core_phy.sh and directly programs
    # accept-frame type, port parameters and link state during boot/restart.
    "phyport": ("start", "stop", "restart", "reload"),
}
offload_source = '. /usr/lib/gateway-failover/offload-boot.sh'
offload_gate = offload_source + ' && gf_offload_stock_allowed'
offload_start_guard = 'if ! { ' + offload_gate + '; }; then return 0; fi # AX53_OFFLOAD_BOOT_POLICY'
native_l3_marker = "# AX53_NATIVE_L3_BOOT_POLICY"
native_l3_source = '. /usr/lib/gateway-failover/native-l3-boot.sh'
native_l3_gate = native_l3_source + ' && gf_native_l3_stock_allowed'
native_l3_start_guard = 'if ! { ' + native_l3_gate + '; }; then return 0; fi ' + native_l3_marker
for service, methods in native_services.items():
    service_guard = vlan_guard if service == "phyport" else guard
    edits = []
    for name in methods:
        extra = ""
        if name == "start" and service in ("qca-nss-ecm", "shortcut-fe"):
            extra = offload_start_guard + "\n    "
        elif name in ("start", "restart") and service in ("dnsmasq", "radvd", "dhcp6s"):
            extra = native_l3_start_guard + "\n    "
        elif service == "phyport" and name in ("start", "restart", "reload"):
            extra = ('[ ! -e /tp_data/managed-switch/transition.pending ] && '
                     '[ ! -L /tp_data/managed-switch/transition.pending ] || return 1 # AX53_PHY_BOOT_FENCE'
                     "\n    ")
        edits.append(("\n" + name + "() {\n", "\n" + name + "() {\n    " + marker + "\n    " +
                      extra + source + "\n    " + service_guard + "\n"))
    patch("etc/init.d/" + service, edits)
# Separate base Linux interface creation (netifd) from gateway service
# activation during an armed FAILOVER/interrupted cold boot. Runtime
# network start/stop/restart/reload/shutdown and all hotplugs stay blocked.
patch("etc/init.d/network", [
    ("\nstart() {\n",
     "\nboot() {\n"
     "    # AX53_FALLBACK_NETIFD_BOOT_V1\n"
     "    " + source + "\n"
     "    if ax53_vendor_allowed; then\n"
     "        start\n"
     "        return $?\n"
     "    fi\n"
     "    ax53_vendor_fallback_netifd_boot_allowed || { logger -t ax53-switch \"vendor network boot blocked by gateway policy\"; return 1; }\n"
     "    [ -z \"$(pidof netifd 2>/dev/null)\" ] || return 0\n"
     "    [ -e /proc/sys/kernel/core_pattern ] && {\n"
     "        ulimit -c unlimited\n"
     "        echo '/tmp/%e.%p.%s.%t.core' > /proc/sys/kernel/core_pattern\n"
     "    }\n"
     "    service_start /sbin/netifd\n"
     "}\n\nstart() {\n"),
])
# Preserve runtime PHY start/stop guards. Only rcS boot requires the
# managed-switch completion receipt. Factory mode remains stock.
patch("etc/init.d/phyport", [
    ("\nstart() {\n", "\nEXTRA_COMMANDS=owned_boot\n"
     "owned_boot() {\n"
     "    . /usr/lib/gateway-failover/process-lock.sh || return 1\n"
     "    . /usr/lib/gateway-failover/vendor-guard.sh || return 1\n"
     "    gf_lock_owned_by_ancestor /var/run/ax53-network.lock || return 1\n"
     "    [ -f /var/run/gateway-failover.arm.pending ] && [ ! -L /var/run/gateway-failover.arm.pending ] || return 1\n"
     "    [ \"$(cat /var/run/gateway-failover.arm.pending)\" = \"$(cat /var/run/ax53-network.lock/owner)\" ] || return 1\n"
     "    ax53_vendor_quiescent || return 1\n"
     "    if gf_journal_normal_or_absent /tp_data/gateway-failover/journal; then\n"
     "        /usr/lib/gateway-failover/board-qualification preflight-local || return 1\n"
     "    else\n"
     "        /usr/lib/gateway-failover/board-qualification preflight || return 1\n"
     "    fi\n"
     "    . /lib/switch/core.sh\n"
     "    setup_ports\n"
     "}\n\nboot() {\n"
     "    . /usr/lib/gateway-failover/vendor-guard.sh || return 1\n"
     "    local managed ready current\n"
     "    managed=$(ax53_vendor_managed_state) || return 1\n"
     "    if [ \"$managed\" = active ]; then\n"
     "        . /usr/lib/gateway-failover/process-lock.sh || return 1\n"
     "        ready=$(gf_boot_id_read /var/run/ax53-managed-switch.boot-ready) || return 1\n"
     "        current=$(gf_boot_id_current) || return 1\n"
     "        [ \"$ready\" = \"$current\" ] || return 1\n"
     "        /usr/sbin/ax53-failover boot-control || return 1\n"
     "        if [ -f /tp_data/gateway-failover/vid1.owner ]; then\n"
     "            /usr/sbin/ax53-failover boot-phy\n"
     "            return $?\n"
     "        fi\n"
     "    fi\n"
     "    start || return 1\n"
     "    if [ \"$managed\" = active ]; then\n"
     "        gf_boot_id_record /var/run/ax53-phy.boot-ready || return 1\n"
     "    fi\n"
     "}\n\nstart() {\n"),
])
# The stock helper previously logged success even after a failed write.
# Propagate the three mandatory PHY/CPU setup errors to the boot controller.
core_phy_owned_boot_or_vlan = (
    "\t" + marker + "\n\t" + source + "\n"
    "\tif ! ax53_vendor_vlan_allowed; then\n"
    "\t\t. /usr/lib/gateway-failover/process-lock.sh || return 1\n"
    "\t\tgf_lock_owned_by_ancestor /var/run/ax53-network.lock || return 1\n"
    "\t\t[ -f /var/run/gateway-failover.arm.pending ] && [ ! -L /var/run/gateway-failover.arm.pending ] || return 1\n"
    "\t\t[ \"$(cat /var/run/gateway-failover.arm.pending)\" = \"$(cat /var/run/ax53-network.lock/owner)\" ] || return 1\n"
    "\tfi\n"
)
core_phy_vlan_guard = "\t" + marker + "\n\t" + source + "\n\t" + vlan_guard + "\n"
patch("lib/switch/core_phy.sh", [
    ("link_down_all_ports () {\n", "link_down_all_ports () {\n" + core_phy_vlan_guard),
    ("link_up_all_ports () {\n", "link_up_all_ports () {\n" + core_phy_owned_boot_or_vlan),
    ("set_port_duplex () {\t#\t<port> <rate> <duplex> <auto>\n",
     "set_port_duplex () {\t#\t<port> <rate> <duplex> <auto>\n" + core_phy_vlan_guard),
    ("echo 1 > /proc/driver/rtl8367s/sgmii\n",
     "echo 1 > /proc/driver/rtl8367s/sgmii || return 1\n"),
    ("echo ptype set $CPU_PORTS 1 > /proc/driver/rtl8367s/port\n",
     "echo ptype set $CPU_PORTS 1 > /proc/driver/rtl8367s/port || return 1\n"),
    ("echo linkup 1 > /proc/driver/rtl8367s/phy\n",
     "echo linkup 1 > /proc/driver/rtl8367s/phy || return 1\n"),
])
# Exactly the stock autoload list and service helper paths observed in the
# original ROM. Keep all other module entries, including Wi-Fi/NSS drivers.
boot_load = 'load_modules "$(ls /etc/modules.d/* | grep -v -e 33-qca-wifi-* -e button-poll)"'
patch("etc/init.d/boot", [
    ('\t' + boot_load,
     '\tif ' + offload_gate + '; then # AX53_OFFLOAD_BOOT_POLICY\n\t\t' + boot_load +
     '\n\telse\n\t\t' + boot_load.replace('-e button-poll)', "-e button-poll -e '^/etc/modules.d/53-shortcut-fe$')") +
     '\n\tfi'),
])
for service, helpers in (("qca-nss-ecm", ("load_sfe", "load_ecm")), ("shortcut-fe", ("load_sfe_cm",))):
    patch("etc/init.d/" + service, [
        ("\n" + name + "() {\n", "\n" + name + "() {\n    " + offload_start_guard + "\n")
        for name in helpers
    ])
patch("etc/rc.d/S90nf-shortcut", [
    ("\nstart() {\n", "\nstart() {\n\t" + marker + "\n\t" + offload_start_guard + "\n\t" + source + "\n\t" + guard + "\n"),
])
patch("usr/sbin/monit", [
    ("\tlocal pid_file=$3\n",
     "\tlocal pid_file=$3\n\tcase \"$proc_name:$init_file\" in dnsmasq:*|*:dnsmasq|radvd:*|*:radvd|dhcp6s:*|*:dhcp6s)\n\t\tif ! { " + native_l3_gate + "; }; then return 0; fi " + native_l3_marker + "\n\t\t;;\n\tesac\n"),
])
patch("etc/init.d/sysctl", [
    ("\t\tdone\n}",
     "\t\tdone\n\tif ! { " + native_l3_gate + "; }; then " + native_l3_marker + "\n\t\tprintf '0\\n' > /proc/sys/net/ipv4/ip_forward\n\t\tprintf '0\\n' > /proc/sys/net/ipv6/conf/all/forwarding\n\t\tprintf '0\\n' > /proc/sys/net/ipv6/conf/default/forwarding\n\tfi\n}"),
])
iface_guard = 'ax53_vendor_allowed || { logger -t ax53-switch "vendor L3 callback blocked"; exit 1; }'
for hook in ("20-firewall", "20-nat", "01-ipv6", "03-lanv6", "08-switch_lut", "25-dnsproxy", "99-set_vlanid"):
    path = "etc/hotplug.d/iface/" + hook
    # A Wi-Fi VLAN reconfiguration or LUT rewrite may alter switch state.
    selected_guard = iface_guard.replace("ax53_vendor_allowed", "ax53_vendor_vlan_allowed") if hook in ("08-switch_lut", "99-set_vlanid") else iface_guard
    ipv6_l3_guard = ('if ! { ' + native_l3_gate + '; }; then exit 0; fi ' + native_l3_marker + '\n') if hook in ("01-ipv6", "03-lanv6", "25-dnsproxy") else ''
    patch(path, [("#!/bin/sh\n", "#!/bin/sh\n" + marker + "\n" + source + "\n" + selected_guard + "\n" + ipv6_l3_guard)])
# Preserve factory asynchronous behavior; in a managed profile retain the
# lease for the synchronous wifi command. Its internal descendants still
# require separate qualification.
patch("etc/hotplug.d/iface/99-set_vlanid", [
    ("/sbin/wifi vlan &", "ax53_vendor_callback vlan /sbin/wifi vlan || exit 1 # AX53_SYNC_MANAGED_WIFI")
])
# Direct stock helpers write RTL8367S port/PVID-related state outside the
# guarded switch init service. Guard their own entrypoints as well, so an
# already-running UI/hotplug invocation is leased and a new one is refused
# during owned transitions or an explicit writer freeze.
for path in (
    "sbin/giga_lite",
    "sbin/jumbo_frame",
    "sbin/switch_link_up",
    "sbin/switch_link_down",
    "sbin/portset",
    "usr/sbin/port_flow_control",
):
    patch(path, [
        ("#!/bin/sh\n", "#!/bin/sh\n" + marker + "\n" + source +
         '\nax53_vendor_vlan_allowed || { logger -t ax53-switch "direct RTL8367S helper blocked"; exit 1; }\n')
    ])
patch("sbin/portspeed", [
    ("\n. /lib/switch/core_phy.sh\n",
     "\n" + marker + "\n" + source +
     '\nax53_vendor_vlan_allowed || { logger -t ax53-switch "direct RTL8367S portspeed blocked"; exit 1; }\n\n. /lib/switch/core_phy.sh\n')
])
patch("etc/hotplug.d/iface/65-iptv", [
    ("#!/bin/sh\n\n[ \"$DEVICE\" == \"lo\" ] && exit 0\n",
     "#!/bin/sh\n" + marker + "\n" + source +
     '\nax53_vendor_vlan_allowed || { logger -t ax53-switch "vendor iface IPTV blocked"; exit 1; }\n\n[ "$DEVICE" == "lo" ] && exit 0\n')
])
for path, anchor in (
    ("etc/hotplug.d/iface/20-firewall", 'fw_configure_interface "$INTERFACE" add "$DEVICE" &'),
    ("etc/hotplug.d/iface/20-nat", 'nat_event network "$INTERFACE" ifup "$DEVICE" &'),
):
    patch(path, [(anchor, "ax53_vendor_callback l3 " + anchor[:-2] + " || exit 1 # AX53_SYNC_VENDOR_CALLBACK")])
# MSCS is a real ECM holder on AX53. The stock Wi-Fi setup directly
# changes its classifier and loads/unloads qca-nss-mscs. Guard just these
# optional QoS blocks, not the remaining AP configuration or radio setup.
# The normal stock path is unchanged whenever the writer policy allows it.
wifi_source = offload_gate + ' && ' + source
patch("lib/wifi/tplink.sh", [
    ('\t\t\t### config mscs\n\t\t\tif [ "$wireless_qos_support" = "yes" ]; then',
     '\t\t\t### config mscs\n\t\t\tif [ "$wireless_qos_support" = "yes" ] && { '+wifi_source+' && ax53_vendor_allowed; }; then # AX53_MSCS_WRITER_GUARD'),
])
# The alternate QCA configuration path has two independent module loads
# plus per-VIF knobs. Keep the guard around the complete contiguous block.
qca_mscs = (
    '\t\tconfig_get hlos_tidoverride "$vif" hlos_tidoverride\n'
    '\t\tif [ "$hlos_tidoverride" -eq 1 ]; then\n'
    '\t\t\tinsmod qca-nss-mscs\n'
    '\t\tfi\n\n'
    '\t\t[ -n "$hlos_tidoverride" ] && "$device_if" "$ifname" hlos_tidoverride "$hlos_tidoverride"\n\n'
    '\t\tconfig_get mscs "$vif" mscs 0\n'
    '\t\tif [ "$mscs" -eq 1 ]; then\n'
    '\t\t\tinsmod qca-nss-mscs\n'
    '\t\tfi\n'
    '\t\t[ -n "$mscs" ] && "$device_if" "$ifname" mscs "$mscs"'
)
patch("lib/wifi/qcawificfg80211.sh", [
    (qca_mscs, '\t\tif '+wifi_source+' && ax53_vendor_allowed; then # AX53_MSCS_WRITER_GUARD\n'+qca_mscs+'\n\t\tfi'),
])

# A private PATH for this daemon alone. No replacement of stock ledcli.
# Without an explicit policy and a fresh qualified observation, pass through.
patch("etc/init.d/switch_led", [
    ('\tservice_start /usr/bin/switch_led',
     '\t(export PATH=/usr/lib/gateway-failover/led-shim:$PATH; service_start /usr/bin/switch_led) # AX53_WAN_LED_BRIDGE'),
])

# Native WAN DHCPv4/DHCPv6 client ownership guards: prevent stock netifd
# proto handlers and udhcpc/dhcp6c callbacks from claiming eth1.4094 or
# installing default routes/DNS when managed-switch or l2-only is active.
# Stock router mode (managed inactive + native-l3 stock) is preserved.
wan_dhcp_guard = (
    'if ! { ' + native_l3_gate + '; } || ! { ' + source +
    ' && [ "$(ax53_vendor_managed_state)" = inactive ]; }; then # AX53_WAN_DHCP_OWNERSHIP_GUARD\n'
)
patch("lib/netifd/proto/dhcp.sh", [
    ("\tlocal config=\"$1\"\n\tlocal iface=\"$2\"\n",
     "\tlocal config=\"$1\"\n\tlocal iface=\"$2\"\n\t" + wan_dhcp_guard +
     "\t\tproto_block_restart \"$config\"\n\t\treturn 0\n\tfi\n"),
])
patch("lib/netifd/dhcp.script", [
    ("[ -z \"$1\" ] && echo \"Error: should be run by udhcpc\" && exit 1\n",
     "[ -z \"$1\" ] && echo \"Error: should be run by udhcpc\" && exit 1\n" +
     wan_dhcp_guard + "\texit 0\nfi\n"),
])
patch("usr/share/udhcpc/default.script", [
    ("[ -z \"$1\" ] && echo \"Error: should be run by udhcpc\" && exit 1\n",
     "[ -z \"$1\" ] && echo \"Error: should be run by udhcpc\" && exit 1\n" +
     wan_dhcp_guard + "\texit 0\nfi\n"),
])
patch("lib/netifd/proto/dhcp6c.sh", [
    ("\t[ \"$mode\" = \"ap\" ] && exit 0\n",
     "\t[ \"$mode\" = \"ap\" ] && exit 0\n\t" + wan_dhcp_guard + "\t\texit 0\n\tfi\n"),
])
patch("lib/netifd/dhcp6c.script", [
    ("#!/bin/sh\n", "#!/bin/sh\n" + wan_dhcp_guard + "\texit 0\nfi\n"),
])

for target, text in planned.items():
    target.write_text(text)
