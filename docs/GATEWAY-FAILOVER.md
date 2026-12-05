# AX53 gateway failover — current status and qualification gates

Reviewed 2026-12-05 on `feat/managed-switch-router-on-a-stick`, continuing from implementation `15a1e1d` and documentation `59d032d`.

**Status: candidate implementation, not qualified for deployment.** Factory switch profile and failover policy remain disabled. The observer is explicitly opt-in and cannot perform automatic hardware transitions. The qualification executable and production profile are deliberately absent. No firmware was built or flashed. The stock source snapshot, MIBIB, NAND layout, removal of custom NetBird and no-Actions/no-tags policy remain unchanged.

## Architecture

- Stock TP-Link SPA → `managed_switch.lua` → `ax53-switch` (L2) and `ax53-failover` (policy/status). Lua checks the observer's mode and running postcondition after a service action; a vendor init return code alone is not success.
- Observer: consistent stock init links `S99gateway-failover` and `K04gateway-failover`; the early observer boot entry is a no-op. The managed-switch service applies its profile first and starts observation only after successful application and only when policy is observe. The runner uses an observe-only tick and cannot turn into an auto runner after a policy change.
- Default checks: 5 seconds; minimum elapsed failure/recovery windows 30/120 seconds (6/24 sample intervals); automatic return off. Changing any policy parameter, including auto_return, invalidates the sample window. Unqualified ICMP never authorizes takeover.
- `board-adapter` → `transition.sh` → `qualified-platform` → `rtl8367s.sh` / `platform-l3.sh`. The required independently verified `board-qualification` is absent. The packaging gate refuses an unreviewed copy; no runtime profile is shipped.
- Fixed topology: LAN1 trunk, WAN VID4094/PHY0, LAN VID2/PHY1–4, CPU16; LAN2–4 access and Wi-Fi retained on LAN. `managed-profile.sh` rejects any configured topology other than the exact supported profile; physical readback remains required. AX53 management 172.24.0.2, gateway 172.24.0.1, modem 192.168.0.1, primary WAN 192.168.0.3. Control VID/subnet, fallback WAN reservation, DHCP pool and DNS must be explicitly reserved and validated. Example values and test fixtures are not production reservations.
- Candidate L3 uses existing ip, iptables and dnsmasq; routing table 203, rule priorities 10303/10304, dedicated AX53GF_* chains. No persistent vendor UCI changes. The profile parser rejects overlapping known reservations, duplicate keys, local/overlay DNS dependence and invalid addresses. Full inventory and pool/lease overlap remain hardware/configuration gates.

## Transactions and recovery

Takeover: verify primary layout and native services off → snapshot the explicit profile → fence production VLANs from LAN1 → enable local WAN → install scoped firewall → claim gateway → enable routing → start DHCP/DNS → verify physical and L3 state.
Return: verify fallback and isolated primary readiness → stop DHCP/DNS → stop forwarding/remove exact policy resources → release candidate addresses and chains → disable local WAN → verify isolated services off → reconnect primary → verify normal.

Durable journal `/tp_data/gateway-failover/journal` records pending intent before mutations and stable state only after verification. `transaction.profile` preserves the exact input profile; `transaction.step` records the last attempted mutation, not proof of completion. Mutating platform operations require the matching intent, unchanged profile, appropriate physical layout, service ownership, and a live ancestor holding the network lock. This is an accident-prevention mechanism, not a security boundary against root.

Shared runtime locks contain PID and proc start time. Unknown or live locks cannot be reclaimed. `lock-status` is read-only. `recover-locks --confirmed-quiescent` is for an operator in local maintenance only after independently establishing that all writers and their children are quiescent; it does not remove journals. A dead PID does not prove absence of children. Do not delete orphaned locks or journals blindly; an ownerless/unverifiable lock is retained. No automatic stale-lock recovery.

Two-stage explicit recovery is implemented but remains gated on physical qualification:

1. Establish independent access via LAN2–4 and confirm no concurrent writers. Inspect the journal, attempted step, profile, actual VLAN table and active processes/routes/firewall. If fencing cannot be verified, stop. Do not reconnect the trunk or claim the gateway.
2. `recover-isolated` requires pending takeover/return, a qualified board, verified fencing, unchanged profile, and independently verified ownership of candidate resources. It stops/removes only known candidate resources (exact rules/routes, addresses, owned chains and daemon identity), detaches local WAN if necessary and verifies fully isolated state. The pending journal remains; the primary is **not** reconnected. Unreadable state, unexpected rules/references, or an ambiguous daemon identity blocks progress.
3. `recover-primary` requires freshly verified isolated state and isolated primary readiness before reconnection, followed by normal verification. A failed step retains pending intent. Only verified success records stable:NORMAL. If the physical system is already completely normal or fallback, read-only reconcile-normal/reconcile-fallback can record that verified state instead.
4. Never treat managed-switch stock rollback as gateway recovery: it restores L2 only and may reconnect LAN1.

DNS daemon identity includes PID/start time. Both reserved policy rule priorities and read errors are checked; cleanup uses exact route deletion rather than a table flush. Chain cleanup refuses extra references and preserves unrelated chains. Actual rules, daemon ownership, packet paths, kernel/driver behavior and crash durability require independent hardware validation.

## Vendor coordination

The extracted-rootfs patcher validates exact anchors before writing any patched files. Guards cover observed switch/65-iptv/iptv_core entrypoints, native network/networkx/firewall/NAT/dnsmasq/radvd/dhcp6s entrypoints and firewall/NAT/IPv6 iface callbacks. Reapply after vendor unlock remains bounded and can leave a deferred marker. Factory disabled and ordinary observe policies preserve normal stock execution. These entrypoint guards are **not proof of exclusive ownership**: stock may reset VLANs before reapply, binary and already-running/asynchronous callbacks can still mutate state, and boot/power-loss fencing must be validated. No auto activation before these gates.

## Remaining gates

| Priority | Required work |
| --- | --- |
| P0 | Obtain verified driver readback, exact ingress/PVID behavior, interface and service state, supported firmware identification, control VLAN/subnet and independent primary/upstream health. Implement board-qualification from actual evidence. Verify a failed peer does not prevent local takeover. |
| P0 | Prove exclusive ownership of all switch/network/firewall/NAT/DHCP/IPv6/offload writers across boot, hotplug and transitions; close the transient stock-reset window. Entry-point guards alone are insufficient. |
| P0 | Verify real partial recovery and boot/power loss including a failure before fencing or before daemon identity is recorded. Recovery refuses unverified layouts and ambiguous daemon identity. |
| P0 | Reserve WAN address, full non-overlapping fallback pool and DNS; verify old leases, ARP, management, IPv6/RA and forwarding state. |
| P1 | Validate real BusyBox/proc/timeout/ip/iptables/dnsmasq behavior, exact chain content and rule order, process identity/signal races, vendor Lua auth/CSRF transport and concurrent UI snapshots. No fully independent security audit has been completed. |
| P1 | Run complete Lua 5.1 controller suite and all integration tests; build and physical validation follow. |
| P2 | Restore complete build environment; Makefile setup still references absent requirements.txt. Sparse development checkout is not the complete firmware build environment. |

Qualification commands must be read-only, bounded, fail closed, and cover preflight, control-vid, verify-control, verify-layout, verify-native-services-off, probe-primary, verify-primary-ready-isolated, verify-l3-off, verify-l3-fallback, verify-recovery-ownership (exact subset of resources owned by the recorded profile, including PID identity and no conflicting native writers). Never use an always-success stub. Preflight must remain usable during verified transitional states and not depend on the failed peer being reachable.

## Offline validation (2026-12-05)

A fresh partial clone was restored in the development workspace. Shell syntax checks, Python patcher compilation and git diff --check passed. `scripts/test-gateway-failover.sh` passed using a disposable executable workspace TMPDIR (host /tmp is noexec); it includes ordered transitions, policy/hysteresis, pending journal and recovery, process locks, fixed topology, layout masks, scoped IPv4 partial cleanup and foreign resource refusal. All network/firewall/daemon actions in the L3 tests are simulated; no live infrastructure changes. Managed-switch packaging and CLI checks reached the Lua gate; Lua 5.1 is not installed, so the complete suite is not declared passing. Hardware SSH answered but strict host-key checking failed because the recovered environment has no trusted key for the AX53. No host-key bypass or physical verification was performed.

Next: restore the independently verified SSH host key and read the actual hardware state; close qualification, ownership and control network gates; rebuild the complete toolchain; run the full suite; then controlled manual takeover/return in a lab before allowing automatic failover. Automatic return only after repeated validated recovery. No build, flash or production auto until those stop points.
