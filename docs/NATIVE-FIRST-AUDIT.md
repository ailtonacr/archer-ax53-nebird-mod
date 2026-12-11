# Native-first audit — Build18 (single candidate)

Historical inventory baseline: source snapshot 6b82861 plus former experimental commits 2a83d4e and e2882d7. Current scope is Build18 only; see closure section below.
This is static source evidence, not live hardware qualification. No change to
the active Build17 firmware. Counts exclude generated packaging artifacts and
are not dynamic call counts.

## Runtime library inventory

All tracked files below are covered by the firmware packaging allowlist.
Static consumers count literal path/name references; generated invocations
and shell function dispatch still require contract tests.

| Module | Lines | Decision | Static consumers |
| --- | ---: | --- | ---: |
| board-adapter | 69 | KEEP: dispatcher and diagnostics | 9 |
| board-qualification | 873 | KEEP: physical authority and service ownership | 15 |
| commission-profile.sh | 85 | KEEP: runtime integrity | 6 |
| control-autostart.sh | 207 | KEEP: boot ownership and durable intent | 9 |
| control-contract.sh | 159 | KEEP: control VLAN protocol and isolation | 6 |
| control-profile.sh | 57 | KEEP: validated profiles | 24 |
| core.sh | 103 | KEEP: state machine | 9 |
| disarmed-boot.sh | 264 | KEEP: boot recovery | 4 |
| gf-health | binary | KEEP: compiled native client | 11 |
| health-client.sh | 20 | KEEP: native UDP semantic health | 4 |
| layout.sh | 24 | KEEP: ASIC layout contract | 7 |
| led-shim/ledcli | 48 | KEEP: private stock renderer bridge | 8 |
| managed-profile.sh | 15 | KEEP: profile validation | 12 |
| native-l3-boot.sh | 83 | KEEP: stock daemon exclusion | 11 |
| offload-boot.sh | 45 | KEEP: boot policy | 10 |
| offload-ecm.sh | 157 | REUSE: stock ECM debugfs; qualify on bench | 5 |
| offload-policy.sh | 52 | KEEP: module dependency proof | 5 |
| platform-l3.sh | 1574 | REPLACE selectively: native ip/iptables/dnsmasq/udhcpc; preserve ownership | 21 |
| primary-probe.sh | 96 | KEEP: isolated routing probe using ip | 5 |
| process-lock.sh | 502 | REPLACE selectively: shared clock; keep boot/PID/ownership | 34 |
| qualified-platform | 1007 | KEEP: ownership and transaction execution; reuse kernel primitives | 10 |
| rtl-getter-probe | 20 | KEEP: stock RTL8367S driver primitives and qualified readback | 5 |
| rtl-getter.awk | 84 | KEEP: stock RTL8367S driver primitives and qualified readback | 4 |
| rtl-log-delta.awk | 12 | KEEP: stock RTL8367S driver primitives and qualified readback | 4 |
| rtl-ownership | 258 | KEEP: stock RTL8367S driver primitives and qualified readback | 10 |
| rtl-readback | 84 | KEEP: stock RTL8367S driver primitives and qualified readback | 15 |
| rtl-readback.awk | 60 | KEEP: stock RTL8367S driver primitives and qualified readback | 4 |
| rtl8367s.sh | 112 | KEEP: stock RTL8367S driver primitives and qualified readback | 6 |
| telemetry.sh | 245 | REPLACE selectively: duplicate clock only | 9 |
| transaction-profile.sh | 225 | KEEP: durable transaction seals | 15 |
| transition.sh | 141 | KEEP: ordered state transition; shared clock | 6 |
| vendor-guard.sh | 179 | KEEP: exclusion of stock writers | 14 |
| vid1-transition.sh | 226 | KEEP: physical isolation and rollback | 14 |
| wan-dhcp.script | 112 | REUSE: udhcpc/flock; keep event-only publisher | 7 |
| wan-led-bridge.sh | 77 | REUSE: ledcli stock; keep observation and ownership | 9 |

## Stock mechanisms and compatibility

- Native ip/iptables already perform the kernel operations. ARM xtables-multi
  help confirms iptables-restore --test/--noflush/--table. This does not prove
  the actual kernel transaction, foreign-chain preservation or cross-table
  atomicity. Keep the current rules until scoped restore is qualified.
- Native dnsmasq 2.83 supports DHCP and IPv6, but not DHCPv6 or conntrack
  integration. The new shared staging helper validates full/DNS-only using
  dnsmasq --test before publication. No stock daemon restart.
- Native /sbin/netifd and its DHCP scripts have global UCI, proto_update,
  default routes and hotplug behavior. They are guarded in managed mode.
  Current controller uses stock udhcpc and a lease-event-only publisher
  with stock flock; replacing the publisher with vendor callback is not
  equivalent to exclusive table 203 and transaction ownership.
- Native conntrack 1.0.0 provides -S/-C. Read-only statistics do not qualify
  NSS flow drain; do not run global delete/flush.
- Native stock renderer remains ledcli/switch_led through a private shim.
  Do not replace the global ledcli or write GPIO. Native switch writes
  already use RTL8367S driver primitives. Qualcomm ssdk_sh is not proven
  equivalent for the external RTL8367S ASIC.
- Native flock already serializes WAN event publication and LED rendering.
  Directory ownership retains process identity, boot/journal and unknown
  lock recovery semantics; replacing it with flock alone is not equivalent.
- GF3/HMAC legacy implementation moved byte-identically to OpenWrt scope.
  The installed OpenWrt path and GF2/GF3 compatibility remain unchanged.
  The historical Build14 independent verifier is intentionally untouched.

## Gates

Build18 physical qualification is still required before accelerated
production transitions. The former Build19 branch is historical; all changes
belong to Build18, not a production deployment. No claim of a complete dynamic call graph, hardware
qualification, or equivalent stock service lifecycle.

## Static dependency graph (consumer to referenced module)

Literal path/name references, including packaging, fixtures and compatibility.
This graph is a navigation aid, not a complete dynamic call graph.

- **board-adapter**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-control-autostart.sh`, `scripts/test-gateway-failover.sh`, `scripts/test-gateway-transition.sh`, `scripts/test-vid1-platform.sh`
- **board-qualification**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/patch-gateway-vendor-guards.py`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-build17-healthcheck.sh`, `scripts/test-fallback-reset-recovery.sh`, `scripts/test-managed-switch.sh`, `scripts/test-native-l3-boot.sh`, `scripts/test-rtl-snapshot.py`, `scripts/test-vid1-platform.sh`, `scripts/verify-build14-independent.sh`
- **commission-profile.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-commission-profile.sh`, `scripts/verify-build14-independent.sh`
- **control-autostart.sh**: `mods/020-managed-switch-files/etc/init.d/gateway-failover`, `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/vendor-guard.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/test-control-autostart.sh`, `scripts/test-disarmed-boot.sh`
- **control-contract.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch.sh`, `scripts/test-gateway-control.sh`, `scripts/test-gateway-l3.sh`
- **control-profile.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-ownership`, `mods/020-managed-switch-files/usr/lib/gateway-failover/vendor-guard.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/wan-dhcp.script`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `openwrt/gateway-failover/ax53-gateway-control.init`, `openwrt/gateway-failover/control-uci.sh`, `openwrt/gateway-failover/health-monitor.sh`, `openwrt/gateway-failover/health.cgi`, `openwrt/gateway-failover/install-files.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-control-autostart.sh`, `scripts/test-disarmed-boot.sh`, `scripts/test-gateway-control.sh`, `scripts/test-gateway-health-cgi.sh`, `scripts/test-native-l3-boot.sh`, `scripts/test-rtl-ownership.sh`, `scripts/test-stock-network-profile.sh`, `scripts/test-wan-dhcp-reconciliation.sh`
- **core.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/patch-gateway-vendor-guards.py`, `scripts/test-build17-healthcheck.sh`, `scripts/test-build17-supervisor.sh`, `scripts/test-gateway-failover.sh`, `scripts/test-native-l3-boot.sh`
- **disarmed-boot.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/test-disarmed-boot.sh`
- **gf-health**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/health-client.sh`, `mods/020-managed-switch.sh`, `openwrt/gateway-failover/ax53-gateway-control.init`, `openwrt/gateway-failover/gf-health.sha256`, `openwrt/gateway-failover/install-files.sh`, `openwrt/gateway-failover/prepare-update.sh`, `scripts/build-gf-health.sh`, `scripts/test-build17-healthcheck.sh`, `scripts/test-gf-health-udp.py`
- **health-client.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch.sh`, `scripts/test-build17-healthcheck.sh`
- **layout.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-adapter`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-gateway-transition.sh`
- **led-shim/ledcli**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-gateway-failover.sh`, `scripts/test-managed-switch.sh`, `scripts/test-wan-led-bridge.sh`
- **managed-profile.sh**: `mods/020-managed-switch-files/etc/init.d/managed-switch`, `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-ownership`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-disarmed-boot.sh`, `scripts/test-gateway-transition.sh`, `scripts/test-rtl-ownership.sh`
- **native-l3-boot.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/vendor-guard.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/ecm-isolated-lab.sh`, `scripts/patch-gateway-vendor-guards.py`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-commission-profile.sh`, `scripts/test-control-autostart.sh`, `scripts/test-native-l3-boot.sh`
- **offload-boot.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/vendor-guard.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/ecm-isolated-lab.sh`, `scripts/patch-gateway-vendor-guards.py`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-commission-profile.sh`, `scripts/test-offload-boot.sh`
- **offload-ecm.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch.sh`, `scripts/ecm-isolated-lab.sh`, `scripts/test-offload-ecm.sh`
- **offload-policy.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch.sh`, `scripts/test-commission-profile.sh`, `scripts/test-offload-policy.sh`
- **platform-l3.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/wan-dhcp.script`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `openwrt/gateway-failover/health.cgi`, `openwrt/gateway-failover/install-files.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-control-autostart.sh`, `scripts/test-gateway-control.sh`, `scripts/test-gateway-health-cgi.sh`, `scripts/test-gateway-l3.sh`, `scripts/test-gateway-transition.sh`, `scripts/test-native-l3-boot.sh`, `scripts/test-network-profile.sh`, `scripts/test-primary-probe.sh`, `scripts/test-stock-network-profile.sh`, `scripts/test-wan-dhcp-reconciliation.sh`, `scripts/verify-build14-independent.sh`
- **primary-probe.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch.sh`, `scripts/test-primary-probe.sh`
- **process-lock.sh**: `mods/020-managed-switch-files/etc/init.d/gateway-failover`, `mods/020-managed-switch-files/etc/init.d/managed-switch`, `mods/020-managed-switch-files/usr/lib/gateway-failover/board-adapter`, `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/led-shim/ledcli`, `mods/020-managed-switch-files/usr/lib/gateway-failover/offload-ecm.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-getter-probe`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-ownership`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-readback`, `mods/020-managed-switch-files/usr/lib/gateway-failover/vendor-guard.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/wan-dhcp.script`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/ecm-isolated-lab.sh`, `scripts/patch-gateway-vendor-guards.py`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-control-autostart.sh`, `scripts/test-controller-queue.sh`, `scripts/test-disarmed-boot.sh`, `scripts/test-gateway-boot-identity.sh`, `scripts/test-gateway-failover.sh`, `scripts/test-gateway-journal.sh`, `scripts/test-managed-switch.sh`, `scripts/test-offload-ecm.sh`, `scripts/test-rtl-ownership.sh`, `scripts/test-rtl-snapshot.py`, `scripts/test-transaction-profile.sh`, `scripts/test-vendor-guard.sh`, `scripts/test-wan-dhcp-reconciliation.sh`, `scripts/test-wan-led-bridge.sh`
- **qualified-platform**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-adapter`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-build17-healthcheck.sh`, `scripts/test-control-autostart.sh`, `scripts/test-fallback-reset-recovery.sh`, `scripts/test-managed-switch.sh`, `scripts/test-vid1-platform.sh`
- **rtl-getter-probe**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/test-managed-switch.sh`, `scripts/test-rtl-getters.sh`
- **rtl-getter.awk**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch.sh`, `scripts/test-managed-switch.sh`, `scripts/test-rtl-getters.sh`
- **rtl-log-delta.awk**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch.sh`, `scripts/test-managed-switch.sh`, `scripts/test-rtl-getters.sh`
- **rtl-ownership**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-readback`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-commission-profile.sh`, `scripts/test-fallback-reset-recovery.sh`, `scripts/test-rtl-ownership.sh`, `scripts/test-rtl-snapshot.py`
- **rtl-readback**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-adapter`, `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-getter-probe`, `mods/020-managed-switch-files/usr/lib/managed-switch/rtl-readback`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-managed-switch.sh`, `scripts/test-rtl-getters.sh`, `scripts/test-rtl-snapshot.py`, `scripts/test-vid1-platform.sh`
- **rtl-readback.awk**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch.sh`, `scripts/test-gateway-control.sh`, `scripts/test-rtl-snapshot.py`
- **rtl8367s.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-gateway-transition.sh`
- **telemetry.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/transition.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-build17-supervisor.sh`, `scripts/test-offload-ecm.sh`
- **transaction-profile.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-ownership`, `mods/020-managed-switch-files/usr/lib/gateway-failover/vendor-guard.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-commission-profile.sh`, `scripts/test-control-autostart.sh`, `scripts/test-disarmed-boot.sh`, `scripts/test-rtl-ownership.sh`, `scripts/test-transaction-profile.sh`
- **transition.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-control-autostart.sh`, `scripts/test-gateway-transition.sh`
- **vendor-guard.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-ownership`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/ecm-isolated-lab.sh`, `scripts/patch-gateway-vendor-guards.py`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-control-autostart.sh`, `scripts/test-disarmed-boot.sh`, `scripts/test-gateway-failover.sh`, `scripts/test-rtl-ownership.sh`, `scripts/test-vendor-guard.sh`
- **vid1-transition.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform`, `mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-ownership`, `mods/020-managed-switch-files/usr/lib/gateway-failover/vendor-guard.sh`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch-files/usr/sbin/ax53-switch`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-control-autostart.sh`, `scripts/test-disarmed-boot.sh`, `scripts/test-rtl-ownership.sh`, `scripts/test-vid1-transition.sh`
- **wan-dhcp.script**: `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/platform-l3.sh`, `mods/020-managed-switch.sh`, `scripts/test-build16-asic-critical-path.sh`, `scripts/test-control-autostart.sh`, `scripts/test-wan-dhcp-reconciliation.sh`, `scripts/verify-build14-independent.sh`
- **wan-led-bridge.sh**: `mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification`, `mods/020-managed-switch-files/usr/lib/gateway-failover/commission-profile.sh`, `mods/020-managed-switch-files/usr/lib/gateway-failover/led-shim/ledcli`, `mods/020-managed-switch-files/usr/sbin/ax53-failover`, `mods/020-managed-switch.sh`, `scripts/test-build15-performance-reliability.sh`, `scripts/test-commission-profile.sh`, `scripts/test-gateway-failover.sh`, `scripts/test-wan-led-bridge.sh`

## Critical dynamic dispatch paths (manual review)

- CLI -> board-adapter -> qualified-platform -> board-qualification -> native_off / offload_off.
- qualified-platform -> transition.sh -> gf_step -> platform dispatcher -> RTL8367S/L3 primitives.
- udhcpc -> wan-dhcp.script -> flock/event queue -> controller process-dhcp-events -> WAN reconciliation.
- gateway init -> boot control/ownership -> reconcile/monitor -> native UDP gf-health.
- switch_led -> private ledcli shim -> validated journal/boot observation -> original ledcli.
- OpenWrt legacy CGI -> OpenWrt-scoped health-auth and health-legacy-handler; UDP server is independent.
- Lab script -> native ECM debugfs + timeout; not included in production packaging.

## Native firewall backend status

Canonical rule stream, candidate per-table noflush application and scoped compensation
are implemented in d5dcec9, 605a523 and bd6ed6d. The existing backend remains selected.
No cross-table atomicity claim. If ownership or compensation cannot be proved, do not
enable forwarding or automatically fall back to the imperative backend.

## Build18 — dispatch and packaging closure (209d3c1)

The frozen-source audit now runs during preparation and independent
verification. It checks 51 source-to-image mappings, complete runtime library
membership and commissioning coverage, and the following literal boundaries:
29 CLI calls, 38 adapter verbs, 71 platform verbs, 32 transition steps and
25 qualification calls. The missing CLI verify-fenced forwarding edge was
corrected without changing platform preflight or the fenced readback itself.

Indirect calls reviewed in the runtime:

| Boundary | Source of command | Existing constraint |
| --- | --- | --- |
| CLI transition | direction / verify-direction | takeover or return, with corresponding verify verb |
| CLI reconcile | verification / verify | verify-return, verify-takeover; existing journal-specific recovery checks |
| CLI maintenance | positional command | enclosing VID1, control Linux and control boot case arms |
| Adapter | positional command | explicit adapter case arms; plan is handled locally |
| Platform | platform / dispatch_step | ordered transition steps and explicitly enumerated outer commands |
| Qualification | QUAL / gf_qual | same bq_dispatch contract for external and sourceable implementations |
| OpenWrt | install-files.sh, health.cgi, health-monitor.sh, init | control-profile, platform-l3, control-runtime, legacy auth/handler, native gf-health binary |
| Stock integration | init, hotplug, patched vendor guards and private LED shim | package and commission inventory; native service ownership retained |

The literal checker is deliberately bounded to the known dispatch syntax.
It is not a general shell interpreter or dynamic call-graph proof. Changes
to dispatch syntax require updating the checker and reviewing the
corresponding indirect calls. Graphify is supplementary, not the authority.
Historical module line counts above are not current metrics. No module was
removed solely on graph degree; OpenWrt and Build17 rollback remain intact.
