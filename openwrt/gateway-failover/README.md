# OpenWrt health service — Build17

This directory contains a staged-only OpenWrt update. Nothing here edits the
active OpenWrt VM, Proxmox, UCI, or firewall unless an operator separately
performs the documented maintenance procedure.

## Contract and trust boundary

- New AX53 clients send a single P byte via UDP to 192.168.250.2:18765 from 192.168.250.1; response is exactly one token:
  `HEALTHY`, `DEGRADED`, `UPSTREAM_DOWN`, `READY`, or `NOT_READY`.
- The persistent native UDP responder only reads the volatile cache. A separate supervised
  health monitor refreshes it once per second from `/proc/uptime`; updates use
  a private temporary file and atomic rename. Cache entries older than 3000 ms,
  from the future, malformed, or missing yield `NOT_READY`.
- The service binds only to the configured control address. The added dedicated UDP
  control-zone rule permits source `192.168.250.1` on the dedicated VLAN99;
  no WAN/LAN forwarding is added. The UDP responder accepts only one P byte from the configured control source and has no mutation endpoint.
- There is deliberately no cryptographic authentication on the new query.
  VLAN99 isolation and source filtering are the trust boundary, not proof of
  peer identity: a compromised device with access to that control network can
  forge a response. The UDP state is never proof of gateway ownership.
  Existing fencing, physical layout/readback, ownership locks, transaction
  journal, and transition verification remain mandatory.
- The old `/cgi-bin/health` GF3/GF2 signed endpoint remains staged temporarily
  for Build16 rollback and server-first migration. It is not used by the new
  AX53 client. Keep its key until the rollback window closes.

`HEALTHY` means required local forwarding/configuration and DNS/DHCP listener readiness are operational;
`UPSTREAM_DOWN` is an ISP/upstream issue and must not start takeover;
`READY` means the isolated primary is ready for a controlled return; `DEGRADED`
means the primary is degraded: keep NORMAL, clear failure samples and show orange WAN LED. NOT_READY remains inconclusive. The native connected UDP socket has a 50ms receive deadline. A single native client exec per query avoids a second persistent daemon on the AX53. Transport failure requires a separate bounded LAN gateway check; a responding LAN is degradation, not gateway death. Only confirmed transport AND independent LAN failure may contribute to consecutive-down confirmation. The CPU-facing eth1 carrier is telemetry, not a decisive PHY signal.
The background monitor uses one bounded ICMP probe to a fixed IP to distinguish
upstream availability and performs no DNS lookup. The UDP responder never runs
that probe and returns the cached result locally, so DNS/Internet is not a
request-time dependency. The temporary GF3 endpoint retains its legacy classifier for Build16 compatibility.
The monitor loads `health-profile.conf`, which records both expected primary
and AX53 fallback DHCP ranges. The primary range must match OpenWrt UCI and
must not overlap the fallback range; missing, malformed, overlapping, or
changed ranges are `NOT_READY`. Build17 currently accepts only reserved ranges
`.100–.249` primary and `.60–.89` fallback on OpenWrt and AX53; the OpenWrt
monitor and AX53 auto preflight both reject another range. Review the profile
against AX53 `platform.conf` before activation. The simple protocol does not
exchange pool metadata; a future range change requires a coordinated software
profile update and requalification. An old Build16 OpenWrt `board.conf` can
retain its schema and continue serving GF3 during server-first rollout.
Staging ships only `health-profile.conf.example`; it intentionally does not
create the active profile. The new endpoint stays `NOT_READY` until the
operator reviews the ranges against AX53 `platform.conf` and copies the example
to `health-profile.conf`.

## Offline staging, validation, and backup

Use a disposable staging root and a private backup directory. Do not point the
staging root at `/`:

```sh
sh openwrt/gateway-failover/prepare-update.sh \
  /path/to/openwrt-staging-root /path/to/private-backup
```

The command:

1. makes one protected, idempotent backup of existing network/firewall,
   control profile/key, service/init, and health-handler files;
2. stages the new monitor and simple endpoint without overwriting UCI or
   `board.conf`;
3. runs shell syntax checks and verifies both new and legacy entrypoints.

The backup may contain network credentials and the legacy control key. Keep it
outside Git and the firmware tree with owner-only access. The script never
restarts a service or changes live configuration.

Before activation, independently review the exact VLAN99 device/address,
uhttpd bind address, firewall source/destination/port, absence of forwarding,
and the existing network/firewall UCI diff. Validate the target with OpenWrt's
own `uci`, `ip`, and `uhttpd` binaries in an isolated maintenance environment.
Do not apply `control-uci.sh` output as a replacement import; merge reviewed
fragments additively and preserve unrelated settings.

## Coordinated update and rollback

1. Confirm independent local recovery and an isolated maintenance window.
   Back up `/etc/config/network`, `/etc/config/firewall`,
   `/etc/ax53-gateway-control/board.conf`,
   `/etc/ax53-gateway-control/health-profile.conf`, the service files, and the
   Build16 control key off the VM.
2. Stage and inspect the package; check that `/cgi-bin/health` still serves
   GF3/TCP for Build16 while the native UDP listener serves only the cache token.
   Compare `health-profile.conf.example` against the current AX53
   `platform.conf`; only after exact range agreement, install it as
   `/etc/ax53-gateway-control/health-profile.conf` mode `0600`. Do not activate
   the simple endpoint before this explicit profile step.
3. Apply the OpenWrt service update first, preserving unrelated settings. Merge the dedicated firewall rule generated by control-uci.sh: allow TCP and UDP 18765 only from 192.168.250.1 in ax53ctrl to 192.168.250.2. Validate the generated firewall and reload during authorized maintenance; no broad LAN/WAN rule. Restart only `ax53-gateway-control` after syntax, bind, and
   firewall validation. Confirm the listener is on `192.168.250.2:18765` and
   unavailable from WAN/LAN/NetBird; do not infer isolation from a successful
   control-VLAN request alone.
4. Only after that service check and the separate AX53 software/build gates,
   update the AX53. The new client uses only UDP; the retained
   signed CGI allows a Build16 AX53 rollback during the compatibility window.
5. For rollback, stop the control service, restore the exact backed-up service
   and UCI files, validate them with OpenWrt tools, then start the previous
   service. If AX53 is already on Build17, restore the compatible service
   before returning the AX53 to Build16. Do not change VLANs, flash firmware,
   or remove the control key as part of this software procedure.

For AX53 Build17 commissioning after disabling the prior policy, select a
bounded policy before the manual lab cycle and authorization:
`ax53-failover set-monitor-policy 1 3 30`. This fixes the recovery sample
interval at 1 s, permits 3–5 consecutive failures with 100 ms suspect cadence
and a minimum confirmation window of 200–400 ms, and requires at least 30
recovery samples/seconds (maximum 3600). Setting this policy durably invalidates
both previous receipts; complete a new lab cycle
and authorization against the exact new runtime. Existing Build16 values such
as interval=5/fail_samples=6 are deliberately not silently migrated.

Deployment on 2026-12-08: OpenWrt GF17 UDP active, TCP GF3 preserved,
with a separate ax53_control_health_udp rule (existing TCP rule untouched).
The real AX53 temporary ARM client returned HEALTHY 100/100 times in 290 ms
(2.9 ms average including process launch). A LAN-originated UDP probe was
rejected (RC12). No AX53 Build17 image has been installed; physical timeout,
WAN/NetBird isolation, automatic transitions and end-to-end client validation
remain open. Actual private rollback archive and procedure are recorded in
Obsidian; do not copy secrets into this repository.

### Native build and cadence

Source: src/gf-health.c. Run scripts/build-gf-health.sh with native gcc
and arm-linux-gnueabi-gcc to generate static x86-64 and ARMv7 soft-float
executables. Verify both binaries and source against gf-health.sha256 before
staging. The pinned firmware toolchain need not cross-compile the binary.
The server is persistent under procd. The client is one native process/socket
per check; no HTTP, CGI, nonce, wget, or additional client daemon. A fresh
source port avoids reusing queued packets from prior checks.

The existing interval=1 configuration represents the 1s recovery sample
period; in NORMAL the automatic policy targets 500ms, in SUSPECT with
consecutive-down samples 100ms. Three failed samples must span at least
200ms; the final full preflight and fresh recheck are separate from this
detection window. Recovery remains 30s. Transport timeout and LAN
reachability confirmation are separate (50ms UDP + bounded 100ms LAN ping).
Degraded/ISP-down never authorize takeover; degraded cannot authorize return.
These are scheduler targets, not measurements on physical AX53.
