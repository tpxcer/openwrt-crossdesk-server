#!/bin/sh
set -eu

# Standalone installer/upgrader/uninstaller for OpenWrt systems (aarch64 / x86_64)
# (useful when opkg/apk feeds are offline or mismatched, e.g. custom firmware).

ACTION="${1:-install}"
PURGE=0
if [ "${2:-}" = "--purge" ] || [ "${1:-}" = "--purge" ]; then
	PURGE=1
fi
INSTALL_LUCI=1
if [ "${CROSSDESK_NO_LUCI:-0}" = "1" ]; then
	INSTALL_LUCI=0
fi

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"

is_true() {
	case "${1:-}" in
		1|on|true|yes|enabled) return 0 ;;
		*) return 1 ;;
	esac
}

require_root() {
	if [ "$(id -u)" -ne 0 ]; then
		echo "ERROR: please run as root" >&2
		exit 1
	fi
}

check_binary_arch() {
	bin_path="${BASE_DIR}/bin/crossdesk_server"
	[ -s "$bin_path" ] || return 0
	if command -v hexdump >/dev/null 2>&1; then
		magic_hex="$(dd if="$bin_path" bs=1 count=4 2>/dev/null | hexdump -v -e '1/1 "%02x"' || true)"
		emach_hex="$(dd if="$bin_path" bs=1 skip=18 count=2 2>/dev/null | hexdump -v -e '1/1 "%02x"' || true)"
	elif command -v od >/dev/null 2>&1; then
		magic_hex="$(dd if="$bin_path" bs=1 count=4 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n' || true)"
		emach_hex="$(dd if="$bin_path" bs=1 skip=18 count=2 2>/dev/null | od -An -tx1 | tr -d ' \t\r\n' || true)"
	else
		return 0
	fi
	if [ "$magic_hex" != "7f454c46" ]; then
		echo "ERROR: ${bin_path} is not a valid ELF executable" >&2
		exit 1
	fi
	if [ "$emach_hex" != "$EXPECTED_EMACH_HEX" ]; then
		echo "ERROR: archive binary e_machine=${emach_hex} does not match host ${HOST_ARCH} (expected ${EXPECTED_EMACH_HEX})" >&2
		exit 1
	fi
}

check_arch_and_pkg_conflict() {
	arch="$(uname -m)"
	case "$arch" in
		aarch64|arm64)
			HOST_ARCH="aarch64"
			expected_ld="/lib/ld-musl-aarch64.so.1"
			EXPECTED_EMACH_HEX="b700"
			;;
		x86_64|amd64)
			HOST_ARCH="x86_64"
			expected_ld="/lib/ld-musl-x86_64.so.1"
			EXPECTED_EMACH_HEX="3e00"
			;;
		*)
			echo "ERROR: unsupported architecture '${arch}' (expected aarch64 or x86_64)" >&2
			exit 1
			;;
	esac
	if [ ! -e "$expected_ld" ]; then
		echo "ERROR: ${expected_ld} not found; musl runtime required" >&2
		exit 1
	fi
	check_binary_arch
	if command -v apk >/dev/null 2>&1 && apk info -e crossdesk-server >/dev/null 2>&1; then
		echo "ERROR: 'crossdesk-server' is already managed by apk; use apk instead" >&2
		exit 1
	fi
	if command -v opkg >/dev/null 2>&1 && opkg status crossdesk-server 2>/dev/null | grep -q "Status: install"; then
		echo "ERROR: 'crossdesk-server' is already managed by opkg; use opkg instead" >&2
		exit 1
	fi
}

preflight_files() {
	for req in \
		"${BASE_DIR}/bin/crossdesk_server" \
		"${BASE_DIR}/share/admin/index.html" \
		"${BASE_DIR}/share/generate-certs.sh" \
		"${BASE_DIR}/share/crossdesk-ip-sync.sh" \
		"${BASE_DIR}/etc/crossdesk.config" \
		"${BASE_DIR}/etc/crossdesk.init" \
		"${BASE_DIR}/etc/crossdesk.hotplug"; do
		if [ ! -s "$req" ]; then
			echo "ERROR: missing required package file: ${req}" >&2
			exit 1
		fi
	done
}

is_service_running() {
	if command -v ubus >/dev/null 2>&1 && command -v jsonfilter >/dev/null 2>&1; then
		svc_json="$(ubus call service list '{"name":"crossdesk"}' 2>/dev/null || true)"
		if [ -n "$svc_json" ] && [ "$svc_json" != "{}" ]; then
			srv_r="$(printf '%s' "$svc_json" | jsonfilter -e '@.crossdesk.instances.server.running' 2>/dev/null || true)"
			turn_r="$(printf '%s' "$svc_json" | jsonfilter -e '@.crossdesk.instances.coturn.running' 2>/dev/null || true)"
			if [ "$srv_r" = "true" ] || [ "$turn_r" = "true" ]; then
				return 0
			fi
		fi
		return 1
	fi
	if command -v pgrep >/dev/null 2>&1 && pgrep -x crossdesk_server >/dev/null 2>&1; then
		return 0
	fi
	return 1
}

clean_cron_entries() {
	cron_file="/etc/crontabs/root"
	if [ -f "$cron_file" ] && grep -q -F '# openwrt-crossdesk-server' "$cron_file" 2>/dev/null; then
		tmp_cron="${cron_file}.tmp.$$"
		old_umask="$(umask)"
		umask 077
		rc=0
		grep -v -F '# openwrt-crossdesk-server' "$cron_file" > "$tmp_cron" 2>/dev/null || rc=$?
		if [ "$rc" -le 1 ]; then
			chmod 0600 "$tmp_cron" 2>/dev/null || true
			mv -f "$tmp_cron" "$cron_file"
			if [ -x /etc/init.d/cron ]; then
				/etc/init.d/cron reload >/dev/null 2>&1 || /etc/init.d/cron restart >/dev/null 2>&1 || true
			fi
		else
			rm -f "$tmp_cron"
		fi
		umask "$old_umask"
	fi
}

install_files() {
	require_root
	preflight_files
	check_arch_and_pkg_conflict

	for cmd in openssl curl jsonfilter; do
		if ! command -v "$cmd" >/dev/null 2>&1; then
			echo "WARNING: '${cmd}' not found; install it before using features that require it" >&2
		fi
	done

	was_running=0
	if is_service_running; then
		was_running=1
	fi
	is_upgrade=0
	if [ -x /usr/bin/crossdesk_server ] || [ -f /etc/init.d/crossdesk ]; then
		is_upgrade=1
	fi

	mkdir -p /usr/bin /usr/share/crossdesk /etc/config /etc/init.d /etc/hotplug.d/iface

	# Stage admin web directory alongside old one before atomic swap
	rm -rf /usr/share/crossdesk/admin.new
	mkdir -p /usr/share/crossdesk/admin.new
	cp -R "${BASE_DIR}/share/admin/." /usr/share/crossdesk/admin.new/

	cp "${BASE_DIR}/bin/crossdesk_server" /usr/bin/crossdesk_server.new
	chmod 0755 /usr/bin/crossdesk_server.new

	if [ "$was_running" -eq 1 ] && [ -x /etc/init.d/crossdesk ]; then
		/etc/init.d/crossdesk stop >/dev/null 2>&1 || true
	fi

	mv -f /usr/bin/crossdesk_server.new /usr/bin/crossdesk_server
	rm -rf /usr/share/crossdesk/admin.old
	if [ -d /usr/share/crossdesk/admin ]; then
		mv /usr/share/crossdesk/admin /usr/share/crossdesk/admin.old
	fi
	mv /usr/share/crossdesk/admin.new /usr/share/crossdesk/admin
	rm -rf /usr/share/crossdesk/admin.old

	cp "${BASE_DIR}/share/generate-certs.sh" /usr/share/crossdesk/generate-certs.sh
	cp "${BASE_DIR}/share/crossdesk-ip-sync.sh" /usr/share/crossdesk/crossdesk-ip-sync.sh
	chmod 0755 /usr/share/crossdesk/generate-certs.sh /usr/share/crossdesk/crossdesk-ip-sync.sh

	cp "${BASE_DIR}/etc/crossdesk.init" /etc/init.d/crossdesk
	chmod 0755 /etc/init.d/crossdesk

	cp "${BASE_DIR}/etc/crossdesk.hotplug" /etc/hotplug.d/iface/90-crossdesk
	chmod 0755 /etc/hotplug.d/iface/90-crossdesk

	if [ "$INSTALL_LUCI" -eq 1 ] && [ -d "${BASE_DIR}/luci" ] && [ -d /usr/share/luci/menu.d ]; then
		mkdir -p /usr/share/luci/menu.d /usr/share/rpcd/acl.d /usr/libexec/rpcd /www/luci-static/resources/view
		cp "${BASE_DIR}/luci/menu.d/luci-app-crossdesk-server.json" /usr/share/luci/menu.d/
		cp "${BASE_DIR}/luci/acl.d/luci-app-crossdesk-server.json" /usr/share/rpcd/acl.d/
		cp "${BASE_DIR}/luci/rpcd/luci.crossdesk" /usr/libexec/rpcd/luci.crossdesk
		chmod 0755 /usr/libexec/rpcd/luci.crossdesk
		cp "${BASE_DIR}/luci/view/crossdesk-server.js" /www/luci-static/resources/view/
		rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
		/etc/init.d/rpcd restart >/dev/null 2>&1 || /etc/init.d/rpcd reload >/dev/null 2>&1 || true
		echo "Installed LuCI interface (Services -> CrossDesk)"
	fi

	if [ ! -f /etc/config/crossdesk ]; then
		cp "${BASE_DIR}/etc/crossdesk.config" /etc/config/crossdesk
		chmod 0600 /etc/config/crossdesk
		echo "Installed default config at /etc/config/crossdesk"
	else
		echo "Preserved existing /etc/config/crossdesk"
	fi

	if [ "$is_upgrade" -eq 0 ]; then
		/etc/init.d/crossdesk enable >/dev/null 2>&1 || true
	fi

	if ! command -v turnserver >/dev/null 2>&1; then
		echo "WARNING: 'turnserver' not found; install 'coturn' from your OpenWrt telephony feed or set crossdesk.coturn.enabled='0'" >&2
	fi

	enabled="$(uci -q get crossdesk.main.enabled 2>/dev/null || true)"
	if [ "$was_running" -eq 1 ] && is_true "$enabled"; then
		/etc/init.d/crossdesk start
	elif [ "$is_upgrade" -eq 0 ] && is_true "$enabled"; then
		/etc/init.d/crossdesk start
	else
		echo "Install complete. Edit /etc/config/crossdesk, set enabled='1', then run: /etc/init.d/crossdesk start"
	fi
}

uninstall_files() {
	require_root
	if command -v apk >/dev/null 2>&1 && apk info -e crossdesk-server >/dev/null 2>&1; then
		echo "ERROR: 'crossdesk-server' is managed by apk; run 'apk del luci-app-crossdesk-server crossdesk-server'" >&2
		exit 1
	fi
	if command -v opkg >/dev/null 2>&1 && opkg status crossdesk-server 2>/dev/null | grep -q "Status: install"; then
		echo "ERROR: 'crossdesk-server' is managed by opkg; run 'opkg remove luci-app-crossdesk-server crossdesk-server'" >&2
		exit 1
	fi

	if [ -x /etc/init.d/crossdesk ]; then
		/etc/init.d/crossdesk stop >/dev/null 2>&1 || true
		/etc/init.d/crossdesk disable >/dev/null 2>&1 || true
	fi
	clean_cron_entries

	rm -f /usr/bin/crossdesk_server \
		/etc/init.d/crossdesk \
		/etc/hotplug.d/iface/90-crossdesk \
		/usr/share/luci/menu.d/luci-app-crossdesk-server.json \
		/usr/share/rpcd/acl.d/luci-app-crossdesk-server.json \
		/usr/libexec/rpcd/luci.crossdesk \
		/www/luci-static/resources/view/crossdesk-server.js
	rm -rf /usr/share/crossdesk /var/run/crossdesk /tmp/luci-indexcache* /tmp/luci-modulecache
	/etc/init.d/rpcd restart >/dev/null 2>&1 || /etc/init.d/rpcd reload >/dev/null 2>&1 || true

	if [ "$PURGE" -eq 1 ]; then
		rm -f /etc/config/crossdesk
		echo "Removed binaries, scripts, and /etc/config/crossdesk."
		echo "Persistent data/log directories (e.g. /opt/crossdesk) were NOT deleted automatically."
	else
		echo "Uninstalled binaries and service scripts; preserved /etc/config/crossdesk and persistent data."
	fi
}

case "$ACTION" in
	install|upgrade)
		install_files
		;;
	uninstall|remove)
		uninstall_files
		;;
	*)
		echo "Usage: $0 [install|upgrade|uninstall [--purge]]" >&2
		exit 1
		;;
esac
