#!/bin/sh
# Build16 security, regression, integration, and reproducible micro-benchmark
# suite (synthetic drivers/clocks only; never qualifies ARM hardware/PHY).
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
LIB="$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover"
CLI="$ROOT/mods/020-managed-switch-files/usr/sbin/ax53-failover"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

fail() { echo "FAIL: $*" >&2; exit 1; }
reject() { if "$@"; then fail "unexpected success: $*"; fi; }

###############################################################################
# 1. Pure-shell monotonic clock, borrow math, octal safety & zero-fork locks
###############################################################################
(
    export GF_RUN_ROOT="$tmp/p1-run"
    export GF_CLOCK_FILE="$tmp/p1-clock"
    export GF_TELEMETRY_LOG="$tmp/p1-run/telemetry.log"
    mkdir -p "$GF_RUN_ROOT"
    . "$LIB/telemetry.sh"
    . "$LIB/process-lock.sh"

    # Centisecond parsing + 08/09 octal safety + borrow + integer-second clock
    printf '08.08 1.00\n' > "$GF_CLOCK_FILE"
    [ "$(gf_mono_now)" = "08.08" ] || fail "gf_mono_now 08.08 mismatch"
    printf '09.09 2.00\n' > "$GF_CLOCK_FILE"
    [ "$(gf_mono_now)" = "09.09" ] || fail "gf_mono_now 09.09 mismatch"
    [ "$(gf_mono_diff_ms 08.08 09.09)" = "1010" ] || fail "08.08->09.09 borrow math mismatch"
    [ "$(gf_mono_diff_ms 100.95 101.02)" = "70" ] || fail "100.95->101.02 borrow math mismatch"
    [ "$(gf_mono_diff_ms 100 100.5)" = "500" ] || fail "100->100.5 scaling mismatch"
    [ "$(gf_mono_diff_ms 105.00 104.00)" = "0" ] || fail "clock rollback diff != 0"
    [ "$(gf_mono_diff_ms 0.00 2500000.00)" = "2500000000" ] || fail "awk fallback >2M sec mismatch"

    printf 'garbage\n' > "$GF_CLOCK_FILE"
    reject gf_mono_now
    printf '10.04 1.00\n' > "$GF_CLOCK_FILE"
    reject gf_poll_expired 10.00 50
    printf '10.05 1.00\n' > "$GF_CLOCK_FILE"
    gf_poll_expired 10.00 50 || fail "exact 50ms boundary not expired"
    printf '09.99 1.00\n' > "$GF_CLOCK_FILE"
    gf_poll_expired 10.00 3000 || fail "rollback must expire gf_poll_expired"

    reject gf_proc_start 1
    sleep 2 &
    child_pid=$!
    cur_start=$(gf_proc_start "$child_pid") || fail "live gf_proc_start failed"
    cur_parent=$(gf_proc_parent "$child_pid") || fail "live gf_proc_parent failed"
    kill "$child_pid" 2>/dev/null || :
    wait "$child_pid" 2>/dev/null || :
    case "$cur_start:$cur_parent" in *[!0-9:]*|:*|*:) fail "invalid self proc fields";; esac

    own="$GF_RUN_ROOT/owner.test"
    printf '123 456\n' > "$own"
    [ "$(gf_owner_state "$own")" = stale ] || fail "valid format PID 123 != stale"
    printf '123\t456\n' > "$own"
    [ "$(gf_owner_state "$own")" = unknown ] || fail "tab separator not rejected"
    printf '123 456 \n' > "$own"
    [ "$(gf_owner_state "$own")" = unknown ] || fail "trailing space not rejected"
    printf '123 456' > "$own"
    [ "$(gf_owner_state "$own")" = unknown ] || fail "missing LF not rejected"

    bid="$GF_RUN_ROOT/boot.id"
    printf '12345678-1234-4abc-8def-0123456789ab\n' > "$bid"
    [ "$(gf_boot_id_read "$bid")" = "12345678-1234-4abc-8def-0123456789ab" ] || fail "valid UUID rejected"
    printf '12345678-1234-4ABC-8def-0123456789ab\n' > "$bid"
    reject gf_boot_id_read "$bid"
    printf '12345678-1234-4abc-8def-0123456789ab' > "$bid"
    reject gf_boot_id_read "$bid"

    # Telemetry bounded trimming
    printf '20.00 1.00\n' > "$GF_CLOCK_FILE"
    i=0
    while [ "$i" -lt 280 ]; do
        gf_telemetry_emit test phase step 0 1
        i=$((i + 1))
    done
    lines=$(wc -l < "$GF_TELEMETRY_LOG")
    [ "$lines" -le 272 ] || fail "telemetry log exceeded bound: $lines"
)
echo "OK: Build16 pure-shell monotonic clock, borrow/octal safety, and zero-fork lock primitives"

###############################################################################
# 2. Unified 1-batch scan_operational + rtl-ownership/rtl-readback end-to-end
###############################################################################
(
    export GF_LIB_ROOT="$tmp/p2-lib"
    export GF_DATA_ROOT="$tmp/p2-data"
    export GF_RUN_ROOT="$tmp/p2-run"
    export GF_TEST_SHIM="$tmp/p2-shim"
    mkdir -p "$GF_LIB_ROOT" "$GF_DATA_ROOT/gateway-failover" "$GF_DATA_ROOT/managed-switch" \
        "$GF_RUN_ROOT" "$tmp/p2-bin" "$GF_TEST_SHIM/proc/driver/rtl8367s" \
        "$GF_TEST_SHIM/lib/modules/4.4.60"
    cp "$LIB/"*.sh "$GF_LIB_ROOT/"
    cp "$LIB/rtl-ownership" "$LIB/rtl-readback" "$GF_LIB_ROOT/"
    cp "$ROOT/scripts/collect-rtl-vlan-batch.sh" "$GF_LIB_ROOT/rtl-full-diagnostic"
    cp "$ROOT/scripts/rtl-vlan-batch.awk" "$GF_LIB_ROOT/rtl-vlan-batch.awk"
    cp "$ROOT/scripts/rtl-snapshot.awk" "$GF_LIB_ROOT/rtl-snapshot.awk"
    cp "$ROOT/mods/020-managed-switch-files/usr/lib/managed-switch/rtl-log.awk" "$GF_LIB_ROOT/rtl-log.awk"
    # Point collector to mock /proc, /var/run/switch-set.lock, and module file
    sed -i \
        -e "s|export PATH=/sbin:/usr/sbin:/bin:/usr/bin|export PATH=\"$tmp/p2-bin:/sbin:/usr/sbin:/bin:/usr/bin\"|" \
        -e "s|/lib/modules/4.4.60/qca-ssdk.ko|$GF_TEST_SHIM/lib/modules/4.4.60/qca-ssdk.ko|" \
        -e "s|/proc/driver/rtl8367s|$GF_TEST_SHIM/proc/driver/rtl8367s|g" \
        -e "s|/var/run/switch-set.lock|$GF_RUN_ROOT/switch-set.lock|g" \
        "$GF_LIB_ROOT/rtl-full-diagnostic"
    sed -i \
        -e "s|export PATH=/usr/sbin:/usr/bin:/sbin:/bin|export PATH=\"$tmp/p2-bin:/usr/sbin:/usr/bin:/sbin:/bin\"|" \
        -e "s|/usr/lib/managed-switch/rtl-log.awk|$GF_LIB_ROOT/rtl-log.awk|" \
        "$GF_LIB_ROOT/rtl-ownership" "$GF_LIB_ROOT/rtl-readback"
    chmod +x "$GF_LIB_ROOT/rtl-ownership" "$GF_LIB_ROOT/rtl-readback" "$GF_LIB_ROOT/rtl-full-diagnostic"

    # Populate module hash matching collector constant (skip real file hashing mismatch by computing stub? No, checksha!)
    # Collector validates exact SHA256 f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428; keep real check or abi_cache!
    cur_boot=$(cat /proc/sys/kernel/random/boot_id)
    printf '%s\n' "$cur_boot" > "$GF_RUN_ROOT/ax53-abi.verified"
    : > "$GF_TEST_SHIM/proc/driver/rtl8367s/vlan"
    : > "$GF_TEST_SHIM/proc/driver/rtl8367s/port"
    : > "$GF_TEST_SHIM/proc/driver/rtl8367s/reg"
    : > "$GF_RUN_ROOT/switch-set.lock"
    printf 'control_vid=99\ncontrol_ip=192.168.250.1\npeer_ip=192.168.250.2\n' > "$GF_DATA_ROOT/gateway-failover/board.conf"
    printf 'wan_ip=dhcp\n' > "$GF_DATA_ROOT/gateway-failover/platform.conf"
    cat > "$GF_DATA_ROOT/managed-switch/config" <<'M'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
M
    printf 'mode=lab\ninterval=5\nfail_samples=6\nrecovery_samples=24\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"

    # Build synthetic primary dmesg emitter triggered only by query writes:
    cat > "$tmp/p2-bin/dmesg" <<'DMESG'
#!/bin/sh
echo 1 >> "$GF_RUN_ROOT/dmesg.calls"
cat "$GF_RUN_ROOT/dmesg.buf"
DMESG
    chmod +x "$tmp/p2-bin/dmesg"

    python3 - "$GF_RUN_ROOT/dmesg.buf" <<'PY'
import sys
lines = ["[  10.000000] kernel-anchor-unique\n"]
t = 1
def add_vid(m, u):
    global t
    for f in (f"mbr={m}", f"untag={u}", "fid_msti=0", "envlanpol=0", "ivl_en=1", "meteridx=0", "vbpen=0", "vbpri=0"):
        lines.append(f"[  10.{t:06d}] {f}\n"); t += 1
for m, u in [("0","0"),("1001e","1c"),("0","0"),("0","0"),("0","0"),("10002","0"),("3","1")]:
    add_vid(m, u)
for p, pv, pt in [(0,4094,0),(1,2,1),(2,2,0),(3,2,0),(4,2,0),(16,1,1),(17,1,0)]:
    lines.append(f"[  10.{t:06d}] pvid={pv} priority=0\n"); t += 1
    lines.append(f"[  10.{t:06d}] type={pt}\n"); t += 1
lines.append(f"[  10.{t:06d}] get asic reg addr 7a9 value df\n"); t += 1
lines.append(f"[  10.{t:06d}] get asic reg addr 7aa value 1004\n")
#Wait: for collector, before needs ONLY anchor, after needs anchor+72! Use alternate toggle!
open(sys.argv[1] + ".full", "w").writelines(lines)
open(sys.argv[1] + ".anchor", "w").write(lines[0])
PY
    cat > "$tmp/p2-bin/dmesg" <<'DMESG'
#!/bin/sh
nfile="$GF_RUN_ROOT/dmesg.calls"
n=$(cat "$nfile" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$nfile"
# Odd call = before scan -> anchor only; Even call = after scan -> anchor + 72 lines!
if [ $((n % 2)) -eq 1 ]; then
    cat "$GF_RUN_ROOT/dmesg.buf.anchor"
else
    if [ "${GF_DIVERGE_ON_SCAN2:-0}" = 1 ] && [ "$n" -eq 4 ]; then
        sed 's/mbr=3/mbr=1/' "$GF_RUN_ROOT/dmesg.buf.full"
    else
        cat "$GF_RUN_ROOT/dmesg.buf.full"
    fi
fi
DMESG
    chmod +x "$tmp/p2-bin/dmesg"

    . "$GF_LIB_ROOT/process-lock.sh"
    gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/maint"
    trap 'gf_lock_release "$GF_RUN_ROOT/ax53-network.lock" 2>/dev/null || :; rm -rf "$tmp"' EXIT HUP INT TERM

    : > "$GF_RUN_ROOT/dmesg.calls"
    out=$(PATH="$tmp/p2-bin:$PATH" "$GF_LIB_ROOT/rtl-readback" classify 99)
    [ "$out" = primary ] || fail "unified 1-batch rtl-readback classify != primary (got $out)"
    dcalls=$(cat "$GF_RUN_ROOT/dmesg.calls")
    [ "$dcalls" -eq 4 ] || fail "expected exact 4 dmesg calls across double-scan (got $dcalls)"

    # Divergence between scan1 and scan2 MUST still fail closed!
    : > "$GF_RUN_ROOT/dmesg.calls"
    GF_DIVERGE_ON_SCAN2=1 PATH="$tmp/p2-bin:$PATH" reject "$GF_LIB_ROOT/rtl-readback" classify 99

    # Standalone abi_cache corrupt/symlink rejection (if non-matching module exists)
    rm -f "$GF_RUN_ROOT/ax53-abi.verified"
    printf 'tampered\n' > "$GF_TEST_SHIM/lib/modules/4.4.60/qca-ssdk.ko"
    PATH="$tmp/p2-bin:$PATH" reject "$GF_LIB_ROOT/rtl-readback" classify 99

    gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"
)
echo "OK: Unified 1-batch 72-line operational scan uses 4 dmesg total & rejects divergence"

###############################################################################
# 3. Checklist 02 writer guards (portspeed, iface/65-iptv, switch/65-iptv pre-lock,
#    08-switch_lut, core_phy.sh), dead lease pruning, diagnostics busy/unconf yield
###############################################################################
(
    export GF_DATA_ROOT="$tmp/p3-data" GF_RUN_ROOT="$tmp/p3-run" GF_LIB_ROOT="$LIB"
    mkdir -p "$GF_DATA_ROOT/gateway-failover" "$GF_DATA_ROOT/managed-switch" "$GF_RUN_ROOT" \
        "$tmp/p3-root/etc/hotplug.d/switch" "$tmp/p3-root/etc/hotplug.d/iface" \
        "$tmp/p3-root/etc/init.d" "$tmp/p3-root/etc/rc.d" "$tmp/p3-root/lib/iptv" \
        "$tmp/p3-root/lib/wifi" "$tmp/p3-root/lib/switch" "$tmp/p3-root/lib/netifd/proto" \
        "$tmp/p3-root/usr/share/udhcpc" "$tmp/p3-root/sbin" "$tmp/p3-root/usr/sbin" \
        "$tmp/p3-root/usr/lib/gateway-failover" "$tmp/p3-bin"

    if [ -f "$ROOT/rootfs/sbin/portspeed" ]; then
        for f in etc/inittab etc/init.d/boot etc/init.d/switch_led etc/init.d/switch etc/hotplug.d/switch/65-iptv \
            etc/hotplug.d/iface/65-iptv lib/iptv/iptv_core.sh lib/iptv/iptv_arch.sh \
            etc/init.d/firewall etc/init.d/nat etc/init.d/network etc/init.d/networkx \
            etc/init.d/dnsmasq etc/init.d/radvd etc/init.d/dhcp6s etc/init.d/qca-nss-ecm etc/init.d/shortcut-fe \
            etc/rc.d/S90nf-shortcut etc/init.d/phyport etc/init.d/sysctl lib/switch/core_phy.sh \
            etc/hotplug.d/iface/08-switch_lut etc/hotplug.d/iface/25-dnsproxy etc/hotplug.d/iface/99-set_vlanid \
            lib/netifd/proto/dhcp.sh lib/netifd/dhcp.script usr/share/udhcpc/default.script \
            lib/netifd/proto/dhcp6c.sh lib/netifd/dhcp6c.script \
            etc/hotplug.d/iface/20-firewall etc/hotplug.d/iface/20-nat etc/hotplug.d/iface/01-ipv6 etc/hotplug.d/iface/03-lanv6 \
            sbin/giga_lite sbin/jumbo_frame sbin/switch_link_up sbin/switch_link_down sbin/portset sbin/portspeed \
            usr/sbin/port_flow_control usr/sbin/monit lib/wifi/tplink.sh lib/wifi/qcawificfg80211.sh; do
            cp "$ROOT/rootfs/$f" "$tmp/p3-root/$f"
        done
        python3 "$ROOT/scripts/patch-gateway-vendor-guards.py" "$tmp/p3-root"
        grep -Fq 'AX53_GATEWAY_VENDOR_GUARD_V1' "$tmp/p3-root/sbin/portspeed" || fail "portspeed unguarded"
        grep -Fq 'AX53_GATEWAY_VENDOR_GUARD_V1' "$tmp/p3-root/etc/hotplug.d/iface/65-iptv" || fail "iface/65-iptv unguarded"
        grep -Fq 'vendor VLAN writer blocked pre-lock' "$tmp/p3-root/etc/hotplug.d/switch/65-iptv" || fail "65-iptv missing pre-lock guard"
        grep -Fq 'AX53_GATEWAY_VENDOR_GUARD_V1' "$tmp/p3-root/lib/switch/core_phy.sh" || fail "core_phy unguarded"

        sed -i "s|/usr/lib/gateway-failover/vendor-guard.sh|$LIB/vendor-guard.sh|g; s|/usr/lib/gateway-failover/process-lock.sh|$LIB/process-lock.sh|g" \
            "$tmp/p3-root/sbin/portspeed" "$tmp/p3-root/etc/hotplug.d/iface/65-iptv" "$tmp/p3-root/etc/hotplug.d/switch/65-iptv" "$tmp/p3-root/lib/switch/core_phy.sh" "$tmp/p3-root/etc/hotplug.d/iface/08-switch_lut"
        printf '#!/bin/sh\nexit 0\n' > "$tmp/p3-bin/logger"
        chmod +x "$tmp/p3-bin/logger"

        printf 'mode=disabled\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
        printf 'enabled=1\n' > "$GF_DATA_ROOT/managed-switch/config"
        : > "$GF_DATA_ROOT/gateway-failover/vid1.owner"

        PATH="$tmp/p3-bin:$PATH" sh -c '. "'"$tmp/p3-root/sbin/portspeed"'"' && fail "portspeed allowed under vid1.owner" || :
        DEVICE=eth1 INTERFACE=lan ACTION=ifup PATH="$tmp/p3-bin:$PATH" sh "$tmp/p3-root/etc/hotplug.d/iface/65-iptv" && fail "iface/65-iptv allowed" || :
        DEVICE=eth1 INTERFACE=lan ACTION=ifup PATH="$tmp/p3-bin:$PATH" sh "$tmp/p3-root/etc/hotplug.d/iface/08-switch_lut" && fail "08-switch_lut allowed with vid1.owner" || :
        PATH="$tmp/p3-bin:$PATH" sh -c '
            lock() { echo "ERROR: switch-set.lock called before pre-lock guard!" >&2; touch "'"$tmp"'/lock_grabbed"; }
            . "'"$tmp/p3-root/etc/hotplug.d/switch/65-iptv"'"
        ' && fail "switch/65-iptv bypassed pre-lock" || :
        [ ! -e "$tmp/lock_grabbed" ] || fail "switch/65-iptv acquired switch-set.lock before vendor guard!"
    else
        echo "NOTE: rootfs not mounted at $ROOT/rootfs; skipping live rootfs guard patching in host checkout" >&2
    fi

    # Test vendor-guard.sh pruning dead lease dirs under ax53-network.lock
    . "$LIB/process-lock.sh"
    . "$LIB/vendor-guard.sh"
    mkdir -p "$GF_RUN_ROOT/gateway-failover.vendor/2147483647.1"
    gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/maint"
    ax53_vendor_quiescent || fail "dead lease rejected"
    [ ! -d "$GF_RUN_ROOT/gateway-failover.vendor/2147483647.1" ] || fail "dead lease not pruned under network lock"

    # board-adapter diagnostics yields cleanly when ax53-network.lock is active,
    # and qualified-platform diagnostics does not crash under set -u when board.conf is missing!
    GF_LIB_ROOT="$LIB" "$LIB/board-adapter" diagnostics | grep -qx 'asic_sample=busy' || fail "diagnostics did not yield when network lock held"
    gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"
    diag_out=$("$LIB/qualified-platform" diagnostics) || fail "qualified-platform diagnostics failed without board.conf"
    printf '%s\n' "$diag_out" | grep -qx 'control=unconfigured' || fail "diagnostics missing control=unconfigured"
)
echo "OK: Checklist 02 stock writer guards, pre-lock 65-iptv, lease prune & diagnostics yield"

###############################################################################
# 4. End-to-end ax53-failover Takeover (=5 ASIC reads) & Failback (=5 ASIC reads),
#    lock-bound txn-ctx security, partial-write recovery, pre-fence firewall & telemetry
###############################################################################
(
    export GF_LIB_ROOT="$tmp/e2e-lib"
    export GF_DATA_ROOT="$tmp/e2e-data"
    export GF_RUN_ROOT="$tmp/e2e-run"
    export GF_ETC_ROOT="$ROOT/mods/020-managed-switch-files/etc"
    export GF_CLOCK_FILE="$tmp/e2e-clock"
    export GF_TELEMETRY_LOG="$GF_RUN_ROOT/gateway-failover.telemetry"
    export GF_TEST_DRIVER="$tmp/e2e-drv"
    mkdir -p "$GF_LIB_ROOT" "$GF_DATA_ROOT/gateway-failover" "$GF_DATA_ROOT/managed-switch" \
        "$GF_RUN_ROOT/ax53-fallback" "$GF_TEST_DRIVER" "$tmp/e2e-bin"
    cp "$LIB/"* "$GF_LIB_ROOT/" 2>/dev/null || :
    sed -i "s|DRIVER=/proc/driver/rtl8367s|DRIVER=\"$GF_TEST_DRIVER\"|" "$GF_LIB_ROOT/qualified-platform"
    sed -i 's|printf .*%s\\n.* "\$cmd" > "\$DRIVER/\$node"|printf "%s:%s\\n" "$node" "$cmd" >> "'"$GF_TEST_DRIVER"'/batch.log"|g' "$GF_LIB_ROOT/qualified-platform"
    sed -i 's|printf .*%s\\n.* "\$\*" > "\$DRIVER/\$node"|printf "%s:%s\\n" "$node" "$*" >> "'"$GF_TEST_DRIVER"'/batch.log"|g' "$GF_LIB_ROOT/qualified-platform"
    chmod +x "$GF_LIB_ROOT/board-adapter" "$GF_LIB_ROOT/qualified-platform" "$GF_LIB_ROOT/board-qualification" "$GF_LIB_ROOT/rtl-ownership" "$GF_LIB_ROOT/rtl-readback"

    : > "$GF_RUN_ROOT/switch-set.lock"
    : > "$GF_TEST_DRIVER/vlan"
    : > "$GF_TEST_DRIVER/port"
    printf 'control_vid=99\ncontrol_ip=192.168.250.1\npeer_ip=192.168.250.2\nboard_abi=ax53-v1-rtl8367s-1\n' > "$GF_DATA_ROOT/gateway-failover/board.conf"
    cp "$GF_DATA_ROOT/gateway-failover/board.conf" "$GF_DATA_ROOT/gateway-failover/control.profile"
    cat > "$GF_DATA_ROOT/gateway-failover/platform.conf" <<'EOF'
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
EOF
    cat > "$GF_DATA_ROOT/managed-switch/config" <<'EOF'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
EOF
    printf 'mode=lab\ninterval=5\nfail_samples=6\nrecovery_samples=24\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
    printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$GF_DATA_ROOT/gateway-failover/control.key"
    chmod 0600 "$GF_DATA_ROOT/gateway-failover/control.key"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf 'primary\n' > "$GF_DATA_ROOT/asic.state"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"

    . "$GF_LIB_ROOT/process-lock.sh"
    . "$GF_LIB_ROOT/transaction-profile.sh"
    . "$GF_LIB_ROOT/control-profile.sh"
    . "$GF_LIB_ROOT/vid1-transition.sh"
    . "$GF_LIB_ROOT/telemetry.sh"
    gf_control_load "$GF_DATA_ROOT/gateway-failover/board.conf"
    cur_boot=$(gf_boot_id_current)
    vdigest=$(gf_vid1_profile_digest "$GF_DATA_ROOT/gateway-failover")
    printf '99 install primary %s %s\n' "$vdigest" "$cur_boot" > "$GF_DATA_ROOT/gateway-failover/vid1.owner"

    for t in flock arping wget sysctl ping iptables ip; do
        printf '#!/bin/sh\nexit 0\n' > "$tmp/e2e-bin/$t"
        chmod +x "$tmp/e2e-bin/$t"
    done
    printf '#!/bin/sh\n[ "${1:-}" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n' > "$tmp/e2e-bin/id"
    chmod +x "$tmp/e2e-bin/id"
    cat > "$tmp/e2e-bin/dnsmasq" <<'DM'
#!/bin/sh
if [ "${1:-}" = --test ]; then
    echo 1 >> "$GF_DATA_ROOT/dm.tests"
    grep -q '^interface=' "$3" && grep -q '^server=' "$3"
    exit $?
fi
: > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid"
exit 0
DM
    chmod +x "$tmp/e2e-bin/dnsmasq"

    cat > "$GF_LIB_ROOT/rtl-readback" <<'MOCK'
#!/bin/sh
# AX53-READBACK-SOURCEABLE-V1
gf_readback_exec() {
    d="$GF_DATA_ROOT"
    drv="$GF_TEST_DRIVER"
    if [ -s "$drv/batch.log" ]; then
        while IFS= read -r line; do
            node=${line%%:*}
            cmd=${line#*:}
            state=$(cat "$d/asic.state")
            case "$state:$node:$cmd" in
                'primary:vlan:set 4094 1 1') state=wan-fenced;;
                'wan-fenced:vlan:set 2 65564 28') state=lan-fenced;;
                'lan-fenced:port:pvid set 1 99 0') state=fenced;;
                'fenced:vlan:set 4094 65537 1') state=fallback;;
                'fallback:vlan:set 4094 1 1') state=fenced;;
                'fenced:vlan:set 4094 3 1') state=wan-test;;
                'wan-test:vlan:set 4094 1 1') state=fenced;;
                'wan-test:port:pvid set 1 2 0') state=wan-test-pvid;;
                'wan-test-pvid:vlan:set 4094 1 1') state=lan-fenced;;
                'wan-test-pvid:vlan:set 2 65566 28') state=primary;;
                *) echo "invalid asic transition $state -> $node:$cmd" >&2; exit 1;;
            esac
            printf '%s\n' "$state" > "$d/asic.state"
        done < "$drv/batch.log"
        : > "$drv/batch.log"
    fi
    n=$(cat "$d/readback.count" 2>/dev/null || echo 0)
    echo $((n + 1)) > "$d/readback.count"
    state=$(cat "$d/asic.state")
    printf 'read:%s:%s\n' "$1" "$state" >> "$d/readback.trace"
    case "$1" in classify) printf '%s\n' "$state";; *) [ "$state" = "$1" ];; esac
}
if [ "${GF_RTL_READBACK_SOURCE:-0}" != 1 ]; then gf_readback_exec "$@"; fi
MOCK
    chmod +x "$GF_LIB_ROOT/rtl-readback"
    printf '#!/bin/sh\n[ "$1" = assert-transition ] && exit 0\n' > "$GF_LIB_ROOT/rtl-ownership"
    chmod +x "$GF_LIB_ROOT/rtl-ownership"

    cat >> "$GF_LIB_ROOT/board-qualification" <<'PATCH'
firmware_matches() { return 0; }
control_matches() { return 0; }
native_off() { return 0; }
offload_off() { return 0; }
primary_forwarding() { return 0; }
health() { echo healthy; }
gf_dnsmasq() { "$tmp_dm4" "$@"; }
gf_probe_verify() { return 0; }
gf_probe_available() { return 0; }
gf_probe_partial_owned() { return 0; }
gf_probe_remove() { return 0; }
gf_probe_restore() { return 0; }
gf_l3_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_addresses_services_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_prepare_firewall() { : > "$GF_RUN_ROOT/l3.fw"; }
gf_firewall_verify() { [ -f "$GF_RUN_ROOT/l3.fw" ]; }
gf_l3_claim() { : > "$GF_RUN_ROOT/l3.claimed"; : > "$GF_RUN_ROOT/l3.wan"; }
gf_l3_start_routing() { : > "$GF_RUN_ROOT/l3.route"; }
gf_l3_dns_record() {
    [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" ] || return 1
    printf '%s\n' "$$" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid"
    gf_identity "$$" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity"
}
gf_l3_dns_running() { [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity" ]; }
gf_l3_stop_dns() { rm -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity" "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf.staged"; }
gf_l3_stop_routing() { rm -f "$GF_RUN_ROOT/l3.route"; }
gf_l3_release() { rm -f "$GF_RUN_ROOT/l3.claimed" "$GF_RUN_ROOT/l3.wan" "$GF_RUN_ROOT/l3.fw"; }
gf_l3_routing_dns_off() { [ ! -e "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ ! -e "$GF_RUN_ROOT/l3.route" ]; }
gf_l3_wan_active_load() { [ -f "$GF_RUN_ROOT/l3.wan" ] || return 1; GF_WAN_IP=192.168.0.250; GF_WAN_PREFIX=24; GF_WAN_NET=192.168.0.0/24; GF_UPSTREAM=192.168.0.1; }
gf_l3_verify() { gf_l3_wan_active_load && [ -f "$GF_RUN_ROOT/l3.claimed" ] && [ -f "$GF_RUN_ROOT/l3.fw" ] && [ -f "$GF_RUN_ROOT/l3.route" ] && gf_l3_dns_running; }
gf_l3_verify_lease_lost() { return 1; }
gf_l3_recover() { gf_l3_stop_dns && gf_l3_stop_routing && gf_l3_release; }
gf_l3_wan_dhcp_stop() { return 0; }
gf_gateway_announce() { return 0; }
gf_legacy_announce() { return 0; }
gf_route_via_wan() { return 0; }
gf_health_key_ok() { return 0; }
gf_commission_digest() { printf '%064d\n' 0; }
gf_rules_read() { printf '0: from all lookup local\n32766: from all lookup main\n'; }
gf_ip() { return 0; }
PATCH
    export tmp_dm4="$tmp/e2e-bin/dnsmasq"
    cat >> "$GF_LIB_ROOT/qualified-platform" <<'PATCH2'
gf_dnsmasq() { "$tmp_dm4" "$@"; }
gf_probe_verify() { return 0; }
gf_probe_available() { return 0; }
gf_probe_remove() { return 0; }
gf_probe_restore() { return 0; }
gf_l3_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_addresses_services_off() { [ ! -f "$GF_RUN_ROOT/l3.claimed" ]; }
gf_l3_prepare_firewall() { : > "$GF_RUN_ROOT/l3.fw"; }
gf_firewall_verify() { [ -f "$GF_RUN_ROOT/l3.fw" ]; }
gf_l3_claim() { : > "$GF_RUN_ROOT/l3.claimed"; : > "$GF_RUN_ROOT/l3.wan"; }
gf_l3_start_routing() { : > "$GF_RUN_ROOT/l3.route"; }
gf_l3_dns_record() {
    [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf" ] || return 1
    printf '%s\n' "$$" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid"
    gf_identity "$$" > "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity"
}
gf_l3_dns_running() { [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ -r "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity" ]; }
gf_l3_stop_dns() { rm -f "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" "$GF_RUN_ROOT/ax53-fallback/dnsmasq.identity" "$GF_RUN_ROOT/ax53-fallback/dnsmasq.conf.staged"; }
gf_l3_stop_routing() { rm -f "$GF_RUN_ROOT/l3.route"; }
gf_l3_release() { rm -f "$GF_RUN_ROOT/l3.claimed" "$GF_RUN_ROOT/l3.wan" "$GF_RUN_ROOT/l3.fw"; }
gf_l3_routing_dns_off() { [ ! -e "$GF_RUN_ROOT/ax53-fallback/dnsmasq.pid" ] && [ ! -e "$GF_RUN_ROOT/l3.route" ]; }
gf_l3_wan_active_load() { [ -f "$GF_RUN_ROOT/l3.wan" ] || return 1; GF_WAN_IP=192.168.0.250; GF_WAN_PREFIX=24; GF_WAN_NET=192.168.0.0/24; GF_UPSTREAM=192.168.0.1; }
gf_l3_verify() { gf_l3_wan_active_load && [ -f "$GF_RUN_ROOT/l3.claimed" ] && [ -f "$GF_RUN_ROOT/l3.fw" ] && [ -f "$GF_RUN_ROOT/l3.route" ] && gf_l3_dns_running; }
gf_l3_verify_lease_lost() { return 1; }
gf_l3_recover() { gf_l3_stop_dns && gf_l3_stop_routing && gf_l3_release; }
gf_l3_wan_dhcp_stop() { return 0; }
gf_gateway_announce() { return 0; }
gf_legacy_announce() { return 0; }
gf_route_via_wan() { return 0; }
gf_health_key_ok() { return 0; }
gf_commission_digest() { printf '%064d\n' 0; }
gf_rules_read() { printf '0: from all lookup local\n32766: from all lookup main\n'; }
gf_ip() { return 0; }
PATCH2

    # 4a. Lock-bound handoff negative security checks
    test_ctx_observe() {
        gf_txn_ctx_write "$@" "$(gf_poll_now)" "$(gf_txn_ctx_digest "$GF_DATA_ROOT")"
    }
    gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/maint"
    ctx="$GF_RUN_ROOT/test.txn-ctx"
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000 || fail "valid handoff rejected"
    [ ! -e "$ctx" ] || fail "consumed handoff not unlinked"
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000

    # Replay / stale / mismatch rejections
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL fallback 3000
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    printf '55.00 10.00\n' > "$GF_CLOCK_FILE"
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    printf '#comment\n' >> "$GF_DATA_ROOT/gateway-failover/platform.conf"
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000
    sed -i '/^#comment$/d' "$GF_DATA_ROOT/gateway-failover/platform.conf"
    ln -s /etc/passwd "$ctx"
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000
    rm -f "$ctx"
    # Journal mismatch, lock-owner mismatch, clock rollback, corrupt timestamp & missing clock
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" pending:takeover primary 3000
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    printf '99999 1\n' > "$GF_RUN_ROOT/ax53-network.lock/owner"
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000
    gf_identity "$$" > "$GF_RUN_ROOT/ax53-network.lock/owner"
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    sed -i 's/ 50\.00$/ bad.clock/' "$ctx"
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    printf '49.00 10.00\n' > "$GF_CLOCK_FILE"
    reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    # Journal promotion preserves original ts + digest and forbids invalid upgrades or renewal
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    orig_line=$(cat "$ctx")
    orig_ts=${orig_line##* }
    printf '51.50 10.00\n' > "$GF_CLOCK_FILE"
    printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    gf_txn_ctx_promote_journal "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL pending:takeover primary 3000 || fail "valid promotion rejected"
    prom_line=$(cat "$ctx")
    [ "${prom_line##* }" = "$orig_ts" ] || fail "promotion artificially renewed original timestamp!"
    reject gf_txn_ctx_promote_journal "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL pending:takeover primary 3000
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" pending:takeover fallback
    printf 'pending:return\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    rm -f "$ctx"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    # Invalid transition contract (stable:NORMAL -> pending:return) must fail & unlink!
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    printf 'pending:return\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    reject gf_txn_ctx_promote_journal "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL pending:return primary 3000
    [ ! -e "$ctx" ] || fail "rejected promotion left txn-ctx on disk"
    # Promotion must NEVER re-create an absent/consumed txn-ctx or pass after >3000ms from original ts!
    reject gf_txn_ctx_promote_journal "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL pending:takeover primary 3000
    [ ! -e "$ctx" ] || fail "promote re-created absent txn-ctx"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    test_ctx_observe "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary
    printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf '53.50 10.00\n' > "$GF_CLOCK_FILE"
    reject gf_txn_ctx_promote_journal "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL pending:takeover primary 3000
    [ ! -e "$ctx" ] || fail "expired promote left txn-ctx"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"

    GF_CLOCK_FILE="$tmp/nonexistent.clock" reject gf_txn_ctx_consume "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 3000
    gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"

    # A slow verification must not mint a fresh observation at publication.
    gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/maint"
    obs_digest=$(gf_txn_ctx_digest "$GF_DATA_ROOT")
    printf '54.00 10.00\n' > "$GF_CLOCK_FILE"
    reject gf_txn_ctx_write "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 50.00 "$obs_digest"
    [ ! -e "$ctx" ] || fail "stale observation published"
    printf '50.50 10.00\n' > "$GF_CLOCK_FILE"
    reject gf_txn_ctx_write "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 50.00 invalid
    gf_txn_ctx_write "$ctx" "$GF_RUN_ROOT/ax53-network.lock" "$GF_DATA_ROOT" stable:NORMAL primary 50.00 "$obs_digest"
    [ "$(awk '{print $NF}' "$ctx")" = 50.00 ] || fail "publication changed observation timestamp"
    rm -f "$ctx"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"

    # 4b. End-to-end manual-takeover: subset-closed setter security keeps 6 ASIC readbacks (down from 8),
    #     run prepare-firewall in prep, pre-stage dnsmasq (staged=1), no flash txn.step cutover!
    echo 0 > "$GF_DATA_ROOT/readback.count"
    : > "$GF_DATA_ROOT/readback.trace"
    : > "$GF_TELEMETRY_LOG"
    : > "$GF_DATA_ROOT/dm.tests"
    PATH="$tmp/e2e-bin:$PATH" sh "$CLI" manual-takeover --confirmed-local-lab >/dev/null
    tk_reads=$(cat "$GF_DATA_ROOT/readback.count")
    [ "$tk_reads" -eq 6 ] || fail "manual-takeover expected 6 ASIC reads, got $tk_reads"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:FAILOVER ] || fail "takeover journal != stable:FAILOVER"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/transaction.step")" = "pending:takeover snapshot-profile" ] || fail "cutover steps wrote unnecessarily to UBIFS transaction.step"
    grep -q 'step=prepare-firewall ' "$GF_TELEMETRY_LOG" &&
        grep -q 'phase=prep step=prepare-firewall ' "$GF_TELEMETRY_LOG" || fail "prepare-firewall not in prep phase"
    grep -q 'step=dnsmasq-start-full .*staged=1' "$GF_TELEMETRY_LOG" || fail "pre-staged dnsmasq not reused"
    [ "$(wc -l < "$GF_DATA_ROOT/dm.tests")" -eq 1 ] || fail "dnsmasq --test ran more than once"

    # 4c. End-to-end manual-return: probe_primary consumes txn-ctx so transition() does NOT renew
    #     and rtl_reconnect keeps intermediate wan-test-pvid verify -> 7 ASIC readbacks (down from 10),
    #     includes pre_txn_ms in summary, leaves no stale txn-ctx!
    echo 0 > "$GF_DATA_ROOT/readback.count"
    : > "$GF_DATA_ROOT/readback.trace"
    : > "$GF_TELEMETRY_LOG"
    PATH="$tmp/e2e-bin:$PATH" sh "$CLI" manual-return --confirmed-local-lab >/dev/null
    ret_reads=$(cat "$GF_DATA_ROOT/readback.count")
    [ "$ret_reads" -eq 7 ] || fail "manual-return expected 7 ASIC reads, got $ret_reads"
    [ "$(cat "$GF_DATA_ROOT/gateway-failover/journal")" = stable:NORMAL ] || fail "return journal != stable:NORMAL"
    [ ! -e "$GF_RUN_ROOT/gateway-failover.txn-ctx" ] || fail "stale txn-ctx lingered after CLI exit"
    grep -q 'op=return.*pre_txn_ms=' "$GF_TELEMETRY_LOG" || fail "missing pre_txn_ms in return telemetry"

    # 4d. Partial-write batch recovery proof: simulate interrupted fence/reconnect
    #     leaving wan-fenced, lan-fenced, and wan-test-pvid -> normalize-fence recovers all 3 to fenced!
    gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/maint"
    for pstate in wan-fenced lan-fenced wan-test-pvid; do
        printf '%s\n' "$pstate" > "$GF_DATA_ROOT/asic.state"
        printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
        PATH="$tmp/e2e-bin:$PATH" "$GF_LIB_ROOT/qualified-platform" normalize-fence
        [ "$(cat "$GF_DATA_ROOT/asic.state")" = fenced ] || fail "normalize-fence failed to recover $pstate"
    done
    gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"

    # 4e. Queue telemetry split: queue-delay vs client-total + worker_ms
    qwrap="$tmp/e2e-q.sh"
    awk '/^controller_command\(\) \{/{inside=1} /^supervise\(\) \{/{inside=0} inside{print}' "$CLI" > "$qwrap"
    mkdir -p "$GF_RUN_ROOT/gateway-failover.queue"
    epoch=$(gf_identity "$$")
    printf '%s\n' "$epoch" > "$GF_RUN_ROOT/gateway-failover.controller"
    : > "$GF_TELEMETRY_LOG"
    (
        export RUN="$GF_RUN_ROOT"
        . "$qwrap"
        controller_identity() { cat "$GF_RUN_ROOT/gateway-failover.controller"; }
        controller_submit "$epoch" status >/dev/null 2>&1 || :
    ) &
    sub_pid=$!
    qi=0
    until [ -d "$GF_RUN_ROOT/gateway-failover.queue"/request.* ]; do
        qi=$((qi + 1)); [ "$qi" -lt 100 ] || { kill "$sub_pid" 2>/dev/null || :; fail "timeout waiting for queued request"; }
        sleep 0.05 2>/dev/null || sleep 1
    done
    req_dir=$(echo "$GF_RUN_ROOT/gateway-failover.queue"/request.*)
    printf '51.00 10.00\n' > "$GF_CLOCK_FILE"
    printf '51.20\n' > "$req_dir/started"
    : > "$req_dir/stdout"
    : > "$req_dir/stderr"
    printf '52.50 10.00\n' > "$GF_CLOCK_FILE"
    printf '0\n' > "$req_dir/result"
    wait "$sub_pid"
    grep -q 'step=queue-delay:status ' "$GF_TELEMETRY_LOG" || fail "missing queue-delay metric"
    grep -q 'step=client-total:status .*worker_ms=1300' "$GF_TELEMETRY_LOG" || fail "missing client-total/worker_ms split"

    echo "OK: End-to-end Build16 takeover=$tk_reads reads (was 8), failback=$ret_reads reads (was 10), partial-write recovery & queue split"

    # 4f. Point 1 end-to-end tests: >3000ms delay between reconcile() & transition(),
    #     profile drift before transition(), and prior context consumption MUST force live classify!
    # Create thin wrapper over ax53-failover functions so we test exact reconcile -> delay/drift -> transition flow.
    e2e_p1="$tmp/e2e-p1.sh"
    cat > "$e2e_p1" <<EOP1
. "$GF_LIB_ROOT/telemetry.sh"
. "$GF_LIB_ROOT/process-lock.sh"
. "$GF_LIB_ROOT/platform-l3.sh"
. "$GF_LIB_ROOT/control-profile.sh"
. "$GF_LIB_ROOT/transaction-profile.sh"
RUN="$GF_RUN_ROOT" DATA="$GF_DATA_ROOT" LIB="$GF_LIB_ROOT" CONF="$GF_DATA_ROOT/gateway-failover/config"
STATE="$GF_RUN_ROOT/gateway-failover.state" JOURNAL="$GF_DATA_ROOT/gateway-failover/journal"
CLOCK="$GF_CLOCK_FILE" LOCK="$GF_RUN_ROOT/ax53-network.lock" MAINTENANCE="$GF_RUN_ROOT/maint"
ADAPTER="$GF_LIB_ROOT/board-adapter" LAB_RECEIPT="$GF_DATA_ROOT/gateway-failover/lab-return.digest"
RECEIPT="$GF_DATA_ROOT/gateway-failover/commissioned.digest" SWITCH_PENDING="$GF_DATA_ROOT/managed-switch/transition.pending"
die() { echo "\$*" >&2; exit 1; }
say() { :; }
read_conf() { mode=lab interval=5 fail_samples=6 recovery_samples=24 auto_return=0; }
load_state() { phase=NORMAL count=0 probe=unknown action=none last=0 since=0; }
save_state() { :; }
reset_samples() { count=0; since=0; }
monotonic_now() { echo 50; }
read_conf
load_state
block() { die "\$*"; }
adapter_self_preflights() { return 0; }
bounded_adapter() { shift; GF_LIB_ROOT="$GF_LIB_ROOT" "\$ADAPTER" "\$@"; }
commission_token() { printf '%064d\n' 0; }
reconcile() {
$(awk '/^reconcile\(\) \{/{on=1;next} /^publish_supervised_led_sample\(\) \{/{on=0} on{print}' "$CLI")
transition() {
$(awk '/^transition\(\) \{/{on=1;next} /^cold_boot_dns_only_active\(\) \{/{on=0} on{print}' "$CLI")
EOP1
    # Case 4f.1: >3000ms delay between reconcile and transition -> expired txn-ctx unlinked -> 7 reads on takeover!
    printf 'primary\n' > "$GF_DATA_ROOT/asic.state"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    echo 0 > "$GF_DATA_ROOT/readback.count"
    PATH="$tmp/e2e-bin:$PATH" sh -c '
        set -eu
        . "'"$e2e_p1"'"
        gf_lock_acquire "$LOCK" "$MAINTENANCE"
        reconcile
        [ -f "$RUN/gateway-failover.txn-ctx" ] || exit 1
        printf "54.00 10.00\n" > "$GF_CLOCK_FILE"
        transition takeover >/dev/null
        gf_lock_release "$LOCK"
    '
    [ "$(cat "$GF_DATA_ROOT/readback.count")" -eq 7 ] || fail "4f.1 expired reconcile->transition did not re-classify (reads=$(cat "$GF_DATA_ROOT/readback.count"))"
    [ ! -e "$GF_RUN_ROOT/gateway-failover.txn-ctx" ] || fail "4f.1 left stale txn-ctx"

    # Case 4f.2: Profile mutation between reconcile and transition -> digest mismatch forces live re-classify (7 reads)!
    rm -f "$GF_RUN_ROOT/l3."* "$GF_RUN_ROOT/ax53-fallback/dnsmasq."*
    printf 'primary\n' > "$GF_DATA_ROOT/asic.state"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    echo 0 > "$GF_DATA_ROOT/readback.count"
    PATH="$tmp/e2e-bin:$PATH" sh -c '
        set -eu
        . "'"$e2e_p1"'"
        gf_lock_acquire "$LOCK" "$MAINTENANCE"
        reconcile
        [ -f "$RUN/gateway-failover.txn-ctx" ] || exit 1
        printf "#harmless-edit\n" >> "$GF_DATA_ROOT/gateway-failover/platform.conf"
        transition takeover >/dev/null
        gf_lock_release "$LOCK"
    '
    sed -i '/^#harmless-edit$/d' "$GF_DATA_ROOT/gateway-failover/platform.conf"
    [ "$(cat "$GF_DATA_ROOT/readback.count")" -eq 7 ] || fail "4f.2 profile drift reconcile->transition did not re-classify"

    # Case 4f.3: Context already consumed prior to transition -> transition refuses to mint new one -> live re-classify (7 reads)!
    rm -f "$GF_RUN_ROOT/l3."* "$GF_RUN_ROOT/ax53-fallback/dnsmasq."*
    printf 'primary\n' > "$GF_DATA_ROOT/asic.state"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    echo 0 > "$GF_DATA_ROOT/readback.count"
    PATH="$tmp/e2e-bin:$PATH" sh -c '
        set -eu
        . "'"$e2e_p1"'"
        gf_lock_acquire "$LOCK" "$MAINTENANCE"
        reconcile
        rm -f "$RUN/gateway-failover.txn-ctx"
        transition takeover >/dev/null
        gf_lock_release "$LOCK"
    '
    [ "$(cat "$GF_DATA_ROOT/readback.count")" -eq 7 ] || fail "4f.3 consumed txn-ctx before transition was renewed instead of re-classifying"

    # 4g. Point 2: Subset-closed grouped setters under silent driver no-op failures & recovery
    (
        . "$GF_LIB_ROOT/layout.sh"
        . "$GF_LIB_ROOT/rtl8367s.sh"
        NOOP_CMD=""
        : > "$tmp/4g.log"
        rtl_write() {
            local s
            printf 'w:%s\n' "$*" >> "$tmp/4g.log"
            if [ "$*" = "$NOOP_CMD" ]; then return 0; fi
            s=$(cat "$GF_DATA_ROOT/asic.state")
            case "$s:$*" in
                'primary:vlan set 4094 1 1') s=wan-fenced;;
                'primary:vlan set 2 65564 28') s=wan-test-pvid;;
                'wan-fenced:vlan set 2 65564 28') s=lan-fenced;;
                'wan-test-pvid:vlan set 4094 1 1') s=lan-fenced;;
                'lan-fenced:port pvid set 1 99 0') s=fenced;;
                'wan-test:port pvid set 1 2 0') s=wan-test-pvid;;
                'wan-test-pvid:vlan set 2 65566 28') s=primary;;
                *) return 1;;
            esac
            printf '%s\n' "$s" > "$GF_DATA_ROOT/asic.state"
        }
        rtl_classify() { cat "$GF_DATA_ROOT/asic.state"; }
        rtl_verify() { printf 'v:%s\n' "$1" >> "$tmp/4g.log"; [ "$(cat "$GF_DATA_ROOT/asic.state")" = "$1" ]; }

        # Silent no-op W1 -> W2 lands in wan-test-pvid -> verify lan-fenced blocks W3 -> normalize recovers to fenced
        printf 'primary\n' > "$GF_DATA_ROOT/asic.state"; : > "$tmp/4g.log"
        NOOP_CMD="vlan set 4094 1 1"
        reject rtl_fence 99
        ! grep -q '^w:port pvid set 1 99 0$' "$tmp/4g.log" || fail "W3 executed after silent W1 no-op!"
        [ "$(cat "$GF_DATA_ROOT/asic.state")" = wan-test-pvid ] || fail "unexpected subset state on W1 no-op"
        NOOP_CMD=""; rtl_normalize_fence 99 || fail "normalize_fence failed from wan-test-pvid"
        [ "$(cat "$GF_DATA_ROOT/asic.state")" = fenced ] || fail "normalize_fence did not reach fenced"

        # Silent no-op W2 -> W1 lands in wan-fenced -> verify lan-fenced blocks W3 -> normalize recovers to fenced
        printf 'primary\n' > "$GF_DATA_ROOT/asic.state"; : > "$tmp/4g.log"
        NOOP_CMD="vlan set 2 65564 28"
        reject rtl_fence 99
        ! grep -q '^w:port pvid set 1 99 0$' "$tmp/4g.log" || fail "W3 executed after silent W2 no-op!"
        [ "$(cat "$GF_DATA_ROOT/asic.state")" = wan-fenced ] || fail "unexpected subset state on W2 no-op"
        NOOP_CMD=""; rtl_normalize_fence 99 || fail "normalize_fence failed from wan-fenced"
        [ "$(cat "$GF_DATA_ROOT/asic.state")" = fenced ] || fail "normalize_fence did not reach fenced"

        # Silent no-op R1 in rtl_reconnect -> verify wan-test-pvid blocks R2 (no LAN split-brain!)
        printf 'wan-test\n' > "$GF_DATA_ROOT/asic.state"; : > "$tmp/4g.log"
        NOOP_CMD="port pvid set 1 2 0"
        reject rtl_reconnect 99
        ! grep -q '^w:vlan set 2 65566 28$' "$tmp/4g.log" || fail "R2 reconnected LAN after silent R1 PVID failure!"
        [ "$(cat "$GF_DATA_ROOT/asic.state")" = wan-test ] || fail "rtl_reconnect partial state corrupted"
    )
    echo "OK: Point 1 non-renewable txn-ctx E2E & Point 2 silent no-op subset-closed setter proof"

    # 4h. Point 3: Volatile record_step() interruption & warm/cold reboot recovery across ALL states + RC=42
    rm -f "$GF_RUN_ROOT/l3."* "$GF_RUN_ROOT/ax53-fallback/dnsmasq."*
    sed -n '/^case "${1:-}" in$/,/^preflight || fail /d; /^platform() { dispatch_step/{p;q}; p' \
        "$GF_LIB_ROOT/qualified-platform" > "$GF_LIB_ROOT/qp-sourceable"
    (
        PATH="$tmp/e2e-bin:$PATH"
        . "$GF_LIB_ROOT/qp-sourceable"
        gf_lock_acquire "$GF_RUN_ROOT/ax53-network.lock" "$GF_RUN_ROOT/maint"
        # Only physical Linux VLAN inventory is mocked; run the actual reset gate.
        control_linux_absent() { return 0; }
        ax53_vendor_quiescent() { return 0; }
        # Snapshot baseline seal in boot B0 (simulate interrupted live takeover after snapshot-profile)
        printf 'primary\n' > "$GF_DATA_ROOT/asic.state"
        printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
        rm -f "$GF_DATA_ROOT/gateway-failover/vid1.pending"
        preflight >/dev/null
        snapshot_profile
        # Warm reboot from every non-reset ASIC state into B1, then simulate 2nd reboot B2 checking gf_fallback_pending_state_valid!
        : > "$GF_RUN_ROOT/gateway-failover.arm.pending"
        gf_identity "$$" > "$GF_RUN_ROOT/gateway-failover.arm.pending"
        boot_old=$(gf_boot_id_current)
        vid1_maintenance() {
            local bdig cur_b
            bdig=$(gf_vid1_profile_digest "$DATA")
            cur_b=$(gf_boot_id_current)
            printf '%s install primary %s %s\n' "$GF_CONTROL_VID" "$bdig" "$cur_b" > "$DATA/vid1.owner"
            return 0
        }
        # Simulate new boot B1 != transaction.boot B0 via fake boot_id override
        b1_id="11111111-1111-4111-8111-111111111111"
        b2_id="22222222-2222-4222-8222-222222222222"
        printf '%s\n' "$b1_id" > "$tmp/fake_boot_id"
        gf_boot_id_current() { cat "$tmp/fake_boot_id"; }
        for warm_state in primary wan-fenced lan-fenced fenced fallback wan-test wan-test-pvid; do
            # Each iteration represents a new controller process after reboot.
            rtl_invalidate_asic
            printf '%s\n' "$warm_state" > "$GF_DATA_ROOT/asic.state"
            printf 'pending:takeover\n' > "$GF_DATA_ROOT/gateway-failover/journal"
            printf '%s\n' "$boot_old" > "$GF_DATA_ROOT/gateway-failover/transaction.boot"
            printf '%s install primary %s %s\n' "$GF_CONTROL_VID" "$(gf_vid1_profile_digest "$DATA")" "$boot_old" > "$DATA/vid1.owner"
            "$LIB/rtl-ownership" >/dev/null 2>&1 || :
            cat > "$GF_LIB_ROOT/rtl-ownership" <<ROWNER
#!/bin/sh
if [ "\${1:-}" = audit-reset-state ]; then cat "$GF_DATA_ROOT/asic.state"; exit 0; fi
exit 0
ROWNER
            chmod +x "$GF_LIB_ROOT/rtl-ownership"
            printf '%s\n' "$b1_id" > "$tmp/fake_boot_id"
            fallback_reset_rebuild l2-only || fail "4h warm reboot rebuild failed from $warm_state"
            [ "$(cat "$GF_DATA_ROOT/asic.state")" = fallback ] || fail "4h did not reach fallback from $warm_state"
            # Simulate immediate 2nd reboot B2 before boot-fallback-l3 updates transaction.boot:
            printf '%s\n' "$b2_id" > "$tmp/fake_boot_id"
            gf_fallback_pending_state_valid "$DATA" "$b2_id" post-phy || fail "4h 2nd-reboot validation failed after warm reboot from $warm_state (step=$(cat "$DATA/transaction.step"))"
        done
        # Also verify RC=42 WAN trial compensation (dns-only -> pending:takeover rebuild-fallback-l3-dns-only) survives next reboot!
        printf 'pending:return\n' > "$DATA/journal"
        printf '%s\n' "$boot_old" > "$DATA/transaction.boot"
        printf '%s install primary %s %s\n' "$GF_CONTROL_VID" "$(gf_vid1_profile_digest "$DATA")" "$boot_old" > "$DATA/vid1.owner"
        printf '%s\n' "$b1_id" > "$tmp/fake_boot_id"
        gf_journal_write "$DATA/journal" pending:takeover
        gf_transaction_step_record "$DATA" rebuild-fallback-l3-dns-only
        gf_fallback_pending_state_valid "$DATA" "$b1_id" post-phy || fail "4h RC=42 dns-only compensation failed post-reboot validation"
        rm -f "$GF_RUN_ROOT/gateway-failover.arm.pending"
        gf_lock_release "$GF_RUN_ROOT/ax53-network.lock"
    )
    echo "OK: Point 3 volatile cutover step, RC=42 & warm-reboot recovery across all 7 non-reset states verified"
)

###############################################################################
# 6. Point 4: Build15 (AX53-COMMISSION-V7) -> Build16 (AX53-COMMISSION-V8) upgrade compatibility
###############################################################################
(
    u6="$tmp/upg"
    if [ ! -f "$ROOT/rootfs/sbin/portspeed" ]; then
        echo "NOTE: rootfs not mounted at $ROOT/rootfs; skipping Build15->Build16 commission upgrade test in host checkout" >&2
        exit 0
    fi
    export GF_DATA_ROOT="$u6/data" GF_RUN_ROOT="$u6/run" GF_LIB_ROOT="$u6/lib" GF_ROOT="$u6/root" GF_CLOCK_FILE="$u6/clock"
    mkdir -p "$GF_DATA_ROOT/gateway-failover" "$GF_DATA_ROOT/managed-switch" "$GF_RUN_ROOT" "$GF_LIB_ROOT" "$u6/bin"
    cp -a "$ROOT/rootfs" "$GF_ROOT"
    python3 "$ROOT/scripts/patch-gateway-vendor-guards.py" "$GF_ROOT" >/dev/null
    cp "$LIB/"* "$GF_LIB_ROOT/" 2>/dev/null || :
    cp "$ROOT/scripts/collect-rtl-vlan-batch.sh" "$GF_LIB_ROOT/rtl-full-diagnostic"
    cp "$ROOT/scripts/rtl-vlan-batch.awk" "$GF_LIB_ROOT/rtl-vlan-batch.awk"
    cp "$ROOT/scripts/rtl-snapshot.awk" "$GF_LIB_ROOT/rtl-snapshot.awk"
    cp "$CLI" "$GF_ROOT/usr/sbin/ax53-failover"
    cp "$ROOT/mods/020-managed-switch-files/usr/lib/gateway-failover/wan-dhcp.script" "$GF_LIB_ROOT/"
    mkdir -p "$GF_LIB_ROOT/led-shim"
    cp "$LIB/led-shim/ledcli" "$GF_LIB_ROOT/led-shim/ledcli"
    for f in board.conf platform.conf offload-boot.conf native-l3-boot.conf control-autostart.conf; do :; done
    # Populate Build15 persisted configs cleanly
    printf 'control_vid=99\ncontrol_ip=192.168.250.1\npeer_ip=192.168.250.2\nboard_abi=ax53-v1-rtl8367s-1\n' > "$GF_DATA_ROOT/gateway-failover/board.conf"
    cp "$GF_DATA_ROOT/gateway-failover/board.conf" "$GF_DATA_ROOT/gateway-failover/control.profile"
    cat > "$GF_DATA_ROOT/gateway-failover/platform.conf" <<'P15'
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
P15
    cat > "$GF_DATA_ROOT/managed-switch/config" <<'M15'
enabled=1
profile=router-on-a-stick
wan_vid=4094
lan_vid=2
trunk_port=1
access_ports="2 3 4"
cpu_lan=1
cpu_wan=0
M15
    printf 'mode=software-only\n' > "$GF_DATA_ROOT/gateway-failover/offload-boot.conf"
    printf 'mode=l2-only\n' > "$GF_DATA_ROOT/gateway-failover/native-l3-boot.conf"
    printf 'managed\n' > "$GF_DATA_ROOT/gateway-failover/control-autostart.conf"
    printf 'stable:NORMAL\n' > "$GF_DATA_ROOT/gateway-failover/journal"
    printf 'mode=observe\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/config"
    printf 'mode=auto\ninterval=1\nfail_samples=3\nrecovery_samples=30\nauto_return=0\n' > "$GF_DATA_ROOT/gateway-failover/boot-desired.conf"
    # Verify Build15 persisted profiles pass Build16 validation directly
    . "$GF_LIB_ROOT/control-profile.sh"
    . "$GF_LIB_ROOT/platform-l3.sh"
    . "$GF_LIB_ROOT/managed-profile.sh"
    . "$GF_LIB_ROOT/commission-profile.sh"
    . "$GF_LIB_ROOT/offload-boot.sh"
    . "$GF_LIB_ROOT/native-l3-boot.sh"
    gf_control_load "$GF_DATA_ROOT/gateway-failover/board.conf" || fail "Build15 board.conf rejected"
    gf_l3_load "$GF_DATA_ROOT/gateway-failover/platform.conf" || fail "Build15 platform.conf rejected"
    gf_managed_profile_matches "$GF_DATA_ROOT/managed-switch/config" || fail "Build15 managed config rejected"
    . "$GF_LIB_ROOT/process-lock.sh"
    # Verify Build15 AX53-COMMISSION-V7 digest differs from Build16 AX53-COMMISSION-V8 and is rejected without auto-granting!
    # Populate remaining stub paths referenced by gf_commission_paths in mock GF_ROOT
    for p in $(gf_commission_paths "$GF_DATA_ROOT/gateway-failover" "$GF_LIB_ROOT" "$GF_ROOT"); do
        mkdir -p "$(dirname "$p")"
        [ -s "$p" ] || printf 'stub\n' > "$p"
    done
    # End-to-end CLI upgrade gate verification: boot-policy-resume, authorize-auto & set-auto MUST reject V7
    # without auto-granting mode=auto, and accept fresh Build16 V8 cycle!
    printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$GF_DATA_ROOT/gateway-failover/control.key"
    chmod 0600 "$GF_DATA_ROOT/gateway-failover/control.key"
    printf '50.00 10.00\n' > "$GF_CLOCK_FILE"
    sed -i "s|commission-token) gf_commission_digest .*|commission-token) gf_commission_digest \"\$DATA\" \"\$LIB\" \"$GF_ROOT\";;|" "$GF_LIB_ROOT/board-qualification" 2>/dev/null || :
    cat > "$GF_LIB_ROOT/board-adapter" <<B6AD
#!/bin/sh
case "\${1:-}" in
    commission-token)
        . "$GF_LIB_ROOT/commission-profile.sh"
        . "$GF_LIB_ROOT/offload-boot.sh"
        . "$GF_LIB_ROOT/native-l3-boot.sh"
        gf_commission_digest "$GF_DATA_ROOT/gateway-failover" "$GF_LIB_ROOT" "$GF_ROOT";;
    probe-primary) echo healthy;;
    verify-return|preflight) exit 0;;
    *) exit 0;;
esac
B6AD
    chmod +x "$GF_LIB_ROOT/board-adapter"
    cat > "$GF_LIB_ROOT/vendor-guard.sh" <<'V6'
ax53_vendor_quiescent() { return 0; }
gf_native_switch_lock_init() { : > "$1"; }
V6
    printf '#!/bin/sh\n[ "${1:-}" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n' > "$u6/bin/id"
    printf '#!/bin/sh\nexit 0\n' > "$u6/bin/flock"
    chmod +x "$u6/bin/id" "$u6/bin/flock"
    : > "$GF_RUN_ROOT/switch-set.lock"
    gf_boot_id_record "$GF_RUN_ROOT/ax53-managed-switch.boot-ready"
    gf_boot_id_record "$GF_RUN_ROOT/ax53-phy.boot-ready"
    : > "$GF_RUN_ROOT/ax53-wan-up.ok"
    # Replace commission check token helper inside ax53-failover copy so auto_reset_allowed uses $GF_ROOT
    cp "$CLI" "$u6/ax53-failover-v8"
    sed -i "s|gf_commission_digest \"\$DATA/gateway-failover\" \"\$LIB\" \"\"|gf_commission_digest \"\$DATA/gateway-failover\" \"\$LIB\" \"$GF_ROOT\"|" "$u6/ax53-failover-v8"
    chmod +x "$u6/ax53-failover-v8"

    v8_tok=$(gf_commission_digest "$GF_DATA_ROOT/gateway-failover" "$GF_LIB_ROOT" "$GF_ROOT") || fail "V8 digest computation failed"
    # Synthesize a V7 token using the same file list with AX53-COMMISSION-V7 prefix
    v7_list=$(gf_commission_paths "$GF_DATA_ROOT/gateway-failover" "$GF_LIB_ROOT" "$GF_ROOT")
    set -- $v7_list
    v7_tok=$({ printf '%s\n' AX53-COMMISSION-V7 "offload_boot=software-only" "native_l3_boot=l2-only" && sha256sum "$@"; } | sha256sum)
    v7_tok=${v7_tok%% *}
    [ "$v7_tok" != "$v8_tok" ] || fail "V7 and V8 commission tokens collapsed!"
    gf_commission_receipt_write "$GF_DATA_ROOT/gateway-failover/commissioned.digest" "$v7_tok"
    gf_commission_receipt_write "$GF_DATA_ROOT/gateway-failover/lab-return.digest" "$v7_tok"
    # Stale V7 receipts must NEVER validate against V8 token
    [ "$(gf_commission_receipt_read "$GF_DATA_ROOT/gateway-failover/commissioned.digest")" != "$v8_tok" ] || fail "V7 commissioned accepted as V8"
    [ "$(gf_commission_receipt_read "$GF_DATA_ROOT/gateway-failover/lab-return.digest")" != "$v8_tok" ] || fail "V7 lab-return accepted as V8"

    # 6a. boot-policy-resume with stale V7 receipts MUST fail & keep mode=observe (never auto-grant auto!)
    PATH="$u6/bin:$PATH" reject sh "$u6/ax53-failover-v8" boot-policy-resume 2> "$u6/resume.err"
    grep -q "saved auto policy retained; live qualification or authorization missing" "$u6/resume.err" || fail "boot-policy-resume failed for unrelated reason"
    grep -qx 'mode=observe' "$GF_DATA_ROOT/gateway-failover/config" || fail "V7 upgrade unexpectedly promoted config away from observe"
    [ -f "$GF_DATA_ROOT/gateway-failover/boot-desired.conf" ] || fail "boot-desired.conf discarded on V7 refusal"
    # 6b. set-auto & authorize-auto MUST refuse V7 receipts
    PATH="$u6/bin:$PATH" reject sh "$u6/ax53-failover-v8" set-auto 2> "$u6/auto.err"
    grep -q "commissioning required" "$u6/auto.err" || fail "set-auto failed for unrelated reason"
    sed -i 's/^mode=observe$/mode=lab/' "$GF_DATA_ROOT/gateway-failover/config"
    PATH="$u6/bin:$PATH" reject sh "$u6/ax53-failover-v8" authorize-auto --validated-local-lab 2> "$u6/auth.err"
    grep -q "verified manual takeover/return cycle required" "$u6/auth.err" || fail "authorize-auto failed for unrelated reason"
    # 6c. Fresh V8 lab cycle (lab-return.digest = v8_tok) unlocks authorize-auto -> set-auto without auto-migration!
    gf_commission_receipt_write "$GF_DATA_ROOT/gateway-failover/lab-return.digest" "$v8_tok"
    PATH="$u6/bin:$PATH" sh "$u6/ax53-failover-v8" authorize-auto --validated-local-lab >/dev/null || fail "V8 authorize-auto failed"
    [ "$(gf_commission_receipt_read "$GF_DATA_ROOT/gateway-failover/commissioned.digest")" = "$v8_tok" ] || fail "V8 commissioned.digest mismatch"
    PATH="$u6/bin:$PATH" sh "$u6/ax53-failover-v8" set-auto >/dev/null || fail "V8 set-auto failed after re-commissioning"
    grep -qx 'mode=auto' "$GF_DATA_ROOT/gateway-failover/config" || fail "V8 set-auto did not persist mode=auto"
    echo "OK: Build15->Build16 profile compatibility, strict AX53-COMMISSION-V7 CLI rejection without auto-grant & V8 re-commission"
)

###############################################################################
# 5. Reproducible synthetic micro-benchmark: Build15 19-cycle vs Build16 1-batch
###############################################################################
(
    command -v python3 >/dev/null 2>&1 || exit 0
    bdir="$tmp/bench"
    mkdir -p "$bdir/bin" "$bdir/driver"
    cp "$ROOT/scripts/collect-rtl-vlan-batch.sh" "$bdir/rtl-full-diagnostic"
    cp "$ROOT/scripts/rtl-vlan-batch.awk" "$bdir/rtl-vlan-batch.awk"
    cp "$ROOT/scripts/rtl-snapshot.awk" "$bdir/rtl-snapshot.awk"
    cp "$ROOT/mods/020-managed-switch-files/usr/lib/managed-switch/rtl-log.awk" "$bdir/rtl-log.awk"
    chmod +x "$bdir/rtl-full-diagnostic"
    sed -i \
        -e "s|export PATH=/sbin:/usr/sbin:/bin:/usr/bin|export PATH=\"$bdir/bin:/sbin:/usr/sbin:/bin:/usr/bin\"|" \
        -e "s|/lib/modules/4.4.60/qca-ssdk.ko|$bdir/qca-ssdk.ko|" \
        -e "s|/proc/driver/rtl8367s|$bdir/driver|g" \
        -e "s|/var/run/switch-set.lock|$bdir/driver/switch.lock|g" \
        "$bdir/rtl-full-diagnostic"
    : > "$bdir/driver/vlan"; : > "$bdir/driver/port"; : > "$bdir/driver/reg"
    : > "$bdir/driver/mib"; : > "$bdir/driver/lut"
    : > "$bdir/driver/log"; : > "$bdir/driver/exec.count"
    : > "$bdir/driver/switch.lock"
    cur_boot=$(cat /proc/sys/kernel/random/boot_id)
    printf '%s\n' "$cur_boot" > "$bdir/ax53-abi.verified"

    # Build exact 72-line operational dmesg payload matching rtl8367s printk format
    python3 - "$bdir/driver/op72" <<'PY'
import sys
lines = ["[  10.000000] bench-anchor\n"]
t = 1
for m, u in [("0","0"),("1001e","1c"),("0","0"),("0","0"),("0","0"),("10002","0"),("3","1")]:
    for f in (f"mbr={m}", f"untag={u}", "fid_msti=0", "envlanpol=0", "ivl_en=1", "meteridx=0", "vbpen=0", "vbpri=0"):
        lines.append(f"[  10.{t:06d}] {f}\n"); t += 1
for p, pv, pt in [(0,4094,0),(1,2,1),(2,2,0),(3,2,0),(4,2,0),(16,1,1),(17,1,0)]:
    lines.append(f"[  10.{t:06d}] pvid={pv} priority=0\n"); t += 1
    lines.append(f"[  10.{t:06d}] type={pt}\n"); t += 1
lines.append(f"[  10.{t:06d}] get asic reg addr 7a9 value df\n"); t += 1
lines.append(f"[  10.{t:06d}] get asic reg addr 7aa value 1004\n")
open(sys.argv[1] + ".full", "w").writelines(lines)
open(sys.argv[1] + ".anchor", "w").write(lines[0])
PY
    cat > "$bdir/bin/dmesg" <<DM
#!/bin/sh
echo dmesg >> "$bdir/driver/exec.count"
n=\$(cat "$bdir/driver/dmesg.n" 2>/dev/null || echo 0)
n=\$((n + 1))
echo "\$n" > "$bdir/driver/dmesg.n"
if [ \$((n % 2)) -eq 1 ]; then
    cat "$bdir/driver/op72.anchor"
else
    cat "$bdir/driver/op72.full"
fi
DM
    cat > "$bdir/bin/flock" <<'FL'
#!/bin/sh
exit 0
FL
    cat > "$bdir/bin/awk" <<AW
#!/bin/sh
echo awk >> "$bdir/driver/exec.count"
exec /usr/bin/awk "\$@"
AW
    chmod +x "$bdir/bin/dmesg" "$bdir/bin/flock" "$bdir/bin/awk"

    # Measure Build16 unified 1-batch double-scan + pure-shell clock/proc helpers (3 runs)
    : > "$bdir/driver/exec.count"
    b16_ms=$(python3 - "$bdir" "$LIB" <<'PY'
import os, subprocess, sys, time
bdir, lib = sys.argv[1], sys.argv[2]
env = os.environ.copy()
env["PATH"] = f"{bdir}/bin:" + env["PATH"]
env["GF_RTL_DRIVER_DIR"] = f"{bdir}/driver"
env["GF_RTL_LOCK"] = f"{bdir}/driver/switch.lock"
env["GF_RTL_AWK"] = f"{bdir}/rtl-vlan-batch.awk"
env["GF_RTL_SNAPSHOT_AWK"] = f"{bdir}/rtl-snapshot.awk"
env["GF_RUN_ROOT"] = bdir
env["GF_CLOCK_FILE"] = "/proc/uptime"
t0 = time.monotonic()
for _ in range(3):
    subprocess.check_call(
        ["sh", f"{bdir}/rtl-full-diagnostic", "--scoped-observation", f"{bdir}/rtl-vlan-batch.awk", "--operational-layout", f"{bdir}/rtl-log.awk", f"{bdir}/rtl-snapshot.awk", "7", "99"],
        env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    )
    subprocess.check_call(
        ["sh", "-c", f'. "{lib}/telemetry.sh"; . "{lib}/process-lock.sh"; gf_mono_now >/dev/null; gf_mono_diff_ms 10.05 11.20 >/dev/null; gf_proc_start $$ >/dev/null'],
        env=env, stdout=subprocess.DEVNULL
    )
dt_ms = (time.monotonic() - t0) * 1000.0 / 3.0
print(f"{dt_ms:.1f}")
PY
)
    b16_execs=$(($(wc -l < "$bdir/driver/exec.count") / 3))
    b16_dmesg=$(($(grep -c '^dmesg$' "$bdir/driver/exec.count") / 3))
    b16_awk=$(($(grep -c '^awk$' "$bdir/driver/exec.count") / 3))

    # Measure Build15-equivalent unbatched shell pattern (76 dmesg + 78 awk + 4 awk clock/proc calls)
    b15_ms=$(python3 - "$bdir" <<'PY'
import os, subprocess, sys, time
bdir = sys.argv[1]
env = os.environ.copy()
env["PATH"] = f"{bdir}/bin:" + env["PATH"]
script = f'''
i=0
while [ "$i" -lt 76 ]; do dmesg >/dev/null; i=$((i+1)); done
i=0
while [ "$i" -lt 82 ]; do awk 'BEGIN{{print 1}}' >/dev/null; i=$((i+1)); done
'''
t0 = time.monotonic()
for _ in range(3):
    subprocess.check_call(["sh", "-c", script], env=env)
dt_ms = (time.monotonic() - t0) * 1000.0 / 3.0
print(f"{dt_ms:.1f}")
PY
)

    [ "$b16_dmesg" -eq 4 ] || fail "benchmark expected 4 dmesg per Build16 double-scan, got $b16_dmesg"
    [ "$b16_awk" -eq 2 ] || fail "benchmark expected exact 2 awk per Build16 double-scan, got $b16_awk"
    echo "OK: Synthetic micro-benchmark (Docker x86 host, non-hardware): Build15-pattern=${b15_ms}ms (158+ dmesg/awk execs) vs Build16-unified=${b16_ms}ms (${b16_execs} dmesg/awk execs: ${b16_dmesg} dmesg + ${b16_awk} awk)"
)
