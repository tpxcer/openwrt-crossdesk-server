#!/bin/sh
set -eu

# Validate POSIX/BusyBox ash compatibility of all shell scripts and dry-run
# the upstream source patch against crossdesk-server with --fuzz=0.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OFFLINE=0
UPSTREAM_TAG="${UPSTREAM_TAG:-v1.1.42}"

if [ "${1:-}" = "--offline" ]; then
	OFFLINE=1
fi

OPENWRT_SCRIPTS="
install.sh
package/crossdesk-server/files/crossdesk.init
package/crossdesk-server/files/crossdesk.hotplug
package/crossdesk-server/files/crossdesk-ip-sync.sh
package/crossdesk-server/files/generate-certs.sh
package/luci-app-crossdesk-server/root/usr/libexec/rpcd/luci.crossdesk
scripts/install-standalone.sh
"

ALL_SCRIPTS="$OPENWRT_SCRIPTS
scripts/build-crossdesk-musl.sh
tests/validate-scripts.sh
"

echo "==> Checking JSON and LuCI JS syntax..."
if command -v python3 >/dev/null 2>&1; then
	for jf in \
		package/luci-app-crossdesk-server/root/usr/share/luci/menu.d/luci-app-crossdesk-server.json \
		package/luci-app-crossdesk-server/root/usr/share/rpcd/acl.d/luci-app-crossdesk-server.json; do
		python3 -m json.tool "${ROOT_DIR}/${jf}" >/dev/null
		echo "  OK JSON: ${jf}"
	done
fi
if command -v node >/dev/null 2>&1; then
	node --check "${ROOT_DIR}/package/luci-app-crossdesk-server/root/www/luci-static/resources/view/crossdesk-server.js"
	echo "  OK JS:   package/luci-app-crossdesk-server/root/www/luci-static/resources/view/crossdesk-server.js"
fi

echo "==> Checking POSIX shell syntax (sh -n)..."
for rel in $ALL_SCRIPTS; do
	path="${ROOT_DIR}/${rel}"
	sh -n "$path"
	if command -v dash >/dev/null 2>&1; then
		dash -n "$path"
	fi
	echo "  OK: ${rel}"
done

echo "==> Checking OpenWrt scripts for bash-only constructs..."
for rel in $OPENWRT_SCRIPTS; do
	path="${ROOT_DIR}/${rel}"
	stripped="$(sed '/^[[:space:]]*#/d; s/\[install|upgrade|uninstall \[--purge\]\]//g; s/@\.Answer\[@\.type=1\]\.data//g' "$path")"
	if printf '%s\n' "$stripped" | grep -n -E '(\[\[|\]\]|\$\{!|^[[:space:]]*function[[:space:]]|^[[:space:]]*(declare|typeset)[[:space:]]|local[[:space:]]+-|<<<|&>|^[[:space:]]*source[[:space:]])' | grep -v -F '[[:space:]' >/dev/null 2>&1; then
		printf '%s\n' "$stripped" | grep -n -E '(\[\[|\]\]|\$\{!|^[[:space:]]*function[[:space:]]|^[[:space:]]*(declare|typeset)[[:space:]]|local[[:space:]]+-|<<<|&>|^[[:space:]]*source[[:space:]])' | grep -v -F '[[:space:]'
		echo "ERROR: bashism detected in ${rel}" >&2
		exit 1
	fi
	echo "  OK (no bashisms): ${rel}"
done

if [ "$OFFLINE" -eq 1 ]; then
	echo "==> Skipping upstream patch dry-run (--offline)"
	exit 0
fi

if ! command -v curl >/dev/null 2>&1 || ! command -v patch >/dev/null 2>&1; then
	echo "WARNING: curl or patch not found; skipping upstream patch dry-run"
	exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

echo "==> Testing 001-support-custom-paths-env.patch against upstream ${UPSTREAM_TAG} (--fuzz=0)..."
mkdir -p "${TMP_DIR}/src"
curl -fsSL "https://raw.githubusercontent.com/kunkundi/crossdesk-server/${UPSTREAM_TAG}/src/main.cpp" \
	-o "${TMP_DIR}/src/main.cpp"
curl -fsSL "https://raw.githubusercontent.com/kunkundi/crossdesk-server/${UPSTREAM_TAG}/src/signal_server.cpp" \
	-o "${TMP_DIR}/src/signal_server.cpp"

patch -d "$TMP_DIR" -p1 --dry-run --fuzz=0 < "${ROOT_DIR}/package/crossdesk-server/patches/001-support-custom-paths-env.patch"
echo "==> Patch dry-run passed cleanly!"
