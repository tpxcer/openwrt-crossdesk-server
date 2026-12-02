# openwrt-crossdesk-server

为 **OpenWrt** 软路由打造的原生 [CrossDesk Server](https://github.com/kunkundi/crossdesk-server) 服务包与管理界面。无需 Docker，直接以 `procd` 原生托管信令服务与本地 `coturn` 中继，适合家庭旁路由（如 NanoPi R5C、x86_64 软路由）及主路由部署。

- **支持架构**：`aarch64`（ARM64，如 NanoPi R5C / R4S / R6S 等）与 `x86_64`（N100 / J4125 / x86 虚拟机等）
- **支持固件**：OpenWrt `25.12+`（`apk`）、OpenWrt `23.05 / 24.10`（`opkg`）及基于 musl / `procd` / `uci` 的 OpenWrt 自定义固件（独立包）
- **内置界面**：附带原生 JS LuCI 管理页面（**服务 → CrossDesk 服务器**），支持实时查看在线设备、证书有效期与一键动作

---

## 一键安装 / 升级 / 卸载

以 `root` 登录 OpenWrt 终端执行（自动识别 `aarch64`/`x86_64` 与 `apk`/`opkg`，强制做 SHA-256 校验，**不会修改原有软件源，升级会完整保留现有配置与数据库**）：

```sh
curl -fsSL https://raw.githubusercontent.com/tpxcer/openwrt-crossdesk-server/main/install.sh -o /tmp/crossdesk-install.sh && sh /tmp/crossdesk-install.sh; rm -f /tmp/crossdesk-install.sh
```

如果系统未预装 `curl`，改用 `wget`：

```sh
wget -qO /tmp/crossdesk-install.sh https://raw.githubusercontent.com/tpxcer/openwrt-crossdesk-server/main/install.sh && sh /tmp/crossdesk-install.sh; rm -f /tmp/crossdesk-install.sh
```

也可从 [Releases](https://github.com/tpxcer/openwrt-crossdesk-server/releases) 下载 `install.sh` 与 `SHA256SUMS`，核对后执行（示例版本为 `v1.1.42-r3`）：

```sh
grep -E '(\*| )install\.sh$' SHA256SUMS | sha256sum -c - && sh install.sh --version v1.1.42-r3
```

> 若从 Releases 下载了完整安装包目录，可附加 `--local-dir .` 从当前目录离线安装并校验全部本地文件（不可与 `--version` 同用）。

常用命令：

```sh
# 无损升级到最新版（重复运行即可，现有 /etc/config/crossdesk 与 /opt/crossdesk 不变）
curl -fsSL https://raw.githubusercontent.com/tpxcer/openwrt-crossdesk-server/main/install.sh -o /tmp/crossdesk-install.sh && sh /tmp/crossdesk-install.sh; rm -f /tmp/crossdesk-install.sh

# 指定版本或使用独立部署包（系统源完全不可用时推荐，仍需 OpenWrt UCI/procd 与 openssl）
sh install.sh --version v1.1.42-r3 --method standalone

# 安全卸载（保留自定义配置与数据库） / 彻底卸载（含删除配置与 CrossDesk 数据）
sh install.sh --uninstall
sh install.sh --uninstall --purge
```

---

## 安装后必做设置（重要：装完默认关闭，不做无法连外网）

**这个软件安装完成后，默认处于关闭状态，不能开箱直接从外网连接。** 因为每位用户的网络拓扑（主路由还是旁路由）、DDNS 域名和 HTTPS 证书各不相同，必须按下面 **5 步** 完成基础配置后，才能正常跨网连接与远程控制：

1. **确认宽带具备公网 IPv4**
   - 自建远程桌面服务器需要家里宽带有公网 IPv4（如果是运营商级大内网 NAT 且无公网 IP，则外网无法直连回家）。
2. **安装并托管本地 `coturn` 中继（否则跨网打洞失败时画面连不上）**
   - 装包后先通过系统软件源安装 `coturn`，并停用系统自带默认服务（避免抢占 3478 端口）：
     ```sh
     # OpenWrt 25.12+
     apk add coturn && /etc/init.d/turnserver disable && /etc/init.d/turnserver stop
     # OpenWrt 23.05 / 24.10
     opkg update && opkg install coturn && /etc/init.d/turnserver disable && /etc/init.d/turnserver stop
     ```
3. **准备 DDNS 域名与 HTTPS 证书**
   - **强烈推荐配合 [MiniGate](https://github.com/tpxcer/minigate) 使用**：由 MiniGate 负责更新泛域名 DDNS 和自动续签通配符证书，CrossDesk 直接复用，**所有桌面/手机端免导入自签证书**。
   - 若暂无域名，可暂用默认的 `selfsigned`（自签证书），但必须在每一台控制端和被控端手动导入根证书。
4. **打开 LuCI「服务 → CrossDesk 服务器」开启服务并选对网络模式**
   - 勾选 **启用服务**；
   - 填写 **对外公网域名 (DDNS)**（如 `desk.example.com`）；
   - **公网 IP 获取模式** 务必按实际角色选对：**OpenWrt 直接拨号当主路由选 `iface`**；**OpenWrt 作为旁路由且开着代理选 `dns`**；
   - **证书模式** 选 `custom`（若检测到本机 MiniGate 证书可直接点「一键填入」），无域名则留默认 `selfsigned`；
   - 点击底部 **保存并应用**。
5. **配置主路由端口转发（旁路由必做）+ 设置两端客户端**
   - **旁路由用户**：在上级主路由添加 3 条端口转发指向 OpenWrt：`9099/tcp`、`3478/tcp+udp`、`50000-60000/udp`（主路由模式由 `fw4` 自动放行，跳过本条）；
   - **控制端 & 被控端电脑/手机**：各自在 CrossDesk 设置里开启自建服务器，填**纯域名**和端口 **`9099`** 后保存。

---

## 核心特性

1. **绕开 OpenSSL 3.0 限制**：上游 `v1.1.42` 密码哈希依赖 OpenSSL 3.2+ `ARGON2ID`。项目在 Alpine `3.21` 容器内静态链接 OpenSSL 3.3、SQLite3、spdlog 与 C++ 标准库，产出的二进制仅动态依赖系统 `libc.so`，跨 OpenWrt 版本直接运行。
2. **数据与日志持久化**：默认落盘在 `/opt/crossdesk` 与 `/opt/crossdesk/log`（默认保留 14 天），避免掉入 `/var` tmpfs 内存盘造成设备密码库和日志在重启后丢失。
3. **动态公网 IP 不断连同步**：支持 `iface`（主路由 WAN 接口）、`dns`（通过 DoH 查询 DDNS 域名，**旁路由开代理强烈推荐**）、`http` 与 `static` 四种模式，且公网 IP 变更时仅平滑重载 `coturn`，信令不掉线。
4. **内置定时任务托管**：无需手动写 `crontab`，开启后自动在 `/etc/crontabs/root` 维护每 5 分钟同步公网 IP 与每日 `03:20` 热重载证书。
5. **安全加固与防火墙**：`coturn` 以 `turnserver` 低权限运行，默认通过 `denied-peer-ip` 禁止将中继流量转发回局域网/回环网段（防 SSRF）；并通过 `procd` 原生注册 `fw4`/`fw3` 放行规则。
6. **LuCI 一键自检与根证书下载**：管理页面支持一键跑 7 项全链路只读诊断（信令、TURN 监听、证书配对/到期、公网 IP 同步、域名外网可达、定时任务、防火墙）；使用自签模式时可直接在网页点击 **下载自签根证书 (.crt)**。

---

## 推荐配合 MiniGate 使用（家庭旁路由最佳实践）

如果你正在使用 [MiniGate](https://github.com/tpxcer/minigate) 管理家宽动态公网（DDNS + 通配符 HTTPS 证书），这是最省心的搭配方案——**全程免手写命令，也不需要客户端手动导入自签证书**。

### 两者的职责分工

| 组件 | 负责的事情 |
| --- | --- |
| **[MiniGate](https://github.com/tpxcer/minigate)** | ① 每 5 分钟获取家宽真实公网 IP 并更新泛域名 DDNS（如 `*.example.com`）<br>② 自动申请并续签正规 Let's Encrypt 通配符证书（`fullchain.pem` / `key.pem`） |
| **openwrt-crossdesk-server** | ① 通过 `dns`（DoH）读取同一个 DDNS 域名拿到真实家宽 IP，避开代理出口干扰<br>② 直接复用 MiniGate 的通配符证书，每日 `03:20` 自动热重载<br>③ 通过主路由端口转发直连 CrossDesk（**不走 Nginx 反代**，延迟更低、互不干扰） |

### 第一步：在 MiniGate 中准备好域名与证书

1. 在 LuCI **服务 → MiniGate** 中启用 **DDNS**，配置好主域名与泛解析（例如 `*.example.com`，或专门的 `desk.example.com`），确认已更新到当前家宽公网 IP。
2. 在 MiniGate 中启用 **ACME 证书**，完成 `*.example.com` 通配符证书签发，证书通常会保存在：
   - 证书链：`/etc/minigate/certs/_wildcard_.example.com/fullchain.pem`
   - 私钥：`/etc/minigate/certs/_wildcard_.example.com/key.pem`

### 第二步：在 CrossDesk LuCI 页面完成配置

强制刷新浏览器进入 **服务 → CrossDesk 服务器**，按以下推荐值填写：

1. **基本与网络**：
   - **启用服务**：勾选启用
   - **信令与后台端口**：`9099`
   - **对外公网域名 (DDNS)**：填写子域名，例如 `desk.example.com`
   - **公网 IP 获取模式**：选择 **`DoH 解析 DDNS 域名 (dns，旁路由推荐)`**（旁路由开着 Open-Box 等代理时，`dns` 模式通过阿里 DoH 查询 `desk.example.com`，不会拿成代理节点的海外 IP）
   - **定时同步公网 IP 间隔**：保持 **`每 5 分钟（推荐）`**
   - **每日自动重载证书 (03:20)**：勾选开启（自动同步 MiniGate 续签后的新证书）
   - **持久化数据/日志目录**：保持默认 `/opt/crossdesk` 与 `/opt/crossdesk/log`
2. **证书与管理后台**：
   - 页面会自动扫描 `/etc/minigate/certs/` 下已有的有效证书；如果检测到你的 MiniGate 证书，直接点击 **一键填入下方配置** 即可自动切换为 `custom` 并填入路径（或手动选择 **自定义 / ACME 域名证书** 并填写上述 `fullchain.pem` 与 `key.pem` 路径）。
   - **管理后台用户名 / 密码**：按需填写（均留空则关闭 `/admin` 页面，安全性更高）。
3. **Coturn STUN/TURN 中继配置**：
   - 保持默认开启，端口 `3478`（TCP+UDP），中继 UDP 段 `50000-60000`（`auth_secret` 留空会在首次启动时自动随机生成）。
4. 点击底部 **保存并应用**。

### 第三步：在主路由添加 3 条端口转发（仅旁路由需要）

如果 OpenWrt 是**旁路由**（拨号在上级主路由），需要在上级主路由的「端口转发 / NAT」把以下 3 条规则全部指向 **OpenWrt 的局域网 IP**：

| 规则名称 | 协议 | 外部端口 | 内部目标 IP | 内部端口 | 用途 |
| --- | --- | --- | --- | --- | --- |
| `CrossDesk-Signal` | `TCP` | `9099` | OpenWrt IP | `9099` | WSS 信令、状态与 `/admin` |
| `CrossDesk-TURN` | `TCP + UDP` | `3478` | OpenWrt IP | `3478` | STUN 打洞与 TURN 控制 |
| `CrossDesk-TURN-Relay` | `UDP` | `50000-60000` | OpenWrt IP | `50000-60000` | P2P 失败时的媒体中继通道 |

> 主路由不要在转发端口上与 MiniGate 的 `80/443` 冲突；CrossDesk 走独立 `9099` / `3478` / `50000-60000`，两者互不影响。

---

## 其他部署场景配置

### 场景 B：OpenWrt 直接作为主路由拨号（已有 DDNS 与 ACME）

如果你的 OpenWrt 直接负责 PPPoE 拨号，自带公网 IP：

1. **公网 IP 获取模式** 保持默认 **`主路由 WAN 接口 (iface)`**，**监听逻辑接口名** 填写拨号接口（常见为 `wan`）。
2. 有域名和 ACME 证书（例如 `acme.sh` 签在 `/etc/acme/<domain>/fullchain.cer`）时，**TLS 证书模式** 选 `custom` 并填写证书路径；服务会自动注册 `fw4` 防火墙入站放行并配合 `/etc/hotplug.d/iface/90-crossdesk` 在重拨换 IP 时秒级刷新 `coturn`。
3. 如开启了代理插件但没用 MiniGate，且想用 HTTP 获取 IP，可在 **HTTP IP 探测地址** 填国内直连接口（例如 `https://4.ipw.cn`，亦兼容 `https://ddns.oray.com/checkip`）。

### 场景 C：没有域名，仅用自签证书（适合纯 IP 或内网测试）

1. **TLS 证书模式** 保持默认 `selfsigned`；若无域名，**固定 / 回退公网 IPv4** 填当前公网 IP（或内网直连 IP），**自签证书附加 SAN IP** 可填路由器局域网 IP。
2. 首次启动会自动在 `/opt/crossdesk/certs/` 生成根证书 `api.crossdesk.cn_root.crt` 与服务器证书。在 LuCI **服务 → CrossDesk 服务器**「TLS 证书状态」栏可直接点击 **下载自签根证书 (.crt)** 获取该文件（无需 SSH 拷贝）。
3. **客户端必须导入根证书**，否则 TLS 握手会拒绝连接：
   - **Windows**：双击 `api.crossdesk.cn_root.crt` → 安装到「本地计算机 → 受信任的根证书颁发机构」。
   - **macOS**：导入「钥匙串访问 → 系统」，双击证书将「使用此证书时」设为 **始终信任**。
   - **iOS**：AirDrop 到手机安装描述文件后，在「设置 → 通用 → 关于本机 → 证书信任设置」中启用完全信任。
   - **Android / Linux**：Android 放入系统/用户 CA 或受信任凭据；Linux 放入 `/usr/local/share/ca-certificates/` 并运行 `update-ca-certificates`。

---

## 客户端配置指南

**控制端**与**被控端**都需要在客户端内开启自建服务器（切换到自建后注意查看界面新生成的**设备 ID 与密码**）：

### 桌面端（Windows / macOS / Linux）

1. 打开 CrossDesk，进入 **设置 → 常规 → 自建服务配置**。
2. 填写：
   - **服务器地址**：`desk.example.com`（**只填纯域名或 IP，不要加 `https://`，也不要加 `:9099`**）
   - **端口**：`9099`
3. 勾选开启 **自建服务配置** 并点击设置窗口底部的 **保存**。

### 手机端（iPhone / Android）

- **iPhone / iPad**：从 App Store 下载 [CrossDesk 远程桌面](https://apps.apple.com/app/id6828859211)（需 iOS/iPadOS 16.0+；注意 GitHub Releases 里的未签名包不可直接安装）。
- 在手机端 **设置 → 服务器** 打开 **使用自定义服务器**：
  - **服务器地址**：`desk.example.com`（同样不带协议前缀与端口）
  - **服务器端口**：`9099`
  - **TURN 中继**：保持默认开启（服务端会自动下发 `3478` 与临时凭据，无需手动填）。
- 状态显示 **已连接服务器** 后，即可输入被控电脑的新设备 ID 与密码发起远控（建议关闭 Wi-Fi 用 4G/5G 流量测试公网端口转发与 TURN 是否全通）。

---

## 高频排障速查

| 现象 | 常见原因 | 排查与解决 |
| --- | --- | --- |
| **手机/远端刚连接就立刻断开** | 被控端开启了「仅允许受信任设备连接」 | 检查被控端设置中的「受信任设备」：把手机端的配对信息粘贴批准进 Mac/PC 的受信任名单，或先关闭该限制后再测试 |
| **外网信号能连上，但远控画面一直黑屏或卡连接** | 主路由缺少 `3478` 或 `50000-60000/udp` 转发，或 `coturn` 拿到错误公网 IP | 检查主路由端口转发；在 LuCI 看「当前同步公网 IP」是否与家宽真实公网 IP 一致（开代理的旁路由请用 `dns` 模式） |
| **连接提示 TLS 证书校验失败** | 客户端填了 `https://` 前缀、域名与证书不匹配，或 `selfsigned` 模式未导根证书 | 客户端地址栏只填纯域名；改用 MiniGate 通配符证书最省心 |
| **系统自带软件源失效导致 `apk add` 报错** | 部分定制固件的软件源指向了错误架构 | 本仓库的一键安装脚本会优先检查本地离线依赖；如缺少基础依赖（如 `coturn`），请临时指定与本机型号一致的官方源或使用 `--method standalone` |
| **查看实时状态与一键排障** | 需要核对进程、端口与连通性 | 在 LuCI 点击 **一键配置自检** 完成 7 项只读诊断，或 SSH 运行 `/etc/init.d/crossdesk status`、`netstat -tulnp \| grep -E '9099\|3478'` 与 `/opt/crossdesk/log/` |

---

## 手动下载包安装与常用验收命令

如果你希望手动从 [Releases](https://github.com/tpxcer/openwrt-crossdesk-server/releases) 下载对应架构包安装（请将 `<arch>` 替换为 `aarch64` / `aarch64_generic` 或 `x86_64`）：

- **OpenWrt 25.12+（`apk`）**：下载 `crossdesk-server-<ver>-r<rel>_<pkg_arch>.apk` 与 `luci-app-crossdesk-server-<ver>-r<rel>_all.apk`，校验 `SHA256SUMS` 后执行：
  ```sh
  apk add --allow-untrusted ./crossdesk-server-*.apk ./luci-app-crossdesk-server-*.apk
  ```
- **OpenWrt 23.05 / 24.10（`opkg`）**：下载对应架构 `.ipk` 与 `luci-app-crossdesk-server_*_all.ipk` 后执行：
  ```sh
  opkg install ./crossdesk-server_*.ipk ./luci-app-crossdesk-server_*.ipk
  ```
- **独立压缩包（`standalone.tar.gz`，适用于 OpenWrt musl 系统）**：
  ```sh
  tar -xzf crossdesk-server-v1.1.42-openwrt-<arch>-standalone.tar.gz
  cd crossdesk-server-v1.1.42-openwrt-<arch>-standalone
  sh install.sh install   # 升级用 sh install.sh upgrade；卸载用 sh install.sh uninstall [--purge]
  ```

常用命令验收：

```sh
# 1. 查看服务与端口监听
/etc/init.d/crossdesk status
netstat -tulnp | grep -E '9099|3478'

# 2. 验证外网 HTTPS /stats 接口与 LuCI ubus 接口
curl -fsS https://desk.example.com:9099/stats
ubus call luci.crossdesk status

# 3. 检查防火墙规则与手动触发 IP / 证书同步
fw4 check
/usr/share/crossdesk/crossdesk-ip-sync.sh --sync
/etc/init.d/crossdesk reload_certs
```

---

## 本地校验与源码构建

```sh
# 验证脚本 POSIX/ash 语法、JSON/JS 语法与上游补丁无模糊匹配
./tests/validate-scripts.sh

# 在 Alpine Linux 容器构建静态链接 musl 二进制（支持 aarch64 或 x86_64）
TARGET_ARCH=aarch64 ./scripts/build-crossdesk-musl.sh
TARGET_ARCH=x86_64 ./scripts/build-crossdesk-musl.sh
```
