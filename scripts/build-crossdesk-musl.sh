#!/bin/sh
set -eu

# Compile crossdesk_server on Alpine Linux (musl) for aarch64 or x86_64 with static libs
# so it runs across OpenWrt 23.05 / 24.10 / 25.12 with only musl libc.

RAW_ARCH="${TARGET_ARCH:-$(uname -m)}"
case "$RAW_ARCH" in
	aarch64|arm64)
		TARGET_ARCH="aarch64"
		EXPECTED_FILE_GLOB="*ELF 64-bit LSB*ARM aarch64*"
		EXPECTED_INTERP="/lib/ld-musl-aarch64.so.1"
		ALPINE_LIBC_SONAME="libc.musl-aarch64.so.1"
		;;
	x86_64|amd64)
		TARGET_ARCH="x86_64"
		EXPECTED_FILE_GLOB="*ELF 64-bit LSB*x86-64*"
		EXPECTED_INTERP="/lib/ld-musl-x86_64.so.1"
		ALPINE_LIBC_SONAME="libc.musl-x86_64.so.1"
		;;
	*)
		echo "ERROR: Unsupported TARGET_ARCH '${RAW_ARCH}' (supported: aarch64, x86_64)" >&2
		exit 1
		;;
esac

UPSTREAM_TAG="${UPSTREAM_TAG:-v1.1.42}"
PATCH_DIR="${PATCH_DIR:-$(cd "$(dirname "$0")/.." && pwd)/package/crossdesk-server/patches}"
OUT_DIR="${OUT_DIR:-$(cd "$(dirname "$0")/.." && pwd)/dist/${TARGET_ARCH}-musl}"
WORK_DIR="${WORK_DIR:-/tmp/crossdesk-musl-build-${TARGET_ARCH}}"

ASIO_TAG="asio-1-32-0"
ASIO_SHA256="f1b94b80eeb00bb63a3c8cef5047d4e409df4d8a3fe502305976965827d95672"
JSON_VER="3.11.3"
JSON_SHA256="0d8ef5af7f9794e3263480193c491549b2ba6cc74bb018906202ada498a79406"
SPDLOG_VER="1.14.1"
SPDLOG_SHA256="1586508029a7d0670dfcb2d97575dcdc242d3868a259742b69f100801ab4e16b"
WEBSOCKETPP_VER="0.8.2"
WEBSOCKETPP_SHA256="6ce889d85ecdc2d8fa07408d6787e7352510750daa66b5ad44aacb47bea76755"

verify_sha256() {
	file_path="$1"
	expected="$2"
	[ -n "$expected" ] || return 0
	actual="$(sha256sum "$file_path" | awk '{print $1}')"
	if [ "$actual" != "$expected" ]; then
		echo "ERROR: SHA256 mismatch for ${file_path}: expected ${expected}, got ${actual}" >&2
		exit 1
	fi
}

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR" "$OUT_DIR"

if command -v apk >/dev/null 2>&1; then
	apk add --no-cache \
		build-base cmake curl tar patch perl linux-headers \
		openssl openssl-dev openssl-libs-static \
		sqlite-dev sqlite-static binutils file patchelf
fi

echo "==> Checking OpenSSL CLI & Argon2id KDF support..."
openssl version
if ! printf '' | openssl kdf -keylen 16 -kdfopt pass:test -kdfopt salt:1234567890abcdef -kdfopt memcost:19456 -kdfopt iter:2 -kdfopt lanes:1 -kdfopt threads:1 ARGON2ID >/dev/null 2>&1; then
	echo "ERROR: OpenSSL ARGON2ID KDF check failed (OpenSSL >= 3.2 required)" >&2
	exit 1
fi

SRC_TAR="${WORK_DIR}/crossdesk-${UPSTREAM_TAG}.tar.gz"
SRC_DIR="${WORK_DIR}/crossdesk-src"
mkdir -p "$SRC_DIR"

echo "==> Fetching upstream crossdesk-server (${UPSTREAM_TAG})..."
curl -fsSL "https://github.com/kunkundi/crossdesk-server/archive/refs/tags/${UPSTREAM_TAG}.tar.gz" -o "$SRC_TAR"
if [ "$UPSTREAM_TAG" = "v1.1.42" ]; then
	verify_sha256 "$SRC_TAR" "86ea3f63fb354e0951e6fe910e1a653806c6dc57ff2e7deb3f0920cc60ef1f4d"
fi
tar -xzf "$SRC_TAR" -C "$SRC_DIR" --strip-components=1

if [ -d "$PATCH_DIR" ]; then
	for p in "$PATCH_DIR"/*.patch; do
		[ -f "$p" ] || continue
		echo "==> Applying patch: $(basename "$p")"
		patch -d "$SRC_DIR" -p1 --fuzz=0 < "$p"
	done
fi

DEPS_DIR="${WORK_DIR}/deps"
DEPS_PREFIX="${WORK_DIR}/deps-prefix"
mkdir -p "$DEPS_DIR" "$DEPS_PREFIX/include" "$DEPS_PREFIX/lib"

echo "==> Fetching dependencies matching upstream xmake.lua..."
curl -fsSL "https://github.com/chriskohlhoff/asio/archive/refs/tags/${ASIO_TAG}.tar.gz" -o "${DEPS_DIR}/asio.tar.gz"
verify_sha256 "${DEPS_DIR}/asio.tar.gz" "$ASIO_SHA256"
mkdir -p "${DEPS_DIR}/asio"
tar -xzf "${DEPS_DIR}/asio.tar.gz" -C "${DEPS_DIR}/asio" --strip-components=1
cp -R "${DEPS_DIR}/asio/asio/include/"* "$DEPS_PREFIX/include/"

curl -fsSL "https://github.com/nlohmann/json/archive/refs/tags/v${JSON_VER}.tar.gz" -o "${DEPS_DIR}/json.tar.gz"
verify_sha256 "${DEPS_DIR}/json.tar.gz" "$JSON_SHA256"
mkdir -p "${DEPS_DIR}/json"
tar -xzf "${DEPS_DIR}/json.tar.gz" -C "${DEPS_DIR}/json" --strip-components=1
cp -R "${DEPS_DIR}/json/include/"* "$DEPS_PREFIX/include/"

curl -fsSL "https://github.com/zaphoyd/websocketpp/archive/refs/tags/${WEBSOCKETPP_VER}.tar.gz" -o "${DEPS_DIR}/websocketpp.tar.gz"
verify_sha256 "${DEPS_DIR}/websocketpp.tar.gz" "$WEBSOCKETPP_SHA256"
mkdir -p "${DEPS_DIR}/websocketpp"
tar -xzf "${DEPS_DIR}/websocketpp.tar.gz" -C "${DEPS_DIR}/websocketpp" --strip-components=1
cp -R "${DEPS_DIR}/websocketpp/websocketpp" "$DEPS_PREFIX/include/"

echo "==> Building static spdlog ${SPDLOG_VER}..."
curl -fsSL "https://github.com/gabime/spdlog/archive/refs/tags/v${SPDLOG_VER}.tar.gz" -o "${DEPS_DIR}/spdlog.tar.gz"
verify_sha256 "${DEPS_DIR}/spdlog.tar.gz" "$SPDLOG_SHA256"
mkdir -p "${DEPS_DIR}/spdlog"
tar -xzf "${DEPS_DIR}/spdlog.tar.gz" -C "${DEPS_DIR}/spdlog" --strip-components=1
cmake -S "${DEPS_DIR}/spdlog" -B "${DEPS_DIR}/spdlog-build" \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX="$DEPS_PREFIX" \
	-DBUILD_SHARED_LIBS=OFF \
	-DSPDLOG_BUILD_SHARED=OFF \
	-DSPDLOG_BUILD_EXAMPLE=OFF \
	-DSPDLOG_BUILD_TESTS=OFF
cmake --build "${DEPS_DIR}/spdlog-build" -j"$(nproc)"
cmake --install "${DEPS_DIR}/spdlog-build"

SAN_VER="$(printf '%s' "$UPSTREAM_TAG" | sed 's/[^a-zA-Z0-9.+_-]/_/g')"
CXX="${CXX:-g++}"
OBJ_DIR="${WORK_DIR}/obj"
mkdir -p "$OBJ_DIR"

CXXFLAGS="-std=c++17 -O2 -DNDEBUG -fPIC -pthread \
	-DASIO_STANDALONE -DASIO_HAS_STD_TYPE_TRAITS \
	-DASIO_HAS_STD_SHARED_PTR -DASIO_HAS_STD_ADDRESSOF -DASIO_HAS_STD_ATOMIC \
	-DASIO_HAS_STD_CHRONO -DASIO_HAS_CSTDINT -DASIO_HAS_STD_ARRAY \
	-DASIO_HAS_STD_SYSTEM_ERROR -D_WEBSOCKETPP_CPP11_STL_ -DSIGNAL_LOGGER \
	-DSPDLOG_COMPILED_LIB -DCROSSDESK_SERVER_VERSION=\"${SAN_VER}\" \
	-I${DEPS_PREFIX}/include \
	-I${SRC_DIR}/src \
	-I${SRC_DIR}/src/common \
	-I${SRC_DIR}/src/log \
	-I${SRC_DIR}/src/device_db_manager \
	-I${SRC_DIR}/src/notification \
	-I${SRC_DIR}/src/admin"

SRCS="
src/main.cpp
src/log/log.cpp
src/transmission_manager.cpp
src/signal_negotiation.cpp
src/device_login.cpp
src/device_auth_limiter.cpp
src/turn_credentials.cpp
src/ice_server_config_issuer.cpp
src/session_recovery.cpp
src/presence_manager.cpp
src/signal_server.cpp
src/resource_monitor.cpp
"
for f in \
	"$SRC_DIR"/src/device_db_manager/*.cpp \
	"$SRC_DIR"/src/notification/*.cpp \
	"$SRC_DIR"/src/admin/*.cpp; do
	[ -f "$f" ] || continue
	rel="${f#${SRC_DIR}/}"
	SRCS="$SRCS $rel"
done

OBJS=""
echo "==> Compiling crossdesk_server sources..."
for rel in $SRCS; do
	obj="${OBJ_DIR}/$(printf '%s' "$rel" | tr '/' '_').o"
	echo "  CXX $rel"
	# shellcheck disable=SC2086
	$CXX $CXXFLAGS -c "${SRC_DIR}/${rel}" -o "$obj"
	OBJS="$OBJS $obj"
done

echo "==> Linking static-deps musl binary..."
# Link spdlog, sqlite3, openssl, libstdc++, and libgcc statically so only musl libc is required.
# shellcheck disable=SC2086
$CXX $OBJS \
	-L"${DEPS_PREFIX}/lib" -L"${DEPS_PREFIX}/lib64" \
	-Wl,-Bstatic -lspdlog -lsqlite3 -lssl -lcrypto \
	-Wl,-Bdynamic -pthread -static-libstdc++ -static-libgcc \
	-o "${OUT_DIR}/crossdesk_server"

# OpenWrt's musl package provides libc.so (and /lib/ld-musl-<arch>.so.1 -> libc.so),
# whereas Alpine links DT_NEEDED as libc.musl-<arch>.so.1. Align SONAME for OpenWrt SDK.
if readelf -d "${OUT_DIR}/crossdesk_server" | grep -qF "${ALPINE_LIBC_SONAME}"; then
	patchelf --replace-needed "${ALPINE_LIBC_SONAME}" libc.so "${OUT_DIR}/crossdesk_server"
fi

strip --strip-unneeded "${OUT_DIR}/crossdesk_server"
chmod 0755 "${OUT_DIR}/crossdesk_server"

rm -rf "${OUT_DIR}/admin"
cp -R "${SRC_DIR}/src/admin/web" "${OUT_DIR}/admin"

echo "==> Verifying binary ELF architecture, interpreter, and DT_NEEDED allowlist..."
FILE_OUT="$(file "${OUT_DIR}/crossdesk_server")"
echo "$FILE_OUT"
# shellcheck disable=SC2254
case "$FILE_OUT" in
	$EXPECTED_FILE_GLOB) ;;
	*)
		echo "ERROR: Unexpected binary format for ${TARGET_ARCH}: ${FILE_OUT}" >&2
		exit 1
		;;
esac

INTERP="$(readelf -l "${OUT_DIR}/crossdesk_server" | sed -n 's/.*Requesting program interpreter: \(.*\)]/\1/p')"
echo "ELF interpreter: ${INTERP}"
if [ "$INTERP" != "$EXPECTED_INTERP" ]; then
	echo "ERROR: Unexpected ELF interpreter '${INTERP}' (expected ${EXPECTED_INTERP})" >&2
	exit 1
fi

readelf -d "${OUT_DIR}/crossdesk_server"
NEEDED="$(readelf -d "${OUT_DIR}/crossdesk_server" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')"
for lib in $NEEDED; do
	case "$lib" in
		libc.so) ;;
		*)
			echo "ERROR: Disallowed dynamic dependency: ${lib}" >&2
			exit 1
			;;
	esac
done

echo "==> Running stripped musl runtime smoke test (${TARGET_ARCH})..."
SMOKE_DIR="${WORK_DIR}/smoke"
mkdir -p "${SMOKE_DIR}/db" "${SMOKE_DIR}/certs" "${SMOKE_DIR}/log"
SMOKE_OUT="$(CROSSDESK_DATA_DIR="$SMOKE_DIR" CROSSDESK_LOG_DIR="${SMOKE_DIR}/log" "${OUT_DIR}/crossdesk_server" invalid_port 2>&1 || true)"
printf '%s\n' "$SMOKE_OUT"
case "$SMOKE_OUT" in
	*"Invalid port"*) ;;
	*)
		echo "ERROR: Stripped binary smoke test failed for ${TARGET_ARCH}" >&2
		exit 1
		;;
esac
rm -rf "$SMOKE_DIR"

echo "==> Build & verification succeeded: ${OUT_DIR}/crossdesk_server"
