# AX53 gateway failover — current status and qualification gates

## Decisão vigente — fases do Build6 (06/12/2026)

Operador aprovou separar geração do candidato, instalação em bancada e produção. Esta decisão substitui exclusivamente a exigência histórica de fechar todos os A/B antes de gerar a imagem. Nenhum critério físico foi dispensado ou declarado aprovado.

- `python3 scripts/check-build-gate.py CHECKLIST.md --phase build`: exige implementação, timeout qualificado, evidência de software e documentação. O preparador congela A28/B06 durante C01; a receita de firmware executa test-md5-fix e test-firmware e valida insumos. A07/A10–A13/A15/A17/B04 permanecem em aberto para qualificação.
- `--phase install`: exige A28/B06, C01/C02 e B03 (recuperação independente), mais autorização específica e bancada isolada. Candidato desarmado por padrão. Nunca instalar automaticamente.
- `--phase production`: exige todos os A–D concluídos com evidência, inclusive B04 e D07.
- Não executar o roteiro staged OpenWrt como está: `uci import` sem merge pode substituir configuração; exigir aplicação aditiva validada, backup e rollback; usar contexto de bancada separado de hash de imagem final quando necessário. A17 permanece aberto. Não tocar a rede ativa.
- A14 já comprovado em ARMv7 real (recibo verificado). Nenhum firmware instalado ou produzido por esta alteração documental.


Reviewed 2026-12-05 on `feat/managed-switch-router-on-a-stick`, continuing from implementation `15a1e1d` and documentation `59d032d`.

**Status: candidate implementation, not qualified for deployment.** Factory switch profile and failover policy remain disabled. The observer is explicitly opt-in and cannot perform automatic hardware transitions. The qualification executable is now shipped, with strict runtime gates. The production profile, secret and commissioning receipt are deliberately absent. No firmware was built or flashed. The stock source snapshot, MIBIB, NAND layout, removal of custom NetBird and no-Actions/no-tags policy remain unchanged.

## Architecture

- Stock TP-Link SPA → `managed_switch.lua` → `ax53-switch` (L2) and `ax53-failover` (policy/status). Lua checks the observer's mode and running postcondition after a service action; a vendor init return code alone is not success.
- Observer: consistent stock init links `S99gateway-failover` and `K04gateway-failover`; the early observer boot entry is a no-op. The managed-switch service applies its profile first and starts observation only after successful application and only when policy is observe. Observe and auto use separate policy-pinned runners. Auto requires a verified commissioning digest and live state at startup; it does not blindly reset the switch after a power loss.
- Default checks: 5 seconds; minimum elapsed failure/recovery windows 30/120 seconds (6/24 sample intervals); automatic return off. Changing any policy parameter, including auto_return, invalidates the sample window. Unqualified ICMP never authorizes takeover.
- `board-adapter` → `transition.sh` → `qualified-platform` → `rtl8367s.sh` / `platform-l3.sh`. `board-qualification` implements live state checks, authenticated peer health and strict seven-VID readback. `rtl-ownership` now composes network lock, live mode/journal/profile/boot checks, stock guards/leases and the driver's native lock; proprietary binary/root bypasses and omitted-VID invariance still require physical qualification, so production authorization remains gated. Unknown actual output is rejected; no runtime profile is shipped.
- Fixed topology: LAN1 trunk, WAN VID4094/PHY0, LAN VID2/PHY1–4, CPU16; LAN2–4 access and Wi-Fi retained on LAN. `managed-profile.sh` rejects any configured topology other than the exact supported profile; physical readback remains required. AX53 management 172.24.0.2, gateway 172.24.0.1, modem 192.168.0.1, primary WAN via DHCP in 192.168.0.0/24 (historical .3, observed .21 on 2026-12-06). Control VID/subnet, fallback WAN reservation, DHCP pool and DNS must be explicitly reserved and validated. Example values and test fixtures are not production reservations.
- Candidate L3 uses existing ip, iptables and dnsmasq; routing table 203, rule priorities 10303/10304, dedicated AX53GF_* chains. No persistent vendor UCI changes. The profile parser rejects overlapping known reservations, duplicate keys, local/overlay DNS dependence and invalid addresses. Full inventory and pool/lease overlap remain hardware/configuration gates.

## Transactions and recovery

Takeover: verify primary layout and native services off → snapshot the explicit profile → fence production VLANs from LAN1 → enable local WAN → install scoped firewall → claim gateway → enable routing → start DHCP/DNS → verify physical and L3 state.
Return: verify fallback and isolated primary readiness → stop DHCP/DNS → stop forwarding/remove exact policy resources → release candidate addresses and chains → disable local WAN → verify isolated services off → reconnect primary WAN only → authenticate primary upstream health → reconnect primary LAN → verify normal. Failed WAN trial closes WAN again and preserves pending intent.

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
| P0 | Qualify operational readback for VIDs 1–5, 4094 and control, all seven port PVID/priority/type values and full ingress/accept words; prove ownership, baseline/invariance of omitted VIDs, deadline, exact ingress/PVID behavior, interfaces/services, firmware and independent primary/upstream health. Full 4094-VID inventory is for commissioning/audit/investigation only, never the watchdog or each transition. Verify a failed peer does not prevent local takeover. |
| P0 | Prove exclusive ownership of all switch/network/firewall/NAT/DHCP/IPv6/offload writers across boot, hotplug and transitions; close the transient stock-reset window. Entry-point guards alone are insufficient. |
| P0 | Verify real partial recovery and boot/power loss including a failure before fencing or before daemon identity is recorded. Recovery refuses unverified layouts and ambiguous daemon identity. |
| P0 | Reserve WAN address, full non-overlapping fallback pool and DNS; verify old leases, ARP, management, IPv6/RA and forwarding state. |
| P1 | Validate real BusyBox/proc/timeout/ip/iptables/dnsmasq behavior, exact chain content and rule order, process identity/signal races, vendor Lua auth/CSRF transport and concurrent UI snapshots. No fully independent security audit has been completed. |
| P1 | Run on-target integration tests; offline Lua 5.1, shell mocks, synthetic readback and HMAC tests now pass. |
| P2 | Restore complete build environment; requirements.txt now declares compatible vendored ubi_reader dependencies; restore compiler/toolchain and resolve a reproducible lock in the isolated build VM. Sparse development checkout is not the complete firmware build environment. |

Qualification commands must be read-only, bounded, fail closed, and cover preflight, control-vid, verify-control, verify-layout, verify-native-services-off, probe-primary, verify-primary-ready-isolated, verify-l3-off, verify-l3-fallback, verify-recovery-ownership (exact subset of resources owned by the recorded profile, including PID identity and no conflicting native writers). Never use an always-success stub. Preflight must remain usable during verified transitional states and not depend on the failed peer being reachable.

## Offline validation (2026-12-05)

A fresh partial clone was restored in the development workspace. Shell syntax checks, Python patcher compilation and git diff --check passed. `scripts/test-gateway-failover.sh` passed using a disposable executable workspace TMPDIR (host /tmp is noexec); it includes ordered transitions, policy/hysteresis, pending journal and recovery, process locks, fixed topology, layout masks, scoped IPv4 partial cleanup and foreign resource refusal. All network/firewall/daemon actions in the L3 tests are simulated; no live infrastructure changes. Managed-switch packaging and CLI checks reached the Lua gate; Lua 5.1 was subsequently recovered from the official Debian package into a user-space test directory; both managed-switch and controller tests passed. Hardware SSH answered but strict host-key checking failed because the recovered environment has no trusted key for the AX53. No host-key bypass or physical verification was performed.

Next: restore the independently verified SSH host key and read the actual hardware state; close qualification, ownership and control network gates; rebuild the complete toolchain; run the full suite; then controlled manual takeover/return in a lab before allowing automatic failover. Automatic return only after repeated validated recovery. No build, flash or production auto until those stop points.

## 2026-12-05 — Auto mode and authenticated control implementation

- The separate OpenWrt health CGI listens only on the dedicated peer address, uses HMAC-SHA256 challenge/response with a fresh nonce and requires a private 32-byte key. It checks primary addresses, forwarding, default route, firewall presence and source-bound upstream ICMP. These checks do not prove real client NAT/forwarding. The public probe addresses chosen for this candidate are 1.1.1.1 and 8.8.8.8; validate them on the actual network.
- `board.conf.example` and `platform.conf.example` must be filled using the verified network inventory. Do not use the synthetic VID 99 or the test /30 as a reservation. Provision the control VID on AX53 LAN1/CPU only and an isolated tagged interface in OpenWrt via the Proxmox VLAN-aware bridge. Before any switch programming verify actual driver format, ingress controls and independent LAN2–4 recovery.
- `openwrt/gateway-failover/control-uci.sh BOARD_CONF TRUNK_DEVICE` prints separate reviewable network/firewall fragments; it does not apply or reload UCI. `install-files.sh STAGING_ROOT` stages the CGI, shared validation library and init service. Merge configuration only in a planned maintenance window; verify that the control network has no forwarding, DHCP or IPv6 delegation and no listener exposed outside its IP.
- Provision the same independently generated secret in `/tp_data/gateway-failover/control.key` on AX53 and `/etc/ax53-gateway-control/control.key` on OpenWrt, mode 0600. No key material is packaged, logged, or stored in Git/Obsidian. The AX53 control interface, IPv6 isolation and real driver readback must be independently prepared and verified; no live provisioning was executed.
- `authorize-auto --validated-local-lab` is a local-only commissioning action after physical tests, not a substitute for those tests. It records a digest of exact profiles, firmware identity and implementation. `set-auto` checks the receipt, freezes guarded writers, checks quiescence and verified primary health before persisting policy. Vendor entrypoint leases are PID/start-time bound; binary and unguarded asynchronous writers still need independent validation.
- The stock-context UI exposes auto enable, disable, automatic return and manual return, all mediated by CLI checks. Auto stays disabled at factory. If cold boot loses the commissioned layout or identity, the automatic runner refuses to start; cold-boot recovery still needs physical evidence.
- The new WAN-only trial retains the isolated LAN until authenticated primary upstream health passes. A failure leaves the durable journal pending rather than pretending the primary is restored.

Validation: managed-switch shell/packaging and Lua 5.1 tests, gateway failover/hysteresis/recovery tests, ordered transition and L3 mock tests, HMAC independent fixed-vector self-test, synthetic readback positive/negative cases, profile parser, and OpenWrt staging/UCI generation pass. No physical router, production VM or firmware flash was modified. Full toolchain build and actual RTL8367S readback remain unverified. The official GPL archive download is incomplete; a different public RTL8367S driver mirror cannot establish the stock readback format.

## 2026-12-05 — Post-audit corrections

- Stable L3 verification now checks every candidate firewall rule, exact chain order, one expected parent jump at the correct position, both policy priorities and all three exact routes. The partial-ownership verifier remains separate, solely for recovery. The generated dnsmasq config is compared with the installed runtime configuration before declaring stable fallback.
- A failed primary WAN trial now closes the trial and restores fallback from a verified fenced layout. After reconnecting primary LAN, a separate LAN-origin probe checks transit through OpenWrt; failure re-fences a verified normal layout and compensates. Exit 42 means the AX53 was restored, not that primary return succeeded. The CLI independently verifies fallback before recording stable:FAILOVER. If any compensating step fails or the physical layout is unknown, keep pending intent and stop mutation. Outer transition deadline is increased to 180 seconds; actual timings must be measured on target.
- Primary health now requires a route through OpenWrt and a LAN-origin ICMP probe (two destinations). Two confirmed failures despite signed peer WAN success classify as down; unknown routes/tools remain unknown. This is an improvement over router-origin WAN ping, not proof of all client traffic, DNS, DHCP or IPv6.
- Optional legacy_dns_alias=172.24.0.53 provides DNS continuity for old leases only after the original Technitium is proven exclusively behind the fenced trunk. Fallback dnsmasq listens on the alias, firewall permits only DNS for it, and gratuitous ARP is attempted; release removes the alias before any primary LAN reconnection. Default none. Existing alternate cloud/NetBird DNS, filtering and private zones are not reproduced by public resolvers. Before enabling, validate ARP cache updates (including after return), absence of duplicate address, actual DNS/DHCP and policy. Stable gateway DNS advertisement remains a separate planned migration.
- Runner remains alive with a bounded 15-second retry after blocked ticks; durable pending and ERROR prevent replay. Local explicit lock recovery also checks stale arming owner identity before removing a volatile freeze. No durable intent is erased. Read-only reconciliation can record a qualified complete physical layout after receipt invalidation; automatic mutations still require commissioning. Manual takeover is explicitly local and requires a commissioned normal layout; not an independent pre-commissioning lab path.
- Tests added for missing/empty chains, missing NAT/routes, optional DNS rules/address, failed WAN/forwarding return and compensation failures, and committing result 42 as stable:FAILOVER in the CLI. Tests simulate commands, not real kernel networking. The complete offline shell/Lua/control suite passed.

**Remaining blocking work (not closed by these corrections):** real RTL8367S readback and ingress proof; AX53 control-link provisioning/removal (the OpenWrt generator/staging already exists), safe cold-boot reconstruction, independent writer exclusion and intermediate physical-layout recovery, full supervision of a killed runner, pre-commissioning manual lab mode, verified client forwarding/DHCP/DNS/IPv6 and reserved real profiles. The current code still refuses auto without live qualification; no firmware build, flash, or infrastructure change. Do not treat the stricter synthetic readback or mocks as evidence that stock supports the proposed commands. Some attempted control-link changes were rejected by the remote execution environment and are not part of this commit.

## 2026-12-05 — Intermediate recovery, manual lab and supervised monitoring

- The strict synthetic RTL reader now recognizes wan-fenced, lan-fenced and wan-test-pvid. Fence/reconnect verify each intermediate step. Recovery can normalize only these recognized states with pending durable intent, unchanged snapshots and proven local L3 off; unknown readback causes no writes. Recovery remains explicit, not blind replay.
- Snapshot board.conf, platform.conf and managed-switch config before first hardware mutation; all must match throughout the transaction. No key is copied into snapshots. The commissioning digest covers the controller, platform, readback, boot scripts, control contract and init configuration.
- Install and verify complete candidate firewall while both production paths remain fenced, before joining the WAN PHY to the AX53 CPU. Compensation uses the same order. This closes the previous unprotected WAN attachment window in the candidate sequence.
- Local manual lab: \`set-lab --confirmed-local-lab\` requires verified normal layout, healthy primary and quiescent guarded writers. No automatic tick can transition in lab mode. With independent local recovery access, \`manual-takeover --confirmed-local-lab\` and \`manual-return --confirmed-local-lab\` exercise the same verified transition machinery. A successful round trip records a digest, required by \`authorize-auto --validated-local-lab\`. This is not a substitute for physical tests, boot proof, duplicate-address and client verification. The web UI cannot authorize lab or the receipt. Disarm only after verified normal.
- Supervisor: stock /sbin/init points at BusyBox and its inittab has the known sysinit/shutdown entries. Packaging adds exactly one respawn entry on the extracted rootfs only. rcS requests observation/auto after its startup gate, not a detached untracked worker. Active identity is verified by PID, start time, parent and command. The supervisor calls serialized one-shot ticks and rechecks auto qualification after a restart. It does not reclaim stale network locks or resume a pending mutation. Stop removes the request only under the network lock. Actual respawn/boot behavior requires stock hardware validation.
- Control link: a read-only control-plan exposes the requested VID/interface/address and isolation contract without a secret. Qualification requires exactly the control IPv4 address, no IPv6 address, IPv6 disabled, dedicated INPUT/FORWARD rules and their placement. AX53CTRL_IN permits established/related traffic only from the peer then drops; AX53CTRL_FWD drops and is hooked for both ingress and egress. These are required commissioned resources; the firmware does not yet apply/remove them automatically. Do not run an improvised driver write or assume the control network is reserved.
- Tests: offline Shell/Lua mocks and HMAC/readback fixtures, including stateful intermediate recovery, no writes for unknown layouts, lab no auto, refusal to authorize without completed manual cycle, supervisor packaging/request lifecycle, control chain absence/order and address checks. No actual PID1 service was launched in tests, no router/proxmox changes.

**Remaining critical gate:** real readback syntax and ingress capability on this stock RTL8367S firmware, exact control-link creation/removal, independent writer/descendant exclusion and safe cold-start reconstruction. A cold boot can reset the switch and lose volatile Linux resources; the current supervisor intentionally refuses auto if they do not match. It is not an automatic cold-boot recovery implementation. Full GPL archive remains incomplete and no independently trusted AX53 SSH fingerprint was found. Before writing any hardware or deploying, collect the real read-only evidence via a trusted local SSH session and verify reserved control profile, WAN/DHCP/DNS, isolation, ARP and real client paths. No build/flash performed here.

## 2026-12-05 — Official SDK restored and stock integration corrections

The official Archer AX53 V1 GPL archive (TP-Link 2023-02-06) was recovered outside the repository at /workspace/router_turbo/reference/GPL_AX53v1.tar.gz: 381927996 bytes; gzip integrity passed; SHA256 fd6ff2d1aff5ab10bac6d18f4034118d502246d20e7923ac6e771bdb95651ab3. This is a locally calculated digest, not a vendor signature. Source: https://static.tp-link.com/upload/gpl-code/2023/202302/20230206/GPL_AX53v1.tar.gz. The Readme identifies QCASPF11_4, Iplatform and Ubuntu 14.04. The archive has Lua LNUM/opcode sources, QCA ECM init, U-Boot Realtek VLAN/PVID/ingress APIs and generic Linux rtl8367/rtl8367b drivers. Streaming scan of relevant Linux/platform C/header/patch/shell files (up to 5 MB each, excluding U-Boot) found no rtl8367s_proc, /proc/driver/rtl8367s or extphysw matches. The U-Boot vlan.h enum ALL=0, TAG_ONLY=1, UNTAG_ONLY=2 is not evidence of the running kernel's proc grammar. Do not replace the current fail-closed parser with guesses. A public experimental OpenWrt port and upstream DSA patch series are separate projects, not the stock driver ABI.

- Return stops DHCP/routing, verifies WAN physically detached, then releases gateway addresses and dedicated firewall. Interrupted recovery likewise detaches WAN before removing protection. If detach fails no cleanup/reconnect follows. Takeover announces gateway MAC via arping only after local DNS/DHCP starts; actual client ARP update and primary announcement after return still require validation.
- Native ECM: exact-anchor guards cover stock qca-nss-ecm start/stop. Local-only prepare-ecm --confirmed-local-lab requires disarmed policy, known normal layout and local L3 off. It invokes the original service stop, not direct module removal, and independently checks proc/modules and sys/module for residual acceleration. No NSS datapath/Wi-Fi module is removed by custom code. A failure remains unqualified; native restart or unknown acceleration remains a commissioning gate.
- Linux control provisioning/removal: prepare-control-linux/remove-control-linux --confirmed-local-lab use the shared lock, writer freeze and durable control.pending/control.profile, reject conflicts and overlapping routes, install INPUT/FORWARD isolation before native vconfig add, disable IPv6 and validate address/interface/firewall. Removal requires the exact owned profile and verified control resources, removes the Linux interface before protection. Pending intent blocks further qualification and known writers. Physical ASIC control VID membership must already be independently verified; these commands do not program or remove it. Interrupted partial provisioning remains an explicit maintenance stop point, not a claim of automatic recovery. Requires existing qualified fallback WAN Linux interface and stock service state. No live commands were invoked.
- Read-only ax53-failover diagnostics reports firmware identity/hash, driver node names/raw reads, IP link/address/route and relevant loaded modules/tool availability, not credentials or control key. Run only over an independently trusted local session. It can aid matching actual proc grammar to the driver contract.
- Remaining P0: actual driver readback and ingress, physical control VID and cold-boot reconstruction, partial control recovery, verified primary ARP announcement after return, stock binary/child writer exclusion, real WAN/DHCP/DNS/IPv6/client path. SDK alone does not establish these. Build VM lacks compiler/make/fakeroot in current PATH; no full build/flash. Full SDK is reference outside Git; do not add it or credentials to repository. No changes to stock rootfs, main, workflow files or tags.

## 2026-12-05 — Routing/control isolation and build hardening

- The fallback RPDB rejects non-local earlier rules, requires exactly the standard local rule, refuses foreign references to table 203, and verifies real FIB lookups for local gateway/WAN sources and one representative forwarded client. Unknown stock policy or unsupported route-get syntax is a qualification failure, not grounds for deleting vendor rules. This is not proof of live client connectivity.
- Control INPUT/FORWARD hooks now precede every fallback/vendor rule. The fallback filter hooks move to INPUT position 2 and FORWARD position 3; both exact rule contracts must pass together. Previously installed candidates require disarmed control-link reprovisioning and new qualification.
- A committed control.profile blocks managed-switch changes and known native VLAN writers, even while disarmed. Preflight requires matching owned profile. The stock firewall/NAT iface callbacks previously observed with asynchronous '&' now run synchronously under the guarded process lease. This does not establish ownership of every binary or descendant.
- Local recover-control-linux --confirmed-local-lab removes only recognized partial Linux control resources under the common lock, freeze, exact board snapshot, known normal/unarmed ASIC layout and local L3-off gates. It refuses unowned interface addresses, foreign rules and unknown physical layouts. The interface is detached before firewall removal; partial cleanup can be retried while ownership persists. It does not remove physical ASIC membership or reconstruct cold boot.
- HMAC response parsing requires canonical single-line wire format; no new authentication scheme. Dev SSH generates its own persistent host key at /tp_data/devssh/ecdsa_host_key with root-only directory/file permissions, validates existing keys and never packages private host identity. First start after upgrade may require independently confirming the new fingerprint. Development authorized_keys/password behavior remains unchanged; distribution policy still requires review.
- md5-fix validates regular file/size, read/allocation/hash/write/close errors and source identity, writes a synced temporary file beside the original, and replaces only after success. Tests use synthetic inputs. OpenSSL 3 emits MD5 deprecation warnings because the stock safeloader format requires MD5; not an authentication mechanism. Makefile requires test-md5-fix before firmware; full firmware build now demands an explicitly confirmed disposable private checkout and refuses to overwrite an output image.
- Remaining P0: actual RTL8367S proc grammar/ingress evidence, ASIC control membership creation/removal, safe cold boot and independently proved writer exclusion, real client/DHCP/DNS/ARP/offload validation. In particular a persisted control profile can stop boot-time VLAN reset; this is intentional fail-closed protection, NOT a recovered cold boot. Do not deploy this candidate without physical recovery and boot testing. Build toolchain remains absent in the Router Turbo environment. No live networking, flash or full build performed.

## 2026-12-05 — Source-derived RTL8367S getter diagnostics

Reference: https://github.com/JiaY-shi/rtl83xx/blob/main/src/extphysw.c (tree 42755cad58fdd6ca064e7bda1b5e3300e30b1481; extphysw.c SHA256 43a789826ce78f4da13887e1b67c69b9e6388af7ba57f0967b5b03889f8e5eff, re-fetched and checked). Its Linux command dispatcher registers /proc/driver/extphy/rtl8367s and uses printk for vlan get, pvid get, ptype get and port isoget. The tracked AX53 stock IPTV script instead uses /proc/driver/rtl8367s/vlan and /port, and confirms setter syntax only. Do not assume the getter ABI or port enum is identical.

- New rtl-getter.awk parses the eight ordered VLAN fields, PVID/priority, raw frame-type enum and port isolation output, rejecting malformed, duplicated, missing, contradictory or unrelated lines. It does not infer ingress filtering from frame acceptance or port isolation. rtl-log-delta.awk requires the old kernel log to remain an exact prefix and rejects a wrapped, truncated, empty or oversized delta. These are conservative diagnostic correlations, not authenticated query responses; other kernel messages or same-shaped concurrent getters can make correlation ambiguous.
- New rtl-getter-probe supports two explicit diagnostic modes: stock-candidate (split proc nodes, extrapolated getter syntax) and extphy-reference (single proc command node, source-derived syntax). Only fixed getters for VLAN 2/4094/control and ports 0/1/2/3/4/16 are constructed; no setters, reset, arbitrary command, register access, or dmesg clear. It prints only parsed records, and aborts on the first unrecognized response. It never runs in the watchdog or qualifies a layout. A complete diagnostic still reports qualification=INCOMPLETE, ingress=UNKNOWN, vlan_inventory=PARTIAL, correlation=BEST_EFFORT.
- Local diagnostic entry point: ax53-failover diagnose-rtl --confirmed-local-lab stock-candidate CONTROL_VID (or extphy-reference only when the corresponding node is present). Requires a managed profile, disabled/observe policy, stable normal or absent journal, no pending network/control transition, ancestor network lock and guarded vendor quiescence. Use only with independently confirmed local recovery and correct reserved VID; syntax for the stock candidate is not yet proven. Guarded leases do not cover all binary writers. The collector never records a commissioning receipt. It has not been executed against hardware.
- Existing complete-table verifier is kept separate and now requires all 4094 VID rows in runtime mode. Sparse synthetic fixtures and three-VID getter output cannot authorize mutation. The dense table grammar is still unconfirmed on stock; this is a deliberately restrictive safety gate, not a new working production ABI.
- Packaged diagnostic and parsers, included in commissioning digest, and added tests to test-firmware. Four offline suites pass (managed-switch/Lua, failover/L3, control/full-inventory, source-derived getter and log-delta fixtures). Fixtures reproduce source format, not physical observations.

Remaining P0: obtain actual AX53 stock getter output via trusted local access or matching kernel source, identify a reliable full VLAN enumeration and ingress-filter readback, confirm masks/port isolation and ownership, integrate proven live reader into qualification, then provision ASIC control VID and validate cold boot. No live network, firmware build or flash performed. No new GPL archive downloaded in this step; MR80X/ER7212PC remain reference candidates, not verified matching sources.

### 2026-12-05 — stock diagnostic integration and Internet indicator

Real Build 2: root SSH succeeds; qca-ssdk module hash matches the recovery
reader. VID 2/4094 membership and PVID/ptype getters have been observed on
hardware. VID1 retains mask 0x3001f, including WAN and access ports; this
is a risk requiring ingress and traffic tests, not proof of leakage.
The common custom network lock and native flock serialize UI sampling.
The production layout verifier deliberately refuses authorization:
the full VLAN inventory and ingress proof have not been established.
The stock driver has no readable complete table, stat, timeout or setsid.
The SSH shell PATH omits /sbin and /usr/sbin; ip/iptables/uci exist.
Stock-compatible SSH/key packaging and health key ownership checks are
ported from recovery. Do not deploy this experimental branch as auto.

Internet LED: actual g_wan=0/o_wan=1 while OpenWrt responds, AX53 has no
default route. Native ledcli WAN0_OFF + WAN1_ON produced green=1/orange=0
for 5 seconds; WAN1_OFF + WAN0_ON restored the original state. Respect
GENERAL/NIGHT configuration. Future LED ownership should follow verified
active-gateway Internet health, not link or ping to the gateway alone.
No persistent LED change or route addition has been applied.

OpenWrt SSH is still blocked by an unverified host key; Proxmox SSH
authentication is not available. No control VLAN, fencing, L3 transition,
automatic return or cold boot test has been performed on the live network.

## 2026-12-05 — ASIC ingress register, real Build 2

Hardware: stock qca-ssdk.ko SHA256 f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428; Build 2 still installed. Under the native switch lock, `get reg 0x07a9` via `/proc/driver/rtl8367s/reg` returned `get asic reg addr 7a9 value df` twice. VLAN 1 members/untag 0x3001f; VLAN 2 0x1001e/0x1c; WAN VLAN 4094 0x3/0x1. Logical port 17 PVID 1/type 0; port 16 PVID 1/type 1. SDK register map suggests enabled ingress bits 0–4,6,7; logical-to-physical CPU mapping and actual traffic isolation are still unproven. VLAN 1 membership includes WAN and access ports, so ingress filtering alone does not prove isolation. No register value writes or production network changes occurred.

The on-demand managed-switch reader now includes logical port 17 and a fixed, read-only 0x07a9 query in both locked samples. Parser requires the exact register address and one fresh response, rejects ambiguous/invalid responses, and compares complete repeated samples. Lua and SPA expose raw register value only, explicitly `qualification=incomplete`. No arbitrary register query, inferred CPU mapping, or automatic gate is introduced. Production `gateway-failover/rtl-readback` remains fail-closed until complete inventory, traffic isolation, recovery and writer exclusion are verified.

Build telemetry: `scripts/build-metrics.py` runs the build inside a dedicated cgroup v2, stores stdout/stderr in build.log, samples CPU/memory/swap/PIDs/block I/O/OOM counters each second in metrics.csv, and stores summary.json. CPU percent is relative to one logical CPU (can exceed 100%); cgroup peak includes page cache and monitoring overhead. Build logs no longer discard output at unpack/apply/repack. Preserve each attempt, including failures, in a unique output directory. Run in a disposable private checkout, never on the router; no CI, tags or flash.

## 2026-12-05 — Inventário físico integral (Build 2)

Varredura real, RC0, VIDs 1..4094 individualmente, blocos de 32 sob flock nativo exclusivo não bloqueante, pausa entre blocos, sem set/reset/init, sem limpar dmesg. Captura em ~/projects/router_turbo/ax53-vlan-inventory.n7l229/{scan.tsv,scan.log,exit-code,summary.json}. SHA256 scan.tsv: 54a1c97d4c21e7723b637c4fed6da8801b6052055c519a2776760e887c91fb8a. 4094 registros sequenciais, 4091 vazios, somente VID1 0x3001f/0x3001f, VID2 0x1001e/0x1c, VID4094 0x3/0x1, nenhum bit de porta fora do mapa conhecido. VID1 única associação WAN/access simultânea. Inventário distribuído no tempo, não snapshot atômico nem prova de isolamento de tráfego. SDK RTL8367C: VLAN accept frame type base 0x07aa, 2 bits por porta física, 0=both, 1=tagged only, 2=untagged only; PVID control base 0x0700 contém índice de member config, não VID direto; priority base 0x0851. Cruzamento bruto 0x07aa e análise de tabela no módulo Linux não executados por bloqueio do executor, sem extrapolar confirmação. ECM e shortcut_fe/shortcut_fe_cm/shortcut_fe_ipv6 ativos em hardware; arping/wget presentes, timeout ausente. Não parar módulos em produção. Scripts host collect-rtl-vlan-inventory.sh, verify-rtl-vlan-inventory.py e test-rtl-vlan-inventory.py; coletor reutilizável baseado na captura real (sintaxe e validador testados, versão final do coletor ainda não reexecutada fisicamente). Makefile inclui testes de inventário. Probe marca ingress=RAW_ONLY, mantém qualification=INCOMPLETE. Testes offline managed switch, failover, gateway control, getter e inventário passaram. Firmware Build 4 já gerado anteriormente não inclui estas alterações posteriores; nenhum novo flash/build. Próximo gate: laboratório com acesso independente do Proxmox, validar mapeamento Linux/accept frame, isolamento VID1 e writers/offload, toolchain timeout e transições reais. Não liberar auto somente com inventário.

## 2026-12-05 — Stock runtime dependency audit and laboratory gates

QEMU ARM invoked the exact stock BusyBox from Build 4's extracted filesystem: `--list` lacks timeout, od and setsid; it contains hexdump, awk, sha256sum, wget, sleep, start-stop-daemon. Actual ARM BusyBox hexdump `-v -n 16 -e '16/1 "%02x"'` converted the fixed 16-byte ASCII vector `0123456789abcdef` to `30313233343536373839616263646566`. health-auth.sh now prefers hexdump over od, validates exact 32 lowercase hex chars and fails closed on unavailable/invalid output. board-qualification requires a working nonce generator; negative cases are covered by the offline control suite. No replacement of stock BusyBox. Complete ARM HMAC test was blocked by the executor; host fixed vector and negative tests passed, not a claim of on-device HMAC qualification. Board-adapter diagnostics no longer cats command-only proc nodes; it calls the existing locked, hash-checked, repeat-sampled reader, explicitly reports unavailable samples/platform and lists hexdump/od/flock. The CLI's bounded diagnostics still requires timeout; the standalone managed-switch physical-status remains the separate diagnostic path.

A proposed isolated Debian GNU coreutils 9.1-1 cross-build of static ARMv7 timeout was blocked before execution; no toolchain/binary generated, no host package install. Retain strict timeout -k semantics and test signal/grace/descendants on ARM; do not substitute a single-PID timer or remove transition deadlines. Complete inventory requires minutes, not a real-time atomic snapshot: do not wire the host collector into the 10-second preflight/watchdog or treat its persisted output as live authority. Production rtl-readback remains fail-closed. Remaining hard gates are validated fast/live readback and writer exclusion, independent physical recovery, VLAN1 tagged/untagged isolation, reserved control/IPv4 profiles, real ECM/shortcut/dnsmasq ownership, manual takeover/return and cold-boot/recovery. The Obsidian recovery runbook now has the laboratory checklist; no production changes. All host control, getter, inventory, gateway transition and managed-switch tests passed after these corrections. Build 5 candidate includes these source changes, pending build/verification evidence below.

Build 5 candidate completed RC0 (76.102 s, 78 samples, CPU 74.312202 s / 97.65% of one core, peak cgroup memory 386744320 B, sampled peak 344375296 B, write I/O 231178240 B, OOM 0). Ubuntu directory ~/projects/router_turbo/ax53-failover-build5.bLhhN2/; output/Archer-AX53-Failover-candidate-build5.bin 39457554 B, SHA256 6e932d3de842049b7fb3d54b37e931c761f04f5deda2cb168a56f1fdc98d56da. Independent re-extraction verified 3707/3707 rootfs entries, zero differences, original kernel and driver, header/MD5/geometry, key-only SSH, nonce and diagnostics changes, disabled defaults and fail-closed production readback. UBI headroom 4587520 B. Full build.log, metrics.csv and summary.json in output/telemetry; output/verify.log; base-commit.txt, source.patch, input-sha256.txt preserve provenance. Documentation changes appended after build snapshot. Candidate is not qualified or flashed; Build 2 remains in production, timeout and hardware/lab gates outstanding.

## Current tracker and mandatory build gate

The operator established `../CHECKLIST.md` as the active implementation/qualification tracker on 2026-12-05. Historical milestones above remain evidence, not current task statuses. Only Pendente, Parcial, Concluído are permitted. No new firmware build/repack until all implementation and pre-build validation items A/B are Concluído. Component tests remain allowed; final build and post-build physical qualification are separate gates. Build 5 is historical, not final. See repository AGENTS.md and Obsidian Homelab for operational restrictions.

### 2026-12-05 — Revalidação integral e correções pré-build

- **Hardware:** A08 concluído. Coletor definitivo RC0, 4094 VIDs, TSV idêntico à captura original (SHA256 54a1c97d4c21e7723b637c4fed6da8801b6052055c519a2776760e887c91fb8a), em `~/projects/router_turbo/ax53-vlan-revalidation.CpNbtk/`. Coletor SHA256 d80f25f419bb165811b5acea1a1df7d15d8581805f8d698f0fb665260de96bd8. Nenhuma mutação de configuração; inventário temporal, não snapshot atômico.
- **Alternativa descartada:** swconfig real expõe QCA MP interno, 2 portas/CPU0/128 VLANs, não RTL8367S externo.
- **Código local:** porta17 obrigatória no contrato completo, control VID3–4093; guards stock adicionais e flock nativo por escrita; wget sem -T com limite de resposta e sem proxy; UCI control access/trunk e validação de readiness sem lease. Probe via tabela 204, prioridades 10305/10306, origem 172.24.0.2 e destinos 1.1.1.1/8.8.8.8, sem alterar default main. Retirar antes de assumir gateway e restaurar após relinquish. Recursos estrangeiros bloqueiam operação.
- **Teste:** make test RC0 em Docker isolado, log `~/projects/router_turbo/ax53-offline-validation.DJwRDX/test.log`; teste do gate recusa firmware enquanto A/B abertos. Sem novo build/repack/flash, sem tags/actions.
- **Limites:** A10 permanece fail-closed; falta leitura autoritativa dentro do deadline e prova de exclusão de writers. A07/timeout ARM/HMAC ARM permanecem sem evidência após bloqueios do executor; não contornar. VID1 exige prova física de isolamento e recovery local independente antes de alterar trunk. OpenWrt/Proxmox sem sessão administrativa verificada para confirmar leases, VLAN e NIC atuais. Nenhuma reserva de produção inferida de fixtures. Build 2 continua em produção.

### 2026-12-05 — Remote development: immutable input manifest (A28)

Published directly to the existing feature branch, without the Ubuntu host. `scripts/build-input-manifest.py` records an exact clean source HEAD/tree, verifies that an uncompressed `git archive --format=tar COMMIT` matches that commit byte-for-byte, records SHA256 of stock and archive, an explicit build number and immutable Docker image ID. It never executes Docker, builds or flashes firmware, collects environment variables, or replaces an existing receipt. Verify mode compares preserved input hashes, toolchain ID and build number; rejects malformed/duplicate JSON fields.

Preparation procedure **only after A/B gate is satisfied**, in an authorized environment:
- Use a clean source branch at the final commit. Keep archive, stock and receipt outside that checkout.
- Generate uncompressed tar using `git archive --format=tar` at the exact commit; obtain image ID with `docker image inspect --format '{{.Id}}' IMAGE`.
- Invoke `python3 scripts/build-input-manifest.py record --repo REPO --commit FULL_SHA --archive ARCHIVE --stock STOCK --image-id IMAGE_ID --build-number N --manifest RECEIPT`. Verify before unpacking/building using the same flags except `--repo` and `--commit`, with action `verify`.
- The operator must ensure the exact recorded image ID is actually used and verify the stock against the trusted reference; this receipt is not a signature, does not capture the operator public key input or prove deterministic output. Enforcing the receipt at the actual build entry point and propagating verified identity to the firmware stamp remain A28 work.

Eight synthetic tests (Git repository and dummy stock data) passed in an isolated ChatGPT sandbox, not on the homelab. Git blob SHA of the tested implementation: 9966b1701e7f6a5c526a605bbccbcca5e1a7470c; tests: 52f16982d7efe96f3b1cdc4a67e883dc73728954; both verified against GitHub. Makefile offline suite includes the new test, but full suite not rerun after the remote changes. No firmware build, CI, tag or flash.

A22 static review: current fallback probe reports authenticated readiness/upstream-down as healthy. Proposed distinction of readiness from end-to-end health was blocked by the executor before publication. Treat as open; do not claim implementation or weaken the independent WAN trial.

### 2026-12-05 — Remote provenance enforcement and HMAC failure handling

A28: published build-context.py, test-build-context.py, test-build-stamp.sh and test-build-make-recipe.py. The frozen receipt binds the public-key input digest, source archive, stock, build number and supplied immutable toolchain ID. Archive member contents, symlink targets and executable bits are verified before unpack; BUILD is the only intentional tracked override. Makefile now requires BUILD_CONTEXT_FILE, BUILD_SOURCE_ARCHIVE and BUILD_TOOLCHAIN_IMAGE_ID and uses verified metadata for the firmware stamp (six identity fields, no unknown Git identity or public-key material). Freeze with `python3 scripts/build-context.py freeze --receipt RECEIPT --context CONTEXT --archive ARCHIVE --stock STOCK --public-key PUBLIC_KEY --image-id IMAGE_ID --build-number N`. The host must actually launch the recorded image ID, preserve all receipts externally, verify the trusted stock and use a private workspace. Extra generated files are not attested; this is provenance, not a signature or proof of deterministic output. Eleven new context tests, stamp and make dry-run passed in synthetic host tests; published blobs checked. A15: HMAC now requires pipefail, validates a single key snapshot and rejects intermediate hash/producer errors; regression suite and known vector passed on host. Stock ARM and actual peer still require validation. Full integrated suite not rerun. No firmware build, flash, CI or tag. Code checkpoint 48236443a968bce58878d5b62ffa371f64b9d2c3; checklist a5515b91280343530b8d626a7fdaebbf63b25259.

### 2026-12-05 — Timeout artifact contract and read-only ASIC crosscheck (remote)

A14 now partial. `scripts/test-timeout-contract.sh` tests stdout/exit status, TERM deadline RC124, escalation RC137, bounded monotonic elapsed time and inert descendant using PID/start identity. GNU coreutils 9.7 x86_64 passed; BusyBox 1.37 returned 143 rather than 124 and was rejected (not a qualified alternative). Report binds machine and SHA256 before/after; x86_64 report cannot qualify ARM. No emulator, cross libc or ARM compiler in sandbox; external package DNS unavailable. No ARM binary generated. `scripts/package-timeout.py` verifies static ELF32 little-endian ARM EABI5 ET_EXEC, non-dynamic program headers, size, source/license/binary/report hashes and an ARMv7 contract report, then stages exact binary and license/receipt in an isolated rootfs without replacing files. Six synthetic tests passed, not evidence of executable ARM compatibility. The receipt is operator evidence, not a signature; preserve corresponding source and build instructions externally. Detached descendants and nesting still require real writer-ownership review. The final Makefile requires BUILD_TIMEOUT_RECEIPT, BUILD_TIMEOUT_BINARY, BUILD_TIMEOUT_SOURCE, BUILD_TIMEOUT_LICENSE, BUILD_TIMEOUT_REPORT and verifies before unpack, stages before stamp. A/B checklist remains the first gate. Host recipe dry-run with runtime gate passed; no firmware built. To qualify on return of lab: obtain trusted static GNU timeout from pinned source/toolchain, execute contract test in isolated ARM environment, preserve stdout report and stderr separately, then run `python3 scripts/package-timeout.py record --receipt RECEIPT --binary BINARY --source SOURCE --license COPYING --report REPORT --version VERSION`; preserve source and logs, do not invent an ARM receipt.

A07: `scripts/collect-rtl-port-map.sh` is a standalone read-only diagnostic for the hash-pinned stock driver, using native flock, exact fresh log correlation and two matching samples of seven port types and 0x07a9/0x07aa. `scripts/verify-rtl-port-map.py` compares SDK physical mapping against raw fields and emits JSON; mismatch returns 2, malformed input 1. Consistency is not independent Linux mapping proof or traffic isolation. Synthetic parser, mismatches and malformed sample tests passed. Collector has not run on hardware, no new physical evidence. Use the existing authorized management path and local recovery precautions from Obsidian; capture TSV and verify with Python on host. Do not alter VLANs or use the sample as production qualification. Offline suite now includes all tests; full integrated suite not rerun. Tested blob hashes: package f1fa792b24d7dac3ff4ab94fafbe6ebea0285d9f, package tests 229efbc675396236746b09b4ce7f2054ca07028b, timeout contract cb8fe8e3f1e85b45d5a6e24c419472b2bdea23ef, collector 18a0ae0f46c3ac606e6f5aa26f6fd6a39fa49a22, verifier d32c7555c812727abe5b6a53f9b2deffe8aad230, test 5c13f71f405567a40cc6932dabc764259f79f739. Checklist checkpoint 825bb302f339c4eba88c72c28df7e682d39afe55: 9 complete, 21 partial, 13 pending, 25 A/B open. No firmware build, flash, CI or tags.

### Remote failback readiness correction (A22/A26)

Published atomically: signed peer readiness while fenced/fallback maps to ready, not healthy. Verified primary healthy still requires forwarding; ambiguous layouts are unknown. Only ready increments recovery counters and permits an isolated WAN trial. Old recovery counts marked healthy are discarded. The actual WAN trial and forwarding verification remain mandatory. CLI, Lua and SPA share the new state; UI refuses stale or unqualified return. Regression fixtures added; integrated execution pending. No hardware change or firmware build.

### Durable journal hardening (A23/A24)

Gateway journal decisions use an exact canonical record reader shared across CLI, switch, vendor guard and platform. Missing is distinct from malformed, nonregular, symlink or conflicting records. Writes use exclusive temporary files, mode 0600, sync before and after rename and verified readback. Corrupt evidence is preserved. Auto/lab reconciliation never infers NORMAL when durable journal is absent. Volatile control-resource reconstruction and hardware qualification remain pending. Unit and integration regression fixtures added. Failback pure policy: 17 cases passed in sandbox against Git blob 9438027221ccac74fc8bed4873427eebf62f65b4; full integrated run pending.

### Frozen runtime input binding (A28)

The build context schema is now v2 and requires `--timeout-receipt RECEIPT` during freeze and verify. It pins the exact timeout receipt SHA256; that receipt itself binds source, license, ARM report and binary. The Makefile passes the frozen receipt path. The firmware stamp refuses to mutate soft-version unless the staged receipt exists and matches the frozen SHA256, recording a seventh non-secret identity field. Old v1 contexts are intentionally rejected; regenerate only when A/B are closed. This is still a private-workspace provenance contract, not an authenticated signature. Tests updated; real ARM artifact and final build remain pending.

### Nested timeout contract v2 (A14/A15)

The health fetch uses GNU `timeout --foreground -k 1 7` for the synchronous stock wget applet so it stays in the outer adapter's process group. The outer timeout can terminate the nested child even if TERM is ignored. The isolated x86_64 GNU timeout checks returned RC124 for foreground and RC137 for outer group escalation, with the recorded nested child inert. Contract reports now require `timeout_contract=2`; v1 reports are rejected. Updated regression fixtures; full host/ARM suites not rerun yet. This does not prove termination of deliberately detached daemons; their independent ownership contract remains required.

### Batched VLAN inventory candidate (A10)

Added a separate read-only laboratory collector and strict batch parser. Up to 32 consecutive stock getters per dmesg snapshot pair, exact unique anchor/overlap and exactly eight response lines per requested VID. Reject all output from any invalid batch, require two complete equal inventories under the native lock and record each scan duration. No use by watchdog, no firmware integration or qualification token. The ABI replies omit VID, so serialized ordering and exclusion of proprietary writers still require real validation; timestamps and performance are not inferred. Run only with independently verified local recovery in a quiet lab, never on a production transition. Compare TSV with the earlier inventory and verify with the existing inventory verifier. Production rtl-readback stays fail-closed.

### WAN trial retry and stock offload preparation

The WAN trial allows up to five authenticated readiness/upstream-down observations with two-second gaps, under the existing outer deadline. Any unknown/authentication/layout error aborts; every sample checks WAN-test fencing and local L3 absence. A fresh single healthy sample is still required immediately before reconnect, without another retry loop. Stock prepare-ecm now stops Shortcut-FE connection manager before ECM using observed native services, verifies each manager disappears, and rechecks quiescence under the writer freeze. Remaining core SFE modules deliberately block qualification: no forced unload or guessed restoration. No hardware operation, build or deployment performed; regression cases added.

### Explicit control-link cold boot repair (A16/A24)

`ax53-failover restore-control-boot --confirmed-local-lab` reconstructs only volatile control Linux resources when stable:NORMAL, exact persisted profile, primary ASIC readback, native L3/offload quiescence and absence of all control resources are independently verified. It never writes the ASIC, claims the gateway or reconnects LAN1. Durable `boot` intent precedes resource changes. `cleanup-control-boot --confirmed-local-lab` removes only verified partial resources while preserving the profile for an explicit retry. Both commands hold the network lock and writer freeze; reject fallback, pending gateway journal, malformed intent and foreign resources. Intent parser rejects multiple records/symlinks. Not automatic boot replay; fallback reconstruction and physical boot tests remain open. No operations executed on hardware; test fixtures added.

### Failback compensation after partial reconnect (A19/A23)

If reconnect-primary or its layout/services/forwarding postcondition fails, the return transaction attempts recover-return-fence. It requires pending:return, the exact transaction profile, local L3 off and native service ownership; only a recognized primary, wan-test, fenced or normalized intermediate layout is accepted. Restore fallback only after fresh fenced readback; return 42 only after complete fallback verification. Unknown layout retains pending journal. One-shot and persistent-failure test cases added; hardware and integrated execution pending.

### Explicit fallback cold boot recovery (A24)

The initial takeover snapshot records the kernel boot UUID. Control-link repair accepts stable:FAILOVER only with a different boot UUID, exact transaction profiles and a freshly verified fallback layout; it rebuilds control without primary probe routes. `restore-fallback-boot --confirmed-local-lab` is explicit, not a boot timer. It requires that qualified fallback layout and control are intact, local L3 resources absent, writer freeze and matching snapshot, and at least 360 seconds of current boot uptime (fallback DHCP leases are five minutes). Persist pending:takeover before reconstructing firewall, addresses, routing and DNS/DHCP. Check fallback fencing before each L3 stage; never write/reconnect production VLANs in this path. Update boot UUID and stable journal only after verification. Unknown or stock-reset layout refuses recovery, partial failure retains intent; explicit isolated recovery remains necessary. The lease holdoff is conservative and assumes compliant DHCP clients, a separately reserved pool and the existing 5m lease contract; validate all on hardware. Tests not executed on router; no firmware built.

### Final-build preparation automation (A28/B06)

`scripts/prepare-final-build.py` prepares an exact clean checkout only when every A/B gate is closed. It verifies the trusted stock digest and qualified timeout receipt, resolves an installed Docker image to its immutable ID, copies inputs to a private directory, records the source archive/context, verifies the extracted workspace, and writes a reviewed shell command using read-only inputs, network none, dedicated CPU/RAM limits and build telemetry. It never runs the build or pulls images. Requires Python 3.12+ extraction filter, Git and Docker on the authorized host. The generated command explicitly runs `make tools` and `make firmware` only when invoked by the operator. Do not invoke while checklist remains open. Real inputs and end-to-end validation pending.

Source extraction was refined to preserve stock absolute symlink targets as opaque data. Every member name/type and parent is validated before extraction; symlink ancestors, traversal, duplicates, hardlinks and special entries are refused. The workspace must be an empty real directory. Synthetic extraction and gate-first tests added.

### Reproducible ARM timeout dependency recipe

`scripts/prepare-arm-timeout.sh COREUTILS_TAR TRUSTED_SHA256 VERSION NEW_OUTPUT_DIR [JOBS]` compiles only the GNU timeout dependency in a pre-provisioned offline cross-toolchain. Validates trusted source SHA256 before extraction, cross compiler tuple, conservative ARMv7 soft-float flags and static ELF; captures configure/compiler/build evidence and license. Requires Python 3.12+ and a known toolchain/source, never fetches packages. The binary is not qualified by compilation: run the v2 contract on isolated ARM and record the receipt. Not executed in the remote session, no ARM compiler/sysroot/source tar available. No firmware build.

### WAN LED health policy (A25)

The active primary must have authenticated WAN health plus verified primary forwarding; fallback must have qualified L3 state and external ICMP on the actual fallback source/FIB path. `ax53-failover wan-indicator` reports green/orange/unknown; `wan-led-plan` emits the two known native command names, never executes them. `ready`, local ICMP, ambiguous layout and stale/unverified observations cannot yield green. The stock `switch_led` daemon is started by S99zswitch_led and also handles link indicators; automatic LED writes remain blocked until native ownership/integration is proven. Do not kill that daemon or change stock LED behavior just to show green. Regression policy cases added.

### Fechamento de evidências da rodada remota

Testes isolados host: 4 cenários de polling WAN, 8 de retorno/compensação e 12 de LED aprovados. Blobs conferidos: core.sh ea6c8c823204305e1d067304a0aa1283ab7ef2a5; transition.sh bbab422df5c82d47eeac0796df4ea948dd6c3207. Helper de boot ID copiado do código publicado e testado em host: UUID procfs, registro 0600, distinção mesma/nova inicialização, recusa de truncamento, duplicados, maiúsculas, symlink/FIFO e ausência. Teste correspondente incluído na suite, não executada integralmente após os commits. Indicador exige journal estável correspondente ao layout; verificador offload inclui shortcut_fe_drv e os nomes restantes no sysfs. Não há homologação de runtime. Quadro auxiliar do CHECKLIST separa código delimitado de evidência real; nenhum gate A/B foi relaxado. Sem build/repack/flash, tags ou Actions. Pendências centrais: readback autoritativo, VID1, writers/offload/LED stock, parâmetros reais, timeout ARM e testes integrados.

### Compensação unificada de abertura e retorno (A19/A23)

Abertura de WAN trial, health trial e reconexão podem falhar após mutação parcial. Todos os cinco pontos de falha do retorno passam pelo mesmo recover-return-fence, que exige journal, perfil e L3 off antes de reconhecer/reforçar fencing. RC42 somente após fallback integral. Matriz de testes por posição, incluindo cada segunda falha da compensação, substitui testes por nome que não alcançavam a segunda ocorrência de verificações repetidas. Testes ainda precisam execução; sem alteração física ou firmware.

### OpenWrt FIB qualification (A17)

Before reporting healthy, require actual route lookups to modem (direct eth0), Internet from WAN .3 and from documented AX53 .2 entering br-lan (eth0 via modem). Reject incorrect gateway/device, duplicate route fields and query failures; no inference from default route list alone. A missing DHCP address/default route still yields ready for isolated WAN trial. This only verifies the selected FIB paths; actual firewall/NAT forwarding still requires independent LAN tests. Mock cases expanded, no live configuration touched.

### Fail-closed signed readiness classification (A22)

Signed not-ready includes configuration mismatch, unsupported FIB query or tool errors. It is now unknown, not down, and resets the failure streak. HMAC authenticates the report but cannot distinguish those causes. A verified primary forwarding failure (signed healthy plus both qualified forwarding probes failing) or verified dual loss of primary control and gateway reachability remains eligible for takeover. Regression assertions added. Separately, 164 ordinal transition/failure-compensation scenarios passed in the isolated host sandbox using transition.sh blob db24283be7c443cd69ea6d988e15d73c1c92e83d, checked against GitHub. This was the extracted pure transition matrix, not the whole repository test suite or actual ASIC.

### Evidências do checkpoint c6082bd (host isolado)

Transições: 164 injeções por posição e falhas secundárias aprovadas; módulo db24283be7c443cd69ea6d988e15d73c1c92e83d conferido. OpenWrt: simulações de rota efetiva direta, WAN e encaminhada, gateway incorreto, campos duplicados e erro de consulta passaram; módulo 610bc0d4d5de3bfa6ad8255dece103677710e658 conferido, harness local não idêntico byte a byte ao teste remoto. Política pura: 26 casos de not-ready/ready/upstream-down e falhas de encaminhamento, RC0, blob ce786bb16ed51515f78b1559171665af140fa7f1 idêntico. Sem teste de hardware ou suite integral. Validar se route get com iif br-lan funciona na VM103 ainda isolada; se não funcionar, manter unknown e corrigir o contrato antes de liberar. Não houve build. Executor isolado sem DNS externo, Lua5.1, QEMU ARM ou cross compiler; não confundir limitação de execução com conclusão dos gates.

### Python 3.11 compatibility for frozen source preparation

The resumed proxy uses Python 3.11.2 without tarfile extraction filters. The preparer now validates all members/parents before creating anything, explicitly creates directories, copies regular files exclusively, then creates symlink leaves last. It does not restore archive ownership or special permission bits; Git executable semantics are preserved. No tar.extractall on this path. Added a regression for implicit directories and symlink leaves. ARM dependency source extraction still requires its documented newer Python environment. No firmware build.

### Retomada do ambiente local — teste offline 05/12

Fast-forward limpo 337a17c→35e8fc6→b20b30b no checkout esparso montado pelo proxy; nenhuma alteração local descartada. Logs persistidos em ax53-resumed-tests.60NgVi e ax53-current-offline.BQEWw4. /tmp noexec: fixtures executáveis testadas no workspace autorizado, sem modificar montagem; OpenWrt ausente no sparse checkout, usado git archive em cópia independente. Scripts reais passaram para failover, transição 164 injeções, boot UUID, journal, HMAC, controle/OpenWrt, probes, getters, inventário/parsers, manifesto 8, contexto 12, stamp, pacote 6, timeout GNU x86_64; preparador falhou em Python 3.11 e passou 5 testes após correção. Makefile agora executa também a matriz de transição, anteriormente apenas verificava sintaxe; checa todos os scripts bash individualmente. Lua5.1/make indisponíveis no proxy; make test integral pendente. Acesso Ubuntu: fingerprint ED25519 anteriormente validada coincide, mas a chave de sessão do proxy foi perdida; autenticação ainda não restabelecida. Nenhuma alteração no roteador, build de firmware ou rede.

### Retomada com Docker e AX53 acessíveis (05/12/2026)

- **Evidência:** make test integral RC0 na imagem ax53-recovery-toolchain:562548a, ID 70eeb9accaa8, rede desabilitada, CPU 2, RAM 2 GiB, checkout de teste extraído separadamente. Primeira execução falhou por escape Makefile de variável shell; corrigido e repetido. Logs ax53-integrated.CFeEzj/test.log, test-retry.log, exit-code-retry. Inclui Lua/SPA, 164 injeções e demais suites do host. Não equivale a ARM/hardware.
- **Evidência física read-only:** ax53-port-crosscheck.q49Kb3, RC0, duas amostras sob lock. Ptype lógico 0–4 e 17 = 0, 16 = 1, 0x07a9=0xdf, 0x07aa=0x1000. TSV SHA256 38be52ee575cd14326fe4c73d41f430e1e8b76d5fbbb51ed07fb03ef3037787f. SDK consistente; não prova mapeamento Linux independente, exclusão de escritores ou isolamento. Não iniciar coleta longa sob lock contínuo sem bancada/recovery.
- **Evidência runtime:** Build2, ARMv7l, BusyBox 1.19.4; timeout/od/stat/setsid ausentes; ferramentas restantes presentes (presença não prova semântica). ECM refcnt1 holder qca_nss_mscs, SFE IPv4/IPv6 refcnt1 holder shortcut_fe_cm, switch_led /usr/bin/switch_led ativo. Nenhum serviço interrompido.
- **Dependência ARM:** artefatos ax53-arm-dependency.ynfJze, provision.exit=0, fonte oficial Debian coreutils 9.1, SHA256 61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423 coincide com .dsc; GCC armel 12.2, binutils 2.40, libc armel 2.36. Execução do cross-build bloqueada pelo executor antes de gerar binário. Receita ainda requer compatibilidade de extração Python 3.11. Sem recibo ARM v2.
- **Bloqueios:** host key OpenWrt não validada e Proxmox sem autenticação; não coletadas reservas atuais. Recovery independente LAN2–4 não demonstrado. Sem mutação de VLAN, offload, serviços, firmware, Actions ou tags. Gate A/B continua fechado.

### 2026-12-06 — Operator-supplied DHCP/WAN evidence and candidate reservations

OpenWrt 25.12.6: eth0 DHCP 192.168.0.21/24, default via 192.168.0.1; br-lan 172.24.0.1/24; legacy eth2 192.168.10.254/24. LAN DHCP .100–249, 12h, leases .113/.180/.205/.225; no UCI .ip reservations returned. DNS offered .53 and 100.85.104.135, upstream DNS 181.213.132.2/.3. IPv6 DHCP/RA active; IPv6 continuity not guaranteed by IPv4 fallback. ip route show table all warned of corrupted database tables line 14; do not infer that forwarding itself is broken. No direct OpenWrt/Proxmox administration authorized or performed.

Decision: operator prefers fixed fallback WAN above .100; select 192.168.0.250 as candidate, and .60–89 LAN fallback candidate outside primary DHCP range. Operator states machine IPs are fixed. Confirm .250 is excluded/reserved on modem and static LAN addresses do not overlap before commissioning; merely selecting a high address does not reserve it. No runtime profile or modem change. Control VID/subnet and independent DNS path remain to be qualified.

Code: OpenWrt health uses the current unique valid eth0 IPv4 host in 192.168.0.0/24 and rechecks it before healthy; fallback profile refuses primary DHCP pool overlap and historical/current WAN IP .3/.21. Tests include dynamic WAN addresses, malformed/duplicate/invalid IP, boundary overlaps. Full make test RC0 in isolated Docker, log ax53-wan-dhcp-validation.5smty8/test.log, exit-code 0; no firmware build or live deployment.

### 2026-12-06 — Configurable contingency network profile (A15/A17/A18/A20/A26)

**Decision:** keep the validated Homelab LAN 172.24.0.0/24, gateway .1, AX53 management .2 and VLAN layout unchanged; parameterize upstream and both DHCP pools and DNS. WAN supports a private IPv4 upstream subnet with prefix 8–30, disjoint from LAN expansion 172.24/13, legacy recovery 192.168.10/24 and the configured control /30. No compiled-in upstream address or prefix at runtime. Validate usable host addresses, subnet boundaries, duplicate/missing fields, primary observed address, disjoint pools and known static LAN addresses. Static modem DHCP exclusion and LAN reservations remain independent commissioning evidence.

New platform.conf fields are explicit and required (old profiles without them fail closed). Example file is blank, never installed as active configuration. Current candidate values (not live reservations):

```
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
```

The observed primary WAN is a collision guard, not a fixed primary lease. Actual primary DHCP WAN is checked dynamically against subnet/prefix/gateway/fallback. The two proposed external DNS servers are illustrative until verified; clients with fixed DNS still require a separately qualified compatibility alias or other DNS continuity. IPv6 continuity is not implied.

**Editing:** SPA "Rede de contingência" uses authenticated stock LuCI dispatcher -> CLI network-profile/set-network-profile. Saving requires disabled policy, no monitor request/legacy runner, normal or absent durable journal, no switch/control/arming pending. It only writes canonical /tp_data/gateway-failover/platform.conf atomically, mode 0600, and invalidates prior qualification receipts/state; no ASIC, IP, DHCP, service or modem mutation. An invalid existing profile must be corrected through explicit CLI maintenance; no automatic conversion. Export in SPA or CLI network-profile (omit metadata lines configured=yes and revision=...). The operator must manually provision the same canonical profile on OpenWrt at /etc/ax53-gateway-control/platform.conf when deploying the staged control service. No agent SSH to OpenWrt or Proxmox authorized. Do not enable failover until both sides match and all hardware gates close.

**Health protocol:** GF2 request and response MACs bind the canonical network profile SHA256, in addition to nonce and state. Old GF1 peers cannot authenticate; deploy both components in the planned lab, not in a staggered live failover. Primary state also checks actual UCI DHCP start/limit against the shared profile. Unknown/mismatch never counts as a confirmed outage on its own. Profile digest does not prove real upstream DHCP reservation or all static clients.

**Evidence:** host tests of alternative 10.10.4.0/23 with gateway 10.10.4.1, prefix/host boundaries, overlapping control/LAN/recovery, pool drift, collision, canonical digest, stale GF1/context, routing verification, CLI persistence/invalidation and Lua validation passed. Full make test RC0 on Docker ax53-recovery-toolchain:562548a (2 CPUs, 2 GiB, network none), ax53-configurable-network.b96NaZ/test-retry.log and exit-code-retry=0. Initial Lua fixture failure (mock fail flag carried over) fixed before rerun. No live deployment or firmware build; ARM ABI, reader, physical fencing, offload/LED, independent recovery and actual reservations remain blockers.

### 2026-12-06 — Source extraction, profile concurrency and strict writer metadata

**A14:** split GNU source extraction into scripts/extract-timeout-source.py. Verify the pinned digest using the opened archive stream, validate names/types/ancestors before writing, reject duplicate/traversing entries, symlinks, hardlinks and special files; copy regular files exclusively and preserve only the executable bit. Python 3.11 compatible. Four synthetic unittest cases pass; pinned GNU coreutils 9.1 archive from ax53-arm-dependency.ynfJze extracted on Ubuntu into ax53-timeout-source-check.tPVgol (3099 files, COPYING and executable configure present, RC0). This is source-only; no cross-build rerun after earlier executor block, no ARM binary, no ARM contract receipt.

**A26:** network-profile returns configured and revision metadata; revision is SHA256 of the exact saved file bytes or none if absent. set-network-profile now requires REVISION_OR_NONE as its first argument, checks it while holding network lock and refuses stale edits before any receipt invalidation or write. Lua and SPA forward the revision; export continues to show only canonical profile fields. GF2 canonical network digest remains separate from the raw revision. CLI tests cover stale initial create, stale update, successful CAS and invalid/pending/mode refusal. Lua tests validate revision and all fields. No profile applied to hardware.

**A12/A23:** guard rejects broken symlinks and unexpected file types in config/control ownership and lease root/children, duplicate or invalid enabled flag and malformed PID/start lease names. Shared lock state accepts only a single canonical owner record with exact length; release refuses unknown owners, maintenance symlink blocks acquisition. Synthetic tests use only private temp directories. This does not prove native asynchronous descendant or proprietary writer exclusion.

**Evidence:** full make test RC0 (ax53-guard-validation.xgWsL3/test.log and exit-code=0), isolated Docker existing toolchain (2 CPUs/2 GiB/network none). Includes all existing tests plus new extraction, CAS and guard cases. Prior integration claims reconciled in tracker. Hardware gates intentionally unchanged. No direct OpenWrt or Proxmox access, no AX53 runtime mutation, no firmware build/flash, no tags or Actions. Remaining physical qualification requires independently verified local recovery and actual reservations; earlier executor block on ARM cross-build remains.

### GF2 staged client/handler integration (2026-12-06)

The fixed-path OpenWrt CGI launcher now loads a separate exact health-handler.sh module, staged by install-files.sh. This allows the production handler and AX53 client to be exercised together with synthetic readiness observations, without sockets, live OpenWrt access or configuration changes. Handler rechecks control readiness after probing and before signing; response MAC binds the canonical profile. Control/default route parsers reject duplicate or wrong device/gateway tokens. Board profile must be a regular non-symlink file of at most 4096 bytes.

New test-gateway-health-cgi.sh tests four signed states, verifies HMAC against Python hashlib/hmac using a public test key, rejects wrong method/source, extra/duplicate/malformed query, wrong MAC, profile drift and lost control readiness, and exercises client fetch through a synthetic wget transport invoking the exact staged handler. An initial test fixture variable collision was corrected before successful rerun. Full make test RC0 in isolated Docker (network none, 2 CPU, 2 GiB), ax53-gf2-integration.VzipYE/test.log and exit-code=0. This is a host integration test, not a live CGI transport, ARM ABI or physical qualification.

No A/B status upgraded on the strength of these mocks. 9 complete, 22 partial, 12 pending; eight additional partial items must meet their original criteria to reach fewer than 15. The remaining common blockers are independent lab recovery, qualified ASIC readback/isolation and stock writer/offload ownership, modem/control reservations and ARM runtime dependency. No access to OpenWrt/Proxmox, no AX53 mutation, firmware build, flash, tag or Actions.

### Stock ARM profile and filesystem ABI (2026-12-06)

Actual BusyBox ARM 1.19.4 and native flock from preserved Build5 source rootfs tested under existing QEMU user mode, no cross-compilation or network writes. BusyBox SHA256 9d2e920f682c5c97b8bd601208c5daffdae2994c9a443a47f2a4fde93f06539e and flock SHA256 721ab5fca9cf85596a0d95f70930c56381690aed93b025fe1cd93c97736a86e3 independently match live AX53 Build2 read-only hash checks. New scripts/test-stock-network-profile.sh: 14 cases using actual ARM AWK with exact current profile validation, alternative private subnets and /8,/20,/23,/24,/30, high unsigned IPv4 values and invalid boundaries. Stock ash pipefail/local, mktemp/cp/cmp/mv/sync and native flock contention/release passed in private fixture. Log ax53-stock-runtime-abi.r5DZCX/test.log, exit-code=0. No HMAC ARM rerun or timeout cross-build; earlier executor blocks respected. No assertion about network applet semantics, physical writer exclusivity or complete ARM runtime qualification. No firmware build or live state mutation. A12/A13 remain partial.

### Stock network ABI — isolated read-only checks (2026-12-06)

Existing QEMU inside Docker network none, stock rootfs read-only: iproute2-ss3.3.0-1-openwrt version/address/table 203 queries RC0; ip rule show RC255 Not supported by the emulator; iptables v1.4.21 RC0; stock dnsmasq --test with private synthetic config RC0. Log ax53-stock-net-abi.8vplpd/test.log. No network-admin capability added. Independent read-only SSH to live Build2 with fixed PATH: ip -4 rule show RC0 (local/main/default only), tables 203 and 204 empty RC0, iptables filter/nat -S RC0, dnsmasq 2.83 with IPv6 and no-DHCPv6; output ax53-live-net-abi.eqyf32/test.log. Confirms real kernel read semantics despite QEMU limitation, not actual rule/route changes or service takeover. No live network mutation, no direct OpenWrt/Proxmox access, no firmware build. A13 remains partial.

The 22 partial items retain their original acceptance criteria. Further mock/ABI tests cannot establish the missing independent recovery, ASIC readback/isolation, native writer ownership, qualified timeout ARM, or live control/forwarding. Stop before any production mutation. Next operator prerequisite is an independent LAN2–4 recovery station with static address and verified management access, recovery backup/image and isolated laboratory setup as specified in the canonical recovery runbook.

### 2026-12-06 — Full snapshot candidate, sealed transaction ownership and offload preflight

A10/A11: the existing lab-only collect-rtl-vlan-batch.sh now has an optional full-layout mode. It holds the native flock across two full raw captures of VIDs 1–4094, seven logical port PVID/priority/ptype and ingress/accept registers. It compares exact captures and validates the complete schema with scripts/rtl-snapshot.awk before releasing output. The output preserves raw observations; regenerate canonical layout offline with awk -f scripts/rtl-snapshot.awk raw.tsv. A mandatory operator-selected 1–300s budget for full mode is checked between queries/batches; it is not a hard cancellation mechanism for a hung kernel operation. Run only in isolated lab with independent recovery and qualified outer timeout. Candidate SDK mapping and writer exclusivity explicitly remain unproven. Full-mode hardware collector has NOT been run. Existing rtl-readback production stub remains blocked. Tests cover primary/fallback fixtures, stock residual VID1 rejection by strict policy, malformed/missing rows, wrong mapping/register response; 4/4 groups passed on host and stock ARM AWK via QEMU (49.666s for test suite, not hardware scan latency), ax53-stock-full-parser.GIaWk5/test.log. No physical isolation conclusion.

A23/A24: new transaction-profile.sh seals the three exact takeover inputs (platform, board, managed config) with a canonical SHA256 digest; private exclusive staging and durable removal of previous seal precede replacement, publish new seal only after all copies and valid boot UUID are recorded. Recovery and cold boot check seal and exact current inputs; malformed or symlink records refuse. Existing pre-seal snapshots fail closed. Boot identity can be updated after verified reconstruction; it is checked separately as a canonical UUID. Step records use exclusive temporary files. Fixtures inject failure at second rename, verify absent seal, tampering and symlink refusal, successful new snapshot and valid boot identity; negative boot tests now explicitly fail if invalid input is accepted. No on-device reboot or takeover.

A21: offload-policy.sh computes the documented stock stop plan from module inventory, sysfs holders/refcnt and order; refuses unaccounted refs, outside holders, built-in/inconsistent modules and residual datapaths before first stop; revalidates plan before each operation. Actual Build2's qca_nss_mscs holder and SFE residual remain unsupported: no forced or speculative unload and no new live stop attempted. Exact restoration of stock offload still requires lab evidence. Synthetic tests pass.

Full integrated make test RC0 in existing isolated Docker (CPU2, 2GiB, network none), ax53-snapshot-ownership.uv4H7E/test-final.log, exit-code-final=0. Code and evidence only, no firmware build/flash or runtime network mutation, no OpenWrt/Proxmox administration, no tags/Actions. AX53 remains Build2. No A/B item promoted solely by fixture evidence. Independent Mac recovery not yet confirmed; operator indicated it can be connected. Preserve checklist gate and original acceptance criteria.

### 2026-12-06 — Commissioning binds critical runtime and exact lab receipt

New commission-profile.sh defines explicit commissioning V2 input list: profiles, all gateway modules including transaction/offload/commission, timeout binary and artifact receipt/license, build marker, driver, stock BusyBox/flock/ip/dnsmasq/xtables, managed-switch readers, guarded native scripts/hooks and init. Missing, empty or symlink files reject; any changed byte invalidates an old token. No control key is read or logged. Lab and commissioning receipts must be regular non-symlink files of exactly 64 lowercase hex digits plus LF, written via exclusive staging and sync/rename/sync. authorize-auto checks that the final token still matches the lab return receipt after live verification/freeze; V1 receipts must be renewed via the real lab cycle. Tests use private synthetic files, including changed/missing/symlink runtime inputs and malformed receipts. Full make test RC0 in isolated Docker: ax53-commission-integrity.E456RH/test.log, exit-code=0. Hashing deadline on actual ARM and end-to-end lab commissioning remain unqualified. No runtime network changes, build, flash, tags, Actions or direct OpenWrt/Proxmox access. A/B statuses unchanged.

### 2026-12-06 — Diagnostic reader packaging and WAN health UI

The canonical full-layout collector and both conversion parsers are now staged into the failover layer and included in the commissioning digest. Explicit CLI diagnose-full-layout requires confirmed local lab access, disabled policy, stopped monitor, normal/absent journal, no pending operations, matching managed profile and writer freeze. Budget 1–300s with packaged /usr/bin/timeout as outer deadline. The collector is never called by the automatic watchdog and emits raw diagnostic evidence, not qualification. The freeze marker uses exclusive creation and only removes its own matching record. Tests exercise invalid arguments, broken freeze symlink and byte-identical staging; no actual full-layout scan executed in this round.

The SPA now has an on-demand WAN health indicator through the Lua gateway_wan_indicator operation and existing CLI wan-indicator, strictly accepting green/orange/unknown and explicitly labeling the physical LED as stock-owned. This is not physical LED automation. No speculative vendor LED writes, VLAN1 removal, unload of qca_nss_mscs/SFE, or attempt to bypass the blocked ARM cross-build. Full make test RC0: ax53-diagnostic-integration.4DPJ0V/test.log, exit-code=0. Remaining implementation requiring new verified hardware evidence: authoritative production reader, exact VID1 migration/rollback, proprietary writer exclusion, stock offload restoration and physical LED ownership; ARM timeout artifact still blocked. No deployment or physical qualification.

### 2026-12-06 — Root cause of stock ECM/MSCS dependency and opt-in software-only boot

**Observed** on real Build2 over existing SSH identity, read-only: ECM refcnt 1 holder qca_nss_mscs (refcnt 0), shortcut_fe/shortcut_fe_ipv6 held by shortcut_fe_cm. Both wireless.wifi0 and wifi1 mscs_enable=on; ECM IPv4/IPv6 frontend stop=0, MSCS classifier enabled=1, DSCP classifier enabled=0, NSS redirect=1, sfe_status=1. /tp_data mounted UBIFS. No credential/config dumps. Stock LED daemon PID 1164, g_wan brightness=0/o_wan=1. Native init and helper notify link/online test via USR1/USR2; these signals do not provide a verified external-health override.

**Evidence:** original tracked stock scripts compared byte-for-byte by SHA256 with live /etc/init.d/boot, /etc/modules.d/53-shortcut-fe, /etc/init.d/qca-nss-ecm, /etc/init.d/shortcut-fe, /lib/wifi/tplink.sh, /lib/wifi/qcawificfg80211.sh, /etc/init.d/switch_led and /usr/lib/switch_led/switch_led.sh, all eight equal; ax53-stock-source-evidence.vO40G7/{stock,live}.sha256. switch_led executable hash cd6226f796c9ae7cabf98448875a0c02ce11313ef1a5d1c7b3d95d22488290d0 and driver hash unchanged. Original boot calls load_modules for the module list after preinit tp_data; 53-shortcut-fe contains shortcut-fe and shortcut-fe-ipv6. qca-nss-ecm also loads SFE and ECM; shortcut-fe loads CM. tplink.sh configures optional MSCS QoS and qca-nss-mscs; alternate qcawificfg80211.sh loads it for hlos_tidoverride or MSCS. This accounts for the observed holder. Stock scripts do not establish a safe live removal of every datapath or a qualified LED override.

**Implementation decision:** new offload-boot.sh and CLI offload-boot-policy / set-offload-boot-policy stock|software-only --confirmed-local-lab. Absent marker is stock default. A valid mode=software-only marker prevents the exact 53-shortcut-fe autoload entry, native ECM/SFE starts and direct load helpers, and optional MSCS/hlos_tidoverride blocks; other Wi-Fi configuration and NSS drivers are not modified. New starts are gated immediately; already loaded modules remain untouched, so actual effect must be assessed after a planned cold boot. Unknown/invalid marker blocks optional acceleration starts and is never accepted for commissioning. Save only with disabled monitor/normal journal/no pending operations, real persistent data mount on device, and managed profile when selecting software-only; restore stock only with isolated control removed. The setter only writes/removes the marker, invalidates previous qualification and does not reboot or restart services. No live invocation. Stock restoration requires explicit change back and controlled reboot, with verification of exact expected module/traffic state. No claim that all offload paths are covered, Wi-Fi performance preserved, or that physical isolation is established.

The patched source guards also prevent new MSCS writes while gateway ownership forbids native writers. Include qca_nss_mscs in runtime disqualification. Commission digest V3 includes boot scripts, module list, Wi-Fi sources, helper and explicit boot policy. Host tests pass, including default stock, opt-in/restore, malformed/symlink marker, refusal during owner/pending and control profile, digest change, idempotent exact-anchor patch and syntax. Full make test RC0: ax53-offload-boot.0BvGJ2/test.log, exit-code=0. No firmware build/flash, module unload, LED write, runtime configuration change or access to OpenWrt/Proxmox. A/B gates unchanged; actual cold boot and rollback need independent lab recovery, production readback/VID1 isolation and proprietary writer evidence, timeout ARM still blocked.

### 2026-12-06 — Candidate stock LED bridge and reversible VID1 proposal

Stock switch_led ELF strings show native ledcli LAN_ON/LAN_OFF and WAN0/WAN1 commands; native service helper uses start-stop-daemon and ledctrl configuration defines WAN0/WAN1 rules. New candidate shim is scoped to the switch_led daemon PATH only, not a replacement of /usr/bin/ledcli. Missing marker defaults to stock; other commands pass through. Explicit CLI set-wan-led-policy stock|managed --confirmed-local-lab requires disabled monitor, normal/absent journal, no pending operations, persistent mount on device. Invalidates prior commissioning. No marker shipped. wan-led-refresh requires authorized auto policy, stable journal, qualified adapter, real stock daemon executable/start identity and private PATH, publishes a 15-second same-boot/same-journal observation and renders via native LED commands. Unknown or stale observation delegates to stock rather than asserting external health. No stop/signal/GPIO access. Automatic periodic refresh intentionally not integrated into watchdog: a new full health probe may disrupt the failover cadence; measure and qualify scheduling and all native LED writers in lab before declaring completion. Commission V4 includes bridge/stock renderer/daemon/config/helper and policy. Not deployed or physically tested.

Offline scripts/plan-rtl-vid1.py validates the complete raw snapshot (4094 VIDs, 7 port records, ingress and accept). Only the exact previously observed stock-managed baseline and a free candidate VID are accepted. Output is a JSON proposal with source SHA256, VID1 zero membership, LAN1 tagged-only and reserved control membership target states, preserved WAN/LAN/PVIDs and reverse rollback targets. It deliberately emits no device commands and is not a qualification token; setter semantics, sequence and traffic isolation require lab validation. Three tests exercise exact plan and refusals. No hardware capture or mutation this turn. The production reader remains fail-closed because no fast authoritative getter is proven; the prior ARM cross-build block remains respected.

Full make test RC0 in isolated Docker, ax53-led-vid1.VjKPX6/test-final.log and exit-code-final=0; initial suite failed due nonrecursive fixture copy of led-shim, corrected. No firmware build, flash, active network change, or OpenWrt/Proxmox administration. Checklist acceptance unchanged.

### 2026-12-06 — Primary LED sample reuse, stock callback semantics and VID1 evidence comparison

Base `6315d0c`, clean/synchronized checkout at start. A25: supervised auto ticks on stable NORMAL reuse the existing qualified primary probe after reconcile and state persistence; there is no second health or forwarding probe. Existing action ordering/hysteresis is unchanged. Explicit managed LED policy, verified stock daemon/private PATH, same-boot/stable-journal observation still required. Renderer uses `timeout -k 1 1` and failure only clears the volatile indication and logs the failure, never changes a saved gateway decision. Previous primary observation is invalidated before reconciliation; policy changes, stop, transition and explicit reconciliation also clear it. Fallback peer readiness cannot become active WAN health; fallback LED refresh remains explicit. The additional renderer deadline/cadence and actual LED ownership must be checked on ARM, not inferred from host fixtures.

A12: the previous firewall/NAT ifup patch made the originally asynchronous native callbacks synchronous even in stock mode. Shared `ax53_vendor_callback` now checks profile state before and after policy/lease validation, rejects invalid or changed active/inactive state and preserves stock asynchronous invocation only for inactive managed-switch mode. Managed mode invokes the callback in the foreground and propagates failure, keeping the calling shell lease alive; same helper for the Wi-Fi VLAN callback additionally requires the VLAN ownership guard. These changes do not prove that callback-internal detached children or proprietary writers are quiescent. ROM inspection: qca-ssdk init contains ACL/QoS helper definitions, but invocation lines in stock start/stop are commented out; no speculative patch to that service or its driver.

A11: offline planner now accepts both `--target-snapshot` and `--rollback-snapshot` along with the source capture and candidate control VID. It verifies exact proposed changes and preservation of every other VLAN, PVID/priority/type and register, including the corresponding accept-frame register bit change; rollback must match the complete source state. Outputs three SHA256 digests and counts; comparison report remains `qualification=INCOMPLETE`. Capture authenticity, distributed sampling, hardware setter ordering, isolation traffic, recovery and reboot are separate requirements. No execution commands or commissioning receipt generated.

Targeted host tests passed for supervised tick (one probe, healthy/orange/unknown, renderer failure, fallback ready not green, stop invalidation), callback mode/guard contracts and five VID1 tests. Initial proxy execution hit an execution permission error under /tmp, and first full Docker invocation failed because ssh-keygen could not resolve numeric UID 1000 inside the container. Retry in the existing isolated toolchain default user succeeded; no host privilege change or firmware build. New VID1 fixture initially replaced trailing digits of multiple VLAN IDs; fixed to match a complete row and all five tests then passed. No network, firmware, OpenWrt, Proxmox, MTD or LED hardware changes. All A/B gates retain their existing acceptance requirements.

**Final evidence:** complete `make test` exit 0 on the exact changed implementation, isolated Docker image ax53-recovery-toolchain:562548a (immutable ID sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7), 2 CPUs/2 GiB/network none. Ubuntu artifact: `ax53-led-vid1-callbacks.pVc6a1/test.log`, `exit-code=0`. Includes 164 ordinal fault injections. Build gate independently still rejects all 25 open A/B items. No production mutation.

### 2026-12-06 — Live Linux VLAN reservation and supervised fallback WAN indication

Read-only AX53 SSH through Ubuntu confirmed Build2, managed profile router-on-a-stick, management 172.24.0.2/24 and no default IPv4 route. `/proc/net/vlan/config` lists eth1.2, eth1.3, eth1.4, eth1.5 and eth1.4094 on eth1; `ip -d link` confirms 3/4/5 as actual VLAN IDs attached to br-lan, not unused IDs merely because the ASIC VLAN scan was empty. Capture SHA256 1469aa6a918d01d433f41a796fa640355b23119c27a0a0b047f768373d03d3e1, `ax53-vid-reservation-final.zjHkAL/live-vlan-config.tsv`. Candidate control VID range tightened to 6–4093 across board config, layout, readback, diagnostic and VID1 planner (OpenWrt generator shares board validation). No real VID reserved. Linux control verification now reads strict stock VLAN inventory, rejects collisions by VID even under another alias/parent, requires one exact owned row for active control and verifies absence before installation/after removal. Does not prove ASIC or remote VLAN availability.

The supervised auto tick in stable fallback uses the independent qualified WAN indicator, not the primary peer readiness. Optional probe is bounded by timeout 2s + 1s kill grace, skipped below a 5s polling interval; renderer remains independently bounded by 1s + 1s. Stale observations invalidated before reconciliation in either stable phase. Probe/renderer failures do not change saved network state. Up to five seconds extra work per fallback sample is possible; real ARM cadence/latency and LED ownership still need lab qualification. No promise that the full qualified indicator will fit that budget on hardware; unknown delegates to stock.

Evidence: full make test RC0, existing Docker toolchain image ax53-recovery-toolchain:562548a, CPU2/RAM2GiB/network none, `ax53-vid-reservation-final.zjHkAL/test.log`, `exit-code=0`. Includes 164 transition injections, control reservation/alias tests and fallback LED green/orange/unknown/failure with one primary sample. Initial suite failed on AWK lexical comparison of trimmed VID; explicit numeric coercion fixed and full rerun passed. Exact stock ARM BusyBox SHA256 9d2e920f682c5c97b8bd601208c5daffdae2994c9a443a47f2a4fde93f06539e used via existing QEMU to test live Linux VLAN capture: five existing VIDs present and rejected as absent, fixture VID99 absent and rejected as present. Result `arm-vlan-result.txt`. Not a production reservation or physical isolation proof. No runtime mutation, firmware build/flash, tag, workflow, OpenWrt/Proxmox administration. Build2 remains active; no independent local recovery yet.

### 2026-12-06 — Exact raw state classifier and recoverable VID1 engine

A10/A11: the raw snapshot parser now optionally classifies ten exact hardware layouts (stock, vid1-cleared, vid1-tagged/unarmed, primary, wan-fenced, lan-fenced, fenced, fallback, wan-test, wan-test-pvid). It retains priorities and full ingress/accept register words, rejects nonzero unexpected VLANs and any unexpected port values; no state inferred from partial captures. New `diagnose-vid1-state --confirmed-local-lab SECONDS CONTROL_VID` shares the existing diagnostic guards and uses pipefail. Its output explicitly remains qualification=INCOMPLETE; not a live authoritative reader.

A11: staged `vid1-transition.sh` implements typed three-step forward/reverse transition, exact pre/post-state, fresh gate, durable intent before writes and explicit resume. Intent journal records control VID, direction, observed state, profile SHA256 and kernel boot ID, rejects changed context, skipped steps, malformed records and symlinks. Atomic replacement and verified terminal-state completion; no automatic rollback from unknown state. The pending marker blocks stock guards, switch changes, control provisioning and failover ownership operations; diagnosis and stopping the monitor remain allowed. The engine is covered by commissioning digest. **No live setter/readback callbacks are wired** until actual readback and setter semantics are qualified. No production activation.

Evidence: full isolated Docker make test RC0 (ax53-recovery-toolchain:562548a, CPU2/RAM2GiB/network none), `~/projects/router_turbo/ax53-vid1-engine.jscqSv/test.log`, exit-code=0. Ten exact layouts and negative drift, all 12 pre/post write failure cases in both directions, explicit resume, journal context/skip/invalid-record refusal and 164 existing transition injections. Initial fake-backend test had shell dynamic-scope collision in the test variable n; fixed locally before full suite. Attempted additional driver analysis was blocked by the executor; no attempt to circumvent. A10 fast authoritative acquisition, A11 live callbacks and physical setter qualification, A12 proprietary writer exclusivity, A14 ARM timeout artifact and physical gates remain open. No live mutation, firmware build/flash, OpenWrt/Proxmox access, tags or Actions.

### 2026-12-06 — VID1 platform integration and explicit NORMAL boot repair

The journaled migration now connects to the real CLI/dispatcher with typed candidate stock setters, separate maintenance qualification, exact readback before/after each write, and profile/boot binding. The authoritative acquisition remains unavailable: the shipped reader returns failure before any setter. Persistent vid1.owner protects the physical layout between migration and Linux control provisioning/removal, across boot and against guarded stock VLAN resets. Atomic pending-to-owner publication and reverse release protect the transition gap. Explicit NORMAL boot repair supports an exact stock-managed baseline or rebinding an already preserved primary layout without writes, rejects fallback/unknown layouts, stale same-boot requests and profile drift. Stock/default reset to an unrecognized layout is not accepted; fallback physical reconstruction remains unqualified.

Evidence: private-copy integrated platform test RC0 and full make test RC0 in existing isolated Docker toolchain, CPU2/RAM2GiB/network none, `~/projects/router_turbo/ax53-vid1-platform-full.oXsTND/test.log`, exit-code=0. Initial proxy /tmp noexec prevented direct execution; same test passed inside the established offline test container. No live backend was substituted in the source or router. No firmware build/flash, hardware mutation, OpenWrt/Proxmox administration, tags or Actions. A10 and A14 remain hard blockers; A12 proprietary writer exclusivity and fallback cold boot physical qualification remain open. No checklist gate promoted.

### 2026-12-06 — Authoritative ASIC readback: measured bound and fail-closed decision

**Observed read-only on Build 2** (stock `qca-ssdk.ko` SHA256 `f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428`):

- The proc VLAN node accepts only `init`, `reset`, `get <vid>` and `set <vid> <membermap> <untagmap>`; a getter emits exactly eight ordered printk lines with **bare hexadecimal** `mbr`/`untag` (for example `mbr=1001e`, `untag=1c`). No newline is required; newline and trailing spaces also produced one response each, so the canonical no-newline form is retained.
- Latency measured from `/proc/uptime`: 32 consecutive VID getters completed in 0.610 s (≈19.1 ms/VID); an earlier 32-VID sample took 0.92 s (≈28.8 ms/VID). A complete 4094-VID scan therefore costs ≈78–118 s and two equal scans under the native lock cost ≈2.6–4 min, before seven port PVID/priority/ptype getters and the two register reads.
- The kernel log ring held ≈296 lines. One 32-VID batch emits 8×32 = 256 response lines, leaving ≈40 lines of unique-anchor headroom; 40 VIDs already overflow/wrap it. The collector's ≤32-VID batch is thus a physical ring-buffer constraint, not a performance tuning choice.
- `ssdk_sh vlan show`, `vlan entry show` and `reg get` were rejected or unsupported, and `vlan entry next` returned zeroed entries for VIDs known to be populated. `ssdk_sh` addresses the internal QCA MP switch, not the external RTL8367S, so it is not an authoritative reader for this board.

**Official vendor source proof.** From `reference/GPL_AX53v1.tar.gz`, `rtl8367c_asicdrv_vlan.c` implements `rtl8367c_getAsicVlan4kEntry` as: busy-status poll (≥1 register read), address write, control read-modify-write (one read + one write), another busy poll, then `RTL8367C_VLAN_4KTABLE_LEN = 3` RDDATA reads. That is at least eight SMI transactions per VID; there is no bulk, range or auto-increment read command. The same table access is required for every VID, so a complete inventory is inherently minutes long.

**Decision.** No fast authoritative production reader is physically possible through the verified stock ABI. A10 therefore remains **Parcial (blocked)**, and production `gateway-failover/rtl-readback` stays fail-closed; it is not acceptable to promote a sampled, cached or temporally distributed capture.

Two tiers are explicitly separated and **neither is transition authority**:

1. Bounded diagnostic sample (`usr/lib/managed-switch/rtl-readback`): VIDs 1–5 plus LAN/WAN/control, seven ports, ingress register, two samples under the native lock. About 44 getters, i.e. roughly 0.9–1.3 s at the measured per-VID latency; used only for on-demand diagnosis and `diagnose-rtl`, and it can never authorize a takeover.
2. Full-layout lab collector (`scripts/collect-rtl-vlan-batch.sh`, staged as `rtl-full-diagnostic`): two complete 4094-VID scans plus ports/registers under the native lock, explicit 1–300 s budget and external `timeout`, output `qualification=INCOMPLETE`. It is a maintenance operation of minutes, not a hot-path probe, and is never called by the watchdog.

Authority still requires the full inventory to be atomic/fresh, writer exclusivity, physical VLAN1 isolation and independent recovery; those remain hardware-lab gates. The missing piece is not a better parser but a different hardware/interface that does not exist in the qualified stock image.

**Parser correction.** `usr/lib/gateway-failover/rtl-getter.awk` previously required `0x`-prefixed `mbr`/`untag`, so it rejected real Build 2 output. It now accepts both bare hex (real AX53) and `0x`-prefixed hex (extphysw reference) and always interprets those two fields as hexadecimal; the six remaining VLAN fields stay decimal-only. This is a parser correctness fix, not a readback qualification. The historical 2026-12-05 note that `rtl-getter-probe` supports an `extphy-reference` mode is superseded: the shipped probe accepts only `stock-candidate`/`stock-confirmed` and uses the split stock proc nodes.

**Evidence:** live read-only SSH commands and `/proc/uptime` timings above; host `scripts/test-rtl-getters.sh` RC0 with a real bare-hex fixture and a `10`→`0x10` regression; durable bundle `~/projects/router_turbo/ax53-readback-bound.4Hx2GT/{summary.txt,test.log,exit-code}` with the full suite RC0; no setter, reset, module unload, network change, build or flash. No checklist status promoted.

### 2026-12-06 — Scoped reader integration review and safe stop points (A10/A12/A14/A24)

The local, previously uncommitted integration was preserved and reviewed. `rtl-readback observe` and production `classify` now share the seven-VID collector/classifier contract: VID 1–5, VID 4094, configured control VID, seven ports with PVID/priority/type, and complete ingress/accept register words. Operational mode uses batches only for those seven VIDs, two identical raw captures, and a 1–10 second collector budget; full 4094-VID scan remains the separate lab audit path. The collector's `--scoped-observation` invocation and the raw parser schema agree. Board qualification performs one classification per decision. No data is inferred for omitted VIDs.

The new `scripts/test-rtl-snapshot.py` regression had a real Python syntax error: nested single quotes around the shell `trap` terminated the Python string. Repaired by using a Python double-quoted string with explicit shell quoting. `rtl-readback` refuses production classify unless an executable `rtl-ownership` backend exists and a live network lock is held. **No `rtl-ownership` implementation exists in the checkout.** It was deliberately not replaced by a backend whose only evidence is a file/receipt/flock: native flock serializes the stock proc interface, and guarded callbacks/leases cover only known source paths; neither proves all proprietary writers and detached descendants quiescent. Therefore production reader and all transitions remain fail-closed. A12 needs an independently verifiable mechanism and hardware evidence, not a success-shaped stub.

A24 review: current fallback cold-boot repair is explicit, journal/boot/profile bound, waits 360 seconds for prior five-minute leases, and rebuilds L3 only when fallback ASIC layout and control link are freshly preserved. NORMAL repair accepts the exact stock-managed baseline or rebinds a preserved primary. There is intentionally no ASIC-reset reconstruction path: the existing callbacks cannot safely distinguish a proven stock baseline from unknown/partially lost state under the required ownership conditions. Reprogramming VID1/WAN/LAN from unknown state without independent recovery risks reconnecting the production trunk or enabling split-brain. This remains a real implementation gap, dependent on qualified A10/A12 evidence and recovery access; no destructive reconstruction was added.

A14: read-only inspection found only the previously extracted Debian GNU coreutils 9.1 source and ARM toolchain provenance; no qualified static ARM timeout binary, ARM contract report or usable prebuilt artifact exists locally. The previous executor block on cross-compilation/driver investigation was respected; no alternate compiler, agent or indirect build was attempted. The supported next option is an independently trusted compatible prebuilt artifact or explicit authorization for the documented isolated recipe, followed by the existing ARM timeout/TERM/KILL/descendant/status contract and receipt. A14 remains blocked.

**Targeted validation only** (the prior checkpoint explicitly forbade repeating the full suite through an indirect route): `python3 -m py_compile scripts/test-rtl-snapshot.py`; `python3 scripts/test-rtl-snapshot.py` (7 tests); `python3 scripts/test-rtl-vlan-batch.py`; `sh scripts/test-gateway-boot-identity.sh`; `sh scripts/test-gateway-failover.sh` (including 164 transition injections); `sh scripts/test-vid1-transition.sh`; `sh scripts/test-vid1-platform.sh`; `bash scripts/test-commission-profile.sh`; `sh scripts/test-vendor-guard.sh`; modified shell syntax and `git diff --check` all passed. Logs and per-test return codes: `~/projects/router_turbo/ax53-scoped-reader-review.UVJqy0/`. Commission-profile was initially invoked under `sh` and correctly rejected Bash process substitution; rerun using its declared `#!/bin/bash` contract passed. Host fixtures are not hardware or writer-exclusion evidence. `graphify update .` was unavailable (`graphify: command not found`); no generated graph was present.

Implementation and evidence updates from this review were committed and pushed on the existing feature branch as `cbfec7f89711910e5f3110f72e6c9a9b4ac2f71f`; the commit contains the previously local scoped-reader work plus the syntax correction and documentation. No firmware command was run.

### 2026-12-06 — Live writer admission and explicit ASIC-reset fallback recovery (A12/A24)

**A12 implementation.** New staged executable `rtl-ownership` is now the backend used by scoped production `rtl-readback`. It runs no command supplied by a caller: only the fixed seven-VID collector invocation is accepted. Before and after each two-sample read it verifies a live ancestor of the network lock, exact configured control VID, strict managed-switch profile, canonical mode/journal, no malformed/incompatible freeze, no active writer leases, current kernel boot UUID and unchanged hashes of board/managed/platform profiles. Output is held in a private temporary file and emitted only after all postconditions pass. Every RTL setter now calls `rtl-ownership assert-transition` immediately before acquiring the stock native switch flock; the enclosing failover CLI holds the common network lock throughout, while lab/auto policy and patched stock admission guards prevent new known writers between individual setters. The collector itself holds the stock `switch-set.lock` across both samples. There is no persistent owner token or cached layout.

Source audit of tracked stock proc writes found the lock-protected IPTV VLAN setters/reset, guarded switch init and Wi-Fi/HOTPLUG paths, plus direct helper entrypoints. The vendor patcher now guards stock `phyport` (which calls `core_phy.sh` and programs port accept/type), `giga_lite`, `jumbo_frame`, `switch_link_up`, `switch_link_down`, `portset` and `port_flow_control`; direct guarded shell invocations create the existing PID/start lease in managed mode and fail admission during lab/auto or freeze. `rtl-ownership`, these exact stock helper paths and `phyport` are part of the runtime commissioning digest and staging. `08-switch_lut` and IPTV LUT resets remain guarded by existing hooks/entrypoints. Guards preserve normal inactive stock behavior. A boot with failover ownership suppresses `phyport` reprogramming; if the ASIC's actual full reset state then differs from the recognized baseline, reset recovery refuses to write. The boot-time setter/driver interaction requires physical validation.

**Boundary, not a qualification claim:** this covers source-known stock paths and observes their real live leases; it cannot prevent a proprietary binary or root process from writing `/proc/driver/rtl8367s/*` without honoring these controls. No kernel-level access-control API is exposed by the stock ABI. Therefore A12 remains Parcial until isolated hardware verifies the writer inventory, process descendants and no bypass writer. Auto/production qualification is not promoted by the new executable or its synthetic tests.

**A24 implementation.** This section supersedes the earlier 2026-12-06 note above that no ASIC-reset reconstruction path existed. `restore-fallback-boot --confirmed-local-lab` now has a separate reset path, distinct from the fast preserved-layout path. It requires lab/auto owner, stopped monitor, writer freeze and quiescence, prior stable/pending failover transaction with valid seal and previous boot UUID, retained matching VID1 owner, control/Linux/L3/native services absent, six-minute DHCP lease holdoff, and valid commissioning receipt in auto mode. It then invokes `rtl-ownership audit-reset-state`, which takes two complete 4094-VID raw scans plus seven port records and ingress/accept words under the stock lock, classifies the exact full snapshot, and buffers output until boot/profile/lease revalidation. The audit budget is 300s and the enclosing bounded reset-reconstruction operation is 360s; timeout retains durable intent and never advances to L3. Full audit is used only for explicit reset recovery/audit, never operational verify/watchdog.

Only an exact recognized full state is admitted. From stock/VID1 partial states, the existing journaled VID1 installer is explicitly rebound to the current boot only when its saved state is contiguous with the freshly observed state. The operation persists `pending:takeover` and a step before mutations; it reaches primary with native L3/DHCP still off, then fences WAN and LAN1, sets control PVID, attaches only local WAN, and verifies fallback before any L3 recreation. Recognized interrupted `wan-fenced`/`lan-fenced`/`fenced`/`fallback` states can resume after another complete full audit. Control Linux is restored only after physical fallback verifies; fallback L3/DHCP is reconstructed afterward, and stable FAILOVER plus boot UUID are published only on success. Unknown/incomplete/drifted layouts, missing owner/snapshot, live services, monitor activity, stale/foreign intents, failed setter postconditions or failed audit retain the pending state and stop; no primary reconnect path is called. An interrupted partial local-control setup must pass the existing exact cleanup/restore-control-boot checks.

The new `test-fallback-reset-recovery.sh` exercises ordering, each recognized start-state branch, unknown-state refusal, and failure before WAN attach with private callbacks. `test-rtl-ownership.sh` validates live lock ancestry, writer-lease blocking, profile drift, output buffering, full-table exact stock classification and drift rejection with a synthetic collector. These tests establish software sequencing/parser behavior only. No router was mutated; independent LAN2–4 recovery, physical writer coverage, VLAN1 isolation and actual reboot/lease behavior remain mandatory. A24 remains Parcial until those are verified.

**A14 stop point:** the checkout/environment still contains the pinned GNU 9.1 source and toolchain provenance only; no trusted static ARMv7 timeout, ARM contract report or receipt. The previous executor restriction on cross-building and additional driver investigation was not retried through another compiler, tool or agent. No compatible authorized prebuilt artifact was found among the preserved local inputs. A14 remains externally blocked; do not relax TERM/KILL/group semantics or emit a fabricated receipt.

**Follow-up runtime fixes:** `rtl-ownership` had parsed the production five-key failover policy as if it were a single-line `mode` file; a real policy therefore always failed admission although the fixture passed. It now validates all five canonical keys and reads the mode independently of key order. The regression uses the real multi-key shape and changes to another valid mode mid-capture to test context drift. The direct `verify-fallback-boot` and `rebuild-fallback-reset` dispatcher branches also ran before normal `preflight`, which left `control`/board/L3 variables unset. They now explicitly load and cross-check the validated boot-recovery profiles, without relaxing the normal physical preflight. The reset-order regression exercises this profile-loading guard and a mismatched board VID. These are host software fixes, not physical ownership or cold-boot acceptance.

Targeted validation after these changes: shell syntax/py_compile and `git diff --check`; `test-rtl-ownership.sh`; `test-fallback-reset-recovery.sh`; `test-vid1-transition.sh`; `test-gateway-failover.sh` (including 164 ordinal injections and CLI reset-route fixture); `test-vid1-platform.sh`; `test-vendor-guard.sh`; `bash test-commission-profile.sh`; and `test-managed-switch.sh` in the immutable isolated Docker toolchain (network none), including new direct-writer staging. The tests are host/synthetic as marked. The full suite was not run, and there is no ARM or hardware result.

Durable per-test logs/return codes for the final targeted rerun: `~/projects/router_turbo/ax53-final-a12-a24.UnB649/`. All eight checks returned 0. `make test` was not run.

Implementation was committed/pushed as `f5acf2b2fa2ff638c5b9e337baf0e6f69956f92b`; the final documentation HEAD is `0ef0b022112cd412301230b25633fc7cb42515c2`, also pushed. The implementation commit adds the backend, source-known writer guards, cold-reset recovery flow and component regressions. No firmware/repack/flash, router mutation, OpenWrt/Proxmox administration, tag or Action was performed.

### 2026-12-06 — Recovery lock preflight and evidence preservation

Independent software defect found after the measured readback checkpoint (88fbc8a): recover-locks removed stale network/runner locks before validating the arming freeze; a dangling symlink could be missed and a FIFO or malformed record could block or produce partial recovery. Directory locks with extra objects could lose their owner record before rmdir failed. Shared canonical owner parser now checks regular non-symlink file, bounded exact byte count, PID/start identity and canonical record; directory locks reject unexpected entries including hidden objects. Recovery preflights every record before removal and rechecks the freeze, and lock-status reports freeze state. This is not proof of proprietary descendant quiescence; the explicit independent maintenance precondition still applies.

Evidence: regression CLI policy/recovery test reported OK, including malformed/truncated/noncanonical freeze, symlink, FIFO, live owner and unexpected hidden lock entry, and 164 transition failure injections reported OK. Transaction profile and commission tests reported OK. Log in ~/projects/router_turbo/ax53-lock-recovery.hCJWC8/test.log. Two runs inadvertently overlapped in the same isolated test copy after the first run had an empty log; both reached test-gateway-journal.sh and host sync entered uninterruptible D state. Full suite has no verified final exit code at this checkpoint; do not treat the shared log as a clean complete run. Duplicate isolated test stop requested; no production container or infrastructure touched. Rerun a single clean offline suite when host I/O is healthy. No A/B gate promoted, no firmware build or live driver changes. Production reader remains fail-closed.

### 2026-12-06 — ADR operacional: seven-VID verification, full inventory only for audit

Operator decision: do not read all 4094 possible VIDs at every failover verification. The old A10 requirement combined inventory and operational verification and is superseded. The measured stock ABI limit remains a fact, not a reason to require a new driver for full-table hot-path reads.

- Commissioning, cold-boot baseline audit and explicit investigation: full 4094-entry inventory with the existing diagnostic collector, outside the watchdog.
- Operational verification before/after changes: exactly VIDs 1,2,3,4,5, selected control VID (6–4093), 4094; seven ports (0,1,2,3,4,16,17), PVID, priority, accept-frame type, complete ingress and accept register words. Two matching observations under native lock, bounded to 1–10 s; no unbounded scan or implicit zeros for omitted VIDs.
- Monitoring: bounded health and relevant-state checks; no full-table scan.
- Authority requires independently demonstrated exclusive writer ownership and invariance of the omitted VLANs since the full audit, physical map/isolation and real deadline. Invalidate on boot/reset, loss of ownership, mismatch or drift. Native lock or absence of leases alone is not proof that proprietary writers obey it. No marker, cached scan, or diagnostic output may authorize a transition by itself.

Implemented: shared collector accepts --operational-layout, queries three batches (1–5, control, 4094), then all port/register getters. Two passes total 46 getters; rough extrapolation from measured per-VID latency is 0.88–1.33 s excluding command/log/process overhead, not a benchmark. Shared raw classifier validates exactly 17 rows in operational scope (header, 7 VLANs, 7 ports, 2 registers) and recognizes the same ten states. Scope is explicitly selected; a truncated full audit is rejected, and operational output cannot be converted into a complete-table inventory. diagnose-vid1-state now uses the bounded scope; diagnose-full-layout remains the full audit. Both return INCOMPLETE diagnostic observations. Production rtl-readback remains fail-closed because the independent ownership proof is not yet present. No new firmware, router access or hardware write. A10 is now a scoped qualification problem, not a full-table performance problem.

Tests: all ten layouts in both scopes; reject missing/duplicate/wrong VID, unexpected VLAN in audited scope, port/priority/ingress/accept drift, mixed scopes, and verify exact query planning for control VIDs 6/99/4093. Host parser and batch tests RC0. No physical acceptance claimed.

Full offline suite RC0: ~/projects/router_turbo/ax53-scoped-readback-final.Wv33Df/test.log and exit-code=0. First run failed because a test asserted the old full-table stub comment; replaced with an explicit fail-closed behavior assertion, then reran successfully. No gate promoted.

### 2026-12-06 — Scoped decision dispatch, writer admission and boot/build integrity

After publishing seven-VID scope in 6fd5228, board qualification consumes one canonical fresh state per multi-mode decision rather than invoking a reader repeatedly for each candidate state; historical unarmed maps to vid1-tagged. Unrecognized output fails closed. The real production acquisition is still blocked until independently proven ownership of the switch and omitted VIDs (A10/A12); no diagnostic provider is substituted.

A12: known guarded shell writers now reject the recovery-maintenance lock even in stock/inactive mode, including dangling symlink, and recheck managed state and policy after admission. Managed-profile rejects symlink. This closes a known admission gap, not proof of exclusivity for proprietary binaries/descendants.

A24: operational preflight rejects a durable VID1 owner from an earlier boot. Boot control recovery can rebind installed ownership only after independent expected layout and Linux control verification (NORMAL or retained fenced fallback, exact transaction profile and new boot); no ASIC writes in this path. Old owner cannot be used as an idempotent fresh install or regular control maintenance authorization. Unknown/reset fallback layout is still intentionally not reconstructed without physical fencing and recovery evidence.

A28: exact fresh source workspace check rejects extra entries, while subsequent build verification intentionally allows generated tools. Final preparer uses exact mode. Installed immutable toolchain image identity confirmed: sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7 (amd64/linux). No final firmware preparation or build gate bypass; A14 ARM receipt remains absent and prior executor restriction remains in force.

Evidence: full make test RC0, isolated existing Docker toolchain CPU2/RAM2GiB/network none, ~/projects/router_turbo/ax53-scoped-integration.gQ8veo/test.log, exit-code=0; six snapshot tests (including single-classification dispatch), 13 context tests, five preparer tests, vendor guards, VID1 integration and 164 transition injections. Direct proxy regression initially failed because /tmp is noexec; same test passed in the established offline Docker environment. Ubuntu earlier showed elevated IO PSI and D-state processes; subsequently offline suite completed. No Proxmox/OpenWrt administration, AX53 mutation, ARM cross-build, firmware, tags or Actions. No A/B gate promoted.

### 2026-12-06 — Actual toolchain preflight and remaining stop points

Clean HEAD 9f61903 and remote matched. Existing immutable Docker image sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7 executed the dependency preflight with network none, CPU1/RAM512MiB. Actual Python imports and requirement ranges PASS: lzallright 0.2.6, cryptography 48.0.1, zstandard 0.25.0; all ten checked commands present. Initial probe used obsolete lzo/Crypto names, then unavailable packaging helper; neither is a declared dependency. Corrected stdlib version check passed. Python 3.11.2 is supported by the revised explicit archive extraction (the older 3.12 requirement is superseded). The exact archive of 9f61903 had SHA256 7182c376d997c7f97840cbc125218fc4d50c8345bad1977d7bd0e3e2970ebc7f and extracted workspace validation PASS from the prior round. No firmware build or new dependency compilation. A28 still needs final verified inputs including ARM receipt; image validation belongs to C/D. The actual build gate rejected 25 open A/B rows. A10/A12 require independent physical writer ownership and scope verification; A14 requires a supported qualified ARM artifact without bypassing the previous executor restriction; A24 unknown/reset fallback requires qualified fencing and isolated recovery. B03/B04 remain unconfirmed. No new code or physical acceptance claimed. Do not repeat offline test cycles as a substitute for these prerequisites.

### 2026-12-06 — Reject admissible context drift during readback (A10/A12/A24)

A review of `rtl-ownership` found that mode and journal were revalidated independently after capture but could differ from their initial valid values. Both scoped and full audit paths now compare the live admission tuple (mode, journal, network-lock owner identity and freeze identity/absence) in addition to the existing boot and profile hashes. Explicit reset audit also checks that the previous transaction boot UUID is identical before and after the capture. Any mismatch discards all output. This detects endpoint drift, not transient ABA or unknown writers; the enclosing common lock and independent physical qualification remain mandatory.

Evidence: five synthetic negative cases for lab→auto, NORMAL→FAILOVER, freeze addition, full-audit journal change and previous-boot substitution. Updated fixture with original cd1960e backend fails RC1 at mode-drift; updated backend passes RC0. `sh -n` and `git diff --check` pass. Proxy has dash, so only the private fixture copy used Bash for the existing pipefail contract; no production shebang changed. First attempt was interrupted without a reliable RC; subsequent complete run recorded RC0. Logs: `/workspace/router_turbo/ax53-context-drift.NVJLZu/` (`test-retry.log`, `exit-code`, `baseline.log`, `baseline.rc`). No full suite, ARM test, live network operation, cross-build, firmware build or flash. A10/A12/A24 and other open gates remain unchanged.

### 2026-12-06 — Final software audit, integration fixes and consolidated offline validation

Full four-track audit closed all remaining resolvable software defects and disconnected paths (`dc94f44`, `157a02e`, `dcfbd16`, `75bd880`, `07339c7`):

- **Journal / Lock / L2 (`dc94f44`)**: `gf_txn_sweep_orphans` in `transaction-profile.sh` cleans canonical staging leftovers (`transaction.tmp.*` dirs and `transaction.step.tmp.*` regular files) left by power loss/SIGKILL under the network lock while refusing and preserving non-canonical entries; `gf_lock_state` in `process-lock.sh` runs in a subshell with `set +f` so `ax53-switch` (`set -uf`) still expands globs; `vendor-guard.sh` cleans newly created lease dirs if post-admission checks fail; `managed-switch/rtl-readback` enforces `${#vid} -le 4` against 32-bit BusyBox `ash` overflow; `ax53-switch` adds `! -L` fail-closed checks on `control.profile`/`config`/`transition.pending`/`control.pending`/`arm.pending`, guards `physical-status` on `vid1.pending`, and removes temp files before `die`.
- **Control / Recovery Gates / HMAC (`157a02e`)**: moved `restore-fallback)` from `control_maintenance_gate` (unreachable) into `vid1_maintenance_gate` in `board-qualification` (verified without mocking the gate in `test-fallback-reset-recovery.sh`), hardened `control_maintenance_gate` with `arm.pending == ax53-network.lock/owner`, `runner == absent`, absent `monitor-request`/`monitor-active` and regular `config`, and added constant-time 64-hex comparison `gf_hex_eq` in `health-auth.sh` and `openwrt/gateway-failover/health-handler.sh`.
- **Init / UI / Test Coverage (`dcfbd16`, `75bd880`, `07339c7`)**: `etc/init.d/gateway-failover` `stop()` (and `start()` `disabled|lab`) waits up to 20s for `monitor-active` removal before returning; `src/web/ManagedSwitchPage-AX.js` keeps `observe-off` enabled when `gateway.running === "yes"` and reloads `gateway_status` on `gatewayPolicy` failure instead of locking controls with `gateway === null`; `Makefile` adds `scripts/build-metrics.py`, `rtl-ownership`, `scripts/test-stock-network-profile.sh` to lint checks and invokes `scripts/test-rtl-ownership.sh` with `bash` (needed in Debian `dash` inside the offline Docker toolchain where `pipefail` is absent; target BusyBox `ash` supports `pipefail`).
- **Operational note**: `set-disabled` and `set-observe` are intentionally refused while the gateway is in `FALLBACK` (`verified_normal` and `stable:NORMAL`/absent journal required); run `manual-return` (or `recover-isolated`/`recover-primary`) before disarming so no L3 resources are left orphaned.

Consolidated offline evidence: `make test` over clean `git archive HEAD` inside the immutable offline Docker toolchain (`ax53-recovery-toolchain:562548a`, `--network=none`) returned **RC0** (`~/projects/router_turbo/ax53-final-sw-validation.l3Q6IV/test.log`, `exit-code=0`). Note: host Ubuntu `/usr/bin/timeout` is `uutils coreutils 0.10.0`, which fails the descendant-group kill contract checked by `test-timeout-contract.sh`; the official Docker toolchain's GNU `timeout` passes it. `python3 scripts/check-build-gate.py CHECKLIST.md` returns `RC=1` (`BUILD BLOCKED`) because external/ARM (A14/A13/A15/A28) and physical bench/recovery gates (A07, A10–A12, A16–A26, B03, B04) remain open. No firmware build, repack, flash or live network change was executed.

### 2026-12-06 — Qualification runbook, A18 candidate validation and A14/A28 input audit

- **A18 candidate profile**: verified offline via `gf_control_load` and `gf_l3_load`/`gf_l3_profile_print` (`CONTROL_IF=eth1.99`, `192.168.250.1`/`2`, `wan_ip=192.168.0.250/24`, `upstream_gateway=192.168.0.1`, `primary_wan_observed=192.168.0.21`, `primary_dhcp=172.24.0.100–249`, `dhcp=172.24.0.60–89`, `dns=1.1.1.1`/`8.8.8.8`, `gf_network_context=6decc8138c87c554ac37f801126ff58cf5eb8efb314f3965d7a158093827a6a6`), without activating on live hardware; four operator confirmations documented in [BENCH-QUALIFICATION-RUNBOOK.md](BENCH-QUALIFICATION-RUNBOOK.md).
- **A14/A28 local audit**: `arm-linux-gnueabi-gcc` and `qemu-arm` are absent on both host and `ax53-recovery-toolchain:562548a`, and no prebuilt ARM `timeout` binary or receipt exists locally; previous cross-build restriction remains respected. Verified local `A28` inputs: `stock.bin` (`e9542256dc9483fa0cb10c46bc314b8a90225b69ff0c9ba7039e135961eb320a`), `recovery-inputs/ax53_recovery.pub` (`ddbf456f710a755ad6f6a52d462557c424b94a8035a9773bd93cb9c8925c2931`), `git archive 6c6a742` (`a38a98b2ec72292369baae8da6d07f1372bf4b80beac92fd69a9da5e87bcfc98`) and Docker image ID `sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7`.
- **Operational sequence and circular gate note**: [BENCH-QUALIFICATION-RUNBOOK.md](BENCH-QUALIFICATION-RUNBOOK.md) classifies all 25 open A/B gates, flags the circular dependency between on-target post-boot checks in `A21`/`A24`/`A25`/`A26` and the pre-build gate `C01` for operator decision (no unilateral gate weakening), and groups `B03`, `B04`, `C01`–`C02` and `D01`–`D07` into minimal operator sessions.

### 2026-12-06 — Live read-only SSH audit on AX53 Build 2 and `nf_sc` boot guard (`d44d304`)

- **Evidence bundle**: `~/projects/router_turbo/ax53-live-ssh-audit.vq73PS/` (`hardware.txt`, `network.txt`, `asic-7vid.tsv`, `asic-7vid-timing.txt`, `tools-arm.txt`, `services-offload.txt`, `offload-extra.txt`).
- **Hardware & network**: `Linux Archer_AX53 4.4.60 #1 SMP PREEMPT Fri Feb 13 04:27:59 UTC 2026 armv7l GNU/Linux`, `MemTotal=198044 kB`, `MemAvailable=79120 kB`, `soft_ver:1.7.1-switch mod Build 2`, `qca-ssdk.ko` (`f7f8c2968a11fdf3ec8e85ea59e8e476315f84a0a0f773541a5a27a5401fb428`). `/proc/net/vlan/config` contains only `eth1.2..5` (`br-lan`) and `eth1.4094`; tables `203` and `204` are empty; `VID 99` and `192.168.250.0/30` show zero observed collisions.
- **7-VID operational readback timing**: `collect-rtl-vlan-batch.sh --scoped-observation --operational-layout ... 10 99` completed under native `switch-set.lock` (`RC=0`) in `2.22s` (`scan1=1.12s`, `scan2=1.10s`, `elapsed_s=2.38s` wall, within 1–10s budget); `VID 99` = `0 0`; offline classifier (`rtl-snapshot.awk`) returned `stock`.
- **ARM tools**: confirmed SHA256/versions on Build 2 for `busybox` v1.19.4 (`9d2e920f...`, `ash` `pipefail`/`local` OK, `vconfig`, `arping`, `sha256sum`, `awk`, `wget`, `hexdump`), `flock` (`721ab5fc...`), `ip` (`211c8c15...`, `iproute2-ss3.3.0`), `iptables` (`d22d3926...`, v1.4.21), `dnsmasq` (`a1151c84...`, v2.83), `openssl` (`2ca6efa5...`), `uhttpd` (`26fc9b40...`); `timeout` is absent on Build 2.
- **Concrete offload fix (`d44d304`)**: live `lsmod` showed `nf_sc` loaded by `/etc/rc.d/S90nf-shortcut` (`insmod nf_sc`), which was absent from `offload_off()`, `gf_offload_stop_plan()`, `patch-gateway-vendor-guards.py`, and `commission-profile.sh`. Added `nf_sc` detection and `S90nf-shortcut` boot/vendor guards; targeted tests (`test-offload-policy.sh`, `test-offload-boot.sh`, `test-commission-profile.sh`, `test-managed-switch.sh`) all returned RC0.


## Decisão de fechamento pré-build — 2026-12-06

DECISÃO do operador (2026-12-06): aprovou reorganização A16 e A19–A26 para D01–D06 exclusivamente no escopo on-target dependente da imagem; confirmou reserva/exclusão WAN 192.168.0.250 sem conflito, ausência de estáticos no pool 172.24.0.60–89 e DNS 1.1.1.1/8.8.8.8 sem alias legado. VLAN99 e controle 192.168.250.0/30 já aprovados. WAN primária observada em captura LuCI de 06/12/2026 20:43: eth0 DHCP 192.168.0.21/24 via 192.168.0.1 (lease dinâmico, não IP fixo); colisões no Proxmox/OpenWrt verificadas por captura do operador, sem conflito observado; revalidar antes de ativar. Não implica autorização de implantação.

Aplicada a reorganização aprovada no tracker: A16 e A19–A26 concluídos no escopo pré-build. D01–D06 recebem todos os critérios integrados on-target, D07 bloqueia produção. 16 gates A/B abertos: A07, A10–A15, A17–A18, A28, B01–B06. A14 bloqueado; B03/B04 aguardam bancada/recovery. Nenhum build/flash nem alteração de rede.


## Fechamento A18 — 2026-12-06

EVIDÊNCIA (06/12/2026, saídas somente leitura fornecidas pelo operador): AX53 VLANs Linux 2–5/4094, br-lan 172.24.0.2/24; VID99 ausente, ASIC 0/0 conforme captura anterior. Proxmox vmbr0 VLAN-aware 2–4094, nic0 e tap103i2 permitem VID99, net0 tag4094, net1 tag2, net2 sem tag explícita (trunk amplo), endereços/rotas sem sobreposição 192.168.250.0/30. OpenWrt 25.12.6: eth0 192.168.0.21/24 e default via 192.168.0.1, eth2 192.168.10.254/24 (gestão legada), br-lan 172.24.0.1/24 sobre eth1; UCI sem VID99 ou rede de controle configurada, rotas e regras mostradas sem colisão específica. BusyBox ip não suporta -d e emite aviso na base de nomes de tabelas (não comprova corrupção das rotas do kernel); nenhuma alegação de isolamento físico ou inventário completo de interfaces não configuradas. A18 concluído quanto à reserva e ausência de colisão observada; verificar novamente antes de implantar. A17/B04/D02 retêm staging e testes físicos. Preferência técnica ainda não implantada: NIC dedicada net3 com tag99 no Proxmox, eth3 access no OpenWrt após confirmar nome efetivo, sem modificar net0/net1/net2 ou gestão legada; alternativa trunk precisa revisão específica. Nenhuma mudança de rede autorizada por este fechamento.

Gate pré-build agora com 15 abertos: A07, A10–A15, A17, A28, B01–B06. O firmware continua bloqueado; nenhum build ou flash.

### 2026-12-06 — OpenWrt BusyBox `ip` fallback (`f2454e4`) and real ARMv7 GF2/runtime validation (`A13`/`A15`/`A17`)

- **OpenWrt BusyBox `ip` fix (`f2454e4`)**: OpenWrt 25.12.6 BusyBox `ip` rejects `-d`. `gf_owrt_link_check()` in [openwrt/gateway-failover/control-runtime.sh](../openwrt/gateway-failover/control-runtime.sh) now falls back to `ip link show dev` + `/proc/net/vlan/config` + `/sys/class/net/<dev>/master` (`test-openwrt-control-runtime.sh`, `test-gateway-health-cgi.sh`, `test-gateway-control.sh` RC0). Re-staged `~/projects/router_turbo/ax53-vlan99-staging-kit/` and added `OPENWRT-PROXMOX-APPLY.txt` (`qm set 103 -net3 virtio,bridge=vmbr0,tag=99` + rollback, `SHA256SUMS` OK).
- **Live ARMv7 AX53 validation (`~/projects/router_turbo/ax53-live-arm-gf2.VFmJnl/arm-gf2.log`, `exit-code=0`)**: executed in private `/tmp` on live `armv7l` kernel `4.4.60` (BusyBox 1.19.4): `gf_hmac_selftest`, `gf_health_nonce`, `gf_hex_eq`, 4-state GF2 client/handler (`gf_owrt_health_handle` + `gf_health_reply` + 403 rejections), 14 `gf_l3_load` IPv4 cases via real ARMv7 AWK, atomic file ops and `/usr/bin/flock` contention/release all passed. External `timeout.armv7` (`A14`) and physical bench/recovery (`B03`, `B04`, `A17` live apply) remain the only blockers to `B06`/`C01`.


## A14 — qualificação ARM concluída (06/12/2026)

06/12/2026: operador compilou GNU timeout 9.1 (fonte SHA256 61a1f410d78ba7e7f37a5a4f50e6d1320aca33375484a3255eddf17a38580423) com GCC ARM 15.2.0 após fixes 64e1760/e1c74fd; ELF estático ARMv7-A EABI5, 646 KiB, SHA256 838e749d11245b8623b25ba468dcd95262e63cb86b34a6dce83b98128c551337. Operador executou contrato v2 via SSH em /tmp privado no AX53 real: machine=armv7l, status/output, TERM, KILL, grace e encerramento de descendentes PASS; receipt.json gerado, verificado independentemente com package-timeout.py verify RC0. Artefatos em ~/projects/router_turbo/ax53-arm-timeout-v3/ (timeout.armv7, COPYING, toolchain.log, timeout.report, receipt.json SHA256 a94f2e6bfdae51ab9ed1c53153658f1017d9fdcc7198f474ae725dcaa295c8c0). Sem instalação persistente ou build de firmware. A14 concluído; A13 ainda depende dos contratos de mutação de rede e A28 do contexto final.

Gate atual: 14 abertos (A07, A10–A13, A15, A17, A28, B01–B06). Estado anterior permanece histórico. Reorganização adicional de gates proposta, não aplicada nesta revisão.

## Build 6 — Candidate Generation and Independent Verification (2026-12-06 / 2026-12-07 UTC)

- **Root cause of previous failure:** `01-unpack-ubi.sh`, `02-repack-ubi.sh`, and `RSA_FW_Decrypt/` are identical between `main` (`5ac3d3b`) and `HEAD` (`9d91db1`). Repository `stock.bin` (`e9542256dc9483fa0cb10c46bc314b8a90225b69ff0c9ba7039e135961eb320a`) is the RSA-2048 encrypted Cloud 1.7.1 image and lacked prior decryption via `RSA_FW_Decrypt/decrypt_fw.sh`.
- **Decrypted stock 1.7.1 base:** generated with the original `RSA_FW_Decrypt/decrypt_fw.sh` inside `ax53-recovery-toolchain:562548a` at `/home/ailton/projects/router_turbo/ax53-stock-1.7.1/stock_decrypted.bin` (`39457554` bytes, SHA256 `5051c0bb46513b3878df9d8c79ad74c51c29dcd411aaf59e20d6c8343a49fdcf`, `UBI#` at offset `4882`, `soft_ver:1.7.1 Build 20260213 rel.87654`); repo `stock.bin` and `ax53-recovery-kit/stock.bin` kept untouched.
- **Build 6 artifact (`1.7.1-switch mod Build 6`):** frozen from clean commit `9d91db18e25c2ae06cde4f19b953fa6b142b220a` (`~/projects/router_turbo/ax53-final-build6-9d91db1-decrypted/`) and built with `--network=none` in `ax53-recovery-toolchain:562548a`: **RC=0**, `132.946s`, `oom=0`. Output: `/home/ailton/projects/router_turbo/ax53-final-build6-9d91db1-decrypted/output/Archer-AX53-Failover-final.bin` (`39981842` bytes, SHA256 `44c53d3eb64d31d3e9a03fcb0fd92d04bca57b53ae7f2647b9f21155ac7bb9e0`).
- **Independent re-extraction verification (`verify/verify.log`, RC=0):** header `5072` (`Pr`) at offset `28`, `LEB_SIZE=126976`, `KERNEL_PEBS=17`, `ROOTFS_PEBS=286` (stock `282`), UBI `39976960 <= 44040192` bytes (`4063232` bytes headroom), bit-exact stock kernel (`50fc8998...`) and stock `qca-ssdk.ko` (`f7f8c296...`), `soft_ver:1.7.1-switch mod Build 6`, `/etc/managed-switch-build` matching `9d91db18...`, GNU `timeout` 9.1 ARMv7 (`838e749d...`) + `receipt.json` + `COPYING`, `devssh` + operator pubkey (`ddbf456f...`), `S90nf-shortcut` guard, UI SPA/native menu, and disarmed defaults (`enabled=0`, `wan_vid=4094`, `lan_vid=2`, `mode=disabled`, `auto_return=0`, no `board.conf` or `control.key`).
- **Deployment boundary:** Build 6 is compiled and independently verified offline, **NOT** installed or lab/production homologated (`B03` and `D01–D07` remain open).

## Build 7 — Persistent Reversible L2-only Native L3 Policy, BusyBox `ash` Trap Fix, Gate Diagnostics, and Decoupled WAN LED (2026-12-07 UTC)

- **Native L3 respawn root cause (`Build 6` bench blocker):** `/etc/crontabs/root` (`zzzmonit`) invokes `sh /usr/sbin/monit` every minute, which restarts `dnsmasq` via `/etc/init.d/dnsmasq restart` whenever absent (`PPid=1`); `/etc/init.d/sysctl` (`S99sysctl`) reapplies `net.ipv4.ip_forward=1` and `net.ipv6.conf.all.forwarding=1` on boot; `01-ipv6`/`03-lanv6`/`radvd` re-enable IPv6 forwarding; and `/usr/bin/smartipd` calls `/etc/init.d/dnsmasq restart`.
- **Persistent reversible L2-only policy (`6e11317`):** added `native-l3-boot.sh` (`native-l3-boot.conf`, `mode=l2-only`, reversible to `stock` via `set-native-l3-boot-policy stock --confirmed-local-lab` when `vid1.owner` and `control.profile` are absent), bound into `AX53-COMMISSION-V6`, and applied via `patch-gateway-vendor-guards.py` (`# AX53_NATIVE_L3_BOOT_POLICY`) in `usr/sbin/monit`, `etc/init.d/sysctl`, `etc/init.d/{dnsmasq,radvd,dhcp6s}` (`start`/`restart`, preserving `stop`), and `etc/hotplug.d/iface/{01-ipv6,03-lanv6}`, leaving Wi-Fi, L2 switch, NSS, SSH, UI, and failover's own `/usr/sbin/dnsmasq -C /var/run/ax53-fallback/dnsmasq.conf` unaffected.
- **BusyBox `ash` trap fix, gate diagnostics, and 7-VLAN audit scope:** removed `local` on `EXIT`-trap temp variables in all subshell helpers (validated live in `/tmp` on AX53 ARMv7 BusyBox `1.19.4` `sh -eu`), fixed `{ reject "..."; return 1; }` return semantics and `tolower($1)` awk compatibility in `board-qualification` and `rtl-ownership` with explicit non-secret stderr failure reasons, and confirmed operational readback scans strictly the 7 relevant VLANs (`1, 2, 3, 4, 5, 99, 4094`) with 4094-VLAN scans reserved solely for `diagnose-full-layout`/`audit-reset-state`.
- **Decoupled Managed WAN LED (`95201b7`):** `wan-led-bridge.sh`, `led-shim/ledcli`, `ax53-failover`, and `board-qualification` now drive real WAN connectivity health (`green`/`orange` via GF2 + forwarding + `ledcli`) during L2 `observe` switch/AP mode without requiring auto-failover commissioning, enforcing non-blocking `ax53-wan-led.lock`, `<= 15s` staleness expiry, stock rollback, and zero network side effects on LED failure.
- **Build 7 artifact & offline verification (`RC=0`):** commit `95201b794211739976d513f74ae69f6761862208`, full `make test-md5-fix test` RC0 (`~/projects/router_turbo/ax53-build7-sw-validation-95201b7/test.log`), `/home/ailton/projects/router_turbo/ax53-final-build7-95201b7/output/Archer-AX53-Failover-final.bin` (`39981842` bytes, SHA256 `33b0d29b29315355c5be4d1f718596be517f1a87744a4407ef9d87583cd14822`, version `1.7.1-switch mod Build 7`, `139.153s`, `oom=0`), and independent re-extraction `verify/verify.log` RC0. **Compiled and verified offline; NOT flashed or lab/production homologated (`B03` and `D01–D07` remain open).**

## Build 8 — Stock ARM HMAC binary serialization fix (2026-12-07)

Build7 real reproduced HTTP403 with matching keys/profile. BusyBox 1.19.4 awk printf %c truncated at NUL; shell printf direct three-digit octal escapes returned exact bytes. The new shared health-auth.sh emits ASCII octal escapes, validates length/alphabet, and emits binary without storing NUL in shell variables. Known-vector selftest now includes both pad-XOR NUL cases. Independent Python reference covers all 256 repeated-byte keys; full offline suite RC0. Exact new library tested on live AX53 in an ephemeral shell: selftest PASS, authenticated GF2 healthy. No live filesystem changes or key changes. Build8 generated and independently verified RC0, not installed; no automatic flash. Before upgrade remove Linux control then VID1 ownership using guarded maintenance commands with independent recovery, because ownership is bound to the previous board profile/firmware hash.

Build8 candidate: `~/projects/router_turbo/ax53-final-build8-1c4c359/output/Archer-AX53-Failover-final.bin`; 39981842 bytes, SHA256 `4a1d7bbe9c90afa14c0ab1926f89332e3e5629cc0e510aeaecac42a764bff4d6`; build 143.509s/OOM0. Independent re-extraction RC0; packaged HMAC source byte equality and NUL regression selftest PASS; stock kernel/driver unchanged, UBI headroom 4063232 bytes.

## 2026-12-07 — incidente Build8 e reconciliação disarmada candidata Build9

**Evidência física:** após flash Build8 sem remover ownership/control.profile do Build7, Linux conservou interfaces de base, ASIC retornou a VID1 196639/196639, VIDs 2/3/4/5/4094/99 vazios, PVID1/ptype0 nas sete portas e ingress223. O guard recusou apply e os serviços de porta. Lock nativo ausente. A recuperação isolada arquivou ownership e control.profile; apply produziu VID2 65566/28 e VID4094 3/1, mas ping ao Proxmox ainda falhou. Após switch/phyport start e reaplicação, ping e tráfego Ethernet voltaram. O script stock switch apresentou erros et/nvram; não é usado pela nova reconciliação. O perfil Wi-Fi do Ubuntu era manual sem gateway/DNS; o operador o corrigiu para dinâmico. Nenhuma alteração Ubuntu feita pelo agente.

**Contrato Build9:** recuperar apenas mode=disabled, journal NORMAL/ausente, perfil managed canônico, owner de boot diferente e digest exato, control.profile correspondente (se presente), nenhum intent estrangeiro/monitor, L3 e controle ausentes e quiescência conhecida. Inicializar o inode do lock nativo sem truncá-lo; sob network lock e freeze, verificar duas leituras scoped do reset ou baseline conhecido, gravar intent boot-reconcile:UUID, copiar e verificar owner/control/board/managed em diretório privado antes de remover registros (owner por último) e invalidar recibos antigos. Intent permite retomada com owner arquivado e backup idêntico, mas bloqueia writers stock e PHY enquanto pendente. Reaplicar perfil apenas quando reset; verificar baseline físico antes de limpar intent. S99zphyport stock permanece responsável por SGMII/linkup após S99managed-switch. Não executar o serviço stock switch repetidamente nem mudar o perfil ativo. Estado desconhecido, modo observe/lab/auto, perfil inconsistente e intents estrangeiros são recusados; não rearmar automaticamente. Captura scoped não comprova isolamento de VIDs omitidos nem ausência de writer binário desconhecido.

**Compatibilidade:** board_abi=ax53-v1-rtl8367s-1 é alternativa exclusiva ao hash legado de soft-version, vinculada ao driver qualificado. Novos perfis podem atravessar revisões compatíveis; commissioning continua vinculado a imagem, arquivos e políticas exatos. Não migrar automaticamente board.conf existente nem alterar o peer OpenWrt. Comparações runtime de linha exata substituíram grep -Fxq incompatível por AWK. SSH key-only não mudou.

**Validação:** sh scripts/test-disarmed-boot.sh PASS; suite make test-md5-fix test em Docker isolado com toolchain 70eeb9accaa8 FINAL_TEST_RC=0; parser e AWK enviados apenas por stdin ao BusyBox ARM real STOCK_ARM_PARSER_AND_AWK_PASS. Não houve flash, reboot, nova imagem nem mutações de configuração no AX53, Proxmox, OpenWrt ou Ubuntu. Teste físico independente de cold boot, ordem de PHY, isolamento WAN/LAN durante reset e fallback armado permanece obrigatório. Nenhum gate de produção alterado.

**Revisão pré-build 243f645:** rcS stock continua mesmo se um script falha. S99managed-switch boot publica recibo volátil do UUID atual somente após sucesso, remove recibo anterior e S99zphyport boot exige recibo atual quando managed ativo. Modo stock preservado. Testes de scripts empacotados passaram para sucesso, falha, recibo antigo e stock; suite integral FINAL_TEST_RC=0. A24/B02 fechados somente quanto ao aceite offline da fase build já definido em 06/12; D01/D02/D05 e recuperação armada/observe seguem pendentes. Gate de instalação/produção não dispensado.

**Build9 candidato gerado e verificado (07/12/2026):** ecb4645e42823266ecad50aa8227db86ae6b0ca3; arquivo ~/projects/router_turbo/ax53-final-build9-ecb4645/output/Archer-AX53-Failover-final.bin, 39981842 bytes, SHA256 af8440777448a9688fe6d119650b03c6881af33c7fb91275639769c6becdd449. Build RC0/OOM0; verificação independente RC0, kernel/driver stock preservados bitwise, UBI 39976960/44040192, headroom 4063232 bytes. Scripts boot/recovery e ABI iguais à fonte congelada, ordem e fence PHY presentes. B06/C01/C02 concluídos; B03 (recovery independente) e D01–D07 físicos pendentes. Nenhum flash ou modificação da configuração de produção pelo agente.

**Build9 pós-flash (07/12/2026):** baseline Ethernet/Internet voltou sem intervenção, boot-ready UUID atual e lock presentes. Saída real do reader usa port|logical_port|pvid|priority|ptype, por exemplo port|0|4094|0|0 e port|16|1|0|1. Corrigido gf_boot_layout para cinco campos, priority=0 e ptype na quinta coluna; fixtures reset/baseline e recusas de quatro campos, prioridade e tipo incorretos passaram. Não implantado. LED: test-wan-led-bridge.sh PASS offline; consulta física remota bloqueada, teste visual nativo pendente, GF2/VLAN99 não operacional e LED automático não homologado. Failover permanece disabled.

## 2026-12-07 — Build10: estado desejado persistente e recuperação automática L2

**Fato Build9:** flash pelo operador, baseline LAN/Internet, VLAN2/4094, lock e recibo boot atual verificados sem intervenção. LED nativo verde/laranja confirmado pelo operador. Failover disabled, journal none, owner ausente, GF2 não revalidado após a recuperação. Parser Build9 interpretava quatro campos de porta; dddc559 corrigiu para cinco.

**Contrato novo:** /tp_data é a fonte do estado desejado. Configuração completa preexistente (managed canonical, board/platform, chave GF2 válida 0600, l2-only, software-only) é adotada uma vez; factory sem enrollment permanece stock. control-autostart.conf=managed persistido, política inicial observe e LED managed (decisão explícita do operador para autostart); futuras seleções disabled/stock são preservadas. Modo manual opt-out em set-control-boot-policy. Chave GF2 não é gerada, rotacionada ou copiada para imagem. board.conf.legacy preserva bytes antigos; migração ABI somente sem owner/intents e com driver/base validados. Chave/hostkey DevSSH persistem /tp_data/devssh; pública da imagem é seed de primeira inscrição, nunca substitui autorização persistente, bind pontual do arquivo público se seed diverge, validado em mock, não no alvo.

**Ordem:** S20ax53-control-recovery trata instalação automática interrompida de outro boot antes do netifd, exigindo perfil/digest/boot exatos, journal normal, ausência de L3/control, políticas l2-only/software-only, readback reset conhecido; recusa estado ambíguo. S99managed-switch reconcilia owner antigo disabled/observe, mantém intent durável e backup verificado até readback baseline; S99zphyport publica recibo atual; S99zzgateway-failover só reconstrói controle após ambos os recibos, grava control-boot.intent antes do primeiro setter, reusa install-vid1 e prepare-control-linux e qualifica, limpa intent após sucesso; inicia supervisor observe. Repetição saudável é no-op. Registros de autorização preservados e comparados com digest exato/live qualification antes de armar; não reutilizar autorização inválida após modificação de código/topologia. Freeze de escritores aplicado a observe/tick/LED e status, e antes da qualificação de entrada lab/auto.

**Evidências:** testes sh scripts/test-control-autostart.sh e test-disarmed-boot.sh PASS; suíte completa make test-md5-fix test em Docker offline FINAL_TEST_RC=0 (log /tmp/ax53-build10-lifecycle-complete.log). Enrolamento legado, ausência de recibo PHY, repetição idempotente, chave inalterada, recuperação de intent interrompido, opt-out, modo armado recusado, SSH seed/persistência com fixture mount, LED policy e freeze validados em software. Não há novo artefato, flash, reboot ou alteração de Ubuntu/OpenWrt/Proxmox/AX53 em produção. Cold boot/upgrade com owner e recuperação S20/PHY/GF2 automáticos, bind de chave diferente e LED supervisionado ainda exigem bancada; auto/lab/fallback armado permanece recuperação explícita e fail-closed, não prometer auto-rearm. D05/B03 pendentes. Se early boot não disponibilizar reader/kernel inventory, preservar estado e exigir recovery em vez de inferir segurança.

## 2026-12-07 — Correções de revisão de boot (Build10 não empacotado)

Commits remotos 9de14bb, ffdbfba e e1d0694 sincronizados por fast-forward. A intenção de provisionamento agora sela perfis, chave, política nativa, offload, LED e modo desejado; o digest de ownership ASIC permanece separado. Journal apply-boot vincula UUID e perfil canônico; aceita apenas reboot diferente e readback reset/baseline conhecido. Apply legado/runtime e layouts desconhecidos continuam explícitos.

Nesta rodada: corrigidas fixtures de UUID (shadowing e redefinição por biblioteca). S20 preserva modo auto/lab de um owner NORMAL antigo em boot-desired.conf antes de publicar observe efetivo; o boot reconstrói L2 e controle, sem novo grant. O init PHY verifica recibo atual, provisiona VID1/VLAN de controle antes do start físico quando enrolled, e usa owned_boot sob lock/freeze com preflight e verificação posterior. As escritas stock essenciais de PHY/CPU propagam falha. O monitor só inicia após recibo de PHY; rearmar NORMAL exige recibos válidos do runtime e saúde primária, senão conserva configuração desejada em observe. Escolha explícita de modo cancela snapshot. Removida uma preflight redundante em consultas do adapter. Nenhum segredo copiado ao Git, nenhum flash.

Limites: não há prova física de port link, isolamento desde power-on, GF2/LED e SSH bind no alvo. Reboot com journal stable:FAILOVER ou transição interrompida continua bloqueado para reconstrução isolada: não rearmar nem reconectar primary por inferência. Retenção dos arquivos recovery-boot e medição de tempo das leituras ARM seguem backlog. Revalidação do runtime após mudança de firmware continua obrigatória; preservação das chaves e preferências não equivale a reutilizar recibos obsoletos.

## 2026-12-07 — Conclusão do ciclo de vida automático do failover (Build10 pronto em software)

**Recuperação automática em `stable:FAILOVER` e transições interrompidas (`pending:takeover`, `pending:return`):**
- `S20ax53-control-recovery` (`boot-policy-stage`): preserva modo armado e defere de forma fail-closed para a fase pré-PHY quando há transação selada (`transaction.seal`) de boot anterior (`transaction.boot != current`), recusando selos ausentes/corrompidos.
- `S99managed-switch` (`boot-fallback-fence`): antes de `S99zphyport` ativar as portas físicas, valida comissão exata (`commissioned.digest` + `lab-return.digest` em `auto`), executa `rebuild-fallback-reset-prephy` (com reconhecimento do estado `reset` de cold boot no `rtl-snapshot.awk` e programação direta `reset -> fallback` sem jamais incluir `LAN1`/OpenWrt nas VLANs 2 ou 4094), trata estados intermediários conhecidos (`stock`, `vid1-*`, `primary`, `wan-fenced`, `lan-fenced`, `fenced`, `fallback`, `wan-test`, `wan-test-pvid`) e recusa estados desconhecidos mantendo portas bloqueadas; em seguida restaura VLAN 99 / `eth1.99` / firewall de controle (`restore-control-boot`) e verifica `adapter_ok`.
- `S99zphyport` (`boot-control` + `boot-phy`): confirma controle já qualificado, ativa portas físicas via `owned_boot` sob lock/freeze com `preflight` antes e depois, e grava `ax53-phy.boot-ready`.
- `S99zzgateway-failover` + `supervise` (`boot-fallback-l3` + `request-fallback-boot-monitor`): não bloqueia o `rcS` durante a janela de segurança DHCP; se `uptime < 360s`, retorna `RC=75` e delega ao supervisor (respawnado pelo `init`) a retentativa a cada 10s até `uptime >= 360s`, quando `rebuild-fallback-l3` restaura firewall, NAT, IPs, roteamento e `dnsmasq`, verifica `verify-takeover`, grava `stable:FAILOVER` e retoma imediatamente monitoramento, LED WAN e `auto_return`.

**Persistência de leases DHCP vs. espera de 360s (`gf_fallback_dhcp_wait_ready`):**
- O AX53 não possui RTC com bateria (o relógio de parede reinicia/salta após queda de energia) e o `dnsmasq` stock grava leases com timestamp epoch sem `fsync` em UBIFS. Como não é possível provar integridade nem expiração de leases persistidos após corte de energia arbitrário, a janela monotônica conservadora de **360s** (`/proc/uptime >= 360`, cobrindo lease de 5m + margem de 60s) foi formalizada em `gf_fallback_dhcp_wait_ready` e mantida em modo fail-closed. O isolamento pré-PHY, SSH (`172.24.0.2:2222`) e controle VLAN 99 (`eth1.99`) sobem imediatamente no boot (~35s), sem esperar 360s.

**Retenção de backups, otimização de leituras ASIC e revisão de código (`a3fcd5f..HEAD`):**
- `gf_boot_prune_backups` em `disarmed-boot.sh` mantém os 5 backups `recovery-boot-<uuid>` mais recentes em `/tp_data/gateway-failover`, preservando sempre o backup ativo/protegido, symlinks, nomes não canônicos e diretórios com arquivos desconhecidos (`ls -dt`, compatível com BusyBox sem `stat` e sem `rm -rf`).
- Eliminadas varreduras ASIC redundantes em `verify-return`, `verify-takeover`, `commission-token` e `wan-indicator`; revisados timeouts em `ax53-failover` (`preflight` 15s, `probe-primary` 20s, `verify-*` 25s, `wan-indicator` supervisionado 10s) considerando a medição real de 2,22s por leitura de 7 VLANs.
- Corrigido o bug de BusyBox 1.19.4 `ash` (`local` + `trap EXIT` em subshells `() (`) em `control-autostart.sh`, `ax53-failover` (`status_qualification`) e `ax53-switch` (`boot_reconcile_disarmed`, `boot_apply_managed`), e removida dependência desnecessária de `set -o pipefail` em `gf_txn_digest`.
- Persistência DevSSH (`/tp_data/devssh`) e recibos de comissão (`AX53-COMMISSION-V6`) revisados: reboots na mesma build/topologia preservam autorizações sem reconfiguração manual; mudanças de firmware/código/topologia continuam invalidando recibos antigos.

**Validação e separação de homologação física:**
- Suíte integral `make test-md5-fix test` em Docker offline (`ax53-recovery-toolchain:562548a`, `--network=none`) aprovada com RC=0, incluindo novas regressões em `test-disarmed-boot.sh` e `test-control-autostart.sh`.
- **Pendências exclusivamente físicas (não simuláveis offline):** recovery independente em bancada (`B03`), validação de bancada (`B04`), instalação/homologação do Build10 no AX53 real (`D01–D07`, incluindo cold boot em `FAILOVER`, interrupção real de energia, LED físico, SSH bind com seed divergente e `auto_return` com OpenWrt/Proxmox reais). Sincronizar no Obsidian (`Infraestrutura/Homelab/Runbooks/recuperacao.md` e documentação do projeto).

## 2026-12-07 — Correção dos bloqueios P0/P1 da revisão pré-Build10

1. **P0 — Separação pré-PHY do `netifd` em boot FAILOVER/interrompido:**
   - Adicionado o gate estrito `ax53_vendor_fallback_netifd_boot_allowed` em `vendor-guard.sh` e o entrypoint `boot()` em `etc/init.d/network` (`AX53_FALLBACK_NETIFD_BOOT_V1`), permitindo apenas iniciar `/sbin/netifd` antes de `S99managed-switch` e `S99zphyport` (quando `managed=active`, `l2-only`, `software-only`, `mode=auto|lab`, `journal=stable:FAILOVER|pending:takeover|pending:return`, `transaction.seal` válido e `transaction.boot != current`, sem `boot-ready` atual).
   - Todas as chamadas runtime de `network` (`start`/`stop`/`restart`/`reload`/`shutdown`), serviços stock (`switch`, `iptv`, `firewall`, `nat`, `dnsmasq`, `radvd`, `dhcp6s`, offload, `phyport`, `networkx`) e hotplugs de interface — incluindo `etc/hotplug.d/iface/25-dnsproxy` agora guardado com `ax53_vendor_allowed` e `AX53_NATIVE_L3_BOOT_POLICY` e incluído em `commission-profile.sh` — permanecem bloqueados.
   - Assim `br-lan` e `eth1.4094` sobem antes de `S99managed-switch` sem quebrar `fallback_reset_gate`/`gf_l3_off`/`native_off` e mantendo o OpenWrt isolado antes da ativação das portas físicas.

2. **P1 — Recuperação automática em modo `lab` pelo supervisor existente:**
   - `boot-fallback-pending`, `request-fallback-boot-monitor` e `supervise` agora suportam `lab` (`MONITOR_REQUEST=lab-recover`) além de `auto`, sem criar outro daemon.
   - Em `lab`, o supervisor aguarda a janela DHCP de 360s (`RC=75`), conclui `boot-fallback-l3`, atualiza o LED WAN (`wan-led-refresh`), limpa `lab-recover` (`clear-lab-recover-request`) e retorna ao repouso — nunca iniciando takeover ou failback automático. Em `auto`, retoma monitoramento, GF2, LED WAN e `auto_return`.

3. **P1 — Consistência transacional entre `journal`, `transaction.boot`, `transaction.step` e estado real:**
   - `rebuild-fallback-l3` em `qualified-platform` não atualiza mais `transaction.boot` prematuramente e distingue explicitamente quatro estados reais: (a) L3 já completamente aplicado (`verify-takeover` -> no-op), (b) L3 limpo (`fallback_boot_gate`), (c) L3 parcialmente aplicado próprio de uma interrupção anterior neste boot (`transaction.step = pending:takeover rebuild-fallback-l3` + `verify-recovery-ownership` -> `gf_l3_recover` -> rebuild), e (d) estado desconhecido/estrangeiro (falha fechada).
   - `ax53-failover` (`boot-fallback-l3` e `restore-fallback-boot`) verifica `verify-takeover` antes de gravar `stable:FAILOVER` e só então atualiza `transaction.boot` com `sync`. Interrupções antes, durante ou depois de qualquer gravação (inclusive reboots consecutivos) retomam de forma idempotente sem jamais confiar apenas na presença do arquivo de journal.

4. **Validação:** `python3 scripts/check-build-gate.py CHECKLIST.md` PASS; suíte completa `make test-md5-fix test` em Docker offline (`ax53-recovery-toolchain:562548a`, `--network=none`) RC=0. Homologação física (`B03`, `B04`, `D01–D07`) e congelamento/compilação do `.bin` (`B06`/`C01`/`C02`) permanecem separados da conclusão do software.

## 2026-12-07 — Revisão sistemática de quedas consecutivas de energia (3+ UUIDs)

**Validador compartilhado (`gf_fallback_pending_state_valid` em `transaction-profile.sh`):**
- Fonte única de verdade (DRY) reutilizada por `ax53_vendor_fallback_netifd_boot_allowed` (`vendor-guard.sh`), `fallback_reset_gate` (`board-qualification`) e `boot-policy-stage` (`ax53-failover`).
- Permite `vid1.pending` somente quando é arquivo regular não-symlink, operação `install`, VID/digest idênticos ao perfil atual, `journal=pending:takeover`, boot anterior (em `pre-phy`) e `transaction.step` em `pending:takeover reset-*`. Rejeita `remove`, digest divergente, step incompatível ou symlink.
- Permite `control.pending` somente quando é arquivo regular não-symlink com conteúdo exato `boot\n` (5 bytes), `control.profile == board.conf` e `journal` em `pending:takeover|stable:FAILOVER`. Rejeita `install`, `remove`, lixo ou symlink.
- Admite divergência de 3 UUIDs (`transaction.boot=A`, `vid1.owner=B`, `current=C`) somente quando `journal=pending:takeover` com step `reset-*|rebuild-fallback-l3` **ou** `journal=stable:FAILOVER` com step exato `pending:takeover rebuild-fallback-l3` e `vid1.pending` ausente.
- Correções adicionais descobertas na matriz de interrupção:
  - `ax53-failover` `acquire()` não bloqueia mais prematuramente `boot-policy-stage`, `boot-fallback-fence` e `restore-fallback-boot` na presença de `vid1.pending` (delegando a validação estrita a `gf_fallback_pending_state_valid`/`fallback_reset_gate`).
  - `board-qualification` `vid1_maintenance_gate` aceita `control.pending=boot` para `restore-fallback`/`restore-fallback-l2` (com `control_linux_absent` verificado) antes de `cleanup-control-boot`.
  - `qualified-platform` `reset` fast-path consome atomicamente um `vid1.pending` validado de boot anterior em `vid1.owner` via `gf_vid1_publish_owner` após confirmar `rtl_verify fallback`.

**Matriz de janelas de interrupção (Boot A -> Boot B -> Boot C):**

| Fronteira de interrupção | Estado persistente em `/tp_data` | Recuperação automática? | Comportamento |
| --- | --- | --- | --- |
| Reconstrução ASIC / instalação VLAN 99 (`vid1.pending`) | `journal=pending:takeover`, `transaction.boot=A`, `step=reset-*`, `vid1.pending=install <digest> B` | Sim | `netifd` pré-PHY liberado; `boot-fallback-fence` refaz `reset -> fallback` e consome `vid1.pending` atomicamente em `vid1.owner=C` |
| Reconstrução controle Linux (`control.pending=boot`) | `journal=pending:takeover`, `vid1.owner=B`, `control.pending=boot`, `control.profile=board.conf` | Sim | `netifd` pré-PHY liberado; `vid1_maintenance_gate` admite `boot`; `cleanup-control-boot` + `restore-control-boot` restauram `eth1.99` |
| Atualização de ownership / pré-PHY / ativação PHY | `journal=pending:takeover`, `transaction.boot=A`, `vid1.owner=B`, `step=reset-*` | Sim | Boot C refaz fencing pré-PHY, controle e `owned_boot` |
| Espera DHCP (360s) | Mesmo estado acima; `/var/run` perdido no reboot | Sim | Boot C reinicia janela monotônica de 360s (fail-closed sem RTC) |
| Reconstrução L3 (`rebuild-fallback-l3`) | `journal=pending:takeover`, `transaction.boot=A`, `vid1.owner=B`, `step=rebuild-fallback-l3` | Sim | Mesmo boot: `gf_l3_recover` em L3 parcial próprio + rebuild; reboot consecutivo: fencing pré-PHY + 360s + rebuild |
| Após `rebuild-fallback-l3`, antes de `stable:FAILOVER` | `journal=pending:takeover`, `transaction.boot=A`, L3 completo ativo | Sim | Mesmo boot: `verify-takeover` -> no-op L3 -> grava `stable:FAILOVER` + `transaction.boot`; reboot: fluxo normal pré-PHY |
| Após `stable:FAILOVER`, antes de `transaction.boot` (3 UUIDs) | `journal=stable:FAILOVER`, `transaction.boot=A`, `vid1.owner=B`, `step=rebuild-fallback-l3` | Sim | Mesmo boot: `verify-takeover` -> grava `transaction.boot`; Boot C: admitido via 3-UUID + `rebuild-fallback-l3` -> refaz fencing pré-PHY e L3 |
| Após `transaction.boot=B` | `journal=stable:FAILOVER`, `transaction.boot=B`, `vid1.owner=B` | Sim | Recuperação padrão de 2 UUIDs no Boot C |
| Estado ambíguo/adulterado (`remove`, symlink, selo/digest inválido, `stable:FAILOVER` 3-UUID sem `rebuild-fallback-l3`, recibo inválido em `auto`) | Inconsistente ou estrangeiro | Não (fail-closed) | Bloqueia `netifd`, fencing e PHY; preserva evidências para intervenção explícita |

**Validação:** `sh scripts/test-control-autostart.sh` (regressões 3-UUID + wipe de `/var/run`) PASS; `python3 scripts/check-build-gate.py CHECKLIST.md --phase build` PASS; `make test-md5-fix test` em Docker offline RC=0 (50s).

## 2026-12-07 — Build11: correção do takeover manual, diagnósticos, contenção de locks e otimização de boot

1. **Takeover manual (`iproute2-ss3.3.0` com espaços finais):**
   - Reproduzida a falha real do Build10 (`manual-takeover` falhando antes de `snapshot-profile`, sem criar `transaction.*`): o `iproute2-ss3.3.0` embarcado emite um espaço final em `0:\tfrom all lookup local `, fazendo falhar o regex ancorado `$0!~/^0:[[:space:]]+from all lookup local$/` em `gf_policy_precedence` (`platform-l3.sh`).
   - Auditoria completa de todos os parsers encontrou o mesmo risco de comparação de linha inteira (`$0 == ...`) em `gf_routing_verify` (`platform-l3.sh`) e `owned_rules` (`board-qualification`). Os três parsers foram convertidos para validação estrita por campos AWK (`NF==5` e tokens exatos), preservando o comportamento fail-closed.

2. **Diagnósticos estruturados de transição:**
   - `transition.sh` (`gf_step`) registra `transition_diag op=... step=... rc=... elapsed_s=...` no stderr e syslog ao falhar qualquer etapa; `qualified-platform` (`snapshot_profile`) emite a pré-condição exata que falhou; `ax53-failover` (`transition`) persiste o resumo volátil em `/var/run/gateway-failover.last-error` (exibido em `ax53-failover diagnostics`), sem segredos nem escrita em flash.

3. **Contenção de locks e prioridade administrativa:**
   - Adicionado sinalizador volátil `/var/run/ax53-admin.waiting.<pid>` verificado por `gf_admin_waiting_present` (`process-lock.sh`): comandos administrativos (`stop-monitor`, `set-lab`, `manual-takeover`, etc.) aguardam de forma limitada (até 15s) apenas locks vivos (`live`, nunca stale/unknown/maintenance), enquanto `supervise` e `tick ... supervised` cedem a vez sem iniciar novas amostragens. Nenhum lock ativo é removido e nenhuma mutação física é interrompida.

4. **Instrumentação monotônica e otimização do boot NORMAL:**
   - `gf_boot_mark` grava marcos monotônicos em `/var/run/ax53-boot-timing.log` (exibidos em `ax53-failover diagnostics`) para `S20`, `S99managed-switch`, `S99zphyport` (`boot-control`/`boot-phy`) e `S99zzgateway-failover`.
   - Eliminadas varreduras redundantes no boot NORMAL: `gf_vid1_migrate` removeu 6 leituras ASIC duplicadas (~13s economizados mantendo leitura pré-escrita em `vid1_write` e pós-escrita em `gf_vid1_migrate`); `boot-phy` removeu `adapter_ok` duplicado antes de `owned_boot` (~2,2s); `etc/init.d/gateway-failover` e `etc/init.d/managed-switch` usam `runner-policy` em vez de `status` (~4s); `supervise` reduz o poll ocioso para 1s. A espera DHCP de 360s na recuperação em FAILOVER permanece intacta.

5. **Validação e artefato Build11:** `sh scripts/test-control-autostart.sh` PASS; `python3 scripts/check-build-gate.py CHECKLIST.md --phase build` PASS; `make test-md5-fix test` em Docker offline RC=0 (54s). Artefato congelado/compilado em `~/projects/router_turbo/ax53-final-build11-783c307/output/Archer-AX53-Failover-final.bin` (commit `783c307e843167584d6a4e9efc913879a04648d6`, `39981842` bytes, SHA256 `27bc6b7211c655bce5807432b4c07c79294a7a7f21cb6c9e54a5136ad9f8591c`, `145.997s`, `OOM=0`); reextração independente `BUILD11_INDEPENDENT_VERIFY_PASS` (kernel e `qca-ssdk.ko` stock preservados bitwise, UBI `39976960/44040192`, folga `4063232` bytes). Homologação física (`B03`, `B04`, `D01–D07`) continua pendente no equipamento real.

## 2026-12-07 — Build12: ownership efetivo da WAN, auditoria de escritores stock, recuperação e otimização

**Causa raiz do incidente Build11 (`unexpected IPv4 address on eth1.4094`, `192.168.0.32/24`):**
- Em sysmode `router` stock, `/sbin/netifd` invocava `lib/netifd/proto/dhcp.sh` -> `proto_run_command wan udhcpc -i eth1.4094 -s /lib/netifd/dhcp.script`. Durante operação NORMAL (CPU 16 fora da VLAN 4094), o `udhcpc` ficava transmitindo DHCPDISCOVER sem resposta; assim que `enable-local-wan` incluía CPU 16 na VLAN 4094, o `udhcpc` stock recebia `192.168.0.32/24` + rota default via `192.168.0.1` em menos de 2s, antes de `claim-gateway`. Adicionalmente, `native_off()` não verificava `udhcpc`/`dhcp6c`, permitindo o início do takeover com o cliente DHCP stock já ativo.

**Auditoria dos escritores stock de WAN/L3/switch e mecanismos de bloqueio/restauração:**

| Escritor stock | Quem inicia / aciona | O que modifica | Controle no modo gerenciado (`l2-only` / `managed=1`) | Restauração stock (`managed=0` + `stock`) | Verificação runtime |
| --- | --- | --- | --- | --- | --- |
| `lib/netifd/proto/dhcp.sh` (`udhcpc`) | `/sbin/netifd` em boot, link/hotplug, reload | IPv4, rota default, DNS em `eth1.4094` | `AX53_WAN_DHCP_OWNERSHIP_GUARD`: chama `proto_block_restart "$config"` nativo do `netifd` e retorna 0 | Retoma `udhcpc` stock integralmente | `native_off` rejeita processo `udhcpc` e IPv4 inesperado em `eth1.4094` |
| `lib/netifd/dhcp.script` e `usr/share/udhcpc/default.script` | Callback do `udhcpc` (`bound`/`renew`/`deconfig`) | `proto_add_ipv4_address`, `proto_add_ipv4_route`, `ifconfig`, `route` | `AX53_WAN_DHCP_OWNERSHIP_GUARD`: `exit 0` antes de qualquer mutação | Execução stock integral | `native_off` + ausência de rota/IP stock |
| `lib/netifd/proto/dhcp6c.sh` e `lib/netifd/dhcp6c.script` | `/sbin/netifd` (IPv6 WAN / SLAAC / cron) | IPv6, rota `::/0`, `dhcp6c_slaac.sh` | `AX53_WAN_DHCP_OWNERSHIP_GUARD`: `exit 0` (igual ao modo `ap` stock) | Execução stock integral | `native_off` rejeita `dhcp6c` e `ipv6.all.forwarding != 0` |
| `etc/init.d/dnsmasq`, `radvd`, `dhcp6s`, `usr/sbin/monit`, `etc/hotplug.d/iface/25-dnsproxy` | `rcS`, `monit` cron, `netifd` `ifup` | DHCP/DNS/RA LAN e IPv6 | `AX53_NATIVE_L3_BOOT_POLICY` + `ax53_vendor_allowed` | Reativados em modo stock | `native_off` varre `/proc/[0-9]*/comm` |
| `etc/init.d/switch`, `iptv`, `phyport`, `lib/iptv/*`, `sbin/giga_lite`, `jumbo_frame`, `switch_link_*`, `portset`, `port_flow_control`, `65-iptv`, `99-set_vlanid` | `rcS`, hotplug, UI | Registradores RTL8367S (VLAN/PVID/PHY) | `ax53_vendor_vlan_allowed` + leases `gateway-failover.vendor` + `owned_boot` | Reativados em modo stock | `ax53_vendor_quiescent` + `rtl-readback` |
| `etc/init.d/qca-nss-ecm`, `shortcut-fe`, `S90nf-shortcut`, `lib/wifi/*` MSCS | `rcS`, `boot`, `wifi` | Offload ECM/SFE/MSCS/`nf_sc` | `AX53_OFFLOAD_BOOT_POLICY` (`software-only`) + `ax53_vendor_allowed` | Reativados em modo stock | `offload_off` (`/proc/modules` + `/sys/module`) |

**Outras correções do Build12:**
- **Recuperação sob interferência stock (`recover-isolated`):** `qualified-platform` inclui `cleanup_stock_wan_lease` (executado apenas sob lock + `journal=pending:*` + `profile_matches`, encerrando apenas `udhcpc` verificado em `/var/run/udhcpc-eth1.4094.pid` e removendo apenas o IP exato de `/var/run/udhcpc-eth1.4094.ip` e sua rota default em `eth1.4094`, nunca removendo IPs desconhecidos), e `ax53-failover recover-isolated` permite invocar essa limpeza antes do `preflight` final.
- **Otimização do caminho crítico de transições e boot:** `takeover`, `return`, `recover-isolated`, `recover-primary` e `verify-isolated` executam in-process em `qualified-platform` após um único `preflight` (eliminando 11 `preflight` redundantes ~35–45s em `takeover`/`return`, mantendo `require_intent` e verificação pós-escrita em cada etapa); `vid1_maintenance` removeu leitura duplicada após `gf_vid1_migrate`; `S99zzgateway-failover boot` não bloqueia mais o `rcS` por 20s aguardando `observer-running` (`supervise` assume em 1s).
- **LED WAN em modo `lab`:** `wan-led-refresh` agora suporta `mode=lab` tanto em `stable:NORMAL` quanto em `stable:FAILOVER` (bloqueado em `pending:*`/`ERROR`); `supervise` mantém o LED atualizado a cada 10s em modo `lab` estável (cedendo a comandos administrativos) sem jamais iniciar takeover ou failback automático.

**Validação e artefato Build12:** `make test-md5-fix test` em Docker offline RC=0 (62s); `python3 scripts/check-build-gate.py CHECKLIST.md --phase build` PASS. Artefato congelado/compilado em `~/projects/router_turbo/ax53-final-build12-76c0547/output/Archer-AX53-Failover-final.bin` (commit `76c054719a8dbb50b2e6f2fb527b9de00b8f9a1e`, `39981842` bytes, SHA256 `f67884e25dd61137c20c144798c1a8378526a8b07425fffcb6d46a4031435c6e`, `137.583s`, `OOM=0`); reextração independente `BUILD12_INDEPENDENT_VERIFY_PASS` (kernel e `qca-ssdk.ko` stock preservados bitwise, UBI `39976960/44040192`, folga `4063232` bytes, `AX53_WAN_DHCP_OWNERSHIP_GUARD` nos 5 scripts WAN DHCPv4/DHCPv6). Homologação física (`B03`, `B04`, `D01–D07`) continua pendente no AX53 real.


## 2026-12-07 — Build13 development: recovery correctness and administrative priority (not a candidate)

Build12 on target: pending takeover survived reboot; GF2 reachable while primary LAN gateway unreachable. Explicit isolated recovery failed at `verify-isolated-layout`. The Build12 in-process dispatcher retained eight shell `exit` statements, which could terminate the entire transaction rather than return a step result. This defect is confirmed in source; physical causality and correction remain to be revalidated. Commits `71fe76e`, `8fee01b`, `26f8070`, `f0a4229`, `a062e93`, `ff9d5d4`, `91f867e`, `37c3c5b`, `de16448` correct step returns, readable status under contention, transient owner-file release races, supervisor cancellation and priority, and a combined pending-journal lab recovery operation `ax53-failover recover-normal --confirmed-local-lab` that holds one network lock and reports RC42 if contingency rather than primary is restored. The combined operation requires independently verified local access and retains all physical verification and journal checks; it is not a bypass or a command available in Build12. New regression cases exercise actual dispatcher logic and fake adapter effects. A reduced shell reproduction with copied relevant dispatcher/transition branches passed fallback, fenced and injected failure cases in x86_64 sh and BusyBox ash; this is not the full repository suite or target verification.

Open: full offline test suite, exact stock ARMv7 runtime validation, independent physical recovery, WAN DHCP lease lifecycle, and single-controller architecture. Dynamic WAN must distinguish immutable policy and signed GF2 context from the effective boot-local lease; it cannot be implemented by changing the sealed profile on receipt of an address or accepting arbitrary foreign addresses. No dynamic WAN implementation or full controller rewrite in these commits. Existing static WAN profile remains in effect. Build gate/firmware artifact not updated or generated. Host MCP returned ConnectError, and local repository fetch could not resolve GitHub; all source edits were made via the repository connector. No runtime, MTD, tag, main or workflow changes. Do not flash or arm automatic failover based on this development checkpoint.

## 2026-12-07 — Build13: WAN dinâmica via DHCP, otimização do boot e validação integral

1. **WAN dinâmica via DHCP (separada do perfil durável e do contexto GF2):**
   - `platform.conf` aceita `wan_ip=dhcp`, `wan_prefix=dhcp`, `upstream_gateway=dhcp` (preservando suporte opcional a WAN estática).
   - `gf_network_context()` continua calculando o hash exclusivamente sobre o perfil durável (`wan_ip=dhcp`), garantindo que renovações ou mudanças de endereço IPv4 upstream não invalidem `platform.conf`, contexto GF2, `transaction.seal`, `journal` nem `commissioned.digest`.
   - Adicionado `/usr/lib/gateway-failover/wan-dhcp.script` (empacotado em `020-managed-switch.sh` e incluído em `commission-profile.sh`): durante `FAILOVER`, `gf_l3_claim` inicia o `/sbin/udhcpc` stock exclusivo do controlador (`-p /var/run/ax53-fallback/udhcpc.pid -s /usr/lib/gateway-failover/wan-dhcp.script`), valida não-sobreposição com LAN `172.24.0.0/13`, gestão `192.168.10.0/24` e controle `GF_CONTROL_IP/30`, persiste o lease volátil em `/var/run/ax53-fallback/wan.lease` e atualiza atomicamente a tabela `203` e regra `10304` em caso de renovação com novo IP/gateway (sem tocar a tabela `main`).
   - `board-qualification` (`native_off`) permite apenas o `udhcpc` próprio verificado por `gf_l3_wan_dhcp_pid` (rejeitando qualquer `udhcpc` stock ou `dhcp6c`), e `gf_dns_config` omite `@$GF_WAN_IP` no modo DHCP para funcionar com MASQUERADE por interface.

2. **Simplificação de boot, transições e LED sem contenção:**
   - `gf_board_runtime_abi_ok` (`control-autostart.sh`) valida `qca-ssdk.ko` (SquashFS somente leitura) uma vez por `boot_id` e registra cache volátil em `/var/run/ax53-abi.verified`, eliminando 12+ hashes SHA256 repetidos durante `boot-control` e `boot-phy`.
   - `vid1_write` (`qualified-platform`) e `boot-control` (`ax53-failover`) eliminaram 4 varreduras ASIC redundantes (~25s economizados no boot NORMAL), mantendo verificação pós-escrita em cada etapa e `preflight` em `owned_boot` + pós-PHY.
   - `wan-led-refresh supervised` cede imediatamente quando `ax53-network.lock` está vivo ou há comando administrativo aguardando.
   - Preservadas integralmente todas as correções `71fe76e..704f7fe` (`dispatch_step`, `status` não bloqueante, `recover-normal --confirmed-local-lab`, prioridade administrativa) e a espera conservadora de 360s após reboot em contingência (sem RTC no AX53).

3. **Validação e artefato Build13:** `make test-md5-fix test` em Docker offline (`ax53-recovery-toolchain:562548a`, `--network=none`) RC=0 (55s); `python3 scripts/check-build-gate.py CHECKLIST.md --phase build` PASS. Artefato congelado/compilado em `~/projects/router_turbo/ax53-final-build13-ab18f76/output/Archer-AX53-Failover-final.bin` (commit `ab18f7614b6a6aea608ff183b288e22acaee81d1`, `39981842` bytes, SHA256 `fa31030d1a2a88b08e69a1551cb70a8cb249c4397d4d65b01d64b25235c39d82`, `133.56s`, `OOM=0`); reextração independente `BUILD13_INDEPENDENT_VERIFY_PASS` (kernel e `qca-ssdk.ko` stock preservados bitwise, UBI `39976960/44040192`, folga `4063232` bytes, `wan-dhcp.script` e 5 guardas `AX53_WAN_DHCP_OWNERSHIP_GUARD` presentes). Homologação física (`B03`, `B04`, `D01–D07`) continua pendente no AX53 real.
# Revisão GF3 pós-2cab267 (07/12/2026; candidato não compilado)

O GF3 usa o identificador de protocolo fixo `ax53-openwrt-v1` nas duas
mensagens HMAC, com a chave compartilhada existente e nonce novo por consulta.
VID99, IPs do canal de controle, perfil WAN, gateway e DNS não fazem parte da
identidade. A origem IP e o canal físico são verificações separadas de
autorização de transporte; `ready`/`healthy` e o pool DHCP são informações
operacionais autenticadas, não credenciais. GF2 permanece no handler OpenWrt
para clientes antigos com contexto GF2 idêntico. O cliente GF3 nunca tenta GF2
após 403: uma falha de autenticação não é negociação de versão; atualizar o
servidor primeiro. O GF3 não deve aceitar resposta GF2 mesmo que o chamador
possua um contexto legado.

Se o peer GF3 autentica mas omite o pool operacional, declara `pool=none` ou
envia pools duplicados/inválidos, o cliente conserva a autenticação e
classifica a operação como `incompatible-config`, nunca como credencial ruim
nem como prontidão autorizada. Um estado `healthy` com WAN/gateway operacional
`none` ou `invalid` é autenticado mas classificado `unavailable`; a política
do AX53 converte somente `healthy` operacionalmente inválido e
`incompatible-config` em `not-ready`, preservando `upstream-down` para a
janela de WAN trial, sem fingir falha de HMAC.

O callback WAN DHCP agora exige que o pai real corresponda a PID e início
do `udhcpc` registrado; `client_identity` ausente ou divergente é descartado
na reconciliação. A identidade via ambiente não é confiável. Esses controles
reduzem replays de callbacks atrasados, mas não provam por si só a segurança
de todas as gerações e falhas parciais. Não implantar esta revisão sem concluir
os testes integrais e a revisão independente; a bancada continua bloqueada
por B03/D01–D07.

**Continuação após e9813a9:** `scripts/test-wan-dhcp-reconciliation.sh`
exercita as funções reais de consumo, aplicação, verificação e compensação
contra um adaptador privado de estado de kernel (sem CAP_NET_ADMIN, sem alterar
interfaces do host). Cobre bound, renew, troca de IP/gateway, perda, reobtenção,
callback antigo, entrada sem identidade e falha no meio do RPDB. O mesmo teste
liga o script `wan-dhcp.script` real à fila e ao consumidor real, adaptando
apenas PID/início do udhcpc e operações de kernel; origem de processo divergente
não publica eventos. O flock da fila cobre agora tanto a atribuição da
sequência quanto a publicação do evento, impedindo que N+1 seja consumido
antes da publicação atrasada de N. O recibo
`wan.applied` agora só é publicado depois da verificação do kernel; um
`wan.reconcile` pendente impede que o mirror `wan.lease` seja aceito como
autoridade. A escrita duplicada em `wan.lease` foi removida; o arquivo
legado é apagado na próxima aplicação ou limpeza e nunca é usado para
recuperar estado efetivamente aplicado. O CLI não recupera mais um lock
órfão durante `recover-normal`:
morte do pai não comprova encerramento de descendentes. `recover-locks`
continua a exigir quiescência confirmada pelo operador e rejeita locks vivos
ou desconhecidos. PID morto não prova ausência de filhos; verificar também
descendentes e escritores ativos antes de recuperar manualmente. Nenhum teste
deste adaptador substitui udhcpc/OpenWrt real,
processos ARMv7 ou homologação física.

**Gate:** a decisão aprovada de 06/12/2026 em
`docs/CHECKLIST-REORG-PROPOSAL.md` separa candidato, instalação e produção;
`AGENTS.md` foi alinhado ao `check-build-gate.py`. O candidato desarmado só
exige software, integração e insumos congelados; instalar exige B03, C01/C02,
recovery independente e autorização específica; produzir exige A–D.


## Continuação pós-8c1f5f5 — ciclo de vida DHCP e retorno degradado (Build14 em desenvolvimento)

O agente retomou o trabalho publicado em 8c1f5f5; não alterou rede ativa. Revisão estática identificou que o encerramento de udhcpc ignorava falha de sinal/parada e descartava registros ainda com processo ativo, a daemonização poderia trocar o PID após bound, a remoção da fila descartava o inode do flock e permitia publisher atrasado, o consumidor removia o evento antes da aplicação e a sequência de failback exigia a mesma prova de L3 que a conclusão do takeover. Corrigidos nesses commits: 694f51f, 2bf9ec8 (parada verificada e propagação de erro); f7c6bc5, 382769e, 07af48c (retorno separado de estabelecimento de contingência); 2accdfa (erros de leitura do kernel); dc268ab (udhcpc -f em background, identidade estável); b605d85, c4336a6 (fila com inode estável e revalidação pós-lock); d39bfd4, b73780c (reconciliação de aplicação interrompida e restart de cliente ausente somente após verificação de ownership físico em fallback estável, sem scan adicional ocioso); 15fc910 (ack posterior à aplicação/compensação); 9de3a67, 7f74711, a85a0be (testes); a72a3fd (retorno possível em WAN degradada sem cliente vivo; estado degradado exige tabela LAN e regra LAN, sem regra/rota WAN residual).

**Evidência executada nesta sessão:** trechos copiados do GitHub e conferidos por fingerprint FNV-1a (subset funções supervisão/processos/fila/IPv4 75518c9b, transition.sh b2ca74cd, wan-dhcp.script e248cb86) executados em sandbox x86_64 com sh e BusyBox ash local. Quatro grupos de testes de supervisão, leitura de IPv4, inode da fila, processo filho real privado (TERM com identidade e falha simulada de sinal), três cenários de retorno/takeover/compensação e corrida de callback atrasado passaram. Adaptadores privados simulam kernel e processo udhcpc; não são prova da ABI ARM nem do comportamento DHCP nativo. As últimas regressões de rotas degradadas foram adicionadas à suíte, não executadas na toolchain final. Host MCP ConnectError; git direto no sandbox falha por DNS indisponível. Nenhum Docker completo, build, reextração, instalação ou homologação física realizado.

**Pendências:** execução integral offline da revisão final; inspeção independente de todos os caminhos de mutação e processo persistente central (a fila já serializa os eventos DHCP sob o lock existente, mas CLI e supervisor ainda são processos distintos); retirar dependências não essenciais de autenticação/qualificação do caminho crítico NORMAL sem enfraquecer isolamento; ABI ARMv7 e testes físicos B03/B04/D01-D07; pacote OpenWrt GF3 compatível, freeze/Build14/reextração. B01/B02 permanecem Parciais e B06/C01/C02 Pendente para o novo candidato; os registros Build13 são somente históricos. Não instalar automaticamente, não armar auto, não declarar conclusão integral.


## Continuação após 097dce3 — controlador de runtime e boot NORMAL sem autenticação

**Implementação:** o supervisor respawn do BusyBox init passa a ser o agendador de comandos administrativos do failover e eventos DHCP após rcS. A CLI publica argumentos em diretórios de pedido privados por rename e recebe stdout/stderr/RC; somente filhos síncronos do supervisor executam a operação. A geração é PID/start-time do supervisor. Pedidos de geração anterior não são reexecutados; se a resposta se perde, RC75 e journal são autoridade. O boot pré-supervisor mantém o caminho síncrono existente; manutenção explícita recover-locks continua possível com supervisor indisponível. O lock de hardware existente protege contra escritores stock e filhos sobreviventes. Não há novo lock global; a fila DHCP tem seu flock local já existente. A fronteira de coordenação com ax53-switch e escritores nativos continua necessária. Comandos run/run-auto legados delegam a request-monitor quando o supervisor está presente. O callback DHCP apenas publica e retorna, evitando espera circular durante stop do udhcpc. Supervisor consome eventos durante a espera entre amostras. LED lab tem amostrador independente, sem ocupar a fila; revalida modo/journal e ausência de operação antes de publicar. Status padrão é snapshot sem aquisição de lock ou inicialização de configuração; status --verify e a UI solicitam explicitamente verificação física quando o lock está disponível.

**Boot:** separar gf_control_topology_ok de gf_control_enrollment_ok e preflight-local de preflight operacional. A restauração do transporte e do PHY em NORMAL exige topologia local, isolamento, recursos L3 desativados e guardas stock; não exige a chave GF3, wget, ferramenta de nonce ou teste HMAC. O modo armado continua dependente da qualificação completa. O intent V4 deixa de incluir control.key; V3 é aceito apenas por comparação com o digest histórico, sem alterar o registro (se a chave antiga já não existir, essa intenção histórica específica continua exigindo recuperação). A compatibilidade com estados pendentes de firmware anterior deve ser homologada fisicamente; não apagar journal nem ownership.

**Evidência:** código publicado até 3e126b67ad93e7dfac26c5418016f41a2e72c630 antes de atualização documental. Teste scripts/test-controller-queue.sh incluído nas duas listas de testes do Makefile. Cópia da seção final de fila verificada por FNV-1a 33ee41ff; subset process-lock 3b1d1e88; script teste 3a5b51fd. Executado com processos privados reais em sh e BusyBox ash x86_64: PASS nos dois (fixture adapta identidade init e comando worker). Lógica de boot f73903e7 e gf_txn_hash 1a50fa54 copiadas e verificadas: PASS nos dois shells para ausência/rotação de chave, intent V4/V3, mudança real de topologia (parsers e chave sintéticos). Não é a suíte Docker integral, teste do init stock ARM, PHY/ASIC real ou homologação. Regressões integradas adicionais em test-control-autostart.sh e test-disarmed-boot.sh ainda não rodadas na toolchain. Host MCP ConnectError e DNS GitHub indisponível no sandbox; graphify update, suíte integral, revisão independente final, freeze, pacote OpenWrt e Build14/reextração seguem pendentes. B01/B02 continuam Parciais. Nenhuma rede ativa alterada, sem flash, sem tags/workflows/main.


## Revisão direcionada pós-b766209 (Build14, 2026-12-07)

Correções de código publicadas: f7e914a/ac84021 (retorno compensado RC42 ao operador, monitor continua a partir de fallback verificado, sync do journal; relógio de drenagem DHCP persistente entre pausas); 50f001f (fallback estável degradado não prova sucesso de takeover novo); 68c807e (propagação de falha na limpeza de registros/marcador, não reconhecer evento quando reconciliação incompleta); d6e5959/f56b93f/ef53c6c (identidade DHCP obrigatória, barreira antes de exec ligada ao PID/start-time exato, identidade vazia não é prova); d24bb1b (recuperação pode encerrar órfão comprovadamente associado ao callback dedicado, sob lock e journal apropriados, sem admitir DHCP stock); 69189fb/591f188/6bfea15 (GF3: falha do transporte após HMAC válido retorna HTTP503 e não HTTP403; wget preserva diagnóstico e classificação usa linha de status); 364584e (falha de persistência de despacho/resultado encerra geração do supervisor, sem espera infinita do caller); b52d3f0/bc8ec79/0567c61/0c964c49/3941bd2 (regressões e atualização de fixtures ao novo contrato). Sem modificação de infraestrutura ativa.

EVIDÊNCIA: controller_pause copiado e conferido por FNV-1a 15da0d0; teste de dez pausas de 1s + prioridade administrativa PASS em sh e BusyBox ash no sandbox x86_64. Identidade real do filho via /proc/self/stat igual a $! antes de exec PASS nos dois shells. Regex da classificação HTTP reconhece linha 403, rejeita 503 e números 403 em nonce/URL (PASS). Testes integrados do repositório escritos/atualizados mas não executados na toolchain; nenhuma prova de stock ARM, init real, ASIC ou DHCP real. MCP host ConnectError; sandbox git ls-remote falha DNS. B01/B02 permanecem parciais. Revisão encontrou ainda que o prazo da lease publicado no evento (lease/timestamp) não é consumido como limite independente de expiração; caso de callback perdido necessita implementação e regressão, não considerar ciclo de vida totalmente homologado. Revisão completa, suíte Docker, pacote OpenWrt, freeze/build/reextração e homologação seguem pendentes. Não gerar candidato com gates abertos; sem flash, main, tags, Actions.


## Expiração autônoma DHCP (Build14)

Implementação: prazo absoluto monotônico calculado a partir do timestamp de aquisição e duração do evento, gravado atomicamente nos registros received/applied. Eventos vencidos, futuros ou com duração inválida são recusados; registros aplicados sem prazo válido não constituem autoridade. Supervisor drena renovações válidas antes de recuperar configuração vencida, preservando recursos LAN pelo deconfig existente. A duração máxima DHCP de 4294967295 segundos é tratada conservadoramente como finita, com aritmética awk para evitar overflow de shell ARM. Regressões adicionadas ao teste de reconciliação: renovação na fronteira, callback perdido, evento atrasado, relógio inválido e duração máxima. Validação integrada e homologação física ainda pendentes; sem alteração de rede ativa.


## Fechamento dos gates de software B01/B02 — bf0556d (2026-12-08)

**B01 — testes:** `make test-md5-fix test` executado integralmente no checkout
`bf0556d78c97583d147e37976b029714946672e3`, dentro de
`ax53-recovery-toolchain:562548a` (`--network none`, 2 CPU/2 GiB). A cópia
congelada do rootfs Build13 foi montada somente leitura como fixture de
compatibilidade. Marcadores finais `TEST_RC=0`, `HOST_RC=0`;
log `/tmp/opencode/ax53-suite-bf0556d-review.log`. A suite inclui publisher
DHCP → fila → reconciliador, leases renovadas/expiradas e recibos legados,
fila do supervisor com geração antiga, HMAC/GF3/OpenWrt staged, transições,
boot, journal, propriedade, preparação/manifesto de build e timeout. São
testes de software com adaptadores privados, não homologação do AX53.

**B02 — revisão do código atual:** foi percorrido o fluxo de mutação de rede,
admissão, journal, callbacks, supervisão e boot. O supervisor init é o
agendador pós-rcS; workers síncronos conservam o lock de rede, requests
transportam argv/saída/RC e geração PID+start-time, e uma geração obsoleta não
é reproduzida. O caminho pré-supervisor é síncrono sob o mesmo lock. O callback
udhcpc apenas publica; o consumidor valida origem/generation, idade da lease,
modo/journal e propriedade antes de reconciliar. O recibo applied é publicado
após verificar o kernel; recuperação de aplicação parcial/falha remove somente
recursos próprios. Boot NORMAL usa preflight local sem depender da autenticação
GF3, enquanto operação automática continua qualificada. A análise não encontrou
defeito de software pendente no escopo do candidato.

**Limite explícito:** não executados neste ambiente a ABI BusyBox ARMv7 atual,
peer OpenWrt real, writers binários/descendentes não cooperantes, readback PHY,
tráfego, cold boot ou recovery independente. Permanecem nos critérios A13/A15,
A07/A10–A12/A17, B03/B04 e D01–D07, sem promoção por mock. O fechamento B01/B02
permite apenas a fase de candidato desarmado; instalação e produção continuam
com seus gates próprios.


## Revisão de software B01/B02 — checkout bf0556d (2026-12-08)

`make test-md5-fix test` passou no checkout exato `bf0556d78c97583d147e37976b029714946672e3`, Docker `ax53-recovery-toolchain:562548a` (`--network none`, 2 CPU/2 GiB), com o rootfs de referência Build13 montado somente leitura. Evidência `/tmp/opencode/ax53-suite-bf0556d-review.log`, marcadores `TEST_RC=0` e `HOST_RC=0`. A suite executa `test-controller-queue.sh` e `test-wan-dhcp-reconciliation.sh` além dos testes build, HMAC/GF3, OpenWrt staged, journal, transições, boot, ownership, offload, UI, packaging e firmware tooling.

Revisão ponta a ponta verificou: (1) após o boot, o supervisor respawn do init agenda mutações e mudanças administrativas; workers síncronos adquirem o lock de rede, preservando serialização com ax53-switch/escritores conhecidos; pedidos carregam argv/stdout/stderr/RC e geração PID/start-time, com geração obsoleta recusada e sem replay em reinício; o caminho pré-supervisor é síncrono e opera sob o mesmo lock. (2) O callback udhcpc é somente publisher; geração e publicação da fila são serializadas; consumidor exige identidade viva, verifica deadline, estado/journal e propriedade real antes de alterar kernel; atualização de lease verifica endereços/rotas antes do recibo aplicado; perda de callback é recuperada por deadline monotônico, e recibo Build13 sem `expires_at` não é adotado como DHCP válido. (3) Transições e recuperação mantêm intent/journal em falha; lock morto não é prova de descendentes encerrados; recuperação manual continua explícita e fail-closed. (4) Boot NORMAL/preflight-local não depende de autenticação GF3; modo auto mantém qualificação/HMAC. (5) GF3 mantém chave/nonce atuais, identidade de papel estável separada do transporte, não faz downgrade por 403 e trata disponibilidade como dado autenticado separado.

Resultado de software: **B01/B02 Concluídos para geração de candidato desarmado**, sem transferir evidência Build13. Não foram executados nesta rodada BusyBox ARMv7 1.19.4 do código atual, peer OpenWrt físico, exclusividade contra binários/writers desconhecidos, PHY/ASIC, tráfego, cold boot ou recovery independente. Esses itens permanecem A07/A10–A13/A15/A17, B03/B04 e D01–D07 conforme sua classificação; nenhum resultado mock os conclui.

## Build14 — candidato offline (2026-12-08)

Frozen source commit `ca2ab5320f131f4e6bc6820ac9821926c7a0f8ab`, Build 14,
branch `feat/managed-switch-router-on-a-stick`; archive SHA256
`0036915a2eb5a488997ae36f439b9a09fa2fad73571d74956999755b935c7089`,
stock SHA256 `5051c0bb46513b3878df9d8c79ad74c51c29dcd411aaf59e20d6c8343a49fdcf`,
toolchain `sha256:70eeb9accaa839cddfe1a49225ed6f22f5446917038d4a55c2c1e01fde03b1b7`.
Build command ran in Docker with network disabled, RC=0, 154.049s, OOM=0.

Output: `/home/ailton/projects/router_turbo/ax53-final-build14-ca2ab53/output/Archer-AX53-Failover-final.bin`,
39,981,842 bytes, SHA256
`e10d70d583bfb026e005fd571399c75701f7b0992b9a306e0ef0010cb3656990`.
Independent verification ran a fresh pinned container and independently
unpacked both candidate and stock from the frozen inputs; result
`BUILD14_INDEPENDENT_VERIFY_PASS`, `VERIFY_RC=0` in
`/tmp/opencode/ax53-build14-independent-verify-final.log`. Header offset 28
is `5072`; UBI is `39,976,960 / 44,040,192` bytes; kernel and `qca-ssdk.ko`
match stock bit-for-bit; Build14 identity, runtime source copies, timeout
ARM receipt, public key and disarmed defaults were checked. This is a software
candidate only: not flashed, installed or physically qualified. Install gate
still requires B03 and authorized isolated recovery; production requires A–D.


## Build15 — Otimização de desempenho e confiabilidade (pós-58e2378)

### Resumo das alterações implementadas (Checklists 01–07)

1. **Instrumentação monotônica sub-segundo (Checklist 01):**
   - Novo módulo `/usr/lib/gateway-failover/telemetry.sh` usando `/proc/uptime` em centésimos de segundo (`gf_mono_now`, `gf_mono_diff_ms`), emitindo telemetria estruturada volátil em RAM (`$GF_RUN_ROOT/gateway-failover.telemetry`, truncado em >256 linhas para 192; `$GF_RUN_ROOT/gateway-failover.last-timing`; `$GF_RUN_ROOT/gateway-failover.txn-phases`) e resumo no syslog (`transition_timing`), sem gravação em `/tp_data` e sem chaves/nonces/credenciais.
   - `transition.sh` (`gf_step`) passou a medir e emitir o tempo individual tanto no sucesso quanto na falha, acumulando fases `prep`, `fence`, `cutover`, `restore`, `verify` e `compensate`.
   - `ax53-failover` (`transition`, `recover-isolated`, `recover-primary`, `recover-normal`, `diagnostics`) passou a preservar `last_transition_timing` com `total_ms`, `prep_ms`, `internal_outage_est_ms` (explicitamente rotulado como estimativa interna `GF_TM_FENCE_MS + GF_TM_CUTOVER_MS`, não equivalendo à indisponibilidade real percebida pelos clientes), `verify_ms`, `compensate_ms` e `restore_ms` (em recuperação) no sucesso, `RC=42` e falha, além de delimitar `t_post0` logo após `verify-$direction`/`verify-takeover` para que persistência de journal e recibo `lab` não inflam `verify_ms`.

2. **Redução de leituras do ASIC, preflight em processo e evidência limitada de WAN trial (Checklist 02):**
   - `board-qualification` expõe `# AX53-QUAL-SOURCEABLE-V1` (`GF_BOARD_QUAL_SOURCE=1`) para execução em processo a partir do `qualified-platform` (`preflight-classify`, `classify-layout`, `verify-layout-any`), evitando dezenas de subshells repetidos sem alterar a execução standalone em CLI/testes.
   - `rtl8367s.sh` e `qualified-platform` substituíram sequências de leituras completas alternativas por classificação em captura única (`rtl_classify` em `verify-fenced`, `rtl_normalize_fence`, `recover-return-fence`, `require_recovery`) e rastreamento transacional em memória `GF_TXN_ASIC_STATE` (`rtl_verify_txn`), invalidado via `rtl_invalidate_asic` antes de cada mutação (`rtl_pre_verify`), após `gf_l3_claim`/`gf_l3_start_dns`/`gf_l3_recover`/`gf_l3_wan_dhcp_stop` (inclusive em erro) e antes de toda recuperação.
   - Antes de `reconnect-primary`, `GF_TXN_WAN_TRIAL_VERIFIED` exige evidência vinculada (`wan_trial_evidence_fresh`) ao `control` VID, journal `pending:return`, `ax53-network.lock/owner` vivo e janela monotônica `< 3000 ms`, além de **sempre** executar verificação GF3 autenticada ao vivo antes de reconectar o ASIC (`verify-primary-wan-health` quando a evidência `wan-test` está fresca e pertencente à mesma transação/lock, ou `verify-primary-wan-final` completo quando expirada ou sem vínculo).
   - Readbacks obrigatórios pós-escrita em `rtl8367s.sh` (`rtl_verify`), pós-DHCP em `qualified-platform` e verificação final permanecem sempre leituras vivas ao hardware/driver.
   - `board-adapter` expõe `# AX53-ADAPTER-SELF-PREFLIGHT-V1`, permitindo ao `ax53-failover` eliminar chamadas redundantes `adapter_ok` e `verify-$direction` externas quando `board-adapter` já concluiu preflight e verificação no próprio passo.
   - `scripts/collect-rtl-vlan-batch.sh` consolidou `within_budget` em uma única chamada `awk` sobre `/proc/uptime`; `board-qualification` (`native_off`) e `platform-l3.sh` (`gf_l3_stop_dns`) lêem `/proc/[0-9]*/comm` em shell puro sem fork de `ps`/`basename`/`tr`.

3. **Persistência direcionada sem `sync` global por arquivo (Checklist 03):**
   - `process-lock.sh` introduz `gf_durable_sync`, `gf_durable_install` (`fsync <tmp> && mv && fsync <dir>`) e `gf_durable_remove` (`rm && fsync <dir>`), utilizando `/bin/fsync` do BusyBox 1.19.4 presente no rootfs stock e recuando fail-closed para `sync` global quando `fsync` não existe ou falha (registrando `fallback=1` na telemetria).
   - Adotado em `process-lock.sh` (`gf_journal_write`, `gf_boot_id_record`), `transaction-profile.sh` (`gf_transaction_snapshot`, `gf_transaction_step_record`), `commission-profile.sh` (`gf_commission_receipt_write` + hashing único via `sha256sum "$@"`), `vid1-transition.sh`, `control-autostart.sh`, `offload-boot.sh`, `native-l3-boot.sh`, `board-qualification` e `ax53-failover`.

4. **DHCP, GF3, ARP, deadlines monotônicos de polling e cold boot `strict` (Checklists 04, 05, 06, 07):**
   - Polling sub-segundo (`gf_sleep_ms`, `gf_l3_sleep_ms`, `usleep 200000` em `controller_pause`) agora protegido por deadlines monotônicos reais (`gf_poll_now`/`gf_poll_expired`, `gf_l3_poll_now`/`gf_l3_poll_expired`) em `gf_wan_client_stop` (5s SIGTERM + 5s SIGKILL), `gf_l3_wan_dhcp_start` (5s filho + 5s pai), `gf_l3_claim` (15s), `gf_l3_stop_dns` (5s), `acquire` (45s) e `freeze_writers` (4s), impedindo que fallback para `sleep 1` inteiro amplie limites de 4–15s para 20–150s.
   - Parser zero-fork de eventos DHCP (`gf_wan_process_events` com `IFS='=' read -r`) após validação estrita de esquema em `gf_wan_event_valid`; `gf_l3_off` consolidado em duas chamadas `iptables -S` (`filter` e `nat`); intervalo de WAN trial (`fo_wan_trial_pause`) reduzido para 500ms com verificação GF3 antes do readback `wan-test`.
   - `gf_dns_config` passou a incluir `edns-packet-max=1232` e `cache-size=500`, aceitando modo `full` (padrão pós-360s/takeover ao vivo) ou `dns-only` (`no-dhcp-interface=$GF_LAN`, sem diretivas DHCP).
   - **Cold boot L3+DNS imediato + promoção atômica pós-`c12d188` (`platform-l3.sh`, `qualified-platform`, `board-qualification`, `board-adapter`, `transaction-profile.sh`, `ax53-failover`, `etc/init.d/gateway-failover`, `wan-led-bridge.sh`, `managed_switch.lua`, `ManagedSwitchPage-AX.js`):** removida integralmente a heurística de ausência ARP (`gf_fallback_dhcp_arp_probe_ready`, `_gf_fallback_probe_pool`). Em qualquer reboot durante `FAILOVER` com `< 360s` de uptime monotônico, o AX53 restaura imediatamente WAN/L3/NAT/firewall/roteamento e `dnsmasq` em modo **`dns-only`** (`pending:takeover`, `dhcp_state=held`, `recovery_stage=failover-dns-only`), devolvendo conectividade aos clientes com leases ainda válidas enquanto **retém estritamente o pool DHCP** durante os `360s` completos. Quando o uptime monotônico atinge `>= 360s`, o supervisor (ou `boot-fallback-l3`) executa promoção atômica pré-validada (`promote-fallback-dhcp` -> `gf_l3_promote_dhcp`, com rollback automático para `dns-only` em falha de inicialização) e persiste `stable:FAILOVER` + `transaction.boot`. Failback direto (`manual-return`, `tick-auto`, `recover-normal`) é aceito a partir de `dns-only`, e falhas de WAN trial (`RC=42`) compensam de volta para `dns-only` (`pending:takeover rebuild-fallback-l3-dns-only`) ou para `stable:FAILOVER` (`transaction.boot` atualizado) sem corrida TOCTOU na fronteira dos `360s` e preservando recuperação em reboots subsequentes. Suporte estendido a `wan-led-refresh` / `publish_supervised_led_sample` / `ledcli` e `selected=auto-dns-only` no supervisor.
   - `gf_arp_announce_ip` envia GARP rápido em duas fases (`-U -c 1` e `-A -c 1` com pausa de 100ms); `reconnect-primary` remove vizinho ARP obsoleto (`ip -4 neigh del "$GF_GW" dev "$GF_LAN"`) após reconexão L2.

### Drift-Report (Build14 `58e2378` vs. Build15 software)

| Dimensão | Build14 (`58e2378`) | Build15 (software atual) | Invariantes preservadas / notas |
|---|---|---|---|
| Leituras completas ASIC | ~29 capturas/transição (várias duplas por etapa) | Mock medido: `takeover=7 reads`, `return=8 reads` | Readbacks pós-setter `rtl_verify`, pós-DHCP e verificação GF3 final ao vivo (`verify-primary-wan-health` / `verify-primary-wan-final`) mantidos |
| Sincronização de disco | `sync` global antes e após `mv` de arquivos críticos | `fsync` em arquivo + diretório (`gf_durable_*`) com fallback para `sync` | Ordem atômica e selo de transação/journal idênticos; falhas de `fsync` recuam para `sync` (`fallback=1` na telemetria) |
| Cold boot fallback L3/DNS/DHCP | `boot-fallback-l3` bloqueado (`RC=75`) por `360s` inteiros sem L3 nem DNS | L3 + WAN + firewall + DNS (`dns-only`, `dhcp_state=held`) ativos imediatamente `< 360s`; promoção atômica `dns-only -> full` automática em `>= 360s`; heurística ARP removida | Clientes suspensos com lease válida antes do reboot não sofrem colisão IP no pool DHCP; failback direto e compensação `RC=42` funcionam tanto em `dns-only` quanto em `full` sem corrida TOCTOU nos `360s` nem quebra pós-reboot |
| Retorno WAN trial / polling | Pausa de 2s/tentativa; polling 1s por contador | Pausa WAN trial 500ms; polling 50–200ms limitado por deadline monotônico real (`gf_poll_expired`) | Mantém assinatura HMAC/GF3, nonce, `expires_at` monotônico, identidade PID/start-time e recusa de downgrade GF2 |
| Diagnóstico, UI e telemetria | Durações registradas sobretudo em falha; sem estágio granular no cold boot | Telemetria `total/prep/internal_outage_est_ms/verify/compensate/restore` em RAM + syslog; `dhcp_state`/`recovery_stage`/`dns_mode` no CLI/Lua/UI | `internal_outage_est_ms` explícito como estimativa interna de cutover (não indisponibilidade percebida pelo cliente); sem gravação em `/tp_data` |

### Fronteira explícita de evidência, BusyBox ARM stock, riscos residuais e rollback

- **Verificação estática no rootfs ARM stock Build14 (`/bin/busybox`):**
  - Binário `ELF 32-bit LSB executable, ARM, EABI5 version 1 (SYSV)`, linkado dinamicamente (`/lib/ld-musl-arm.so.1`), `BusyBox v1.19.4 (2026-02-13 04:53:16 UTC)`, com symlinks `/bin/fsync -> busybox`, `/bin/usleep -> busybox`, `/bin/sleep -> busybox` e símbolos `.dynsym` `fsync`, `fdatasync`, `sync`, `sleep`, `usleep`, `strtod`, `pow`/`cos`/`sin`/`atan2` (`FEATURE_AWK_LIBM`), além de `no-dhcp-interface` no `/usr/sbin/dnsmasq` (v2.83) stock. Isso comprova apenas presença estática dos applets/opções no rootfs stock, **não** comportamento em execução ARMv7/UBIFS ou suporte decimal de `sleep` no hardware (**A13** pendente).
- **Evidência atual (x86_64 Docker offline `--network none`, sem rede/hardware real):**
  - Revisão adversarial independente read-only concluída sobre o diff integral pós-`c12d188` (`0 CRITICAL, 0 HIGH, 0 MEDIUM`).
  - Suíte integral `make test-md5-fix test` executada após a última edição em `ax53-recovery-toolchain:562548a` com rootfs Build14 montado somente leitura: **`SUITE_RC=0`** (todos os alvos existentes + `test-build15-performance-reliability.sh` e `test-managed-switch-controller.lua` cobrindo cold boot `dns-only` `<360s`, promoção automática `>=360s` inclusive sob perda de lease WAN, rollback em falha de promoção, failback direto, compensação `RC=42` em `manual-return`/`recover-normal`, fronteira TOCTOU 360s, 3 boots pós-`RC=42`, eventos DHCP reais `bound`/`deconfig`, `mode=auto` `tick-auto`/`boot-check`, `ledcli` `pending:takeover`, deadlines monotônicos sob `sleep 1` e Lua/UI `dhcp_state`/`recovery_stage`).
  - `python3 scripts/check-build-gate.py CHECKLIST.md --phase build` passou (`RC=0`); `BUILD` permanece `14` e nenhuma imagem `.bin` nova foi gerada.
- **Pendências fora do alcance x86/mock (exigem bancada ARMv7 + hardware físico antes de instalação/produção):**
  - Execução real ARMv7 BusyBox 1.19.4 / `fsync` em UBIFS (`/tp_data`) / `usleep` / tempos reais de transição e cold boot sob carga.
  - Validação ao vivo de continuidade dos clientes (IPv4 DHCP/DNS, TCP/UDP DNS, HTTPS, clientes Wi-Fi/cabeados, GARP no failback emitido pelo OpenWrt VM103, e continuidade / expiração de Router Advertisements e rotas IPv6 entre VM103 e AX53 em contingência).
  - Todos os gates físicos `A07`, `A10`–`A13`, `A15`, `A17`, `B03`, `B04` e `D01`–`D07`.
- **Rollback e compatibilidade:**
  - Nenhuma alteração de formato em `/tp_data` em `board.conf`, `platform.conf`, `control.key`, `journal` ou recibos `commission`; `GF_FORCE_GLOBAL_SYNC=1` força `sync` global imediato se necessário diagnosticar `fsync` em UBIFS. Reversão completa de software via `git checkout 58e2378` ou manutenção no Build14 flashado.


## Build16 — Otimização avançada do ASIC e do caminho crítico (pós-`a6d5ffa`)

> Histórico da primeira implementação `f364705`: as contagens 5/5 e projeções abaixo foram superadas pela revisão de segurança complementar descrita ao final desta seção. Não são o baseline atual nem resultados ARM.

### 1. Baseline físico medido no Build15 (`a6d5ffa`) e metas Build16

| Métrica | Build15 físico medido | Meta Build16 | Projeção pós-Build16 (double-scan mantido) |
|---|---:|---:|---:|
| Takeover total | 37,73 s | ≤ 15 s | ~13,0 s (`5` leituras ASIC) |
| Failback total | 53,38 s | ≤ 20 s | ~14,2 s (`5` leituras ASIC) |
| `internal_outage_est_ms` (takeover) | 21,185 s | ≤ 8 s | ~6,5 s (dependente de hardware ARM) |
| `internal_outage_est_ms` (failback) | 25,664 s | ≤ 10 s | ~9,1 s (dependente de hardware ARM) |
| Classificação ASIC individual | 2,85–3,08 s (varredura 2,13–2,20 s) | Reduzir overhead de fork/exec | `4 dmesg + 2 awk` (corte de ~220 execs/leitura) |
| Detecção de falha (`interval=2`, `fail_samples=2`) | Não homologada | 3–5 s (`4 s`) | Viável com tick supervisionado ≤ 1,5–2,0 s |

> Nota de método: projeções dependem de medição on-target na bancada ARMv7; `internal_outage_est_ms` segue rotulado explicitamente como estimativa interna do trecho de cutover no controlador, não substituindo medição externa nos clientes.

### 2. Causa raiz da sobrecarga por leitura e mudanças implementadas

1. **Coleta operacional unificada em lote único de 72 linhas (`scripts/collect-rtl-vlan-batch.sh`, `scripts/rtl-vlan-batch.awk`):**
   - No Build15, uma classificação completa em `rtl-readback`/`collect-rtl-vlan-batch.sh` executava **233 processos externos** (incluindo `76 dmesg`, `38 awk`, `40 within_budget awk`, além de validações repetidas em subshells).
   - `scan_operational()` agora consulta os 7 VIDs relevantes (`1 2 3 4 5 <control> 4094` -> 56 linhas), as 7 portas (`pvid` e `type` -> 14 linhas) e os 2 registradores globais (`0x07a9` ingress e `0x07aa` accept -> 2 linhas) em **1 lote por varredura** (**72 linhas `printk`**, bem abaixo do buffer circular de 256 linhas do kernel 4.4.60), validando âncora única, comparando as duas varreduras por `cmp -s` sob `flock -n -x 9` em `/var/run/switch-set.lock`, mantendo ABI hash em `$GF_RUN_ROOT/ax53-abi.verified` regular não-symlink e dispensando a passagem redundante do `rtl-snapshot.awk` dentro do coletor quando `--scoped-observation` já alimenta o chamador. Total por double-scan completo: **`4 dmesg + 2 awk`**.
2. **Relógio monotônico e utilitários de lock em BusyBox `ash` puro (`telemetry.sh`, `process-lock.sh`):**
   - Leitura direta de `/proc/uptime` em centésimos de segundo (`gf_mono_now`, `gf_mono_diff_ms`, `_gf_poll_elapsed_ms`, `gf_poll_expired`, `gf_poll_fresh`), segura para inteiros signed 32 bits (`#s <= 9`, `ds <= 2000000` com fallback `awk` acima de 2M s) e imune a literais octais `08`/`09` por remoção iterativa de zeros à esquerda via `case`.
   - `gf_txn_ctx_consume` utiliza `gf_poll_fresh "$cts" "$max_age_ms"` (fail-closed diante de clock ilegível, rollback de relógio ou `$cts` malformado).
   - Parsing de `/proc/$pid/stat` (`gf_proc_start`, `gf_proc_parent`) via expansão POSIX `${line##*) }` com `shift 1`/`shift 20` (suportando `comm` com espaços ou parênteses), além de leitura zero-fork em `gf_owner_state`, `gf_boot_id_read` e poda preguiçosa `% 16` em `gf_telemetry_emit`.
3. **Execução em processo e deduplicação de assinatura (`rtl-ownership`, `rtl-readback`, `control-profile.sh`, `board-qualification`, `qualified-platform`):**
   - `rtl-ownership` (`# AX53-OWNERSHIP-SOURCEABLE-V1`) consolida as 6 verificações individuais de `sha256sum` antes/depois em **1 chamada `sha256sum "$@"` multi-arquivo** (incluindo `journal`), carrega `vid1-transition.sh` sob demanda e roda em processo tanto a partir do `rtl-readback` (`# AX53-READBACK-SOURCEABLE-V1`) quanto do `rtl_write`/`rtl_write_batch` no `qualified-platform`.
   - `control-profile.sh` inicializa `GF_CONTROL_*`/`GF_BOARD_ABI`/`GF_FIRMWARE_HASH` como string vazia e `board-qualification diagnostics` protege `layout_state`/`control_matches` quando `board.conf` não existe (`control=unconfigured`), evitando abort sob `set -eu`.
4. **Caminho crítico, escrita em lote, estágio antecipado de DNS/firewall e handshake lock-bound `txn-ctx`:**
   - **Handoff `gateway-failover.txn-ctx` (`process-lock.sh`, `ax53-failover`, `qualified-platform`):** gravado com `0600` e `mktemp` + `mv` somente quando `reconcile`/`transition` mantém `ax53-network.lock` ativo; codifica `owner_pid`, `owner_start`, `boot_id`, digest multi-arquivo de `board.conf`/`platform.conf`/`managed-switch/config`, journal esperado, layout ASIC e timestamp monotônico. Consumido e removido imediatamente (`rm -f`) em uso único sob o mesmo `lock/owner`, mesmo `boot_id`, mesmo journal (lido uma única vez antes do consume em `probe-primary`), mesmo digest e idade `< 3000 ms`. Limpo na aquisição de lock, `freeze_writers` e saída.
   - **Escritas agrupadas (`rtl8367s.sh`, `qualified-platform`):** `_rtl_emit_batch` / `rtl_write_batch` pré-validam todos os pares `(node, cmd)` e dispositivos `/proc/driver/rtl8367s/{vlan,port}` antes de tomar `/var/run/switch-set.lock`, emitindo as escritas individuais sob uma única aquisição de lock e um `rtl_verify` terminal em `rtl_fence` (`3 -> 1` readback), `rtl_reconnect` (`2 -> 1`) e ramos de 2 escritas em `rtl_normalize_fence`. Todos os estados intermediários (`wan-fenced`, `lan-fenced`, `wan-test-pvid`) preservam isolamento L2/L3 monotônico e recuperam via `rtl_normalize_fence` / `boot-fallback-fence`.
   - **`prepare-firewall` pré-fence e `dnsmasq.conf.staged` (`transition.sh`, `platform-l3.sh`, `qualified-platform`):** `gf_step takeover prepare-firewall` foi antecipado para a fase `prep` (antes de `fence-primary`), preparando regras `AX53GF_*` e pré-validando `dnsmasq.conf.staged` via `dnsmasq --test` enquanto o primário ainda encaminha clientes; em `start-dns-dhcp` o arquivo já estagiado é promovido atomicamente após `cmp -s`, e `gf_l3_stop_dns` remove `dnsmasq.conf.staged` incondicionalmente em falhas/rollback.
   - **Journal de passos volátil no cutover vs. durável em recuperação:** `qualified-platform record_step` grava apenas na RAM (`/var/run`) para etapas transientes de cutover ao vivo (economizando ~24 `fsync`s em UBIFS por ciclo ida-volta, já que passos intermediários não servem para retomada cega) e mantém persistência durável `gf_transaction_step_record` (`fsync` em arquivo + diretório) para `snapshot-profile`, `reset-*`, `rebuild-fallback-l3*`, `promote-fallback-dhcp` e `restore-dns-dhcp` (incluindo `reset-enable-local-wan` no warm reboot em `state=fallback` em `fallback_reset_rebuild`).
   - **Polling `controller_submit` e telemetria CLI (`ax53-failover`, `telemetry.sh`):** loop de 100 ms checa `/proc/$_ctrl_pid` e `gateway-failover.controller` em shell puro, executando `controller_identity` completo a cada 1 s (`% 10`); telemetria separa explicitamente `queue-delay:<cmd>`, `client-total:<cmd>` (`worker_ms=...`) e `pre_txn_ms=...` no resumo de transição.

### 3. Matriz de Exclusividade de Escritores Stock e Auditoria `qca-ssdk.ko`

| Alvo / Mecanismo analisado | Descoberta / Evidência (rootfs Build14 + kernel module) | Guard / Remediação Build16 | Status |
|---|---|---|---|
| `/lib/modules/4.4.60/qca-ssdk.ko` (`f7f8c2968a...`) | Desmontagem estática comprova que os 8 nós `/proc/driver/rtl8367s/{init,phy,vlan,port,mib,sgmii,lut,reg}` serializam chamadas individuais por mutex global `_1283` + `_raw_spin_lock_bh`; sem timers/workqueues/ioctls internos tocando RTL8367S; `ssdk_sh`/`mcsd`/`swconfig` atuam apenas no switch QCA interno (`dev_id=0`) | Mantidas escritas individuais por `printf ... > "$node"` sob `switch-set.lock` (`flock -n -x 9`) + `ax53-network.lock` | Verificado estaticamente; hardware **A12 pendente** |
| Binários ELF no rootfs Build14 | Varredura integral de strings ELF: **0** referências a `rtl8367s` ou `switch-set.lock` fora do `qca-ssdk.ko` e utilitários shell gerenciados | Monitoramento contínuo em builds futuros via testes de rootfs | Verificado estaticamente |
| `sbin/portspeed`, `etc/hotplug.d/iface/65-iptv` | Lacuna 1 & 2: mutadores stock de PHY/VLAN executavam sem consulta à guarda de failover/VLAN | Guards adicionados em `patch-gateway-vendor-guards.py` + `commission-profile.sh` (`AX53-COMMISSION-V8`) | Verificado no rootfs Build14 (`test-build16`) |
| `etc/hotplug.d/switch/65-iptv` | Lacuna 3: adquiria `switch-set.lock` antes de consultar `ax53_vendor_vlan_allowed` | Guarda **pré-lock** adicionada antes de `lock()` (preservando verificação pós-lock) | Verificado (`lock_grabbed` negativo em `test-build16`) |
| `etc/hotplug.d/iface/08-switch_lut` | Lacuna 4: usava guarda L3 em vez de `ax53_vendor_vlan_allowed` | Elevado para `ax53_vendor_vlan_allowed` + incluído em `AX53-COMMISSION-V8` | Verificado no rootfs Build14 |
| `lib/switch/core_phy.sh` | `link_down_all_ports`, `link_up_all_ports` e `set_port_duplex` não verificavam exclusividade fora do init | Guards adicionados permitindo apenas `phyport owned_boot` sob `ax53-network.lock` + `arm.pending` | Verificado estaticamente no rootfs |
| Leases órfãos & `board-adapter diagnostics` | Leases mortos `$pid.$start` atrasavam convergência; `diagnostics` concorria no lock | `ax53_vendor_quiescent` poda leases confirmadamente mortos sob `ax53-network.lock`; `diagnostics` cede `asic_sample=busy` | Coberto em `test-build16` |
| Prova física de exclusividade (`writer_exclusivity`) | Apenas validação offline/estática executada nesta rodada | Token `writer_exclusivity=UNPROVEN` **preservado integralmente** até validação on-target em A12 | **Pendente físico (A12)** |

### 4. Análise Formal das Estratégias 1–5 do Checklist 03

- **Estratégia 1 (Baseline sem otimização de coleta/lote):** rejeitada — Build15 mediu 37,73 s takeover / 53,38 s failback devido a 233 execs por readback e 8–10 classificações por ciclo.
- **Estratégia 2 (Lote unificado de 72 linhas + eliminação de forks mantendo double-scan completo + `cmp -s`):** **ADOTADA** como padrão Build16. Reduz cada classificação dupla de 233 para `4 dmesg + 2 awk` + execuções em processo, sem perder detecção de corrida/alteração concorrente entre as duas leituras do buffer `dmesg`.
- **Estratégia 3 (Single-scan operacional no `rtl-full-diagnostic`):** **EXPLICITAMENTE DIFERIDA / NÃO HABILITADA** enquanto `writer_exclusivity=UNPROVEN` no hardware físico. Remover a segunda varredura antes de provar A12 on-target reduziria a proteção contra escritores concorrentes durante a captura no anel `dmesg`.
- **Estratégia 4 (Remover `rtl_verify` pós-escrita):** rejeitada — viola contrato de verificação viva pós-mutação de hardware.
- **Estratégia 5 (Otimização estrutural do caminho crítico mantendo invariantes):** **ADOTADA** em conjunto com a Estratégia 2 (`txn-ctx` single-use em RAM sob lock, `rtl_write_batch`, `prepare-firewall` pré-fence, `record_step` volátil somente para cutover ao vivo, dedup em processo no `qualified-platform`).

### 5. Matriz de Classificação ASIC (Build15 vs. Build16)

| Transição | Leituras Build15 | Leituras Build16 | Mapeamento etapa a etapa (Build16) |
|---|---:|---:|---|
| **Takeover (`manual-takeover` / `takeover`)** | **8** | **5** | **(1)** `reconcile` (`verify-return`, grava `txn-ctx` `stable:NORMAL primary`) -> `transition takeover` (`txn-ctx` `pending:takeover primary`, consumido em `preflight`: **0**; `snapshot-profile` `rtl_verify_txn`: **0**; `prepare-firewall` em `prep`: **0**) -> **(2)** `fence-primary` (`rtl_write_batch` 3 escritas + `rtl_verify fenced`) -> **(3)** `enable-local-wan` (`rtl_verify fallback`) -> `claim-gateway` (invalida `GF_TXN_ASIC_STATE`) -> **(4)** `start-routing` (`rtl_verify_txn fallback`) -> `start-dns-dhcp` (usa `dnsmasq.conf.staged`, invalida cache) -> **(5)** `verify-takeover` / `verify-fenced` |
| **Failback (`manual-return` / `return`)** | **10** | **5** | **(1)** `reconcile` (`verify-return`, grava `txn-ctx` `stable:FAILOVER fallback`) -> `probe-primary` (lê journal vivo e consome `txn-ctx` uma vez + `verify-control`: **0**) -> `transition return` (`txn-ctx` `pending:return fallback`, consumido em `preflight`: **0**; `primary-ready-isolated`/`local-services-off`/`stop-dns`/`stop-routing`/`release-gateway` via `rtl_verify_txn` em processo: **0**) -> **(2)** `disable-local-wan` (`rtl_verify fenced`) -> **(3)** `open-primary-wan-test` (`rtl_verify wan-test`) -> **(4)** `verify-primary-wan` (`board-qualification` `layout_matches wan-test` + GF3 health, registra evidência `<3000ms`) -> **(5)** `reconnect-primary` (evidência `<3000ms` + `verify-primary-wan-health` + `rtl_write_batch` 2 escritas + `rtl_verify primary`) -> `verify-primary-forwarding` (`rtl_verify_txn primary`: **0**) |

### 6. Drift-Report (Build15 `a6d5ffa` -> Build16), Evidências, Rollback e Bancada Cliente

| Dimensão | Build15 (`a6d5ffa`) | Build16 (software pós-`a6d5ffa`) | Invariantes mantidas |
|---|---|---|---|
| Execuções por readback duplo | 233 execs externos | `4 dmesg + 2 awk` + helpers pure-shell/in-process | Double-scan + `cmp -s` + `flock -n -x 9` + ABI check preservados |
| Classificações ASIC por ciclo | `8` takeover / `10` failback | **`5` takeover / `5` failback** | Readbacks vivos mantidos pós-setter, pós-DHCP e em WAN trial/recovery |
| Preflight entre `reconcile`/`probe`/`transition` | Nova classificação completa por subcomando | `txn-ctx` efêmero em RAM (digest+boot+journal+lock `<3000ms`, unlink no uso) | Rejeita replay, symlink, expiração, rollback de clock, mudança de owner/journal/perfil |
| Escritas multi-passo ASIC | `rtl_verify` após cada passo individual | `rtl_write_batch` sob 1 `switch-set.lock` + 1 `rtl_verify` final | Estados intermediários isolados e recuperáveis via `rtl_normalize_fence` |
| `prepare-firewall` / `dnsmasq` | Após `fence-primary` (dentro do blackout) | `prepare-firewall` + `dnsmasq.conf.staged` pré-fence (`prep`) | Firewall neutro com `ip_forward=0`; promoção após `cmp -s`; cleanup em falha |
| `record_step` | `fsync` em arquivo + diretório a cada passo (~24/ida-volta) | Volátil em RAM no cutover; durável mantido em `snapshot-profile`/`reset-*`/cold boot | Sem regressão em `boot-fallback-fence`, `boot-fallback-l3` ou warm-reboot `fallback` |
| Polling de fila CLI (`controller_submit`) | `controller_identity` completo a cada 100 ms | Fast-path `/proc/$pid` + epoch em RAM + full check 1 s; split `queue-delay`/`worker_ms` | Detecta restart/substituição de supervisor sem competir por CPU na janela crítica |

- **Evidência offline verificada após a última edição:**
  - Revisão adversarial independente read-only concluída e re-verificada sobre todas as correções: **`0 CRITICAL, 0 HIGH, 0 MEDIUM`**.
  - `make test-md5-fix test` em `ax53-recovery-toolchain:562548a` (`--network none`, rootfs Build14 montado `:ro`): **`RC=0`** em todas as suítes, incluindo `scripts/test-build16-asic-critical-path.sh` (`takeover=5 reads`, `failback=5 reads`, recuperação parcial `wan-fenced`/`lan-fenced`/`wan-test-pvid`, guardas `portspeed`/`65-iptv`/`08-switch_lut`/`core_phy`, negativos `txn-ctx` e `diagnostics`).
  - Micro-benchmark sintético reprodutível (Docker x86 host, **não representa hardware ARM/ASIC real**): padrão Build15 **`239.6ms`** (`158+` execs `dmesg`/`awk`) vs. Build16 lote unificado **`26.9ms`** (`6` execs: `4 dmesg + 2 awk`).
  - `qemu-arm` / `qemu-arm-static`: ausente no host e no container `ax53-recovery-toolchain:562548a`; execução direta ARMv7/BusyBox 1.19.4 segue dependendo de bancada real (**A13**).
  - `python3 scripts/check-build-gate.py CHECKLIST.md --phase build`: **`RC=0`**. `BUILD` permanece `1`; nenhuma imagem `.bin` nova gerada.
- **Rollback e compatibilidade:** nenhuma mudança de esquema em `/tp_data`; rollback imediato para a imagem Build15 preservada em `/home/ailton/projects/router_turbo/ax53-final-build15-a6d5ffa/output/Archer-AX53-Failover-final.bin` (SHA256 `fee9de184053ca2af1104efb2fc2c732cd73c5fdb868b99d859e8317c1a36f09`).
- **Procedimento de bancada para medir indisponibilidade real percebida pelos clientes:**
  1. Conectar estação cliente na LAN (`172.24.0.x`, porta LAN2–4 ou Wi-Fi isolado de bancada) com lease DHCP válida antes de disparar `manual-takeover` / `manual-return`.
  2. Iniciar em paralelo na estação cliente antes da transição e manter até 10 s após `transition verified`:
     - Sondagem ICMP a cada 100 ms com timestamp (`ping -i 0.1 -D 1.1.1.1` ou `fping -l -p 100 -D 172.24.0.1 1.1.1.1`);
     - Sondagem DNS + handshake TCP periódicos a cada 200 ms para validar recuperação real de DNS (`@172.24.0.1`) e NAT/forwarding.
  3. Registrar no syslog/`gateway-failover.telemetry` do AX53 os campos `total_ms`, `prep_ms`, `pre_txn_ms`, `internal_outage_est_ms`, `verify_ms`, `queue-delay` e `client-total`/`worker_ms`, comparando a janela medida de pacotes perdidos na estação contra `internal_outage_est_ms` e as metas `<= 8 s` (takeover) / `<= 10 s` (failback).


### 7. Revisão complementar de segurança Build16 (2026-12-08)

- O handoff só pode nascer após verificação física sob lock. `reconcile` captura um limite conservador de idade e digest **antes** da verificação; `gf_txn_ctx_write` exige esses valores e recusa expiração ou drift. A promoção de journal preserva timestamp/digest originais, owner e boot; consumo único. `probe-primary` que já consumiu o handoff não permite recriá-lo em `transition`. Expiração, perfil alterado ou contexto ausente exigem nova leitura física.
- `rtl_fence` agrupa apenas remoção de WAN e LAN (subconjuntos reconhecíveis); verifica `lan-fenced` antes de trocar PVID; verifica `fenced` após PVID. `rtl_reconnect` verifica `wan-test-pvid` antes de reconectar LAN e `primary` depois. `rtl_normalize_fence` conserva verificações intermediárias. Falha silenciosa de setter não pode justificar avançar. Double-scan permanece obrigatório; A12 continua aberto.
- `fallback_reset_rebuild` persiste `reset-*` antes do rebind de `vid1.owner` também nos estados warm reboot não-reset; os passos transitórios ao vivo continuam voláteis. Teste sintético de sete layouts não-reset, segundo boot anterior à finalização de `transaction.boot`, e estado durável pós-compensação RC=42. A suíte Build15 cobre o fluxo de compensação operacional; este teste adicional valida o estado persistido, não perda elétrica real.
- Compatibilidade de perfis Build15 e recusa de recibos V7: CLI real com adapter sintético, boot policy fica observe, `set-auto`/`authorize-auto` rejeitam recibos antigos pelos motivos esperados; fixture V8 de ciclo lab permite autorização explícita, não migração automática. A fixture usa recibos sintéticos, não autoriza produção nem prova o ASIC.

| Métrica | Build15 físico | Build16 revisão final (mock nominal) |
|---|---:|---:|
| Classificações no takeover CLI | 8 | 6 |
| Classificações no failback CLI | 10 | 7 |
| Classificações no takeover com handoff expirado/alterado/consumido | — | 7 nos testes |
| Capturas por classificação | 2 | 2 |

A contagem 5/5 e projeções 13,0/14,2 s do primeiro commit não são metas garantidas da revisão final. Medir latência ARM e blackout de clientes; o custo do readback final depende também da validade do handoff. Os gates físicos permanecem inalterados. Build15 instalado e rollback preservado. Nenhuma imagem Build16 gerada.

**Evidência final da revisão complementar:** suíte integral Docker offline (2 CPU/2 GiB, rootfs Build14 somente leitura) RC=0; teste CLI nominal 6/7, negativos de frescor e falha silenciosa, sete estados warm reboot e upgrade V7/V8 aprovados. Microbenchmark sintético x86 247,4 ms vs 26,5 ms; não é latência ARM. Log: /tmp/ax53-build16-resume.uBoaUe/final-suite.log. Revisão direta complementar ChatGPT; não houve novo subagente adversarial independente nesta rodada.

## Build17 — GF UDP nativo e monitor autônomo (2026-12-08)

### Estado atual e incidente de origem

Build16 instalado: commit 2d0a9fd55d79fcf0059ed50276ec3c4fe225ef63,
takeover 12,66 s e failback 20,55 s manuais, outage interno estimado
5,45/9,72 s, ASIC aproximadamente 730 ms por classificação.
No incidente de perda do Proxmox, houve cinco consultas GF3 RC12 de até
7,18 s, com gaps superiores a 18 s. O timeout e a janela de reset de 15 s
podiam impedir acumular seis amostras; não se comprovou causa única.
O candidato HTTP simples posterior (orçamento 300 ms) foi substituído antes
de implantação pelo UDP nativo. O OpenWrt já recebeu GF17; o AX53 ainda
executa Build16. Não existe imagem Build17 nesta revisão.

### Contrato definitivo

- Origem AX53 192.168.250.1, destino OpenWrt 192.168.250.2, VLAN99, UDP 18765.
  Consulta de um byte P; resposta ASCII exata HEALTHY, DEGRADED,
  UPSTREAM_DOWN, READY ou NOT_READY. Servidor persistente procd, cliente
  nativo ARMv7 com socket conectado e um exec por consulta. Deadline
  monotônico de 50 ms; sem HTTP/CGI/wget/HMAC/nonce no caminho novo.
- O cache OpenWrt é publicado atomicamente em RAM, TTL 3000 ms, monitor
  em background aproximadamente 1 s; estado ausente/inválido/expirado
  retorna NOT_READY. Forwarding, presença do firewall, configuração,
  FIB, listeners DNS/DHCP e ping WAN são sinais de saúde, não provas
  end-to-end de NAT ou de transação DHCP/DNS. READY permite ensaio WAN
  isolado, não reconexão imediata da LAN. Perfil fixo primary .100–.249,
  fallback .60–.89, validado nos dois lados.
- VLAN99 e firewall são a fronteira de confiança, não autenticação
  criptográfica. Um dispositivo comprometido nessa VLAN pode falsificar
  a resposta. GF3 TCP/CGI legado no OpenWrt é exclusivamente compatibilidade
  Build16 e rollback. A chave antiga permanece até encerrar essa janela.
- UDP indisponível sozinho não autoriza takeover. Confirmação LAN independente
  exige rota direta para 172.24.0.1 em br-lan, origem 172.24.0.2 e ping com
  orçamento 80+20 ms. Resposta LAN implica DEGRADED, sem takeover;
  deadline ou resumo explícito zero respostas implica down; erro local,
  rota errada, resposta inválida e NOT_READY ficam unknown. Carrier eth1
  CPU-facing é apenas telemetria, não prova do PHY LAN1.
- DEGRADED: NORMAL, contador zero, LED laranja, sem takeover ou autorização
  de failback. UPSTREAM_DOWN: laranja, sem takeover; não equivale a morte
  do gateway. No fallback, READY/HEALTHY/UPSTREAM_DOWN podem indicar
  readiness isolada, mas o ensaio WAN precisa confirmar HEALTHY e as
  verificações físicas. Unknown delega a indicação stock.
- Auto com intervalo base 1 s: NORMAL 500 ms, SUSPECT com falhas 100 ms,
  três amostras consecutivas por padrão, janela mínima 200 ms da primeira
  à última, recuperação 30 amostras e pelo menos 30 s. Configurável 3–5
  falhas e 30–3600 amostras de retorno. Cadência compartilhada entre
  worker/supervisor; start-to-start desconta tempo da própria consulta,
  gap de scheduler >3 s reinicia sequência. Atraso real, locks e preflight
  podem impedir cumprir a meta de detecção subsegundo. Perfil antigo
  5/6/24 não é migrado silenciosamente.
- Estável NORMAL/FAILOVER: heartbeat não lê ASIC repetidamente. Decisão
  de takeover faz recheck completo; transições exigem recibo runtime,
  full preflight, fencing, journal e double-readback. Perfil de monitor
  alterado somente desarmado/lab e sem supervisor, com invalidação durável
  de ambos os recibos antes da publicação. Novo ciclo manual obrigatório.

### Evidência física e implantação servidor-primeiro

OpenWrt x86-64 atualizado; listeners TCP e UDP restritos à .2:18765,
regra separada ax53_control_health_udp permite somente zona ax53ctrl,
origem .1, destino .2; TCP GF3 original preservado. fw4 check PASS,
cache HEALTHY, rota WAN inalterada. Backup real privado no Ubuntu e no
OpenWrt, diretório anterior preservado. AX53 Build16 retornou
GF3 available healthy e stable:NORMAL, monitor já parado. Cliente ARM
temporário com hash conferido: 100/100 HEALTHY, 290 ms totais, média
2,9 ms incluindo shell/exec, relógio /proc/uptime resolução 10 ms.
Consulta Ubuntu LAN .113 -> .2 UDP retornou RC12. Isso não prova isolamento
WAN/NetBird, deadline ARM sob silêncio, cadência completa ou takeover
automático Build17. A revisão do cliente LAN desta rodada não altera o
servidor OpenWrt já implantado. Procedimento e rollback em
openwrt/gateway-failover/README.md e Obsidian.

### Revisão adversarial final — ChatGPT, sem agentes auxiliares

| Achado | Correção e regressão |
|---|---|
| Carrier CPU podia votar down mesmo com UDP saudável | Apenas telemetria; teste carrier=down com HEALTHY e LAN viva |
| Ping usava interface em vez de IP e RC1 genérico era down | FIB direta, origem .2; erro local/rota indevida unknown; teste real de classificação com fixtures |
| Política temporal não invalidava recibos | Remoção durável dos recibos antes de save_policy; CLI recusa autorização antiga até novo ciclo manual |
| Cadência duplicada entre worker e supervisor | Funções comuns fo_sample_period_ms/fo_failure_window_ms; loop supervisor real com clock/worker fixture e overrun |
| Script SSH validava apenas build gate | Aplica também install gate do tracker atual, repete lock e hash antes de sysupgrade |
| Documentação misturava draft HTTP, Build14/16 e evidência atual | Contrato único nesta seção; histórico anterior mantido; gates de imagem e congelamento resetados para candidato 17 |

### Drift-Report Build16 → Build17

| Dimensão | Build16 | Build17 | Evidência residual |
|---|---|---|---|
| Health | GF3 dinâmico HMAC, 7 s | UDP 50 ms, cache TTL 3 s | silêncio/timeout físico ARM |
| Cadência | 5 s, 6 falhas | 500/100 ms, 3 falhas, 200 ms mínimos | supervisor PID1 e cadência sob carga no AX53 |
| Degradação | classificação antiga | laranja, sem takeover | LED físico e falhas reais DNS/DHCP/ISP |
| ASIC | leitura completa em supervisão | estável sem ASIC, transições full preflight | exclusividade de escritores/PHY |
| Failback | 24 x 5 s | 30 s mínimos, ensaio WAN isolado | ciclo real e falha durante retorno |
| Imagem | Build16 instalado e rollback verificado | código candidato, sem .bin | congelamento, build, reextração, recovery B03, D01–D07 |

### Validação e limites

Suite offline integral e teste do supervisor em fixture, sem executar
mutações no hardware. Testes UDP reais x86 loopback: p50 0,430 ms,
máximo 0,572 ms (50), silêncio 50,847 ms; ARM/QEMU p50 7,088 ms,
máximo 7,238 ms (10). Testes CLI cobrem falha intermitente, três sondas
de 7 s sem reset, gap real, takeover rápido, recheck de recuperação,
30 s failback, compensação RC42 e degradação; suíte inclui 164 injeções
ordinais, journal/boot/ownership, DHCP e LED. Supervisor novo usa loop
real com identidade PID1/clock/workers adaptados, não teste físico.
Não confundir revisão individual com revisão por outro agente nem
declarar cobertura física integral. B03, B04, A07/A10–A13/A15/A17 e D01–D07
continuam sujeitos aos critérios físicos. Nenhum flash autorizado nesta rodada.

### Geração e verificação do candidato Build17 (2026-12-08)

Commit local 7878eb6f87072ecbe38adee069e0757d7520ff1a, workspace ax53-final-build17-7878eb6. Build offline RC0, 193,758 s, 40243986 bytes, SHA256 a86bdf80704652d7b6f79ca7f14a94d475e1e0ee1097b19b89801ffac2bb29c7. Reextração independente RC0, quatro marcadores PASS, UBI 40239104/44040192, kernel e driver stock idênticos, manifesto GF UDP e defaults desarmados conferidos. B03 continua aberto: recovery externo não comprovado. Sem flash; Build16 continua instalado.
