CC = gcc
CFLAGS = -Wall -Wextra -pedantic
LDFLAGS = -lcrypto
PYTHON ?= python3
NODE ?= node

TARGET = bin/md5-fix
SRCS = src/md5-fix.c

STOCK ?= stock_decrypted.bin
BUILD_NO := $(shell test -f BUILD && tr -d '[:space:]' < BUILD || echo 1)
FIRMWARE_OUTPUT ?= work/Archer-AX53-ManagedSwitch-build-$(BUILD_NO).bin

.PHONY: all setup tools clean test test-firmware test-md5-fix test-managed-switch-spa firmware

all: $(TARGET)

setup:
	$(PYTHON) -m pip install -r requirements.txt

$(TARGET): $(SRCS)
	mkdir -p bin
	$(CC) $(CFLAGS) $(SRCS) -o $(TARGET) $(LDFLAGS)

# Local/offline validation only. No CI workflow is created by this branch.
test: test-firmware

test-managed-switch-spa:
	$(NODE) scripts/test-managed-switch-spa.mjs

test-firmware:
	sha256sum -c openwrt/gateway-failover/gf-health.sha256
	$(PYTHON) scripts/test-gf-health-udp.py
	for f in apply-mods.sh mods/011-devssh.sh mods/020-managed-switch.sh scripts/stamp-switch-build.sh scripts/test-stock-network-profile.sh; do bash -n "$$f" || exit 1; done
	python3 -m py_compile scripts/patch-managed-switch-menu.py scripts/patch-gateway-vendor-guards.py scripts/build-metrics.py
	$(NODE) --input-type=module --check < src/web/ManagedSwitchPage-AX.js
	$(NODE) scripts/test-managed-switch-spa.mjs
	sh -n mods/011-devssh-files/etc/init.d/devssh
	sh -n mods/020-managed-switch-files/usr/sbin/ax53-switch
	sh -n mods/020-managed-switch-files/etc/init.d/managed-switch
	sh -n mods/020-managed-switch-files/etc/hotplug.d/switch/99-managed-switch
	sh -n scripts/test-managed-switch.sh
	command -v lua5.1 >/dev/null
	sh scripts/test-managed-switch.sh
	sh -n mods/020-managed-switch-files/usr/sbin/ax53-failover
	sh -n mods/020-managed-switch-files/etc/init.d/gateway-failover
	for f in mods/020-managed-switch-files/usr/lib/gateway-failover/*.sh mods/020-managed-switch-files/usr/lib/gateway-failover/board-adapter mods/020-managed-switch-files/usr/lib/gateway-failover/qualified-platform scripts/test-gateway-transition.sh; do sh -n "$$f" || exit 1; done
	sh scripts/test-gateway-failover.sh
	sh scripts/test-gateway-transition.sh
	sh scripts/test-gateway-boot-identity.sh
	sh scripts/test-disarmed-boot.sh
	sh scripts/test-ax53-boot-reconcile.sh
	sh scripts/test-control-autostart.sh
	sh scripts/test-controller-queue.sh
	sh scripts/test-build17-supervisor.sh
	bash scripts/test-wan-dhcp-reconciliation.sh
	sh scripts/test-wan-runtime-state.sh
	sh scripts/test-led-record-contract.sh
	sh scripts/test-owned-daemon.sh
	bash scripts/test-transaction-profile.sh
	bash scripts/test-commission-profile.sh
	sh scripts/test-gateway-journal.sh
	sh scripts/test-vendor-guard.sh
	bash scripts/test-rtl-ownership.sh
	sh scripts/test-fallback-reset-recovery.sh
	sh scripts/test-offload-policy.sh
	sh scripts/test-offload-ecm.sh
	sh -n scripts/collect-ecm-qualification.sh
	sh -n scripts/ecm-isolated-lab.sh
	bash scripts/test-offload-boot.sh
	bash scripts/test-native-l3-boot.sh
	bash scripts/test-wan-led-bridge.sh
	for f in mods/020-managed-switch-files/usr/lib/gateway-failover/board-qualification mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-readback mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-ownership mods/020-managed-switch-files/usr/lib/gateway-failover/rtl-getter-probe openwrt/gateway-failover/*.sh openwrt/gateway-failover/*.cgi openwrt/gateway-failover/ax53-gateway-control.init scripts/test-gateway-control.sh scripts/test-build17-healthcheck.sh; do sh -n "$$f" || exit 1; done
	bash scripts/test-gateway-control.sh
	bash scripts/test-gateway-health-cgi.sh
	bash scripts/test-build17-healthcheck.sh
	bash scripts/test-health-auth-failures.sh
	sh scripts/test-openwrt-control-runtime.sh
	bash scripts/test-network-profile.sh
	sh scripts/test-primary-probe.sh
	sh scripts/test-rtl-getters.sh
	sh -n scripts/collect-rtl-vlan-inventory.sh
	$(PYTHON) scripts/test-rtl-vlan-inventory.py
	$(PYTHON) scripts/test-rtl-port-map.py
	$(PYTHON) scripts/test-rtl-vlan-batch.py
	$(PYTHON) scripts/test-rtl-snapshot.py
	$(PYTHON) scripts/test-plan-rtl-vid1.py
	sh scripts/test-vid1-transition.sh
	sh scripts/test-vid1-platform.sh
	sh -n scripts/test-build15-performance-reliability.sh
	sh scripts/test-build15-performance-reliability.sh
	sh -n scripts/test-build16-asic-critical-path.sh
	sh scripts/test-build16-asic-critical-path.sh
	$(PYTHON) scripts/test-build-gate.py
	$(PYTHON) scripts/test-build-input-manifest.py
	$(PYTHON) scripts/test-build-context.py
	bash scripts/test-build-stamp.sh
	$(PYTHON) scripts/test-build-make-recipe.py
	$(PYTHON) scripts/test-prepare-final-build.py
	$(PYTHON) scripts/test-native-candidate-contract.py
	$(PYTHON) scripts/test-release-evidence.py
	$(PYTHON) scripts/test-ecm-benchmark-report.py
	$(PYTHON) scripts/test-ecm-evidence-kit.py
	$(PYTHON) scripts/test-package-timeout.py
	sh scripts/test-timeout-contract.sh timeout
	bash -n scripts/prepare-arm-timeout.sh
	$(PYTHON) scripts/test-extract-timeout-source.py

test-md5-fix: $(TARGET)
	$(PYTHON) scripts/test-md5-fix.py $(TARGET)

check-build-gate:
	$(PYTHON) scripts/check-build-gate.py CHECKLIST.md

.PHONY: check-build-gate
firmware: check-build-gate test-md5-fix test-firmware
	$(PYTHON) scripts/check-build-gate.py CHECKLIST.md
	@bash -o pipefail -c 'set -e; \
		BUILD_NO="$$(tr -d "[:space:]" < BUILD)"; \
		case "$$BUILD_NO" in ""|*[!0-9]*) echo "Error: BUILD must contain a positive integer" >&2; exit 1;; esac; \
		test "$$BUILD_NO" -ge 1 || { echo "Error: BUILD must be >= 1" >&2; exit 1; }; \
		test "$$BUILD_NO" = "$(BUILD_NO)" || { echo "Error: BUILD changed after make parsed it" >&2; exit 1; }; \
		test -f "$(STOCK)" || { echo "Error: stock image not found: $(STOCK)" >&2; exit 1; }; \
		test "$(BUILD_WORKSPACE_CONFIRMED)" = 1 || { echo "Use a disposable private checkout; set BUILD_WORKSPACE_CONFIRMED=1 only after verifying it" >&2; exit 1; }; \
		test -n "$$DEVSSH_AUTHORIZED_KEY_FILE" && test -f "$$DEVSSH_AUTHORIZED_KEY_FILE" || { echo "Operator public key required" >&2; exit 1; }; \
		test ! -e "$(FIRMWARE_OUTPUT)" && test ! -L "$(FIRMWARE_OUTPUT)" || { echo "Refusing to replace an existing firmware image" >&2; exit 1; }; \
		test -n "$$BUILD_CONTEXT_FILE" && test -n "$$BUILD_SOURCE_ARCHIVE" && test -n "$$BUILD_TOOLCHAIN_IMAGE_ID" || { echo "Frozen build context, source archive and immutable toolchain ID required" >&2; exit 1; }; \
		BUILD_METADATA="$$(mktemp)"; \
		trap "rm -f -- \"$$BUILD_METADATA\"" EXIT; \
		$(PYTHON) scripts/build-context.py verify --context "$$BUILD_CONTEXT_FILE" --archive "$$BUILD_SOURCE_ARCHIVE" --stock "$(STOCK)" --public-key "$$DEVSSH_AUTHORIZED_KEY_FILE" --timeout-receipt "$$BUILD_TIMEOUT_RECEIPT" --image-id "$$BUILD_TOOLCHAIN_IMAGE_ID" --build-number "$$BUILD_NO" --workspace . > "$$BUILD_METADATA"; \
		for value in "$$BUILD_TIMEOUT_RECEIPT" "$$BUILD_TIMEOUT_BINARY" "$$BUILD_TIMEOUT_SOURCE" "$$BUILD_TIMEOUT_LICENSE" "$$BUILD_TIMEOUT_REPORT"; do test -n "$$value" || { echo "Qualified ARM timeout inputs required" >&2; exit 1; }; done; \
		timeout_artifact() { $(PYTHON) scripts/package-timeout.py "$$@" --receipt "$$BUILD_TIMEOUT_RECEIPT" --binary "$$BUILD_TIMEOUT_BINARY" --source "$$BUILD_TIMEOUT_SOURCE" --license "$$BUILD_TIMEOUT_LICENSE" --report "$$BUILD_TIMEOUT_REPORT"; }; \
		timeout_artifact verify; \
		mkdir -p "$(dir $(FIRMWARE_OUTPUT))"; \
		echo "=== Managed Switch Build $$BUILD_NO ==="; \
		echo "=== [1/6] Unpacking stock firmware ==="; \
		rm -rf rootfs tmp-ubi; \
		bash 01-unpack-ubi.sh "$(STOCK)" 2>&1; \
		echo "=== [2/6] Applying SSH + managed-switch modifications ==="; \
		ROOTFS_DIR=rootfs bash apply-mods.sh 2>&1; \
		timeout_artifact stage --rootfs rootfs; \
		echo "=== [3/6] Stamping build identity ==="; \
		bash scripts/stamp-switch-build.sh stamp rootfs "$$BUILD_NO" "$$BUILD_METADATA"; \
		STAMPED_VERSION="$$(sed -n "s/^soft_ver://p" rootfs/etc/partition_config/soft-version | head -n1)"; \
		case "$$STAMPED_VERSION" in *"-switch mod Build $$BUILD_NO") : ;; *) echo "Error: unexpected stamped version: $$STAMPED_VERSION" >&2; exit 1;; esac; \
		echo "=== [4/6] Verifying modified rootfs ==="; \
		test -x rootfs/etc/init.d/devssh || { echo "Error: devssh missing" >&2; exit 1; }; \
		test -x rootfs/usr/sbin/ax53-switch || { echo "Error: ax53-switch missing" >&2; exit 1; }; \
		test -x rootfs/etc/init.d/managed-switch || { echo "Error: managed-switch init missing" >&2; exit 1; }; \
		test -x rootfs/etc/hotplug.d/switch/99-managed-switch || { echo "Error: managed-switch hotplug missing" >&2; exit 1; }; \
		test -f rootfs/usr/lib/lua/luci/controller/admin/managed_switch.lua || { echo "Error: managed-switch LuCI controller missing" >&2; exit 1; }; \
		grep -Fq "controller._index(dispatch)" rootfs/usr/lib/lua/luci/controller/admin/managed_switch.lua || { echo "Error: stock TP-Link controller transport missing" >&2; exit 1; }; \
		test -f rootfs/www/webpages/js/ManagedSwitchPage-AX.js.gz || { echo "Error: managed-switch stock-context SPA module missing" >&2; exit 1; }; \
		test ! -e rootfs/www/webpages/managed-switch.html || { echo "Error: broken legacy standalone page still packaged" >&2; exit 1; }; \
		grep -Fq "update-store-DQkZxaRI.js" <(gzip -dc rootfs/www/webpages/js/ManagedSwitchPage-AX.js.gz) || { echo "Error: managed-switch SPA module does not use stock update-store" >&2; exit 1; }; \
		grep -Fq "api.request(API" <(gzip -dc rootfs/www/webpages/js/ManagedSwitchPage-AX.js.gz) || { echo "Error: managed-switch SPA module does not use stock API request" >&2; exit 1; }; \
		if grep -Fq "fetch(" <(gzip -dc rootfs/www/webpages/js/ManagedSwitchPage-AX.js.gz); then echo "Error: managed-switch SPA module bypasses stock request transport" >&2; exit 1; fi; \
		grep -Fq "__AX53_MANAGED_SWITCH_NATIVE_MENU_V6__" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: native managed-switch menu marker missing" >&2; exit 1; }; \
		grep -Fq "name:\"managedSwitch\",path:\"managedSwitch\"" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: managed-switch route is not registered in stock route table" >&2; exit 1; }; \
		grep -Fq "ManagedSwitchPage-AX.js?v=" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: managed-switch SPA module route import missing" >&2; exit 1; }; \
		grep -Fq "ManagedSwitchRoute" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: managed-switch route lifecycle wrapper missing" >&2; exit 1; }; \
		grep -Fq "findIndex((e=>\"iptvAdv\"===e.key))" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: managed-switch menu is not anchored to stock iptvAdv node" >&2; exit 1; }; \
		grep -Fq "{key:\"managedSwitch\",text:\"Switch / VLAN\"}" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: native managed-switch menu node missing" >&2; exit 1; }; \
		grep -Fq "return ax53ManagedSwitchMenu(n),n" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: native modeMenu integration missing" >&2; exit 1; }; \
		grep -Fq "return H.getExcludedMenu(s.value,e)" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz) || { echo "Error: stock visible-menu filter was not preserved" >&2; exit 1; }; \
		if grep -Eq "MutationObserver|cloneNode\\(|leafIptv|rowFor|__AX53_MANAGED_SWITCH_MENU__" <(gzip -dc rootfs/www/webpages/js/index-D26yCMJF.js.gz); then echo "Error: retired DOM-cloning menu injector remains" >&2; exit 1; fi; \
		grep -Fxq "enabled=0" rootfs/etc/managed-switch/default.conf || { echo "Error: managed-switch must ship disabled" >&2; exit 1; }; \
		grep -Fxq "wan_vid=4094" rootfs/etc/managed-switch/default.conf || { echo "Error: stock-compatible WAN VID missing" >&2; exit 1; }; \
		grep -Fxq "lan_vid=2" rootfs/etc/managed-switch/default.conf || { echo "Error: stock-compatible LAN VID missing" >&2; exit 1; }; \
		echo "=== [5/6] Repacking firmware ==="; \
		bash 02-repack-ubi.sh "$(FIRMWARE_OUTPUT)" 2>&1; \
		test -s "$(FIRMWARE_OUTPUT)" || { echo "Error: firmware output missing/empty" >&2; exit 1; }; \
		echo "=== [6/6] Firmware ready ==="; \
		ls -lh "$(FIRMWARE_OUTPUT)"; \
		echo "Build: $$BUILD_NO"; \
		echo "Version: $$STAMPED_VERSION"; \
		echo "Output: $(FIRMWARE_OUTPUT)"; \
		bash scripts/stamp-switch-build.sh advance "$$BUILD_NO"'

tools:
	$(MAKE) -C vendor/mtd-utils CFLAGS="-O2 -g -include sys/sysmacros.h"
	$(MAKE) -C vendor/squashfs
	$(MAKE) -C vendor/squashfs4

clean:
	rm -f $(TARGET)
	$(MAKE) -C vendor/mtd-utils clean
	$(MAKE) -C vendor/squashfs clean
	$(MAKE) -C vendor/squashfs4 clean
