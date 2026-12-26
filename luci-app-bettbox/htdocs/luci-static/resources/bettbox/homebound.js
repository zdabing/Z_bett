'use strict';
'require baseclass';
'require rpc';
'require ui';
'require bettbox.ui as UI';
'require bettbox.qrcode as QRCode';

var callHomeInfo = rpc.declare({ object: 'bettbox', method: 'home_info' });
var callHomeSave = rpc.declare({ object: 'bettbox', method: 'home_save', params: ['config_json'] });
var callHomeAction = rpc.declare({ object: 'bettbox', method: 'home_action', params: ['action'] });
var callHomeGenCert = rpc.declare({ object: 'bettbox', method: 'home_gen_cert', params: ['host'] });
var callHomeSaveCert = rpc.declare({ object: 'bettbox', method: 'home_save_cert', params: ['cert_pem', 'key_pem'] });

var PROTOCOLS = [
	['anytls', 'AnyTLS (推荐 · 纯 TCP + TLS 1.3)'],
	['trojan', 'Trojan (纯 TCP + TLS)'],
	['shadowsocks', 'Shadowsocks (SS-2022)']
];

var SS_CIPHERS = [
	['2022-blake3-aes-128-gcm', '2022-blake3-aes-128-gcm (16B)'],
	['2022-blake3-aes-256-gcm', '2022-blake3-aes-256-gcm (32B)'],
	['2022-blake3-chacha20-poly1305', '2022-blake3-chacha20-poly1305 (32B)'],
	['aes-256-gcm', 'aes-256-gcm'],
	['chacha20-ietf-poly1305', 'chacha20-ietf-poly1305']
];

var EXIT_MODES = [
	['reject', '仅限内网 (推荐 · MATCH,REJECT)'],
	['main_proxy', '允许走主代理出公网 (经 Mixed 端口)'],
	['direct', '允许走家宽直连出公网 (注意 PCDN 风险)']
];

var CERT_MODES = [
	['self_signed', '10 年自签证书'],
	['path', '本地证书路径 (Lucky)'],
	['upload', '上传 PEM 证书']
];

function fmtMem(bytes) {
	if (typeof bytes !== 'number' || !isFinite(bytes) || bytes <= 0) return '—';
	return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
}

function fmtDate(iso) {
	if (!iso) return '—';
	var d = new Date(iso);
	return isNaN(d.getTime()) ? String(iso) : d.toLocaleDateString();
}

function copyText(text, label) {
	var val = String(text || '');
	if (!val) {
		UI.error('当前没有可复制的内容');
		return Promise.resolve();
	}
	function fallbackCopy() {
		var ta = E('textarea', { style: 'position:fixed;left:-9999px;top:-9999px' });
		ta.value = val;
		document.body.appendChild(ta);
		ta.select();
		var ok = false;
		try { ok = document.execCommand('copy'); } catch (_) {}
		ta.remove();
		if (!ok) throw new Error('浏览器拒绝访问剪贴板');
	}
	var p = (navigator.clipboard && window.isSecureContext)
		? navigator.clipboard.writeText(val).catch(fallbackCopy)
		: Promise.resolve().then(fallbackCopy);
	return p.then(function() {
		ui.addNotification(null, E('p', {}, '已复制' + (label || '内容')), 'info');
	}).catch(UI.error);
}

function makeSwitch(initial, ariaLabel, onChange) {
	var btn = E('button', {
		type: 'button',
		'class': 'switch' + (initial ? '' : ' off'),
		role: 'switch',
		'aria-checked': String(!!initial),
		'aria-label': ariaLabel
	});
	btn.checked = !!initial;
	btn.setValue = function(v) {
		btn.checked = !!v;
		btn.classList.toggle('off', !btn.checked);
		btn.setAttribute('aria-checked', String(btn.checked));
	};
	btn.addEventListener('click', function() {
		btn.setValue(!btn.checked);
		if (onChange) onChange(btn.checked);
	});
	return btn;
}

function randomSecret(protocol, cipher) {
	var bytes = new Uint8Array(32);
	if (window.crypto && window.crypto.getRandomValues) {
		window.crypto.getRandomValues(bytes);
	} else {
		for (var i = 0; i < bytes.length; i++) bytes[i] = Math.floor(Math.random() * 256);
	}
	if (protocol === 'shadowsocks' && String(cipher || '').indexOf('2022-') === 0) {
		var len = cipher === '2022-blake3-aes-128-gcm' ? 16 : 32;
		var bin = '';
		for (var j = 0; j < len; j++) bin += String.fromCharCode(bytes[j]);
		return btoa(bin);
	}
	var chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
	var out = '';
	for (var k = 0; k < 24; k++) out += chars.charAt(bytes[k] % chars.length);
	return out;
}

function buildPanel(initialData, onRefresh) {
	var state = initialData || {};
	var cfg = state.config || {};
	var net = state.network || {};
	var busy = false;

	function snapshotFromConfig(c) {
		return {
			enabled: !!c.enabled,
			protocol: c.protocol || 'anytls',
			listen_port: String(c.listen_port || 48443),
			listen_ipv6: c.listen_ipv6 !== false,
			password: c.password || '',
			ss_cipher: c.ss_cipher || '2022-blake3-aes-128-gcm',
			ss_udp: !!c.ss_udp,
			cert_mode: c.cert_mode || 'self_signed',
			cert_path: c.cert_path || '',
			key_path: c.key_path || '',
			server_host: c.server_host || '',
			sni: c.sni || '',
			node_name: c.node_name || '回家',
			exit_mode: c.exit_mode || 'reject',
			auto_lan: c.auto_lan !== false,
			extra_cidrs: Array.isArray(c.extra_cidrs) ? c.extra_cidrs.join('\n') : '',
			fw4_auto: c.fw4_auto !== false
		};
	}

	var savedSnap = snapshotFromConfig(cfg);
	var certMode = savedSnap.cert_mode;
	var showSecret = false;

	/* ---- Controls ---- */
	var protoSel = E('select', { 'class': 'field', 'aria-label': '回家协议' }, PROTOCOLS.map(function(p) {
		return E('option', { value: p[0] }, p[1]);
	}));
	var portInput = E('input', { 'class': 'field', type: 'number', min: '1', max: '65535', autocomplete: 'off', 'aria-label': '监听端口' });
	var ipv6Switch = makeSwitch(savedSnap.listen_ipv6, 'IPv6 双栈监听', markDirty);
	var canMaskSecret = !!(window.CSS && CSS.supports && CSS.supports('-webkit-text-security', 'disc'));
	var pwdInput = E('input', { 'class': 'field' + (canMaskSecret ? ' bb-secret-masked' : ''), type: canMaskSecret ? 'text' : 'password', autocomplete: canMaskSecret ? 'off' : 'new-password', autocorrect: 'off', autocapitalize: 'off', spellcheck: 'false', 'data-bwignore': 'true', 'data-1p-ignore': 'true', 'data-lpignore': 'true', 'data-form-type': 'other', 'aria-label': '连接密码 / 密钥' });
	var pwdToggleBtn = UI.button('显示', function() {
		showSecret = !showSecret;
		if (canMaskSecret) pwdInput.classList.toggle('bb-secret-masked', !showSecret);
		else pwdInput.type = showSecret ? 'text' : 'password';
		pwdToggleBtn.querySelector('span').textContent = showSecret ? '隐藏' : '显示';
	}, '', 'eye');
	var pwdGenBtn = UI.button('随机生成', function() {
		pwdInput.value = randomSecret(protoSel.value, ssCipherSel.value);
		markDirty();
	}, '', 'refresh');

	var ssCipherSel = E('select', { 'class': 'field', 'aria-label': 'Shadowsocks 加密方式' }, SS_CIPHERS.map(function(c) {
		return E('option', { value: c[0] }, c[1]);
	}));
	var ssUdpSwitch = makeSwitch(savedSnap.ss_udp, '允许 UDP 转发', markDirty);

	var serverHostInput = E('input', { 'class': 'field', type: 'text', placeholder: 'home.example.com 或公网 IP', autocomplete: 'off', 'aria-label': '公网域名或 DDNS' });
	var fillWanBtn = UI.button('填入 WAN IP', function() {
		var w = (state.network && state.network.wan_ipv4) || '';
		if (!w) {
			UI.error('未检测到当前 WAN IPv4 地址');
			return;
		}
		serverHostInput.value = w;
		markDirty();
	});
	var sniInput = E('input', { 'class': 'field', type: 'text', placeholder: '可选，默认使用公网域名或证书 SAN', autocomplete: 'off', 'aria-label': 'TLS SNI' });
	var nodeNameInput = E('input', { 'class': 'field', type: 'text', placeholder: '回家', autocomplete: 'off', 'aria-label': '导出节点名称' });

	var certPathInput = E('input', { 'class': 'field', type: 'text', placeholder: '/etc/lucky/certs/example.crt', autocomplete: 'off', 'aria-label': '证书路径' });
	var keyPathInput = E('input', { 'class': 'field', type: 'text', placeholder: '/etc/lucky/certs/example.key', autocomplete: 'off', 'aria-label': '私钥路径' });

	var uploadCertArea = E('textarea', { 'class': 'field', rows: 3, placeholder: '-----BEGIN CERTIFICATE-----\n...', 'aria-label': '证书 PEM 内容' });
	var uploadKeyArea = E('textarea', { 'class': 'field', rows: 3, placeholder: '-----BEGIN PRIVATE KEY-----\n...', 'aria-label': '私钥 PEM 内容' });
	var uploadCertFile = E('input', { type: 'file', accept: '.pem,.crt,.cer', 'class': 'bb-home-file-input', 'aria-label': '选择证书文件' });
	var uploadKeyFile = E('input', { type: 'file', accept: '.pem,.key', 'class': 'bb-home-file-input', 'aria-label': '选择私钥文件' });

	function bindFileToArea(fileEl, areaEl) {
		fileEl.addEventListener('change', function() {
			var f = fileEl.files && fileEl.files[0];
			if (!f) return;
			if (f.size > 65536) {
				UI.error('证书文件不能超过 64 KiB');
				fileEl.value = '';
				return;
			}
			var reader = new FileReader();
			reader.onload = function() { areaEl.value = String(reader.result || ''); };
			reader.readAsText(f);
		});
	}
	bindFileToArea(uploadCertFile, uploadCertArea);
	bindFileToArea(uploadKeyFile, uploadKeyArea);

	var autoLanSwitch = makeSwitch(savedSnap.auto_lan, '自动放行当前 LAN 网段', markDirty);
	var extraCidrsArea = E('textarea', { 'class': 'field', rows: 2, placeholder: '每行一个 CIDR，例如：\n192.168.10.0/24\n10.10.0.0/16', 'aria-label': '额外放行网段' });
	var exitModeSel = E('select', { 'class': 'field', 'aria-label': '默认出站策略' }, EXIT_MODES.map(function(m) {
		return E('option', { value: m[0] }, m[1]);
	}));
	var fw4Switch = makeSwitch(savedSnap.fw4_auto, '自动管理 fw4 WAN 入站规则', markDirty);

	/* ---- Hero / Status DOM ---- */
	var statusTags = E('div', { 'class': 'bb-home-tags' });
	var statusKv = E('div', { 'class': 'bb-home-kv' });
	var toggleBtn = UI.button('开启回家通道', function() { runAction(state.running ? 'stop' : 'start'); }, 'primary', 'power');
	var restartBtn = UI.button('重启', function() { runAction('restart'); }, '', 'refresh');

	var heroPanel = UI.panel('内网回家通道 · 独立运行', 'home', [
		E('div', { 'class': 'bb-home-hero' }, [
			E('div', { 'class': 'bb-home-hero-meta' }, [
				statusTags,
				statusKv,
				E('p', { 'class': 'bb-home-note' }, '通过独立 procd 子进程复用 Mihomo listeners 运行：主服务更新订阅、重载配置或发生故障重启时，回家通道不会断开。')
			]),
			E('div', { 'class': 'button-row' }, [toggleBtn, restartBtn])
		])
	]);

	/* ---- Cert Mode Views ---- */
	var certSegWrap = E('div', { 'class': 'bb-home-segmented', role: 'radiogroup', 'aria-label': 'TLS 证书来源' });
	var certSegBtns = CERT_MODES.map(function(item) {
		var b = E('button', {
			type: 'button',
			'class': 'bb-home-seg-btn' + (certMode === item[0] ? ' active' : ''),
			'data-mode': item[0],
			'aria-pressed': String(certMode === item[0])
		}, item[1]);
		b.addEventListener('click', function() {
			certMode = item[0];
			updateCertUI();
			markDirty();
		});
		certSegWrap.appendChild(b);
		return b;
	});

	var selfCertMeta = E('div', { 'class': 'bb-home-kv' });
	var selfFpText = E('span', { 'class': 'mono bb-home-fp-val' });
	var genCertBtn = UI.button('生成 / 轮换 10 年自签证书', function() {
		var host = (sniInput.value || '').trim() || (serverHostInput.value || '').trim() || 'home.bettbox.local';
		setBusy(true, '正在生成 10 年自签证书…');
		callHomeGenCert(host).then(function(res) {
			if (!res || res.ok !== true) throw new Error((res && res.error) || '生成失败');
			applyState(res);
			saveStatusEl.textContent = '已生成新自签证书并同步指纹';
		}).catch(UI.error).finally(function() { setBusy(false); });
	}, '', 'shield');

	var selfCertBlock = E('div', { 'class': 'stack' }, [
		selfCertMeta,
		E('div', { 'class': 'bb-home-fp-row' }, [
			selfFpText,
			UI.button('复制指纹', function() { copyText(state.cert && state.cert.fingerprint, '证书 SHA-256 指纹'); }, '', 'copy')
		]),
		E('div', { 'class': 'button-row' }, [genCertBtn])
	]);

	var pathCertMeta = E('div', { 'class': 'bb-home-kv' });
	var pathCertBlock = E('div', { 'class': 'bb-home-grid' }, [
		E('div', { 'class': 'bb-home-field' }, [
			E('div', { 'class': 'bb-home-field-label' }, '证书文件路径 (.crt / .pem)'),
			certPathInput
		]),
		E('div', { 'class': 'bb-home-field' }, [
			E('div', { 'class': 'bb-home-field-label' }, '私钥文件路径 (.key)'),
			keyPathInput
		]),
		E('div', { 'class': 'wide' }, [pathCertMeta])
	]);

	var saveUploadCertBtn = UI.button('验证并保存上传证书', function() {
		var c = (uploadCertArea.value || '').trim();
		var k = (uploadKeyArea.value || '').trim();
		if (!c || !k) {
			UI.error('请先选择或粘贴 PEM 格式证书与私钥');
			return;
		}
		setBusy(true, '正在校验并保存证书…');
		callHomeSaveCert(c, k).then(function(res) {
			if (!res || res.ok !== true) throw new Error((res && res.error) || '保存证书失败');
			applyState(res);
			saveStatusEl.textContent = '证书已校验并保存';
		}).catch(UI.error).finally(function() { setBusy(false); });
	}, 'primary', 'save');

	var uploadCertMeta = E('div', { 'class': 'bb-home-kv' });
	var uploadCertBlock = E('div', { 'class': 'stack' }, [
		E('div', { 'class': 'bb-home-upload-grid' }, [
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, [E('span', {}, '证书 PEM'), uploadCertFile]),
				uploadCertArea
			]),
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, [E('span', {}, '私钥 PEM'), uploadKeyFile]),
				uploadKeyArea
			])
		]),
		uploadCertMeta,
		E('div', { 'class': 'button-row' }, [saveUploadCertBtn])
	]);

	var certContainer = E('div', { 'class': 'bb-home-cert-box' }, [
		E('div', { 'class': 'bb-home-field-label' }, [E('span', {}, 'TLS 证书与指纹'), certSegWrap]),
		selfCertBlock,
		pathCertBlock,
		uploadCertBlock
	]);

	/* ---- Protocol Panel ---- */
	var ssCipherField = E('div', { 'class': 'bb-home-field' }, [
		E('div', { 'class': 'bb-home-field-label' }, 'Shadowsocks 加密方式'),
		ssCipherSel
	]);
	var ssUdpField = E('div', { 'class': 'bb-home-field' }, [
		E('div', { 'class': 'bb-home-field-row' }, [
			E('span', { 'class': 'bb-home-field-label' }, '允许 UDP 转发'),
			ssUdpSwitch
		])
	]);

	var protoPanel = UI.panel('协议与证书配置', 'shield', [
		E('div', { 'class': 'bb-home-grid' }, [
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, '入站协议'),
				protoSel
			]),
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, '公网监听 TCP 端口'),
				portInput
			]),
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, '认证密码 / 密钥'),
				E('div', { 'class': 'bb-home-inline' }, [pwdInput, pwdToggleBtn, pwdGenBtn])
			]),
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-row' }, [
					E('span', { 'class': 'bb-home-field-label' }, 'IPv6 双栈监听 (::)'),
					ipv6Switch
				])
			]),
			ssCipherField,
			ssUdpField,
			certContainer,
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, '公网域名 / DDNS / 公网 IP'),
				E('div', { 'class': 'bb-home-inline' }, [serverHostInput, fillWanBtn])
			]),
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, 'TLS SNI (可选)'),
				sniInput
			]),
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-label' }, '导出节点名称'),
				nodeNameInput
			])
		])
	]);

	/* ---- Security & Firewall Panel ---- */
	var lanDetectTag = UI.tag('自动探测中…', 'neutral');
	var exitWarn = E('p', { 'class': 'bb-home-warn', hidden: true });
	var saveStatusEl = E('span', { 'class': 'bb-home-status', role: 'status' }, '配置已同步');
	var resetBtn = UI.button('重置', function() {
		populateForm(savedSnap);
		markDirty();
	});
	var saveBtn = UI.button('保存并应用', saveSettings, 'primary', 'save');

	var securityPanel = UI.panel('安全策略与防火墙', 'lan', [
		E('div', { 'class': 'bb-home-grid' }, [
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-row' }, [
					E('span', { 'class': 'bb-home-field-label' }, '仅放行当前 LAN 网段'),
					autoLanSwitch
				]),
				lanDetectTag
			]),
			E('div', { 'class': 'bb-home-field' }, [
				E('div', { 'class': 'bb-home-field-row' }, [
					E('span', { 'class': 'bb-home-field-label' }, '自动管理 fw4 WAN 入站规则'),
					fw4Switch
				]),
				E('p', { 'class': 'bb-home-note' }, '开启时自动放行 WAN 入站高位 TCP 端口，关闭时自动移除，不影响主规则。')
			]),
			E('div', { 'class': 'bb-home-field wide' }, [
				E('div', { 'class': 'bb-home-field-label' }, '额外放行内网网段 (CIDR，每行一条)'),
				extraCidrsArea
			]),
			E('div', { 'class': 'bb-home-field wide' }, [
				E('div', { 'class': 'bb-home-field-label' }, '非内网目标默认策略 (MATCH)'),
				exitModeSel,
				exitWarn
			])
		]),
		E('div', { 'class': 'bb-home-actions' }, [
			saveStatusEl,
			E('div', { 'class': 'button-row' }, [resetBtn, saveBtn])
		])
	]);

	/* ---- Export Panel ---- */
	var dirtyBanner = E('p', { 'class': 'bb-home-warn', hidden: true }, '表单存在未保存修改，以下导出内容对应当前已保存的路由器配置。');
	var hostPlaceholderWarn = E('p', { 'class': 'bb-home-warn', hidden: true }, '尚未填写公网域名 / DDNS，且未检测到公网 IPv4，请替换导出配置中的 YOUR_DDNS_OR_IP 后再导入客户端。');
	var qrBox = E('div', { 'class': 'bb-home-qr-frame' });
	var uriPre = E('pre', { 'class': 'bb-home-code' });
	var proxyYamlPre = E('pre', { 'class': 'bb-home-code' });
	var rulesYamlPre = E('pre', { 'class': 'bb-home-code' });

	var exportPanel = UI.panel('一键导出客户端配置', 'link', [
		dirtyBanner,
		hostPlaceholderWarn,
		E('div', { 'class': 'bb-home-export-wrap' }, [
			E('div', { 'class': 'bb-home-qr-card' }, [
				qrBox,
				UI.button('复制分享链接', function() { copyText(state.exports && state.exports.share_uri, '分享链接'); }, 'primary', 'copy'),
				E('p', { 'class': 'bb-home-note' }, '支持 FlClash / Shadowrocket / Mihomo 扫码或链接导入')
			]),
			E('div', { 'class': 'bb-home-export-blocks' }, [
				E('div', { 'class': 'bb-home-code-card' }, [
					E('div', { 'class': 'bb-home-code-head' }, [
						E('strong', {}, '分享链接 (URI)'),
						UI.button('复制', function() { copyText(state.exports && state.exports.share_uri, '分享链接'); }, '', 'copy')
					]),
					uriPre
				]),
				E('div', { 'class': 'bb-home-code-card' }, [
					E('div', { 'class': 'bb-home-code-head' }, [
						E('strong', {}, 'Clash / Mihomo 节点片段 (proxies)'),
						E('div', { 'class': 'button-row' }, [
							UI.button('复制节点', function() { copyText(state.exports && state.exports.proxy_yaml, '节点片段'); }, '', 'copy'),
							UI.button('复制完整覆写 (节点 + 规则)', function() { copyText(state.exports && state.exports.combined_yaml, '完整覆写配置'); }, '', 'copy')
						])
					]),
					proxyYamlPre
				]),
				E('div', { 'class': 'bb-home-code-card' }, [
					E('div', { 'class': 'bb-home-code-head' }, [
						E('strong', {}, '置顶内网分流规则 (rules)'),
						UI.button('复制规则', function() { copyText(state.exports && state.exports.rules_yaml, '分流规则'); }, '', 'copy')
					]),
					rulesYamlPre
				])
			])
		])
	]);

	/* ---- Reactivity & Sync ---- */
	function readForm(includeEnabled) {
		var extras = String(extraCidrsArea.value || '').split(/\r?\n/).map(function(s) { return s.trim(); }).filter(Boolean);
		return {
			enabled: includeEnabled !== undefined ? includeEnabled : savedSnap.enabled,
			protocol: protoSel.value,
			listen_port: String(portInput.value || '').trim(),
			listen_ipv6: ipv6Switch.checked,
			password: pwdInput.value || '',
			ss_cipher: ssCipherSel.value,
			ss_udp: ssUdpSwitch.checked,
			cert_mode: certMode,
			cert_path: (certPathInput.value || '').trim(),
			key_path: (keyPathInput.value || '').trim(),
			server_host: (serverHostInput.value || '').trim(),
			sni: (sniInput.value || '').trim(),
			node_name: (nodeNameInput.value || '').trim() || '回家',
			exit_mode: exitModeSel.value,
			auto_lan: autoLanSwitch.checked,
			extra_cidrs: extras,
			fw4_auto: fw4Switch.checked
		};
	}

	function currentSnap() {
		var f = readForm(savedSnap.enabled);
		f.extra_cidrs = f.extra_cidrs.join('\n');
		return f;
	}

	function isDirty() {
		return JSON.stringify(currentSnap()) !== JSON.stringify(savedSnap);
	}

	function updateProtocolUI() {
		var isSS = protoSel.value === 'shadowsocks';
		ssCipherField.hidden = !isSS;
		ssUdpField.hidden = !isSS;
		certContainer.hidden = isSS;
		sniInput.disabled = isSS;
	}

	function updateCertUI() {
		certSegBtns.forEach(function(b) {
			var on = b.dataset.mode === certMode;
			b.classList.toggle('active', on);
			b.setAttribute('aria-pressed', String(on));
		});
		selfCertBlock.hidden = certMode !== 'self_signed';
		pathCertBlock.hidden = certMode !== 'path';
		uploadCertBlock.hidden = certMode !== 'upload';
	}

	function updateExitWarn() {
		var mode = exitModeSel.value;
		var mixed = (state.network && state.network.mixed_port) || 0;
		if (mode === 'main_proxy' && mixed <= 0) {
			exitWarn.textContent = '当前主 Bettbox 未开启 Mixed 端口，需先在「网络与代理」设置 Mixed 端口后才能通过主代理出公网。';
			exitWarn.hidden = false;
		} else if (mode === 'direct') {
			exitWarn.textContent = '警告：允许走家宽直连出公网可能导致外部流量 1:1 消耗家宽上行带宽，请谨慎开启。';
			exitWarn.hidden = false;
		} else {
			exitWarn.hidden = true;
		}
	}

	function markDirty() {
		updateProtocolUI();
		updateCertUI();
		updateExitWarn();
		var dirty = isDirty();
		dirtyBanner.hidden = !dirty;
		if (!busy) {
			saveStatusEl.textContent = dirty ? '有未保存的修改' : '配置已同步';
		}
	}

	function populateForm(snap) {
		protoSel.value = snap.protocol;
		portInput.value = snap.listen_port;
		ipv6Switch.setValue(snap.listen_ipv6);
		pwdInput.value = snap.password;
		ssCipherSel.value = snap.ss_cipher;
		ssUdpSwitch.setValue(snap.ss_udp);
		certMode = snap.cert_mode;
		certPathInput.value = snap.cert_path;
		keyPathInput.value = snap.key_path;
		serverHostInput.value = snap.server_host;
		sniInput.value = snap.sni;
		nodeNameInput.value = snap.node_name;
		exitModeSel.value = snap.exit_mode;
		autoLanSwitch.setValue(snap.auto_lan);
		extraCidrsArea.value = snap.extra_cidrs;
		fw4Switch.setValue(snap.fw4_auto);
	}

	function renderCertDetails(target, cert) {
		if (!cert || cert.ok !== true) {
			target.replaceChildren(E('span', { 'class': 'muted' }, (cert && cert.error) || '未检测到有效证书'));
			return;
		}
		target.replaceChildren(
			E('span', {}, [E('strong', {}, '类型：'), cert.self_signed ? '自签证书' : '外部 / CA 证书']),
			E('span', {}, [E('strong', {}, '有效期至：'), fmtDate(cert.not_after)]),
			E('span', { 'class': 'mono' }, [E('strong', {}, '指纹：'), (cert.fingerprint || '').slice(0, 16) + '…'])
		);
	}

	function applyState(nextState) {
		state = nextState || {};
		cfg = state.config || {};
		net = state.network || {};
		savedSnap = snapshotFromConfig(cfg);
		populateForm(savedSnap);

		var running = !!state.running;
		statusTags.replaceChildren(
			UI.tag(running ? '运行中' : '已停止', running ? '' : 'neutral'),
			UI.tag('fw4 入站: ' + (state.fw4_active ? '已放行' : '未放行'), state.fw4_active ? '' : 'neutral'),
			UI.tag((cfg.protocol || 'anytls').toUpperCase() + ' :' + (cfg.listen_port || 48443), 'neutral')
		);
		statusKv.replaceChildren(
			E('span', {}, [E('strong', {}, '进程 PID：'), running && state.pid ? String(state.pid) : '—']),
			E('span', {}, [E('strong', {}, '内存占用：'), running ? fmtMem(state.memory_rss) : '—']),
			E('span', {}, [E('strong', {}, '放行网段：'), (state.active_cidrs && state.active_cidrs.length) ? state.active_cidrs.map(function(c) { return c.cidr; }).join(', ') : '无'])
		);
		toggleBtn.querySelector('span').textContent = running ? '停止回家通道' : '开启回家通道';
		toggleBtn.className = 'btn ' + (running ? 'danger' : 'primary');
		restartBtn.disabled = busy || !cfg.enabled;

		var lanList = (net.lan_cidrs || []).map(function(x) { return x.cidr; });
		lanDetectTag.textContent = lanList.length ? ('当前探测 LAN：' + lanList.join(', ')) : '未探测到 LAN 网段，可下方手动补充';

		var cert = state.cert || {};
		selfFpText.textContent = (cert.ok && cert.fingerprint) ? cert.fingerprint : '尚未生成自签证书';
		renderCertDetails(selfCertMeta, savedSnap.cert_mode === 'self_signed' ? cert : null);
		renderCertDetails(pathCertMeta, savedSnap.cert_mode === 'path' ? cert : null);
		renderCertDetails(uploadCertMeta, savedSnap.cert_mode === 'upload' ? cert : null);

		var ex = state.exports || {};
		hostPlaceholderWarn.hidden = !ex.host_placeholder;
		uriPre.textContent = ex.share_uri || '';
		proxyYamlPre.textContent = ex.proxy_yaml || '';
		rulesYamlPre.textContent = ex.rules_yaml || '';
		var svgEl = ex.share_uri ? QRCode.svg(ex.share_uri, { size: 176, label: '内网回家分享二维码' }) : null;
		if (svgEl) qrBox.replaceChildren(svgEl);
		else qrBox.replaceChildren(E('span', { 'class': 'small muted' }, '无法生成二维码'));

		markDirty();
	}

	function setBusy(v, msg) {
		busy = v;
		[toggleBtn, restartBtn, saveBtn, resetBtn, genCertBtn, saveUploadCertBtn, pwdGenBtn, fillWanBtn].forEach(function(b) {
			b.disabled = v;
		});
		if (!v) restartBtn.disabled = !savedSnap.enabled;
		if (msg) saveStatusEl.textContent = msg;
	}

	function runAction(act) {
		if (busy) return;
		var label = act === 'start' ? '正在启动回家通道…' : act === 'stop' ? '正在停止回家通道…' : '正在重启回家通道…';
		setBusy(true, label);
		callHomeAction(act).then(function(res) {
			if (!res || res.ok !== true) throw new Error((res && res.error) || '操作失败');
			applyState(res);
			saveStatusEl.textContent = act === 'stop' ? '已停止' : '运行正常';
			if (onRefresh) onRefresh(res);
		}).catch(function(err) {
			saveStatusEl.textContent = '操作失败';
			UI.error(err);
		}).finally(function() { setBusy(false); });
	}

	function saveSettings() {
		if (busy) return;
		var payload = readForm(savedSnap.enabled);
		var pnum = Number(payload.listen_port);
		if (!Number.isInteger(pnum) || pnum < 1 || pnum > 65535) {
			UI.error('监听端口必须在 1 到 65535 之间');
			return;
		}
		setBusy(true, '正在校验并保存回家配置…');
		callHomeSave(JSON.stringify(payload)).then(function(res) {
			if (!res || res.ok !== true) throw new Error((res && res.error) || '保存失败');
			applyState(res);
			saveStatusEl.textContent = res.running ? '配置已保存并热生效' : '配置已保存';
			if (onRefresh) onRefresh(res);
		}).catch(function(err) {
			saveStatusEl.textContent = '保存失败';
			UI.error(err);
		}).finally(function() { setBusy(false); });
	}

	[protoSel, ssCipherSel, exitModeSel].forEach(function(el) { el.addEventListener('change', markDirty); });
	[portInput, pwdInput, certPathInput, keyPathInput, serverHostInput, sniInput, nodeNameInput, extraCidrsArea].forEach(function(el) {
		el.addEventListener('input', markDirty);
	});

	applyState(state);
	return E('div', { 'class': 'bb-home-page' }, [heroPanel, protoPanel, securityPanel, exportPanel]);
}

return baseclass.extend({
	create: function() {
		if (!document.getElementById('bettbox-homebound-css')) {
			document.head.appendChild(E('link', {
				id: 'bettbox-homebound-css',
				rel: 'stylesheet',
				href: L.resource('bettbox/homebound.css') + '?v=20261226-1'
			}));
		}
		var host = E('div', { 'class': 'bb-home-host' });
		var loaded = false, loading = null;
		function activate() {
			if (loaded || loading) return loading || Promise.resolve();
			host.replaceChildren(UI.skeleton('cards'));
			loading = callHomeInfo().then(function(data) {
				if (!data || data.ok !== true) throw new Error((data && data.error) || '无法读取内网回家信息');
				loaded = true;
				host.replaceChildren(buildPanel(data));
			}).catch(function(err) {
				host.replaceChildren(UI.panel('内网回家', 'home', [
					E('p', { 'class': 'bb-home-warn', role: 'alert' }, '无法读取内网回家配置：' + (err && err.message || err)),
					UI.button('重试', activate, '', 'refresh')
				]));
			}).finally(function() {
				loading = null;
			});
			return loading;
		}
		return { element: host, activate: activate };
	}
});
