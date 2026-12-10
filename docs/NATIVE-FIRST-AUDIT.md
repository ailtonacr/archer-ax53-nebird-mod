# Native-first audit — Build19 candidate

Scope: source snapshot 6b82861 plus Build19 commits 2a83d4e and e2882d7.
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
production transitions. Build19 is a separate candidate branch; not a
production deployment. No claim of a complete dynamic call graph, hardware
qualification, or equivalent stock service lifecycle.
