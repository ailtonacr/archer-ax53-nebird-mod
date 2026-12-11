# Bind lab and automatic authorization to the exact implementation and
# qualified runtime, not only the operator's network configuration.
# No key material is read or emitted. Caller holds the network lock.
gf_commission_paths() {
    local data="$1" lib="$2" root="$3" name
    # Bind commissioning to the qualified runtime implementation and guarded
    # stock writer entrypoints — NOT to board.conf or platform.conf (so WAN IP,
    # DHCP mode, DNS, or gateway changes do not force full lab re-commissioning).
    printf '%s\n' "$data/../managed-switch/config"
    for name in board-adapter qualified-platform board-qualification rtl-readback rtl-ownership rtl-readback.awk rtl-getter-probe rtl-full-diagnostic rtl-vlan-batch.awk rtl-snapshot.awk rtl-getter.awk rtl-log-delta.awk control-profile.sh control-contract.sh gf-health health-client.sh telemetry.sh core.sh layout.sh rtl8367s.sh vid1-transition.sh transition.sh vendor-guard.sh platform-l3.sh primary-probe.sh process-lock.sh transaction-profile.sh offload-policy.sh offload-boot.sh offload-ecm.sh native-l3-boot.sh wan-led-bridge.sh led-shim/ledcli managed-profile.sh commission-profile.sh disarmed-boot.sh control-autostart.sh wan-dhcp.script; do
        printf '%s\n' "$lib/$name"
    done
    for name in etc/partition_config/soft-version etc/managed-switch-build \
        usr/lib/managed-switch/rtl-readback usr/lib/managed-switch/rtl-log.awk \
        usr/sbin/ax53-failover usr/sbin/ax53-switch \
        usr/bin/timeout usr/share/licenses/ax53-timeout/receipt.json \
        usr/share/licenses/ax53-timeout/COPYING \
        lib/modules/4.4.60/qca-ssdk.ko lib/modules/4.4.60/ecm.ko bin/busybox usr/bin/flock \
        usr/sbin/ip usr/sbin/dnsmasq usr/sbin/xtables-multi usr/sbin/monit usr/sbin/conntrack sbin/netifd \
        etc/init.d/gateway-failover etc/init.d/managed-switch etc/init.d/ax53-control-recovery etc/inittab \
        etc/init.d/switch etc/init.d/firewall etc/init.d/nat etc/init.d/network \
        etc/init.d/networkx etc/init.d/dnsmasq etc/init.d/radvd etc/init.d/dhcp6s etc/init.d/phyport lib/switch/core_phy.sh lib/switch/core.sh \
        etc/init.d/sysctl etc/init.d/boot etc/init.d/switch_led usr/bin/switch_led usr/bin/ledcli etc/config/ledctrl lib/functions/service.sh etc/modules.d/53-shortcut-fe etc/init.d/qca-nss-ecm etc/init.d/shortcut-fe etc/rc.d/S90nf-shortcut lib/iptv/iptv_core.sh lib/iptv/iptv_arch.sh lib/wifi/tplink.sh lib/wifi/qcawificfg80211.sh \
        sbin/giga_lite sbin/jumbo_frame sbin/switch_link_up sbin/switch_link_down sbin/portset sbin/portspeed \
        usr/sbin/port_flow_control \
        etc/hotplug.d/switch/65-iptv etc/hotplug.d/switch/99-managed-switch \
        etc/hotplug.d/iface/20-firewall etc/hotplug.d/iface/20-nat etc/hotplug.d/iface/65-iptv \
        etc/hotplug.d/iface/01-ipv6 etc/hotplug.d/iface/03-lanv6 \
        etc/hotplug.d/iface/08-switch_lut etc/hotplug.d/iface/25-dnsproxy etc/hotplug.d/iface/99-set_vlanid \
        lib/netifd/proto/dhcp.sh lib/netifd/dhcp.script usr/share/udhcpc/default.script \
        lib/netifd/proto/dhcp6c.sh lib/netifd/dhcp6c.script; do
        printf '%s\n' "$root/$name"
    done
}
gf_commission_digest() (
    local list digest policy native_l3_policy path hashes
    policy=$(gf_offload_boot_read "$1/offload-boot.conf") || return 1
    native_l3_policy=$(gf_native_l3_boot_read "$1/native-l3-boot.conf") || return 1
    list=$(gf_commission_paths "$1" "$2" "$3") || return 1
    set --
    while IFS= read -r path; do
        [ -f "$path" ] && [ ! -L "$path" ] && [ -s "$path" ] || return 1
        set -- "$@" "$path"
    done <<EOF
$list
EOF
    [ "$#" -gt 0 ] || return 1
    # Check the producer status before hashing its output. On shells without
    # pipefail, a streaming pipeline can otherwise attest a partial manifest.
    # Preserve the V9 byte representation and the existing receipt format.
    hashes=$(sha256sum "$@") || return 1
    printf '%s\n' "$hashes" | LC_ALL=C awk -v expected="$#" '
        NF<2 || length($1)!=64 || $1~/[^0-9a-f]/ {bad=1}
        END {exit !(NR==expected&&!bad)}' || return 1
    digest=$(printf '%s\n' AX53-COMMISSION-V9 "offload_boot=$policy" \
        "native_l3_boot=$native_l3_policy" "$hashes" | sha256sum) || return 1
    digest=${digest%% *}
    case "$digest" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#digest}" -eq 64 ] || return 1
    printf '%s\n' "$digest"
)
gf_commission_receipt_read() {
    local f="$1" v size
    [ -f "$f" ] && [ ! -L "$f" ] || return 1
    size=$(wc -c < "$f") || return 1
    [ "$size" -eq 65 ] || return 1
    IFS= read -r v < "$f" || return 1
    case "$v" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#v}" -eq 64 ] || return 1
    printf '%s\n' "$v"
}
gf_commission_receipt_write() (
    umask 077
    local file="$1" token="$2"
    tmp=""
    case "$token" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#token}" -eq 64 ] || return 1
    [ ! -L "$file" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } || return 1
    tmp=$(mktemp "$file.tmp.XXXXXX") || return 1
    trap 'rm -f "${tmp:-}"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "$token" > "$tmp" &&
        if command -v gf_durable_install >/dev/null 2>&1; then gf_durable_install "$tmp" "$file"; else sync && mv "$tmp" "$file" && sync; fi && {
        tmp=""
        trap - EXIT HUP INT TERM
        [ "$(gf_commission_receipt_read "$file")" = "$token" ]
    }
)
