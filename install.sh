#!/bin/sh
set -eu

# One-line installer / upgrader / uninstaller for openwrt-crossdesk-server
# Compatible with OpenWrt 23.05 / 24.10 (opkg) and 25.12+ (apk),
# on both aarch64 (arm64) and x86_64 (amd64).

REPO="${CROSSDESK_REPO:-tpxcer/openwrt-crossdesk-server}"
VERSION="${CROSSDESK_VERSION:-}"
METHOD="${CROSSDESK_METHOD:-auto}"
INSTALL_LUCI=1
if [ "${CROSSDESK_NO_LUCI:-0}" = "1" ]; then
	INSTALL_LUCI=0
fi
ACTION="install"
PURGE=0
LOCAL_DIR=""
FETCHED_ASSET_PATH=""

usage() {
	cat <<'EOF'
Usage: install.sh [OPTIONS]

Options:
  --version <tag>       Release tag to install (default: latest release)
  --method <mode>       auto | apk | opkg | standalone (default: auto)
  --no-luci             Skip installing luci-app-crossdesk-server
  --local-dir <dir>     Install from a local verified release directory
  --repo <owner/repo>   GitHub repository (default: tpxcer/openwrt-crossdesk-server)
  --uninstall           Uninstall crossdesk-server and luci-app-crossdesk-server
  --purge               Used with --uninstall to also remove config and CrossDesk data
  -h, --help            Show this help message
EOF
}

log() {
	printf '[crossdesk-install] %s\n' "$*" >&2
}

warn() {
	printf '[crossdesk-install] WARNING: %s\n' "$*" >&2
}

die() {
	printf '[crossdesk-install] ERROR: %s\n' "$*" >&2
	exit 1
}

is_true() {
	case "${1:-}" in
		1|on|true|yes|enabled) return 0 ;;
		*) return 1 ;;
	esac
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--version)
			[ "$#" -ge 2 ] || die "--version requires an argument"
			VERSION="$2"
			shift 2
			;;
		--method)
			[ "$#" -ge 2 ] || die "--method requires an argument"
			METHOD="$2"
			shift 2
			;;
		--no-luci)
			INSTALL_LUCI=0
			shift
			;;
		--local-dir)
			[ "$#" -ge 2 ] || die "--local-dir requires an argument"
			LOCAL_DIR="$2"
			shift 2
			;;
		--repo)
			[ "$#" -ge 2 ] || die "--repo requires an argument"
			REPO="$2"
			shift 2
			;;
		--uninstall)
			ACTION="uninstall"
			shift
			;;
		--purge)
			PURGE=1
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			die "Unknown argument: $1 (use --help for usage)"
			;;
	esac
done

case "$METHOD" in
	auto|apk|opkg|standalone) ;;
	*) die "Invalid --method '${METHOD}' (expected: auto, apk, opkg, standalone)" ;;
esac

if [ -n "$VERSION" ] && [ -n "$LOCAL_DIR" ]; then
	die "Cannot combine --version with --local-dir"
fi

if [ -n "$VERSION" ]; then
	case "$VERSION" in
		*[!A-Za-z0-9._-]*|*..*|/*)
			die "Invalid --version '${VERSION}'"
			;;
	esac
fi

case "$REPO" in
	*/*) ;;
	*) die "Invalid --repo '${REPO}' (expected owner/repo)" ;;
esac

if [ "$(id -u)" -ne 0 ]; then
	die "Please run as root"
fi

detect_arch() {
	raw="$(uname -m)"
	case "$raw" in
		aarch64|arm64)
			ARCH="aarch64"
			PKG_ARCH_APK="aarch64_generic"
			PKG_ARCH_IPK="aarch64_generic"
			EXPECTED_LD="/lib/ld-musl-aarch64.so.1"
			;;
		x86_64|amd64)
			ARCH="x86_64"
			PKG_ARCH_APK="x86_64"
			PKG_ARCH_IPK="x86_64"
			EXPECTED_LD="/lib/ld-musl-x86_64.so.1"
			;;
		*)
			die "Unsupported CPU architecture '${raw}' (supported: aarch64, x86_64)"
			;;
	esac
}

detect_method() {
	if [ "$METHOD" != "auto" ]; then
		return 0
	fi
	if command -v apk >/dev/null 2>&1 && { [ -d /lib/apk/db ] || [ -d /etc/apk ]; }; then
		METHOD="apk"
	elif command -v opkg >/dev/null 2>&1; then
		METHOD="opkg"
	else
		METHOD="standalone"
	fi
}

download_file() {
	url="$1"
	dest="$2"
	if command -v curl >/dev/null 2>&1; then
		curl -fsSL --retry 2 --connect-timeout 15 -o "$dest" "$url"
	elif command -v wget >/dev/null 2>&1; then
		wget -q -O "$dest" "$url"
	else
		die "Neither 'curl' nor 'wget' found; cannot download ${url}"
	fi
}

resolve_latest_tag() {
	if [ -n "$VERSION" ]; then
		return 0
	fi
	latest_url="https://github.com/${REPO}/releases/latest"
	api_url="https://api.github.com/repos/${REPO}/releases/latest"
	resolved=""

	if command -v curl >/dev/null 2>&1; then
		eff="$(curl -fsSL -o /dev/null -w '%{url_effective}' --connect-timeout 15 "$latest_url" 2>/dev/null || true)"
		case "$eff" in
			*/releases/tag/*)
				resolved="${eff##*/releases/tag/}"
				resolved="${resolved%%\?*}"
				resolved="${resolved%%\#*}"
				;;
		esac
	fi

	if [ -z "$resolved" ]; then
		tmp_json="${WORK_DIR}/latest.json"
		if download_file "$api_url" "$tmp_json" 2>/dev/null; then
			if command -v jsonfilter >/dev/null 2>&1; then
				resolved="$(jsonfilter -i "$tmp_json" -e '@.tag_name' 2>/dev/null || true)"
			fi
			if [ -z "$resolved" ]; then
				resolved="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$tmp_json" | head -n 1)"
			fi
			rm -f "$tmp_json"
		fi
	fi

	[ -n "$resolved" ] || die "Failed to determine latest release tag from ${REPO}. Specify --version <tag>."
	case "$resolved" in
		*[!A-Za-z0-9._-]*|*..*|/*)
			die "Unexpected tag name '${resolved}'"
			;;
	esac
	VERSION="$resolved"
}

find_sum_entry() {
	sums_file="$1"
	prefix="$2"
	suffix="$3"
	awk -v pfx="$prefix" -v sfx="$suffix" '
		NF == 2 {
			h = $1
			f = $2
			sub(/^\*/, "", f)
			if (h ~ /^[0-9a-fA-F]{64}$/ &&
			    index(f, "/") == 0 &&
			    index(f, "..") == 0 &&
			    index(f, pfx) == 1 &&
			    length(f) > length(pfx) + length(sfx) &&
			    substr(f, length(f) - length(sfx) + 1) == sfx) {
				print h " " f
				exit
			}
		}
	' "$sums_file"
}

verify_sha256_file() {
	file_path="$1"
	expected="$2"
	command -v sha256sum >/dev/null 2>&1 || die "'sha256sum' is required for package verification"
	actual="$(sha256sum "$file_path" | awk '{print $1}')"
	if [ "$actual" != "$expected" ]; then
		die "SHA256 mismatch for $(basename "$file_path"): expected ${expected}, got ${actual}"
	fi
	log "Verified SHA256: $(basename "$file_path")"
}

fetch_and_verify_asset() {
	sums_file="$1"
	prefix="$2"
	suffix="$3"
	FETCHED_ASSET_PATH=""

	entry="$(find_sum_entry "$sums_file" "$prefix" "$suffix")"
	[ -n "$entry" ] || return 1
	expected_hash="${entry%% *}"
	asset_name="${entry#* }"

	if [ -n "$LOCAL_DIR" ]; then
		[ -s "${LOCAL_DIR}/${asset_name}" ] || die "Missing local asset: ${LOCAL_DIR}/${asset_name}"
		cp "${LOCAL_DIR}/${asset_name}" "${WORK_DIR}/${asset_name}"
	else
		url="https://github.com/${REPO}/releases/download/${VERSION}/${asset_name}"
		log "Downloading ${asset_name}..."
		download_file "$url" "${WORK_DIR}/${asset_name}"
	fi
	verify_sha256_file "${WORK_DIR}/${asset_name}" "$expected_hash"
	FETCHED_ASSET_PATH="${WORK_DIR}/${asset_name}"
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
			log "Cleaned managed CrossDesk cron entries"
		else
			rm -f "$tmp_cron"
			warn "Failed to filter ${cron_file}; left unchanged"
		fi
		umask "$old_umask"
	fi
}

refresh_luci() {
	rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
	if [ -x /etc/init.d/rpcd ]; then
		/etc/init.d/rpcd restart >/dev/null 2>&1 || /etc/init.d/rpcd reload >/dev/null 2>&1 || true
	fi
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

purge_crossdesk_data() {
	raw_data_dir="$1"
	raw_log_dir="$2"

	if [ -d "$raw_data_dir" ]; then
		real_data_dir="$(cd "$raw_data_dir" 2>/dev/null && pwd -P || true)"
		case "$real_data_dir" in
			""|"/"|"/bin"|"/dev"|"/etc"|"/lib"|"/lib64"|"/mnt"|"/opt"|"/overlay"|"/proc"|"/rom"|"/root"|"/run"|"/sbin"|"/sys"|"/tmp"|"/usr"|"/var"|"/www")
				warn "Refusing to purge protected directory '${real_data_dir}'; delete CrossDesk data manually"
				;;
			*)
				base_name="$(basename "$real_data_dir")"
				if [ "$base_name" = "crossdesk" ] || [ -f "${real_data_dir}/db/devices.db" ] || [ -f "${real_data_dir}/certs/api.crossdesk.cn_bundle.crt" ]; then
					rm -rf "${real_data_dir}/db" "${real_data_dir}/certs" "${real_data_dir}/log"
					rmdir "$real_data_dir" 2>/dev/null || true
					log "Purged CrossDesk data under ${real_data_dir}"
				else
					warn "Skipping data_dir '${real_data_dir}' (does not look like a dedicated CrossDesk directory)"
				fi
				;;
		esac
	fi

	if [ -n "$raw_log_dir" ] && [ -d "$raw_log_dir" ]; then
		real_log_dir="$(cd "$raw_log_dir" 2>/dev/null && pwd -P || true)"
		case "$real_log_dir" in
			*/crossdesk/log|*/crossdesk-log)
				rm -rf "$real_log_dir"
				;;
		esac
	fi
}

do_uninstall() {
	data_dir="$(uci -q get crossdesk.main.data_dir 2>/dev/null || printf '/opt/crossdesk')"
	log_dir="$(uci -q get crossdesk.main.log_dir 2>/dev/null || printf "${data_dir}/log")"

	log "Stopping and disabling crossdesk service..."
	if [ -x /etc/init.d/crossdesk ]; then
		/etc/init.d/crossdesk stop >/dev/null 2>&1 || true
		/etc/init.d/crossdesk disable >/dev/null 2>&1 || true
	fi
	clean_cron_entries

	if command -v apk >/dev/null 2>&1 && apk info -e crossdesk-server >/dev/null 2>&1; then
		if apk info -e luci-app-crossdesk-server >/dev/null 2>&1; then
			apk del --no-cache luci-app-crossdesk-server
		fi
		apk del --no-cache crossdesk-server
	elif command -v opkg >/dev/null 2>&1 && opkg status crossdesk-server 2>/dev/null | grep -q 'Status: install'; then
		if opkg status luci-app-crossdesk-server 2>/dev/null | grep -q 'Status: install'; then
			opkg remove luci-app-crossdesk-server
		fi
		opkg remove crossdesk-server
	else
		rm -f /usr/bin/crossdesk_server \
			/etc/init.d/crossdesk \
			/etc/hotplug.d/iface/90-crossdesk \
			/usr/share/luci/menu.d/luci-app-crossdesk-server.json \
			/usr/share/rpcd/acl.d/luci-app-crossdesk-server.json \
			/usr/libexec/rpcd/luci.crossdesk \
			/www/luci-static/resources/view/crossdesk-server.js
		rm -rf /usr/share/crossdesk /var/run/crossdesk
	fi

	refresh_luci

	if [ "$PURGE" -eq 1 ]; then
		rm -f /etc/config/crossdesk
		log "Removed /etc/config/crossdesk"
		purge_crossdesk_data "$data_dir" "$log_dir"
	elif [ -f /etc/config/crossdesk ]; then
		log "Uninstall complete (preserved /etc/config/crossdesk and persistent data)."
	else
		log "Uninstall complete (package manager removed unmodified /etc/config/crossdesk; persistent data kept)."
	fi
}

install_apk() {
	sums_file="$1"
	fetch_and_verify_asset "$sums_file" "crossdesk-server-" "_${PKG_ARCH_APK}.apk" \
		|| die "Could not find ${PKG_ARCH_APK} core .apk in SHA256SUMS"
	core_apk="$FETCHED_ASSET_PATH"

	pkgs="$core_apk"
	need_deps="ca-bundle openssl-util curl jsonfilter"
	if [ "$INSTALL_LUCI" -eq 1 ]; then
		fetch_and_verify_asset "$sums_file" "luci-app-crossdesk-server-" "_all.apk" \
			|| die "Could not find luci-app-crossdesk-server _all.apk in SHA256SUMS"
		luci_apk="$FETCHED_ASSET_PATH"
		pkgs="$pkgs $luci_apk"
		need_deps="$need_deps luci-base"
	fi

	# Prefer offline install when dependencies are already present (does not touch /etc/apk/repositories.d/*).
	# shellcheck disable=SC2086
	if apk --repositories-file /dev/null --no-cache add --allow-untrusted --simulate $pkgs >/dev/null 2>&1; then
		log "Installing verified packages via apk (offline dependency check passed)..."
		# shellcheck disable=SC2086
		apk --repositories-file /dev/null --no-cache add --allow-untrusted $pkgs
		return 0
	fi

	missing_deps=""
	for dep in $need_deps; do
		if ! apk info -e "$dep" >/dev/null 2>&1; then
			missing_deps="$missing_deps $dep"
		fi
	done

	if [ -n "$missing_deps" ]; then
		log "Installing missing signed prerequisites from configured repositories:${missing_deps}"
		# Keep signature verification enabled for repository dependencies; never pass --allow-untrusted here.
		# shellcheck disable=SC2086
		if ! apk add --simulate $missing_deps >/dev/null 2>&1; then
			apk update || true
		fi
		# shellcheck disable=SC2086
		if ! apk add $missing_deps; then
			die "Failed to install prerequisites (${missing_deps}). Fix repositories or retry with --method standalone"
		fi
	fi

	# Now install the SHA256-verified local CrossDesk packages offline.
	# shellcheck disable=SC2086
	if apk --repositories-file /dev/null --no-cache add --allow-untrusted --simulate $pkgs >/dev/null 2>&1; then
		# shellcheck disable=SC2086
		apk --repositories-file /dev/null --no-cache add --allow-untrusted $pkgs
	else
		die "apk dependency check still failed after installing prerequisites; retry with --method standalone"
	fi
}

install_opkg() {
	sums_file="$1"
	fetch_and_verify_asset "$sums_file" "crossdesk-server_" "_${PKG_ARCH_IPK}.ipk" \
		|| die "Could not find ${PKG_ARCH_IPK} core .ipk in SHA256SUMS"
	core_ipk="$FETCHED_ASSET_PATH"

	pkgs="$core_ipk"
	need_deps="ca-bundle openssl-util curl jsonfilter"
	if [ "$INSTALL_LUCI" -eq 1 ]; then
		fetch_and_verify_asset "$sums_file" "luci-app-crossdesk-server_" "_all.ipk" \
			|| die "Could not find luci-app-crossdesk-server _all.ipk in SHA256SUMS"
		luci_ipk="$FETCHED_ASSET_PATH"
		pkgs="$pkgs $luci_ipk"
		need_deps="$need_deps luci-base"
	fi

	missing_deps=""
	for dep in $need_deps; do
		if ! opkg status "$dep" 2>/dev/null | grep -q 'Status: install'; then
			missing_deps="$missing_deps $dep"
		fi
	done
	if [ -n "$missing_deps" ]; then
		log "Installing missing opkg dependencies:${missing_deps}"
		opkg update
		# shellcheck disable=SC2086
		opkg install $missing_deps
	fi

	# shellcheck disable=SC2086
	opkg install $pkgs
}

install_standalone() {
	sums_file="$1"
	fetch_and_verify_asset "$sums_file" "crossdesk-server-" "-openwrt-${ARCH}-standalone.tar.gz" \
		|| die "Could not find ${ARCH} standalone tarball in SHA256SUMS"
	tarball="$FETCHED_ASSET_PATH"

	extract_dir="${WORK_DIR}/standalone"
	mkdir -p "$extract_dir"
	tar -xzf "$tarball" -C "$extract_dir"
	inner_dir="$(find "$extract_dir" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
	[ -n "$inner_dir" ] && [ -x "${inner_dir}/install.sh" ] || die "Invalid standalone archive layout"

	if [ "$INSTALL_LUCI" -eq 0 ]; then
		CROSSDESK_NO_LUCI=1
	else
		CROSSDESK_NO_LUCI=0
	fi
	export CROSSDESK_NO_LUCI

	if [ -x /usr/bin/crossdesk_server ]; then
		sh "${inner_dir}/install.sh" upgrade
	else
		sh "${inner_dir}/install.sh" install
	fi
}

detect_arch
if [ ! -e "$EXPECTED_LD" ]; then
	die "Expected musl loader ${EXPECTED_LD} not found on this host"
fi

if [ "$ACTION" = "uninstall" ]; then
	do_uninstall
	exit 0
fi

detect_method

WORK_DIR="$(mktemp -d /tmp/crossdesk-install.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT INT TERM

SUMS_FILE="${WORK_DIR}/SHA256SUMS"
if [ -n "$LOCAL_DIR" ]; then
	[ -d "$LOCAL_DIR" ] || die "Local directory does not exist: ${LOCAL_DIR}"
	[ -s "${LOCAL_DIR}/SHA256SUMS" ] || die "Missing SHA256SUMS in --local-dir ${LOCAL_DIR}"
	log "Using verified packages from --local-dir ${LOCAL_DIR} (method=${METHOD}, arch=${ARCH})..."
	cp "${LOCAL_DIR}/SHA256SUMS" "$SUMS_FILE"
else
	resolve_latest_tag
	log "Installing CrossDesk Server (${VERSION}, arch=${ARCH}, method=${METHOD})..."
	SUMS_URL="https://github.com/${REPO}/releases/download/${VERSION}/SHA256SUMS"
	download_file "$SUMS_URL" "$SUMS_FILE"
fi

was_running=0
if is_service_running; then
	was_running=1
fi
was_enabled=0
enabled_val="$(uci -q get crossdesk.main.enabled 2>/dev/null || true)"
if is_true "$enabled_val"; then
	was_enabled=1
fi

case "$METHOD" in
	apk) install_apk "$SUMS_FILE" ;;
	opkg) install_opkg "$SUMS_FILE" ;;
	standalone) install_standalone "$SUMS_FILE" ;;
esac

refresh_luci

now_enabled=0
enabled_after="$(uci -q get crossdesk.main.enabled 2>/dev/null || true)"
if is_true "$enabled_after"; then
	now_enabled=1
fi

if [ "$was_running" -eq 1 ] && [ "$now_enabled" -eq 1 ] && [ -x /etc/init.d/crossdesk ]; then
	log "Restarting crossdesk service to apply upgraded binaries..."
	/etc/init.d/crossdesk restart
fi

printf '\n' >&2
log "CrossDesk Server installation finished!"
if ! command -v turnserver >/dev/null 2>&1; then
	printf '  - Note: turnserver (coturn) is not installed yet.\n' >&2
	printf '    Install coturn for local STUN/TURN relay, or disable crossdesk.coturn.enabled.\n' >&2
fi
if [ "$was_running" -eq 1 ] && [ "$now_enabled" -eq 1 ]; then
	printf '  - Service restarted with your existing /etc/config/crossdesk preserved.\n' >&2
elif [ "$was_enabled" -eq 1 ]; then
	printf '  - Upgrade completed (service remained stopped as before; start via /etc/init.d/crossdesk start).\n' >&2
else
	printf '  - Open LuCI -> Services -> CrossDesk Server to configure and enable the service.\n' >&2
	printf '  - Recommended: pair with MiniGate (https://github.com/tpxcer/minigate) for DDNS + wildcard HTTPS certs.\n' >&2
fi
