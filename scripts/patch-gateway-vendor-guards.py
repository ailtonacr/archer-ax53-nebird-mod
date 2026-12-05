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
patch("etc/hotplug.d/switch/65-iptv", [
    ("lock /var/run/switch-set.lock\n", "lock /var/run/switch-set.lock\n" + marker + "\n" + source + "\n" + exitguard + "\n"),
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
}
for service, methods in native_services.items():
    patch("etc/init.d/" + service, [
        ("\n" + name + "() {\n", "\n" + name + "() {\n    " + marker + "\n    " + source + "\n    " + guard + "\n")
        for name in methods
    ])
iface_guard = 'ax53_vendor_allowed || { logger -t ax53-switch "vendor L3 callback blocked"; exit 1; }'
for hook in ("20-firewall", "20-nat", "01-ipv6", "03-lanv6"):
    path = "etc/hotplug.d/iface/" + hook
    # Anchor at the shebang (unique in these tracked scripts).
    patch(path, [("#!/bin/sh\n", "#!/bin/sh\n" + marker + "\n" + source + "\n" + iface_guard + "\n")])
for path, anchor in (
    ("etc/hotplug.d/iface/20-firewall", 'fw_configure_interface "$INTERFACE" add "$DEVICE" &'),
    ("etc/hotplug.d/iface/20-nat", 'nat_event network "$INTERFACE" ifup "$DEVICE" &'),
):
    patch(path, [(anchor, anchor[:-2] + " # AX53_SYNC_VENDOR_CALLBACK")])
for target, text in planned.items():
    target.write_text(text)
