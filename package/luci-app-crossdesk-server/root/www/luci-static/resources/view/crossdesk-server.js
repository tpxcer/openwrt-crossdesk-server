'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';
'require poll';

var callCrossdeskStatus = rpc.declare({
	object: 'luci.crossdesk',
	method: 'status',
	expect: {}
});

var callCrossdeskSyncIp = rpc.declare({
	object: 'luci.crossdesk',
	method: 'sync_ip',
	expect: {}
});

var callCrossdeskReloadCerts = rpc.declare({
	object: 'luci.crossdesk',
	method: 'reload_certs',
	expect: {}
});

var callCrossdeskRestart = rpc.declare({
	object: 'luci.crossdesk',
	method: 'restart',
	expect: {}
});

function renderBadge(running, pid, extra) {
	var text = running
		? ('运行中' + (pid ? ' (PID ' + pid + ')' : '') + (extra ? ' · ' + extra : ''))
		: ('未运行' + (extra ? ' · ' + extra : ''));
	return E('span', {
		'class': 'label',
		'style': running
			? 'background:#2ea44f;color:#fff;padding:2px 8px;border-radius:4px;font-weight:600;'
			: 'background:#6e7781;color:#fff;padding:2px 8px;border-radius:4px;font-weight:600;'
	}, text);
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('crossdesk'),
			callCrossdeskStatus().catch(function() { return {}; })
		]);
	},

	updateStatusPanel: function(container, st) {
		if (!container || !st) return;

		var host = st.public_host || st.external_ip || window.location.hostname;
		var port = st.server_port || '9099';
		var adminUrl = 'https://' + host + ':' + port + '/admin';

		var rows = [
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left', 'width': '25%' }, _('信令服务 (crossdesk_server)')),
				E('td', { 'class': 'td left' }, [
					renderBadge(!!st.server_running, st.server_pid, '端口 ' + port + '/TCP')
				])
			]),
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, _('TURN 中继 (coturn)')),
				E('td', { 'class': 'td left' }, [
					renderBadge(
						!!st.coturn_running,
						st.coturn_pid,
						st.turnserver_installed
							? ('端口 ' + (st.coturn_port || '3478') + '/TCP+UDP')
							: '未安装 turnserver'
					)
				])
			]),
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, _('当前同步公网 IP / 域名')),
				E('td', { 'class': 'td left' }, [
					E('strong', {}, st.external_ip || '（尚未同步）'),
					st.public_host ? E('span', { 'style': 'margin-left:10px;opacity:0.8;' }, '域名: ' + st.public_host) : ''
				])
			]),
			E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, _('快捷操作')),
				E('td', { 'class': 'td left' }, [
					E('button', {
						'class': 'cbi-button cbi-button-action',
						'style': 'margin-right:8px;',
						'click': ui.createHandlerFn(this, function() {
							return callCrossdeskSyncIp().then(function(res) {
								ui.addNotification(null, E('p', res && res.ok
									? ('公网 IP 同步完成：' + (res.external_ip || '无变化'))
									: '公网 IP 同步失败，请检查日志'), 'info');
							});
						})
					}, _('立即同步公网 IP')),
					E('button', {
						'class': 'cbi-button cbi-button-neutral',
						'style': 'margin-right:8px;',
						'click': ui.createHandlerFn(this, function() {
							return callCrossdeskReloadCerts().then(function(res) {
								ui.addNotification(null, E('p', res && res.ok
									? '已刷新 coturn 证书副本并发送重载信号'
									: '刷新证书副本失败，请检查证书路径与配对'), 'info');
							});
						})
					}, _('刷新证书副本')),
					E('button', {
						'class': 'cbi-button cbi-button-apply',
						'style': 'margin-right:8px;',
						'click': ui.createHandlerFn(this, function() {
							return callCrossdeskRestart().then(function() {
								ui.addNotification(null, E('p', '已触发 CrossDesk 服务重启，请稍候查看状态'), 'info');
							});
						})
					}, _('重启服务')),
					st.admin_enabled ? E('a', {
						'class': 'cbi-button cbi-button-link',
						'href': adminUrl,
						'target': '_blank',
						'rel': 'noopener noreferrer'
					}, _('打开 CrossDesk 管理后台')) : E('span', { 'style': 'opacity:0.75;' }, '（配置下方管理员账号密码后可打开 /admin）')
				])
			])
		];

		L.dom.content(container, E('table', { 'class': 'table' }, rows));
	},

	render: function(data) {
		var self = this;
		var initialStatus = data[1] || {};
		var statusBox = E('div', { 'id': 'crossdesk-runtime-status' });
		this.updateStatusPanel(statusBox, initialStatus);

		poll.add(function() {
			return callCrossdeskStatus().then(function(st) {
				self.updateStatusPanel(statusBox, st);
			}).catch(function() {});
		}, 5);

		var m, s, o;

		m = new form.Map('crossdesk', _('CrossDesk 服务器'),
			_('OpenWrt 原生 CrossDesk 信令服务器与 Coturn STUN/TURN 联动管理界面。修改配置后点击底部“保存并应用”即可自动重载服务。'));

		s = m.section(form.NamedSection, 'status_panel', 'crossdesk', _('运行状态'));
		s.render = function() {
			return E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('运行状态')),
				statusBox
			]);
		};

		/* 主服务配置 */
		s = m.section(form.NamedSection, 'main', 'crossdesk', _('信令服务与网络配置'));
		s.anonymous = true;
		s.addremove = false;
		s.tab('general', _('基本与网络'));
		s.tab('tls_admin', _('证书与管理后台'));
		s.tab('advanced', _('性能与高级选项'));

		o = s.taboption('general', form.Flag, 'enabled', _('启用服务'),
			_('开启后由 procd 守护启动 crossdesk_server，并联动管理本地 coturn 与防火墙放行规则。'));
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'server_port', _('信令与后台端口'),
			_('WSS 信令、/stats 接口及 /admin 管理后台共用 TCP 端口，默认 9099。'));
		o.datatype = 'port';
		o.default = '9099';
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'public_host', _('对外公网域名 (DDNS)'),
			_('强烈建议填写 DDNS 域名（如 desk.example.com）；填写后外网 IP 变化时仅平滑重载 coturn，信令不断连。'));
		o.datatype = 'host';
		o.placeholder = 'desk.example.com';

		o = s.taboption('general', form.ListValue, 'external_ip_mode', _('公网 IP 获取模式'),
			_('主路由拨号推荐选择接口获取（iface）；旁路由且开启代理时推荐通过 DoH 解析 DDNS 域名（dns）。'));
		o.value('iface', _('主路由 WAN 接口 (iface)'));
		o.value('dns', _('DoH 解析 DDNS 域名 (dns，旁路由推荐)'));
		o.value('http', _('外部 HTTP 接口探测 (http)'));
		o.value('static', _('手动固定公网 IP (static)'));
		o.default = 'iface';

		o = s.taboption('general', form.Value, 'wan_interface', _('监听逻辑接口名'));
		o.default = 'wan';
		o.depends('external_ip_mode', 'iface');

		o = s.taboption('general', form.Value, 'dns_probe_url', _('DoH 查询地址'));
		o.default = 'https://223.5.5.5/resolve';
		o.depends('external_ip_mode', 'dns');

		o = s.taboption('general', form.Value, 'ip_probe_url', _('HTTP IP 探测地址'));
		o.default = 'https://api.ipify.org';
		o.depends('external_ip_mode', 'http');

		o = s.taboption('general', form.Value, 'external_ip', _('固定 / 回退公网 IPv4'));
		o.datatype = 'ip4addr';
		o.placeholder = '203.0.113.10';

		o = s.taboption('general', form.Value, 'data_dir', _('持久化数据目录'),
			_('存放 SQLite 设备数据库与自签证书，避免落在 /var 内存盘导致重启丢失。'));
		o.default = '/opt/crossdesk';
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'log_dir', _('持久化日志目录'),
			_('存放信令与 coturn 日志文件，默认落在持久分区以便重启后排障。'));
		o.default = '/opt/crossdesk/log';
		o.rmempty = false;

		o = s.taboption('general', form.Value, 'log_retention_days', _('日志保留天数'));
		o.datatype = 'range(1,3650)';
		o.default = '14';

		o = s.taboption('general', form.Value, 'offline_retention_days', _('离线设备保留天数'));
		o.datatype = 'range(1,3650)';
		o.default = '90';

		o = s.taboption('general', form.Flag, 'firewall_enable', _('自动注册防火墙放行规则'),
			_('通过 procd firewall data 自动放行信令端口与 TURN 端口，停用服务后自动撤回。'));
		o.default = '1';

		o = s.taboption('general', form.Value, 'firewall_zone', _('防火墙入站区域'));
		o.default = 'wan';
		o.depends('firewall_enable', '1');

		/* 证书与管理后台 */
		o = s.taboption('tls_admin', form.ListValue, 'cert_mode', _('TLS 证书模式'));
		o.value('selfsigned', _('自动生成自签证书 (selfsigned，客户端需导入根证书)'));
		o.value('custom', _('自定义 / ACME 域名证书 (custom，免导入根证书)'));
		o.default = 'selfsigned';

		o = s.taboption('tls_admin', form.Value, 'tls_cert', _('证书链路径 (fullchain.pem)'));
		o.placeholder = '/etc/minigate/certs/_wildcard_.example.com/fullchain.pem';
		o.depends('cert_mode', 'custom');

		o = s.taboption('tls_admin', form.Value, 'tls_key', _('私钥路径 (key.pem)'));
		o.placeholder = '/etc/minigate/certs/_wildcard_.example.com/key.pem';
		o.depends('cert_mode', 'custom');

		o = s.taboption('tls_admin', form.Value, 'cert_san_ips', _('自签证书附加 SAN IP（逗号分隔）'));
		o.placeholder = '192.168.2.2';
		o.depends('cert_mode', 'selfsigned');

		o = s.taboption('tls_admin', form.Value, 'cert_san_domains', _('自签证书附加 SAN 域名（逗号分隔）'));
		o.placeholder = 'desk.local';
		o.depends('cert_mode', 'selfsigned');

		o = s.taboption('tls_admin', form.Value, 'admin_username', _('管理后台用户名'),
			_('与密码同时留空表示关闭 https://<host>:<port>/admin 管理后台。'));

		o = s.taboption('tls_admin', form.Value, 'admin_password', _('管理后台密码'));
		o.password = true;

		/* 高级选项 */
		o = s.taboption('advanced', form.Value, 'nofile', _('信令最大文件描述符 (nofile)'));
		o.datatype = 'uinteger';
		o.default = '8192';

		o = s.taboption('advanced', form.Value, 'max_connections', _('最大并发连接数'));
		o.datatype = 'range(1,65536)';
		o.default = '512';

		o = s.taboption('advanced', form.Value, 'max_handshakes', _('最大并发握手数'));
		o.datatype = 'range(1,4096)';
		o.default = '32';

		o = s.taboption('advanced', form.Value, 'auth_workers', _('鉴权工作线程数'));
		o.datatype = 'range(1,32)';
		o.default = '2';

		o = s.taboption('advanced', form.Value, 'auth_queue_capacity', _('鉴权队列容量'));
		o.datatype = 'range(1,16384)';
		o.default = '512';

		o = s.taboption('advanced', form.Value, 'ice_servers', _('自定义 ICE 服务器 JSON（可选）'),
			_('留空将自动下发本机 Coturn STUN/TURN 地址；填入合法 JSON 数组将覆盖默认列表。'));

		/* Coturn 配置 */
		s = m.section(form.NamedSection, 'coturn', 'coturn', _('Coturn STUN/TURN 中继配置'));
		s.anonymous = true;
		s.addremove = false;

		o = s.option(form.Flag, 'enabled', _('启用本地 Coturn 中继'));
		o.default = '1';
		o.rmempty = false;

		o = s.option(form.Value, 'port', _('STUN / TURN 端口 (TCP+UDP)'));
		o.datatype = 'port';
		o.default = '3478';

		o = s.option(form.Value, 'min_port', _('中继起始 UDP 端口'));
		o.datatype = 'port';
		o.default = '50000';

		o = s.option(form.Value, 'max_port', _('中继结束 UDP 端口'));
		o.datatype = 'port';
		o.default = '60000';

		o = s.option(form.Value, 'listening_ip', _('本地监听 IPv4'),
			_('留空将自动读取 lan 接口 IPv4。'));
		o.datatype = 'ip4addr';

		o = s.option(form.Value, 'relay_ip', _('本地中继 IPv4'),
			_('留空默认与监听 IP 一致。'));
		o.datatype = 'ip4addr';

		o = s.option(form.Value, 'realm', _('TURN Realm'));
		o.default = 'crossdesk';

		o = s.option(form.Value, 'auth_secret', _('共享签名密钥 (auth_secret)'),
			_('首次启动留空会自动生成 64 位随机十六进制密钥，与信令服务共用。'));
		o.password = true;

		o = s.option(form.Value, 'credential_ttl_seconds', _('临时凭据有效期（秒）'));
		o.datatype = 'range(60,86400)';
		o.default = '3600';

		o = s.option(form.Flag, 'dtls', _('启用 DTLS'));
		o.default = '1';

		o = s.option(form.Flag, 'deny_private_peers', _('禁止中继到私网/回环网段（防 SSRF）'));
		o.default = '1';

		o = s.option(form.Value, 'user_quota', _('单用户最大并发分配数'));
		o.datatype = 'uinteger';
		o.default = '32';

		o = s.option(form.Value, 'total_quota', _('全局最大并发分配数'));
		o.datatype = 'uinteger';
		o.default = '256';

		o = s.option(form.ListValue, 'log_level', _('Coturn 日志级别'));
		o.value('error', 'error');
		o.value('warning', 'warning');
		o.value('info', 'info');
		o.default = 'warning';

		o = s.option(form.Value, 'proc_user', _('降权运行用户'));
		o.default = 'turnserver';

		o = s.option(form.Value, 'proc_group', _('降权运行用户组'));
		o.default = 'turnserver';

		o = s.option(form.Value, 'nofile', _('Coturn 最大文件描述符 (nofile)'));
		o.datatype = 'uinteger';
		o.default = '32768';

		return m.render();
	}
});
