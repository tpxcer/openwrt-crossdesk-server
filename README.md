# openwrt-crossdesk-server

面向 **ARM64（aarch64）OpenWrt 家庭软路由** 的 [`kunkundi/crossdesk-server`](https://github.com/kunkundi/crossdesk-server) 原生服务软件包，集成 `procd` 守护、`uci` 配置、`coturn` 自动联动与参数探测、动态公网 IP 同步以及 `firewall4`/`firewall3` 防火墙自动放行。

---

## 核心特性与 OpenWrt 适配

1. **纯 musl 静态依赖编译**
   - 上游 `v1.1.42` 密码校验（Argon2id）强依赖 OpenSSL 3.2+，且官方 Release 基于 Ubuntu glibc 构建。
   - 本项目通过 `scripts/build-crossdesk-musl.sh` 在 Alpine musl (`aarch64`) 环境将 `openssl3`、`sqlite3`、`spdlog`、`libstdc++`、`libgcc` 静态编译进 `crossdesk_server`，仅动态链接 `ld-musl-aarch64.so.1`，兼容 OpenWrt 23.05 / 24.10 / 25.12。
   - 同时保留管理后台静态页（`src/admin/web`）安装至 `/usr/share/crossdesk/admin`。

2. **解决 `/var` 为 tmpfs 重启丢数据问题**
   - 通过补丁 `package/crossdesk-server/patches/001-support-custom-paths-env.patch` 增加 `CROSSDESK_DATA_DIR`、`CROSSDESK_LOG_DIR`、`CROSSDESK_TLS_CERT_FILE`、`CROSSDESK_TLS_KEY_FILE` 环境变量支持。
   - 默认数据目录 `/opt/crossdesk`（证书 `/opt/crossdesk/certs`、数据库 `/opt/crossdesk/db/crossdesk-server.db`），默认日志目录 `/opt/crossdesk/log`（保留 **14 天**，重启后仍可查日志）。
   - 默认调整路由器友好参数：`max_connections=512`、`max_handshakes=32`、`offline_retention_days=90`。

3. **Coturn 联动与老版本参数兼容**
   - OpenWrt 官方软件源中的 `coturn`（例如 `4.6.2-r1`）不支持新版 `--stateless-nonce-secret`、`--cli=false`、`--log-min-level` 等选项。
   - `/etc/init.d/crossdesk` 启动前会探测 `turnserver --help`，仅附加当前版本支持的命令行参数。
   - 首次启动自动通过 `openssl rand -hex 32` 生成并持久化 `coturn.auth_secret`（及支持的 `stateless_nonce_secret`），确保信令服务与 `turnserver` 共用同一密钥。

4. **主路由 / 旁路由动态公网 IP 适配**
   - 主路由（`external_ip_mode='iface'`）：通过 `/etc/hotplug.d/iface/90-crossdesk` 监听 `wan` 口事件自动更新。
   - 旁路由（`external_ip_mode='dns'` 或 `'http'`）：可通过定时任务调用 `/usr/share/crossdesk/crossdesk-ip-sync.sh --sync`，经 DoH 或外部 IP 接口探测公网 IPv4（避开局域网分离 DNS / FakeIP）。
   - 当填写了 DDNS 域名 `public_host` 时，公网 IP 变更仅平滑重载 `coturn`，**不重启 `crossdesk_server` 信令进程**。

5. **双证书模式**
   - `selfsigned`：自动调用兼容 BusyBox `ash` 的 `generate-certs.sh` 生成带多 IP / 域名 SAN 的自签根证书与服务器证书链。
   - `custom`：直接对接已有 ACME / Let's Encrypt 证书文件（例如 `fullchain.pem` 与 `key.pem`），支持原生 mtime 轮询热重载，且会以受限权限副本供给降权运行的 `turnserver`，不改动原证书目录权限。

6. **防火墙与 `procd` 双实例守护**
   - `procd` 统一托管 `server` 与 `coturn` 两个实例，支持崩溃自动拉起与 `nofile` 限制设置。
   - 通过 `procd` firewall data 自动放行 `wan`（可配置）入站规则：
     - `9099/tcp`（信令 WSS / `/stats` / `/admin`）
     - `3478/tcp` + `3478/udp`（STUN / TURN）
     - `50000-60000/udp`（TURN 媒体中继端口段）

---

## 目录结构

```text
openwrt-crossdesk-server/
├── package/crossdesk-server/
│   ├── Makefile
│   ├── patches/001-support-custom-paths-env.patch
│   └── files/
│       ├── crossdesk.config        # /etc/config/crossdesk
│       ├── crossdesk.init          # /etc/init.d/crossdesk
│       ├── crossdesk.hotplug       # /etc/hotplug.d/iface/90-crossdesk
│       ├── crossdesk-ip-sync.sh    # 公网 IP 检测与 coturn 平滑重载
│       └── generate-certs.sh       # BusyBox ash 兼容 SAN 证书生成脚本
├── scripts/
│   ├── build-crossdesk-musl.sh     # aarch64 musl 静态依赖编译脚本
│   └── install-standalone.sh       # 独立便携包安装/升级/卸载脚本
├── tests/
│   └── validate-scripts.sh         # POSIX/ash 语法、bashism 与补丁验证
├── .github/workflows/build-openwrt.yml
└── README.md
```

---

## 安装方法

在 GitHub Actions 构建或 Release 中会产出三类资产：
1. `crossdesk-server-*.apk`（适用于 **OpenWrt 25.12+**）
2. `crossdesk-server_*_aarch64_generic.ipk`（适用于 **OpenWrt 23.05 / 24.10**）
3. `crossdesk-server-v*-openwrt-aarch64-standalone.tar.gz`（适用于软件源受限或定制固件）

### 方式 A：OpenWrt 25.12+（`apk`）

```sh
# 1. 确保已安装基础依赖与 coturn（如官方源可用）
apk update
apk add ca-bundle openssl-util coturn

# 2. 安装本地 apk 包（包含核心服务与 LuCI 网页管理界面；若为无签名本地包需加 --allow-untrusted）
apk add --allow-untrusted ./crossdesk-server-*.apk ./luci-app-crossdesk-server-*.apk
```

### 方式 B：OpenWrt 23.05 / 24.10（`opkg`）

```sh
opkg update
opkg install ca-bundle openssl-util coturn
opkg install ./crossdesk-server_*_aarch64_generic.ipk ./luci-app-crossdesk-server_*_all.ipk
```

安装 `luci-app-crossdesk-server` 后，刷新路由器网页后台即可在左侧 **「服务 → CrossDesk 服务器」** 查看运行状态、同步公网 IP、管理证书和保存配置。

### 方式 C：独立部署压缩包（`standalone.tar.gz`）

适合第三方定制固件或 APK/OPKG 源不匹配的场景：

```sh
tar -xzf crossdesk-server-v1.1.42-openwrt-aarch64-standalone.tar.gz
cd crossdesk-server-v1.1.42-openwrt-aarch64-standalone
./install.sh install
```

> 若系统尚未安装 `turnserver`（`coturn`），请先从匹配固件版本与架构的 OpenWrt `telephony` 源安装 `coturn`，或在 `/etc/config/crossdesk` 中将 `crossdesk.coturn.enabled` 设为 `0`。

---

## 配置说明（`/etc/config/crossdesk`）

### 常用 UCI 配置项

| 节 / 选项 | 默认值 | 说明 |
|---|---|---|
| `main.enabled` | `0` | 服务总开关，配置完成后改为 `1` |
| `main.data_dir` | `/opt/crossdesk` | 持久化数据目录（含 `certs/` 与 `db/`） |
| `main.log_dir` | `/opt/crossdesk/log` | 持久化日志目录（保留 `14` 天） |
| `main.server_port` | `9099` | WSS 信令、`/stats` 与 `/admin` 端口 |
| `main.admin_username` / `admin_password` | 空 | 两者非空时启用 `https://<host>:9099/admin` |
| `main.external_ip_mode` | `iface` | 公网 IP 获取方式：`iface` / `dns` / `http` / `static` |
| `main.wan_interface` | `wan` | `iface` 模式监听的逻辑接口名 |
| `main.public_host` | 空 | 推荐填写 DDNS 域名，启用后 IP 变更不重启信令 |
| `main.cert_mode` | `selfsigned` | 证书模式：`selfsigned` 或 `custom` |
| `main.tls_cert` / `tls_key` | 空 | `custom` 模式下的证书链与私钥绝对路径 |
| `main.firewall_enable` / `firewall_zone` | `1` / `wan` | 是否自动注册防火墙放行规则 |
| `coturn.enabled` | `1` | 是否托管本地 `turnserver` |
| `coturn.port` | `3478` | STUN/TURN 端口（TCP+UDP） |
| `coturn.min_port` / `max_port` | `50000` / `60000` | TURN 媒体中继 UDP 端口段 |
| `coturn.listening_ip` / `relay_ip` | 空（自动 `lan`） | 本地绑定的局域网 IPv4 |

### 场景示例 1：旁路由 + DDNS + 已有 ACME 证书（推荐家庭网络）

若软路由作为旁路由（如上级主路由已将 `9099/tcp`、`3478/tcp+udp`、`50000-60000/udp` 端口转发到软路由）：

```sh
uci set crossdesk.main.enabled='1'
uci set crossdesk.main.external_ip_mode='dns'
uci set crossdesk.main.public_host='desk.example.com'
uci set crossdesk.main.cert_mode='custom'
uci set crossdesk.main.tls_cert='/path/to/fullchain.pem'
uci set crossdesk.main.tls_key='/path/to/key.pem'
# 按需开启管理后台：
# uci set crossdesk.main.admin_username='admin'
# uci set crossdesk.main.admin_password='your_strong_password'
uci commit crossdesk

/etc/init.d/crossdesk restart
```

建议添加一条定时任务每 5 分钟同步一次动态公网 IP（仅在 IP 变化时平滑重载 `coturn`）：

```sh
echo "*/5 * * * * /usr/share/crossdesk/crossdesk-ip-sync.sh --sync" >> /etc/crontabs/root
/etc/init.d/cron restart
```

### 场景示例 2：自签证书模式（客户端需导入根证书）

```sh
uci set crossdesk.main.enabled='1'
uci set crossdesk.main.cert_mode='selfsigned'
uci set crossdesk.main.public_host='desk.example.com'   # 或保持 external_ip_mode='iface' 自动取 WAN IP
uci set crossdesk.main.cert_san_ips='192.168.2.2'       # 可选：附加内网 IP SAN，方便局域网直连
uci commit crossdesk

/etc/init.d/crossdesk start
```

首次启动会自动生成根证书：
`/opt/crossdesk/certs/api.crossdesk.cn_root.crt`

若需重新生成包含新 IP/域名的自签证书，先停止服务并删除 `/opt/crossdesk/certs/` 内旧证书后再启动，或手动运行：

```sh
/usr/share/crossdesk/generate-certs.sh desk.example.com /opt/crossdesk/certs "192.168.2.2"
```

---

## 客户端证书导入（仅 `selfsigned` 模式需要）

使用 `custom`（Let's Encrypt / 受信任 CA）证书时，客户端无需导入任何证书。  
若使用 `selfsigned` 模式，请将路由器上的 `/opt/crossdesk/certs/api.crossdesk.cn_root.crt` 复制到客户端并导入系统受信任根证书存储：

- **Windows（管理员 PowerShell）**：
  ```powershell
  certutil -addstore "Root" "C:\path\to\api.crossdesk.cn_root.crt"
  ```
- **macOS**：
  ```bash
  sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain /path/to/api.crossdesk.cn_root.crt
  ```
- **Ubuntu / Debian**：
  ```bash
  sudo cp /path/to/api.crossdesk.cn_root.crt /usr/local/share/ca-certificates/crossdesk-root.crt
  sudo update-ca-certificates
  ```

---

## 验收与排障命令

### 1. 查看服务运行状态与进程

```sh
/etc/init.d/crossdesk status
ps w | grep -E 'crossdesk_server|turnserver'
```

### 2. 验证 `/stats` 与 `/admin`

```sh
# 自签证书模式：
curl --fail --cacert /opt/crossdesk/certs/api.crossdesk.cn_root.crt https://127.0.0.1:9099/stats

# ACME 域名证书模式：
curl --fail https://desk.example.com:9099/stats
```

开启 `admin_username` 与 `admin_password` 后，浏览器访问 `https://<host>:9099/admin`。

### 3. 检查防火墙规则与端口监听

```sh
netstat -tulnp | grep -E ':(9099|3478)\b'
nft list ruleset | grep -i -C 2 -E 'crossdesk|9099|3478'
```

### 4. 检查日志、运行配置与重启持久化

```sh
logread -e crossdesk
ls -lh /opt/crossdesk/log/ /opt/crossdesk/log/coturn/
tail -n 50 /opt/crossdesk/log/crossdesk-server*.log
tail -n 50 /opt/crossdesk/log/coturn/turn*.log
cat /var/run/crossdesk/turnserver.conf   # 确认 peer ACL 与参数生效
ls -la /opt/crossdesk/certs /opt/crossdesk/db
```

### 5. ACME 证书续签后同步更新 coturn

`crossdesk_server` 原生轮询证书文件修改时间实现自动热重载；如使用 `custom` 证书模式且希望 ACME 续签后同步刷新 `coturn` 受限副本，可在 ACME 续签钩子中追加：

```sh
/etc/init.d/crossdesk reload_certs
```

---

## 本地校验与 GitHub Actions 构建

在仓库根目录执行静态检查与上游补丁 dry-run：

```sh
./tests/validate-scripts.sh
```

在 GitHub Actions 中通过 `Build OpenWrt Packages (aarch64)` 工作流可一键触发（支持 `workflow_dispatch` 手动指定 `upstream_tag`，默认 `v1.1.42`）。
