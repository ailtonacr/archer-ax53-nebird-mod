#!/bin/sh
set -eu

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail(){ echo "FAIL: $*" >&2; exit 1; }

mods="$(find mods -maxdepth 1 -type f -name '[0-9][0-9][0-9]-*.sh' -printf '%f\n' | sort)"
expected="011-devssh.sh
020-managed-switch.sh"
[ "$mods" = "$expected" ] || { echo "$mods" >&2; fail "branch must contain only SSH and managed-switch mods"; }

command -v python3 >/dev/null 2>&1 || fail "python3 is required"
command -v node >/dev/null 2>&1 || fail "node is required to validate SPA module/bundle"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT INT TERM
fake_root="$tmp/rootfs"
mkdir -p "$fake_root/etc/rc.d" "$fake_root/etc/dropbear" "$fake_root/www/webpages/js" "$fake_root/etc/init.d" "$fake_root/etc/hotplug.d/switch" "$fake_root/etc/hotplug.d/iface" "$fake_root/lib/iptv" "$fake_root/lib/wifi" "$fake_root/lib/switch" "$fake_root/lib/netifd/proto" "$fake_root/usr/share/udhcpc" "$fake_root/sbin" "$fake_root/usr/sbin"
# Exact stock files are copied as inert fixtures; no vendor code is executed.
for f in etc/inittab etc/init.d/boot etc/init.d/switch_led etc/init.d/switch etc/hotplug.d/switch/65-iptv lib/iptv/iptv_core.sh lib/iptv/iptv_arch.sh \
    etc/init.d/firewall etc/init.d/nat etc/init.d/network etc/init.d/networkx \
    etc/init.d/dnsmasq etc/init.d/radvd etc/init.d/dhcp6s etc/init.d/qca-nss-ecm etc/init.d/shortcut-fe etc/rc.d/S90nf-shortcut etc/init.d/phyport etc/init.d/sysctl lib/switch/core_phy.sh \
    etc/hotplug.d/iface/08-switch_lut etc/hotplug.d/iface/25-dnsproxy etc/hotplug.d/iface/99-set_vlanid \
    lib/netifd/proto/dhcp.sh lib/netifd/dhcp.script usr/share/udhcpc/default.script \
    lib/netifd/proto/dhcp6c.sh lib/netifd/dhcp6c.script \
    etc/hotplug.d/iface/20-firewall etc/hotplug.d/iface/20-nat etc/hotplug.d/iface/65-iptv \
    etc/hotplug.d/iface/01-ipv6 etc/hotplug.d/iface/03-lanv6 \
    sbin/giga_lite sbin/jumbo_frame sbin/switch_link_up sbin/switch_link_down sbin/portset sbin/portspeed \
    usr/sbin/port_flow_control usr/sbin/monit lib/wifi/tplink.sh lib/wifi/qcawificfg80211.sh; do
    cp "rootfs/$f" "$fake_root/$f"
done

# Minimal syntactically-valid fixture containing the stock contracts observed on
# hardware in index-D26yCMJF.js.gz:
# - route declarations live in `k` and end immediately before class H;
# - navConfig builds a visible menu by filtering the selected stock menu tree.
python3 - "$fake_root/www/webpages/js/index-D26yCMJF.js.gz" <<'PY'
import gzip, sys
text = r'''const C=(e)=>e;
const k=[{name:"networkStatus",path:"networkStatus",component:()=>C((()=>import("./status.js")),[],import.meta.url)},{name:"lanAdv",path:"lanAdv",component:()=>C((()=>import("./lan.js")),[],import.meta.url)},{name:"iptvAdv",path:"iptvAdv",component:()=>C((()=>import("./iptv.js")),[],import.meta.url)}];class H{static getTopMenuInfo(e,t){return e.find((({key:e})=>e===t))}static getExcludedMenu(e,t){return e}}
const de=t("navConfig",(()=>{const{setting:e,deviceConfig:t}=o(T()),{currentDialType:n,mode:r}=o(ie()),a=i((()=>{const t=O.base,n=e.value.region.toLowerCase();if(0===n.length)return t;const i=O[n];return i?{...t,...i}:t})),s=i((()=>{const e=t.value.supportOperationMode[0];return a.value[r.value]||a.value[e]||[]})),u=i((()=>{const e=[...t.value.hiddenFunction.modules,...oe.getToHideModules(n.value),...le.getHideMenus()];return H.getExcludedMenu(s.value,e)}));return{modeMenu:s,menu:u}}));
'''
with gzip.GzipFile(sys.argv[1], "wb", mtime=0) as gz:
    gz.write(text.encode())
PY

ssh-keygen -q -t ecdsa -b 256 -N '' -f "$tmp/test-key"
if DEVSSH_AUTHORIZED_KEY_FILE= ROOTFS_DIR="$fake_root" bash -e mods/011-devssh.sh >/dev/null 2>&1; then fail "build accepted missing operator key"; fi
printf 'not a public key\n' > "$tmp/invalid.pub"
if DEVSSH_AUTHORIZED_KEY_FILE="$tmp/invalid.pub" ROOTFS_DIR="$fake_root" bash -e mods/011-devssh.sh >/dev/null 2>&1; then fail "build accepted invalid key"; fi
DEVSSH_AUTHORIZED_KEY_FILE="$tmp/test-key.pub" ROOTFS_DIR="$fake_root" bash -e mods/011-devssh.sh >/dev/null
cmp -s "$tmp/test-key.pub" "$fake_root/etc/dropbear/authorized_keys" || fail "wrong operator key packaged"
grep -Fq 'HOSTKEY_DIR=/tp_data/devssh' "$fake_root/etc/init.d/devssh" || fail "volatile host identity"
if grep -q 'stat -c' "$fake_root/etc/init.d/devssh"; then fail "stock BusyBox has no stat"; fi
# Source init functions without calling start/stop. Fixtures model the native
# ls -nd format and IP output; no Dropbear process or real interface is changed.
(
    . "$fake_root/etc/init.d/devssh"
    uci(){ echo 192.168.0.1; }
    ip(){ printf '%s\n' '    inet 172.24.0.2/24 scope global br-lan'; }
    [ "$(get_lan_ip)" = 172.24.0.2 ] || fail "stale UCI address preferred"
    lan_is_ready 172.24.0.2 || fail "live LAN not recognized"
    ls(){ echo 'drwx------ 2 0 0 160 Dec 5 01:00 /tp_data/devssh'; }
    root_mode /tp_data/devssh drwx------ || fail "root directory rejected"
    ls(){ echo 'drwx------ 2 1000 1000 160 Dec 5 01:00 /tp_data/devssh'; }
    if root_mode /tp_data/devssh drwx------; then fail "non-root key dir accepted"; fi
    ls(){ echo '-rw-r--r-- 1 0 0 100 Dec 5 01:00 /tp_data/devssh/key'; }
    if root_mode /tp_data/devssh/key -rw-------; then fail "world readable private key accepted"; fi
)
# Public authorization is persistent; fixture mount never touches host
# mounts or starts Dropbear.
(
    . "$fake_root/etc/init.d/devssh"
    HOSTKEY_DIR="$tmp/devssh-data"
    AUTHORIZED_KEY="$HOSTKEY_DIR/authorized_keys"
    IMAGE_AUTHORIZED_KEY="$tmp/image-auth"
    mkdir -m 700 "$HOSTKEY_DIR"
    cp "$tmp/test-key.pub" "$IMAGE_AUTHORIZED_KEY"
    chmod 600 "$IMAGE_AUTHORIZED_KEY"
    root_mode(){ case "$2" in drwx------) [ -d "$1" ] && [ "$(stat -c %a "$1")" = 700 ];; -rw-------) [ -f "$1" ] && [ "$(stat -c %a "$1")" = 600 ];; *) return 1;; esac; }
    mount(){ fail "unexpected bind mount for identical authorization"; }
    prepare_authorized_key
    cmp -s "$AUTHORIZED_KEY" "$IMAGE_AUTHORIZED_KEY" || fail "persistent public key not seeded"
    prepare_authorized_key
    cp "$AUTHORIZED_KEY" "$tmp/persisted-key"
    ssh-keygen -q -t ecdsa -b 256 -N '' -f "$tmp/other-test-key"
    cp "$tmp/other-test-key.pub" "$IMAGE_AUTHORIZED_KEY"
    chmod 600 "$IMAGE_AUTHORIZED_KEY"
    mount(){ [ "$1 $2" = "-o bind" ] && [ "$3" = "$AUTHORIZED_KEY" ] && [ "$4" = "$IMAGE_AUTHORIZED_KEY" ] || return 1; cp "$3" "$4"; }
    prepare_authorized_key
    cmp -s "$tmp/persisted-key" "$AUTHORIZED_KEY" && cmp -s "$AUTHORIZED_KEY" "$IMAGE_AUTHORIZED_KEY" || fail "image seed replaced persisted authorization"
    chmod 644 "$AUTHORIZED_KEY"
    if prepare_authorized_key; then fail "insecure persistent key accepted"; fi
)

grep -Eq '^[[:space:]]*-s[[:space:]\\]*$' "$fake_root/etc/init.d/devssh" || fail "password login enabled"
[ ! -e "$fake_root/tp_data/devssh/ecdsa_host_key" ] || fail "private host key packaged"
ROOTFS_DIR="$fake_root" bash -e mods/020-managed-switch.sh >/dev/null
# Guards must be idempotent, including direct vendor hook invocation.
python3 scripts/patch-gateway-vendor-guards.py "$fake_root"
grep -Fq AX53_REAPPLY_AFTER_VENDOR_UNLOCK "$fake_root/etc/hotplug.d/switch/65-iptv" || fail "direct vendor reapply missing"
grep -Fq AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/etc/init.d/switch" || fail "stock switch guard missing"
grep -Fq AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/etc/init.d/phyport" || fail "stock physical-port writer guard missing"
grep -Fq AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/lib/iptv/iptv_core.sh" || fail "IPTV guard missing"
[ "$(grep -Fc AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/lib/iptv/iptv_arch.sh")" -eq 2 ] || fail "direct ASIC writer guards missing"
grep -Fq AX53_WAN_LED_BRIDGE "$fake_root/etc/init.d/switch_led" || fail "private LED integration missing"
[ -x "$fake_root/usr/lib/gateway-failover/led-shim/ledcli" ] || fail "LED shim not staged"
sh -n "$fake_root/usr/lib/gateway-failover/led-shim/ledcli"
grep -Fq AX53_SYNC_MANAGED_WIFI "$fake_root/etc/hotplug.d/iface/99-set_vlanid" || fail "managed wifi lease missing"
for f in sbin/giga_lite sbin/jumbo_frame sbin/switch_link_up sbin/switch_link_down sbin/portset sbin/portspeed usr/sbin/port_flow_control etc/hotplug.d/iface/65-iptv lib/switch/core_phy.sh; do
    grep -Fq AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/$f" || fail "direct RTL8367S helper guard missing: $f"
    sh -n "$fake_root/$f" || fail "direct RTL8367S helper syntax changed: $f"
done
for f in etc/init.d/boot etc/init.d/qca-nss-ecm etc/init.d/shortcut-fe etc/rc.d/S90nf-shortcut; do
    grep -Fq AX53_OFFLOAD_BOOT_POLICY "$fake_root/$f" || fail "offload boot gate missing: $f"
    sh -n "$fake_root/$f" || fail "stock init syntax changed: $f"
done
for f in usr/sbin/monit etc/init.d/sysctl etc/init.d/dnsmasq etc/init.d/radvd etc/init.d/dhcp6s etc/hotplug.d/iface/01-ipv6 etc/hotplug.d/iface/03-lanv6; do
    grep -Fq AX53_NATIVE_L3_BOOT_POLICY "$fake_root/$f" || fail "native L3 boot gate missing: $f"
    sh -n "$fake_root/$f" || fail "stock native L3 file syntax changed: $f"
done
grep -Fq AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/etc/rc.d/S90nf-shortcut" || fail "nf_sc shortcut guard missing"
grep -Fq '^/etc/modules.d/53-shortcut-fe$' "$fake_root/etc/init.d/boot" || fail "exact SFE autoload exclusion missing"
for f in tplink.sh qcawificfg80211.sh; do
    [ "$(grep -Fc AX53_MSCS_WRITER_GUARD "$fake_root/lib/wifi/$f")" -eq 1 ] || fail "MSCS writer guard missing/duplicated: $f"
    sh -n "$fake_root/lib/wifi/$f" || fail "stock Wi-Fi script syntax changed: $f"
done
grep -Fq ax53_vendor_vlan_allowed "$fake_root/etc/hotplug.d/iface/99-set_vlanid" || fail "wifi VLAN ownership guard missing"
grep -Fq AX53_FALLBACK_NETIFD_BOOT_V1 "$fake_root/etc/init.d/network" || fail "pre-PHY fallback netifd boot separation missing"
grep -Fq AX53_NATIVE_L3_BOOT_POLICY "$fake_root/etc/hotplug.d/iface/25-dnsproxy" || fail "dnsproxy native L3 guard missing"
for f in lib/netifd/proto/dhcp.sh lib/netifd/dhcp.script usr/share/udhcpc/default.script lib/netifd/proto/dhcp6c.sh lib/netifd/dhcp6c.script; do
    grep -Fq AX53_WAN_DHCP_OWNERSHIP_GUARD "$fake_root/$f" || fail "WAN DHCP ownership guard missing in $f"
done
for f in firewall nat network networkx dnsmasq radvd dhcp6s qca-nss-ecm shortcut-fe; do
    grep -Fq AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/etc/init.d/$f" || fail "native service guard missing: $f"
done
for f in 20-firewall 20-nat 01-ipv6 03-lanv6 08-switch_lut 25-dnsproxy 99-set_vlanid; do
    grep -Fq AX53_GATEWAY_VENDOR_GUARD_V1 "$fake_root/etc/hotplug.d/iface/$f" || fail "native callback guard missing: $f"
done

[ -x "$fake_root/etc/init.d/devssh" ] || fail "devssh not packaged"
grep -Fq 'HOSTKEY_DIR=/tp_data/devssh' "$fake_root/etc/init.d/devssh" || fail "volatile SSH identity"
if grep -q 'stat -c' "$fake_root/etc/init.d/devssh"; then fail "stock BusyBox has no stat"; fi
# Source init functions without calling start/stop. Fixtures model the native
# ls -nd format and IP output; no Dropbear process or real interface is changed.
(
    . "$fake_root/etc/init.d/devssh"
    uci(){ echo 192.168.0.1; }
    ip(){ printf '%s\n' '    inet 172.24.0.2/24 scope global br-lan'; }
    [ "$(get_lan_ip)" = 172.24.0.2 ] || fail "stale UCI address preferred"
    lan_is_ready 172.24.0.2 || fail "live LAN not recognized"
    ls(){ echo 'drwx------ 2 0 0 160 Dec 5 01:00 /tp_data/devssh'; }
    root_mode /tp_data/devssh drwx------ || fail "root directory rejected"
    ls(){ echo 'drwx------ 2 1000 1000 160 Dec 5 01:00 /tp_data/devssh'; }
    if root_mode /tp_data/devssh drwx------; then fail "non-root key dir accepted"; fi
    ls(){ echo '-rw-r--r-- 1 0 0 100 Dec 5 01:00 /tp_data/devssh/key'; }
    if root_mode /tp_data/devssh/key -rw-------; then fail "world readable private key accepted"; fi
)
for f in 20-firewall 20-nat; do
    grep -Fq AX53_SYNC_VENDOR_CALLBACK "$fake_root/etc/hotplug.d/iface/$f" || fail "native callback escaped lease"
    grep -Fq "ax53_vendor_callback l3" "$fake_root/etc/hotplug.d/iface/$f" || fail "native callback must preserve inactive stock async path"
    sh -n "$fake_root/etc/hotplug.d/iface/$f" || fail "native callback syntax changed"
done
[ -x "$fake_root/usr/sbin/ax53-switch" ] || fail "ax53-switch not packaged"
[ -x "$fake_root/etc/init.d/managed-switch" ] || fail "managed-switch init not packaged"
[ -x "$fake_root/etc/hotplug.d/switch/99-managed-switch" ] || fail "managed-switch hotplug not packaged"
[ -f "$fake_root/usr/lib/lua/luci/controller/admin/managed_switch.lua" ] || fail "LuCI controller not packaged"
[ -f "$fake_root/www/webpages/js/ManagedSwitchPage-AX.js.gz" ] || fail "stock-context SPA module not packaged"
[ ! -e "$fake_root/www/webpages/managed-switch.html" ] || fail "legacy standalone page must not be packaged"
[ -L "$fake_root/etc/rc.d/S55devssh" ] || fail "S55devssh missing"
[ -L "$fake_root/etc/rc.d/S99managed-switch" ] || fail "S99managed-switch missing"
[ -L "$fake_root/etc/rc.d/S20ax53-control-recovery" ] || fail "early interrupted control boot recovery link missing"
sh -n "$fake_root/etc/init.d/ax53-control-recovery"
[ -L "$fake_root/etc/rc.d/S99zzgateway-failover" ] || fail "observer boot link missing"
[ -L "$fake_root/etc/rc.d/K04gateway-failover" ] || fail "observer shutdown link missing"
[ "$(grep -Fxc '::respawn:/usr/sbin/ax53-failover supervise' "$fake_root/etc/inittab")" -eq 1 ] || fail "init supervisor missing"
[ -x "$fake_root/usr/lib/gateway-failover/qualified-platform" ] || fail "platform dispatcher missing"
[ -x "$fake_root/usr/lib/gateway-failover/board-qualification" ] || fail "qualification implementation missing"
[ -x "$fake_root/usr/lib/gateway-failover/rtl-getter-probe" ] || fail "getter diagnostic missing"
[ -r "$fake_root/usr/lib/gateway-failover/rtl-getter.awk" ] || fail "getter parser missing"
[ -r "$fake_root/usr/lib/gateway-failover/rtl-log-delta.awk" ] || fail "log delta parser missing"
[ ! -e "$fake_root/etc/gateway-failover/control.key" ] || fail "control secret packaged"

grep -Fq 'call("_index")' "$fake_root/usr/lib/lua/luci/controller/admin/managed_switch.lua" || fail "controller route is not stock-dispatch style"
grep -Fq 'controller._index(dispatch)' "$fake_root/usr/lib/lua/luci/controller/admin/managed_switch.lua" || fail "TP-Link stock controller transport missing"
grep -Fq 'function dispatch(body)' "$fake_root/usr/lib/lua/luci/controller/admin/managed_switch.lua" || fail "controller dispatch missing"
grep -Fq 'cpu_wan == "1" and wan_vid ~= "4094"' "$fake_root/usr/lib/lua/luci/controller/admin/managed_switch.lua" || fail "controller CPU/WAN constraint missing"

python3 - "$fake_root/www/webpages/js/ManagedSwitchPage-AX.js.gz" <<'PY'
import gzip, sys
with gzip.open(sys.argv[1], "rt", encoding="utf-8") as fh:
    text=fh.read()
required=[
 'import { s as api } from "./update-store-DQkZxaRI.js"',
 'const API = "/admin/managed_switch"',
 'api.request(API',
 'preventError: true',
 'export function openManagedSwitch()',
 'Resposta de status incompleta do roteador.',
]
missing=[x for x in required if x not in text]
if missing: raise SystemExit("missing stock SPA module tokens: "+", ".join(missing))
if 'fetch(' in text or '/cgi-bin/luci/;stok=' in text:
    raise SystemExit("managed-switch module bypasses TP-Link stock API transport")
PY

python3 - "$fake_root/www/webpages/js/index-D26yCMJF.js.gz" <<'PY'
import gzip, sys
with gzip.open(sys.argv[1], "rt", encoding="utf-8") as fh: text=fh.read()
required=[
 "/*__AX53_MANAGED_SWITCH_NATIVE_MENU_V6__*/",
 'name:"managedSwitch"',
 'path:"managedSwitch"',
 "ManagedSwitchPage-AX.js?v=",
 "ManagedSwitchRoute",
 "ax53ManagedSwitchMenu",
 'findIndex((e=>"iptvAdv"===e.key))',
 '{key:"managedSwitch",text:"Switch / VLAN"}',
 'return ax53ManagedSwitchMenu(n),n',
 'return H.getExcludedMenu(s.value,e)',
 "e.openManagedSwitch()",
 "window.history.back()",
]
missing=[x for x in required if x not in text]
if missing: raise SystemExit("missing native route/menu tokens: "+", ".join(missing))
if text.count('name:"managedSwitch"') != 1: raise SystemExit("managed-switch route is not unique")
if text.count('key:"managedSwitch"') != 1: raise SystemExit("managed-switch menu node is not unique")
if text.count("/*__AX53_MANAGED_SWITCH_NATIVE_MENU_V6__*/") != 1: raise SystemExit("native menu marker is not unique")
for forbidden in (
    "__AX53_MANAGED_SWITCH_MENU__",
    "MutationObserver",
    "cloneNode(",
    "leafIptv",
    "rowFor",
    "/webpages/managed-switch.html",
):
    if forbidden in text:
        raise SystemExit("retired DOM/standalone integration remains: "+forbidden)
PY

gzip -dc "$fake_root/www/webpages/js/index-D26yCMJF.js.gz" | node --input-type=module --check

python3 scripts/patch-managed-switch-menu.py "$fake_root" >/dev/null
python3 - "$fake_root/www/webpages/js/index-D26yCMJF.js.gz" <<'PY'
import gzip, sys
with gzip.open(sys.argv[1], "rt", encoding="utf-8") as fh: text=fh.read()
if text.count('name:"managedSwitch"') != 1: raise SystemExit("second patch duplicated route")
if text.count('key:"managedSwitch"') != 1: raise SystemExit("second patch duplicated menu node")
if text.count("/*__AX53_MANAGED_SWITCH_NATIVE_MENU_V6__*/") != 1: raise SystemExit("second patch duplicated native marker")
if text.count("ManagedSwitchPage-AX.js?v=") != 1: raise SystemExit("second patch duplicated module import")
PY

grep -Fxq 'enabled=0' "$fake_root/etc/managed-switch/default.conf" || fail "default must be disabled"
grep -Fxq 'wan_vid=4094' "$fake_root/etc/managed-switch/default.conf" || fail "WAN VID must preserve stock interface"
grep -Fxq 'lan_vid=2' "$fake_root/etc/managed-switch/default.conf" || fail "LAN VID must preserve stock interface"

state="$tmp/tp_data"; log="$tmp/driver.log"
CLI="$fake_root/usr/sbin/ax53-switch"
ENV="MS_ETC_ROOT=$fake_root/etc MS_TP_DATA_ROOT=$state MS_RUN_ROOT=$tmp/run MS_TEST_LOG=$log MS_LOCK_LIB=$fake_root/usr/lib/gateway-failover/process-lock.sh"

env $ENV "$CLI" init >/dev/null
env $ENV "$CLI" check | grep -Fxq OK || fail "config validation failed"

: > "$log"
env $ENV "$CLI" apply >/dev/null
[ ! -s "$log" ] || fail "disabled profile unexpectedly touched switch"

env $ENV "$CLI" apply --force >/dev/null
grep -Fxq 'vlan reset' "$log" || fail "VLAN reset missing"
grep -Fxq 'vlan init' "$log" || fail "VLAN init missing"
grep -Fxq 'port ptype set 16 1' "$log" || fail "CPU tagged-frame mode missing"
grep -Fxq 'vlan set 4094 3 1' "$log" || fail "default WAN VLAN mask incorrect"
grep -Fxq 'vlan set 2 65566 28' "$log" || fail "default LAN VLAN mask incorrect"

env $ENV "$CLI" configure 4094 2 2 "1 3 4" 1 0 >/dev/null
grep -Fxq 'trunk_port=2' "$state/managed-switch/config" || fail "atomic configure did not move trunk"
grep -Fq 'access_ports="1 3 4"' "$state/managed-switch/config" || fail "atomic configure did not update access ports"
: > "$log"
env $ENV "$CLI" apply --force >/dev/null
grep -Fxq 'vlan set 4094 5 1' "$log" || fail "WAN VLAN did not follow LAN2 trunk"
grep -Fxq 'vlan set 2 65566 26' "$log" || fail "LAN mask did not follow access update"

env $ENV "$CLI" configure 4094 2 2 "2 3 4" 1 0 >/dev/null 2>&1 && fail "invalid trunk/access overlap accepted"
env $ENV "$CLI" configure 100 2 2 "1 3 4" 1 1 >/dev/null 2>&1 && fail "cpu_wan accepted with non-stock WAN VID"
env $ENV "$CLI" configure 4094 100 2 "1 3 4" 1 0 >/dev/null 2>&1 && fail "cpu_lan accepted with non-stock LAN VID"
env $ENV "$CLI" check | grep -Fxq OK || fail "rejected candidate corrupted persistent config"

: > "$log"
env $ENV "$CLI" rollback >/dev/null
grep -Fxq 'vlan set 4094 65537 1' "$log" || fail "fallback WAN layout missing"
grep -Fxq 'vlan set 2 65566 30' "$log" || fail "fallback LAN layout missing"
grep -Fq 'enabled="0"' "$state/managed-switch/config" || fail "rollback did not persist disabled state"

# Atomic activation, immutable active config and shared lock.
env $ENV "$CLI" activate >/dev/null
env $ENV "$CLI" configure 4094 2 1 "2 3 4" 1 0 >/dev/null 2>&1 && fail "active profile edited"
env $ENV "$CLI" set enabled 0 >/dev/null 2>&1 && fail "direct enabled mutation accepted"
mkdir "$tmp/run/ax53-network.lock"
env $ENV "$CLI" rollback >/dev/null 2>&1 && fail "concurrent mutation accepted"
rmdir "$tmp/run/ax53-network.lock"
: > "$tmp/run/ax53-reapply.required"
env $ENV "$CLI" status | grep -qx 'transition=deferred' || fail "deferred reapply not reported"
env $ENV "$CLI" apply >/dev/null
[ ! -f "$tmp/run/ax53-reapply.required" ] || fail "deferred reapply not cleared"
echo apply > "$state/managed-switch/transition.pending"
env $ENV "$CLI" apply >/dev/null 2>&1 && fail "interrupted transition retried"
env $ENV "$CLI" rollback >/dev/null
[ ! -f "$state/managed-switch/transition.pending" ] || fail "rollback left pending intent"
# A committed control profile protects physical membership, even disarmed.
mkdir -p "$state/gateway-failover"
: > "$state/gateway-failover/control.profile"
: > "$log"
env $ENV "$CLI" apply --force >/dev/null 2>&1 && fail "owned control membership reset"
[ ! -s "$log" ] || fail "driver changed under control ownership"
rm "$state/gateway-failover/control.profile"
: > "$state/gateway-failover/vid1.owner"
env $ENV "$CLI" apply --force >/dev/null 2>&1 && fail "owned ASIC layout reset"
[ ! -s "$log" ] || fail "driver changed under ASIC ownership"
rm "$state/gateway-failover/vid1.owner"
ln -s "$tmp/missing" "$state/gateway-failover/control.profile"
env $ENV "$CLI" apply --force >/dev/null 2>&1 && fail "broken control.profile symlink bypassed guard"
rm "$state/gateway-failover/control.profile"
ln -s "$tmp/missing" "$state/gateway-failover/config"
env $ENV "$CLI" apply --force >/dev/null 2>&1 && fail "broken failover config symlink bypassed guard"
rm "$state/gateway-failover/config"
env $ENV "$CLI" configure 4094 2 2 "2 3 4" 1 0 >/dev/null 2>&1 || true
for leftover in "$state/managed-switch"/config.tmp.*; do
    [ ! -e "$leftover" ] || fail "configure leaked temp file: $leftover"
done
# Persistent config is data, not executable shell.
cp "$state/managed-switch/config" "$tmp/config-good"
printf '\nunknown=$(touch %s)\n' "$tmp/executed" >> "$state/managed-switch/config"
env $ENV "$CLI" check >/dev/null 2>&1 && fail "invalid config accepted"
[ ! -e "$tmp/executed" ] || fail "persistent config executed"
cp "$tmp/config-good" "$state/managed-switch/config"

if command -v lua5.1 >/dev/null 2>&1; then
    lua5.1 scripts/test-managed-switch-controller.lua "$fake_root/usr/lib/lua/luci/controller/admin/managed_switch.lua"
else
    fail "Lua 5.1 is required for behavioral controller tests"
fi
if command -v luac >/dev/null 2>&1; then
    luac -p "$fake_root/usr/lib/lua/luci/controller/admin/managed_switch.lua" || fail "LuCI controller syntax invalid"
fi

[ -x "$fake_root/usr/lib/managed-switch/rtl-readback" ] || fail "physical reader missing"
[ -r "$fake_root/usr/lib/managed-switch/rtl-log.awk" ] || fail "physical parser missing"
[ -x "$fake_root/usr/lib/gateway-failover/rtl-full-diagnostic" ] || fail "full diagnostic reader not staged"
cmp scripts/collect-rtl-vlan-batch.sh "$fake_root/usr/lib/gateway-failover/rtl-full-diagnostic"
cmp scripts/rtl-vlan-batch.awk "$fake_root/usr/lib/gateway-failover/rtl-vlan-batch.awk"
cmp scripts/rtl-snapshot.awk "$fake_root/usr/lib/gateway-failover/rtl-snapshot.awk"
python3 scripts/test-rtl-live-parser.py
echo "OK: managed-switch CLI + stock TP-Link SPA/API contract + native route/nav menu model"

# Test the actual packaged rc.common boot functions without running stock
# hardware commands. Only paths and the final start callback are fixtures.
(
    data="$tmp/boot-fixture"
    run="$data/run"
    mkdir -p "$run" "$data/managed-switch"
    export GF_DATA_ROOT="$data" GF_RUN_ROOT="$run" GF_LIB_ROOT="$fake_root/usr/lib/gateway-failover"
    ready="$run/ax53-managed-switch.boot-ready"
    sed -e "s|/usr/lib/gateway-failover|$GF_LIB_ROOT|g" \
        -e "s|/var/run/ax53-managed-switch.boot-ready|$ready|g" \
        "$fake_root/etc/init.d/managed-switch" > "$data/managed-init"
    sed -e "s|/usr/lib/gateway-failover|$GF_LIB_ROOT|g" \
        -e "s|/var/run/ax53-managed-switch.boot-ready|$ready|g" \
        -e "s|/var/run/ax53-phy.boot-ready|$run/ax53-phy.boot-ready|g" \
        -e "s|/usr/sbin/ax53-failover|fixture_failover|g" \
        -e "s|/tp_data/gateway-failover/vid1.owner|$data/gateway-failover/vid1.owner|g" \
        "$fake_root/etc/init.d/phyport" > "$data/phy-init"
    fixture_failover(){ [ "$1" = boot-control ]; }
    printf 'enabled=1\n' > "$data/managed-switch/config"
    . "$data/managed-init"
    start() { return 0; }
    MS_RUN_ROOT="$run"
    logger() { printf '%s\n' "$*" >> "$data/boot-log"; }
    boot_fixture_fail() { echo "fixture readback unavailable" >&2; return 75; }
    if boot_step boot-reconcile boot_fixture_fail; then fail "boot step failure was swallowed"; fi
    grep -q 'boot-reconcile refused (rc=75).*fixture readback unavailable' "$data/boot-log" ||
        fail "boot refusal reason was not logged"
    [ -z "$(find "$run" -name 'ax53-managed-switch.boot.*' -print)" ] ||
        fail "temporary boot diagnostic was retained"
    boot
    [ "$(cat "$ready")" = "$(gf_boot_id_current)" ] || fail "missing current boot receipt"
    . "$data/phy-init"
    start() { printf 'PHY\n' >> "$data/trace"; }
    boot
    [ "$(cat "$data/trace")" = PHY ] || fail "PHY boot not admitted after managed success"
    rm "$data/trace"
    # A failed managed boot must erase prior readiness even if rcS proceeds.
    . "$data/managed-init"
    start() { return 1; }
    if boot; then fail "failed managed boot accepted"; fi
    [ ! -e "$ready" ] || fail "old readiness retained"
    . "$data/phy-init"
    start() { printf 'PHY\n' >> "$data/trace"; }
    if boot; then fail "PHY boot admitted without managed readiness"; fi
    [ ! -e "$data/trace" ] || fail "PHY started after failed managed boot"
    printf '12345678-1234-1234-1234-123456789abc\n' > "$ready"
    if boot; then fail "PHY boot admitted stale boot receipt"; fi
    rm "$ready"
    printf 'enabled=0\n' > "$data/managed-switch/config"
    boot
    [ "$(cat "$data/trace")" = PHY ] || fail "stock PHY boot regressed"
)
echo 'OK: packaged rcS managed boot receipt and PHY ordering; failed, stale and stock cases'
