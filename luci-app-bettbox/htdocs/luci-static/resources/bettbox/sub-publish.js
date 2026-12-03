'use strict';
'require baseclass';
'require rpc';
'require ui';
'require bettbox.ui as UI';
'require bettbox.qrcode as QRCode';

var callSubInfo = rpc.declare({ object: 'bettbox', method: 'sub_info' });
var callSubSave = rpc.declare({ object: 'bettbox', method: 'sub_save', params: ['config_json'] });
var callSubAction = rpc.declare({ object: 'bettbox', method: 'sub_action', params: ['action'] });

function fmtMem(bytes) {
	if (typeof bytes !== 'number' || !isFinite(bytes) || bytes <= 0) return '—';
	return (bytes / (1024 * 1024)).toFixed(1) + ' MB';
}

function fmtDateTime(ts) {
	if (!ts || ts <= 0) return '尚未生成';
	var d = new Date(ts * 1000);
	if (isNaN(d.getTime())) return '—';
	return d.toLocaleString();
}

function fmtDate(ts) {
	if (!ts || ts <= 0) return '长期 / 未知';
	var d = new Date(ts * 1000);
	if (isNaN(d.getTime())) return '—';
	return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
}

function fmtUsageSummary(obj) {
	var used = (obj.upload || 0) + (obj.download || 0);
	var usageText = obj.total > 0 ? (UI.bytes(used) + ' / ' + UI.bytes(obj.total)) : (used > 0 ? ('已用 ' + UI.bytes(used)) : '无流量统计');
	return usageText + ' · 到期：' + fmtDate(obj.expire);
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

function showQrModal(title, urlText) {
	if (!urlText) {
		UI.error('当前暂无可用订阅链接');
		return;
	}
	var svgEl = QRCode.svg(urlText, { size: 220, label: title });
	var frame = E('div', { 'class': 'bb-sub-qr-frame' }, svgEl || E('span', { 'class': 'small muted' }, '无法生成二维码'));
	var code = E('pre', { 'class': 'bb-sub-code mono' }, urlText);
	var body = E('div', { 'class': 'bb-sub-qr-modal' }, [
		frame,
		code,
		E('p', { 'class': 'small muted' }, '使用 FlClash / Mihomo Party / Shadowrocket 扫码导入，客户端更新订阅时将自动同步最新节点与流量信息。')
	]);
	UI.modal(title, body, [
		UI.button('复制链接', function() { copyText(urlText, '订阅链接'); }, 'primary', 'copy'),
		UI.button('关闭', ui.hideModal)
	]);
}

function buildPanel(initialState, opts) {
	opts = opts || {};
	var state = initialState || {};
	var cfg = state.config || {};
	var busy = false;
	var savedSnap = null;

	function snapshotFromConfig(c) {
		return {
			enabled: !!c.enabled,
			profile: String(c.profile || ''),
			sub_name: String(c.sub_name || ''),
			bind_mode: String(c.bind_mode || 'lan'),
			listen_port: String(c.listen_port || 8790),
			public_url: String(c.public_url || ''),
			include_home: c.include_home !== false,
			tls_cert: String(c.tls_cert || ''),
			tls_key: String(c.tls_key || '')
		};
	}

	/* ---- Hero / Service Status Panel ---- */
	var statusTags = E('div', { 'class': 'bb-sub-tags' });
	var statusKv = E('div', { 'class': 'bb-sub-kv' });
	var trafficNote = E('p', { 'class': 'bb-sub-note' });
	var toggleBtn = UI.button('开启订阅分发', function() { runAction(state.running ? 'stop' : 'start'); }, 'primary', 'power');
	var rebuildBtn = UI.button('立即重新生成', function() { runAction('rebuild'); }, '', 'refresh');
	var restartBtn = UI.button('重启服务', function() { runAction('restart'); }, '', 'refresh');

	var heroPanel = UI.panel('订阅分发服务（/sub）', 'link', [
		E('div', { 'class': 'bb-sub-hero' }, [
			E('div', { 'class': 'bb-sub-hero-meta' }, [
				statusTags,
				statusKv,
				trafficNote
			]),
			E('div', { 'class': 'button-row' }, [toggleBtn, rebuildBtn, restartBtn])
		])
	]);

	/* ---- Subscription URLs & Nginx Helper Panel ---- */
	var lanUrlInput = E('input', { 'class': 'field mono', type: 'text', readonly: 'readonly', 'aria-label': '局域网或内网回家订阅地址' });
	var lanCopyBtn = UI.button('复制', function() { copyText(lanUrlInput.value, '内网订阅链接'); }, 'primary', 'copy');
	var lanQrBtn = UI.button('二维码', function() { showQrModal('内网 / 回家订阅二维码', lanUrlInput.value); }, '', 'grid');

	var pubUrlInput = E('input', { 'class': 'field mono', type: 'text', readonly: 'readonly', 'aria-label': '公网或反代订阅地址' });
	var pubCopyBtn = UI.button('复制', function() { copyText(pubUrlInput.value, '公网订阅链接'); }, 'primary', 'copy');
	var pubQrBtn = UI.button('二维码', function() { showQrModal('公网 / 反代订阅二维码', pubUrlInput.value); }, '', 'grid');
	var pubFieldRow = E('div', { 'class': 'hub-field wide' }, [
		E('label', {}, '公网 / 反代订阅地址'),
		E('div', { 'class': 'hub-input-action' }, [pubUrlInput, pubCopyBtn, pubQrBtn])
	]);
	var pubHint = E('p', { 'class': 'small muted wide' });

	var regenTokenBtn = UI.button('重置 Token', function() {
		if (busy) return;
		UI.modal('重置订阅 Token', E('p', {}, '重置后原有订阅链接将立即失效，手机 / 电脑客户端需要替换为新链接，确定继续？'), [
			UI.button('取消', ui.hideModal),
			UI.button('确认重置', function() {
				ui.hideModal();
				runAction('regen_token');
			}, 'danger', 'refresh')
		]);
	}, 'danger', 'refresh');

	var nginxPre = E('pre', { 'class': 'bb-sub-code mono' });
	var nginxCopyBtn = UI.button('复制 Nginx 配置', function() { copyText(nginxPre.textContent, 'Nginx 配置片段'); }, '', 'copy');
	var nginxFold = E('details', { 'class': 'bb-sub-fold' }, [
		E('summary', {}, [
			E('span', {}, 'OpenWrt Nginx / Lucky 反向代理配置参考'),
			UI.icon('chevron')
		]),
		E('div', { 'class': 'bb-sub-fold-body' }, [
			E('p', { 'class': 'small muted' }, '如路由器由 Nginx 统一对外提供 HTTPS（建议下方“访问范围”设为“仅本机 127.0.0.1”），可在站点 server 块内加入以下片段并填写「公网反代前缀」：'),
			nginxPre,
			E('div', { 'class': 'button-row' }, [nginxCopyBtn])
		])
	]);

	var profileListEl = E('div', { 'class': 'bb-sub-profile-list' });
	var profileSectionEl = E('div', { 'class': 'bb-sub-profile-section', hidden: true }, [
		E('div', { 'class': 'bb-sub-profile-head' }, [
			E('strong', {}, '按订阅分别拉取（独立流量头）'),
			E('span', { 'class': 'small muted' }, '每个订阅独立下发自身的流量与到期时间')
		]),
		profileListEl
	]);

	var linksPanel = UI.panel('客户端拉取地址', 'globe', [
		E('div', { 'class': 'hub-form-grid' }, [
			E('div', { 'class': 'hub-field wide' }, [
				E('label', {}, '局域网 / 内网回家订阅地址'),
				E('div', { 'class': 'hub-input-action' }, [lanUrlInput, lanCopyBtn, lanQrBtn])
			]),
			pubFieldRow,
			pubHint
		]),
		profileSectionEl,
		E('div', { 'class': 'bb-sub-links-foot' }, [
			E('span', { 'class': 'small muted' }, '自动透传 Subscription-Userinfo 流量与到期头；支持 /sub/<Token>/<订阅ID> 或 ?profile=<订阅ID> 分别拉取，追加 ?refresh=1 可强制刷新（15 秒限流）。'),
			regenTokenBtn
		]),
		nginxFold
	]);

	/* ---- Config Form Panel ---- */
	var profileSel = E('select', { 'class': 'field', 'aria-label': '导出配置来源' });
	var subNameInput = E('input', { 'class': 'field', type: 'text', maxlength: '64', placeholder: '留空默认使用所选订阅名称' });
	var bindModeSel = E('select', { 'class': 'field', 'aria-label': '访问范围' }, [
		E('option', { value: 'lan' }, '局域网与内网回家（绑定 LAN IP，推荐）'),
		E('option', { value: 'local' }, '仅本机 127.0.0.1（供 Nginx / Lucky 反代）'),
		E('option', { value: 'wan' }, '允许公网直连（0.0.0.0 并自动放行 fw4）')
	]);
	var portInput = E('input', { 'class': 'field', type: 'number', min: '1', max: '65535', placeholder: '8790' });
	var publicUrlInput = E('input', { 'class': 'field', type: 'url', placeholder: '例如 https://sub.example.com:8443（Nginx/Lucky 反代时填写）' });
	var includeHomeSwitch = makeSwitch(true, '自动附带内网回家节点与规则', function() { markDirty(); updateHomeWarn(); });
	var homeDisabledWarn = E('p', { 'class': 'bb-sub-warn', hidden: true },
		'提示：当前「内网回家」服务未开启，已勾选的回家节点暂不会注入客户端配置；请前往「设置 → 内网回家」开启该服务。');

	var tlsCertInput = E('input', { 'class': 'field mono', type: 'text', placeholder: '/etc/acme/example.cer（使用 Nginx 反代时请留空）' });
	var tlsKeyInput = E('input', { 'class': 'field mono', type: 'text', placeholder: '/etc/acme/example.key' });
	var tlsFold = E('details', { 'class': 'bb-sub-fold wide' }, [
		E('summary', {}, [
			E('span', {}, '高级选项：直连 HTTPS 证书路径（可选）'),
			UI.icon('chevron')
		]),
		E('div', { 'class': 'bb-sub-fold-body hub-form-grid' }, [
			E('div', { 'class': 'hub-field' }, [
				E('label', {}, 'TLS 证书绝对路径'),
				tlsCertInput
			]),
			E('div', { 'class': 'hub-field' }, [
				E('label', {}, 'TLS 私钥绝对路径'),
				tlsKeyInput
			])
		])
	]);

	var saveStatusEl = E('span', { 'class': 'bb-sub-status', role: 'status' }, '当前配置');
	var resetBtn = UI.button('还原', function() {
		if (!savedSnap) return;
		populateForm(savedSnap);
		markDirty();
	});
	var saveBtn = UI.button('保存并应用', saveSettings, 'primary', 'save');

	var formPanel = UI.panel('分发与导出设置', 'settings', [
		E('div', { 'class': 'hub-form-grid' }, [
			E('div', { 'class': 'hub-field' }, [
				E('label', {}, '导出配置来源'),
				profileSel
			]),
			E('div', { 'class': 'hub-field' }, [
				E('label', {}, '客户端订阅名称'),
				subNameInput
			]),
			E('div', { 'class': 'hub-field' }, [
				E('label', {}, '访问范围'),
				bindModeSel
			]),
			E('div', { 'class': 'hub-field' }, [
				E('label', {}, '监听端口'),
				portInput
			]),
			E('div', { 'class': 'hub-field wide' }, [
				E('label', {}, '公网 / 反代访问前缀（可选）'),
				publicUrlInput
			]),
			E('div', { 'class': 'hub-setting-line wide bb-sub-toggle-card' }, [
				E('div', { 'class': 'hub-setting-copy' }, [
					E('strong', {}, '自动附带「内网回家」节点与 LAN 分流规则'),
					E('p', { 'class': 'small muted' }, '开启后自动把「设置 → 内网回家」的节点与置顶内网规则打入导出的客户端配置。')
				]),
				includeHomeSwitch
			]),
			homeDisabledWarn,
			tlsFold
		]),
		E('div', { 'class': 'bb-sub-actions' }, [
			saveStatusEl,
			E('div', { 'class': 'button-row' }, [resetBtn, saveBtn])
		])
	]);

	function updateHomeWarn() {
		homeDisabledWarn.hidden = !(includeHomeSwitch.checked && !state.home_enabled);
	}

	function renderProfileLinks(profiles) {
		var list = Array.isArray(profiles) ? profiles : [];
		profileSectionEl.hidden = list.length === 0;
		if (!list.length) {
			profileListEl.replaceChildren();
			return;
		}
		var rows = list.map(function(item) {
			var title = item.label || item.id;
			var tags = [];
			if (item.is_merged) tags.push(UI.tag('合并', 'neutral'));
			if (item.active) tags.push(UI.tag('当前选用', ''));
			var primaryUrl = item.public_url || item.lan_url || '';
			var btns = [];
			if (item.public_url) {
				var copyPub = UI.button('复制公网', function() { copyText(item.public_url, title + ' 公网链接'); }, 'primary', 'copy');
				var copyLan = UI.button('复制内网', function() { copyText(item.lan_url, title + ' 内网链接'); }, '', 'copy');
				copyLan.disabled = !item.lan_url;
				btns.push(copyPub, copyLan);
			} else {
				var onlyLan = UI.button('复制内网', function() { copyText(item.lan_url, title + ' 内网链接'); }, 'primary', 'copy');
				onlyLan.disabled = !item.lan_url;
				btns.push(onlyLan);
			}
			var qrBtn = UI.button('二维码', function() { showQrModal(title + ' 订阅二维码', primaryUrl); }, '', 'grid');
			qrBtn.disabled = !primaryUrl;
			btns.push(qrBtn);

			return E('div', { 'class': 'bb-sub-profile-row' }, [
				E('div', { 'class': 'bb-sub-profile-info' }, [
					E('div', { 'class': 'bb-sub-profile-title' }, [
						E('strong', {}, title),
						E('span', { 'class': 'small muted mono' }, item.id)
					].concat(tags)),
					E('div', { 'class': 'small muted' }, fmtUsageSummary(item)),
					E('div', { 'class': 'bb-sub-profile-url mono', title: primaryUrl }, primaryUrl || '请先生成订阅 Token')
				]),
				E('div', { 'class': 'button-row bb-sub-profile-actions' }, btns)
			]);
		});
		profileListEl.replaceChildren.apply(profileListEl, rows);
	}

	function rebuildProfileOptions(profiles, currentVal) {
		var list = Array.isArray(profiles) ? profiles : [];
		profileSel.replaceChildren(E('option', { value: '' }, '跟随当前选用订阅'));
		list.forEach(function(item) {
			var prefix = item.is_merged ? '[合并] ' : '';
			var suffix = item.active ? '（当前选用）' : '';
			profileSel.appendChild(E('option', { value: item.id }, prefix + (item.label || item.id) + suffix));
		});
		if (currentVal && !list.some(function(item) { return item.id === currentVal; })) {
			profileSel.appendChild(E('option', { value: currentVal }, currentVal + '（已不存在）'));
		}
		profileSel.value = currentVal || '';
	}

	function populateForm(snap) {
		rebuildProfileOptions(state.profiles, snap.profile);
		subNameInput.value = snap.sub_name;
		bindModeSel.value = snap.bind_mode;
		portInput.value = snap.listen_port;
		publicUrlInput.value = snap.public_url;
		includeHomeSwitch.setValue(snap.include_home);
		tlsCertInput.value = snap.tls_cert;
		tlsKeyInput.value = snap.tls_key;
		updateHomeWarn();
	}

	function readForm(enabledFlag) {
		return {
			enabled: !!enabledFlag,
			profile: profileSel.value || '',
			sub_name: subNameInput.value.trim(),
			bind_mode: bindModeSel.value || 'lan',
			listen_port: Number(portInput.value || 8790),
			public_url: publicUrlInput.value.trim(),
			include_home: !!includeHomeSwitch.checked,
			tls_cert: tlsCertInput.value.trim(),
			tls_key: tlsKeyInput.value.trim()
		};
	}

	function isDirty() {
		if (!savedSnap) return false;
		var cur = readForm(savedSnap.enabled);
		return cur.profile !== savedSnap.profile ||
			cur.sub_name !== savedSnap.sub_name ||
			cur.bind_mode !== savedSnap.bind_mode ||
			String(cur.listen_port) !== savedSnap.listen_port ||
			cur.public_url !== savedSnap.public_url ||
			cur.include_home !== savedSnap.include_home ||
			cur.tls_cert !== savedSnap.tls_cert ||
			cur.tls_key !== savedSnap.tls_key;
	}

	function markDirty() {
		if (busy) return;
		var dirty = isDirty();
		saveStatusEl.textContent = dirty ? '有未保存的修改' : '当前配置已同步';
		resetBtn.disabled = !dirty;
	}

	function applyState(nextState) {
		state = nextState || {};
		cfg = state.config || {};
		savedSnap = snapshotFromConfig(cfg);
		populateForm(savedSnap);

		var running = !!state.running;
		var scheme = (cfg.tls_cert && cfg.tls_key) ? 'HTTPS' : 'HTTP';
		var modeLabel = cfg.bind_mode === 'local' ? '仅本机 127.0.0.1' : (cfg.bind_mode === 'wan' ? '公网直连 0.0.0.0' : '局域网 ' + (state.lan_ip || 'LAN'));
		statusTags.replaceChildren(
			UI.tag(running ? '运行中' : '已停止', running ? '' : 'neutral'),
			UI.tag(scheme + ' :' + (cfg.listen_port || 8790), 'neutral'),
			UI.tag(modeLabel, 'neutral'),
			UI.tag('fw4 入站: ' + (state.fw4_active ? '已放行' : '未放行'), state.fw4_active ? '' : 'neutral')
		);

		var meta = state.meta || null;
		statusKv.replaceChildren(
			E('span', {}, [E('strong', {}, '进程 PID：'), running && state.pid ? String(state.pid) : '—']),
			E('span', {}, [E('strong', {}, '内存占用：'), running ? fmtMem(state.memory_rss) : '—']),
			E('span', {}, [E('strong', {}, '导出来源：'), meta ? (meta.profile_label || meta.profile) : '尚未生成']),
			E('span', {}, [E('strong', {}, '节点数：'), meta && meta.proxies != null ? String(meta.proxies) : '—']),
			E('span', {}, [E('strong', {}, '最近生成：'), meta ? fmtDateTime(meta.updated_at) : '尚未生成'])
		);

		if (meta) {
			var homeBadge = meta.home_injected ? '已注入回家节点' : (meta.include_home ? '回家节点未就绪（未开启回家服务）' : '未启用注入回家节点');
			trafficNote.textContent = '客户端流量头（Subscription-Userinfo）：' + fmtUsageSummary(meta) + ' · ' + homeBadge;
		} else {
			trafficNote.textContent = '尚未生成客户端配置快照；开启服务或点击「立即重新生成」后即可通过 /sub 拉取。';
		}

		toggleBtn.querySelector('span').textContent = running ? '停止订阅分发' : '开启订阅分发';
		toggleBtn.className = 'btn ' + (running ? 'danger' : 'primary');
		restartBtn.disabled = busy || !cfg.enabled;

		var urls = state.urls || {};
		lanUrlInput.value = urls.lan || '';
		lanCopyBtn.disabled = !urls.lan;
		lanQrBtn.disabled = !urls.lan;

		var hasPub = !!urls.public;
		pubFieldRow.hidden = !hasPub;
		pubUrlInput.value = urls.public || '';
		pubHint.hidden = hasPub;
		if (!hasPub) {
			pubHint.textContent = '如需在外网不经回家直接通过域名更新订阅，请通过 Nginx / Lucky 反代并在下方填入「公网 / 反代访问前缀」。';
		}

		renderProfileLinks(state.profiles);
		nginxPre.textContent = state.nginx_snippet || '';
		markDirty();
	}

	function setBusy(v, msg) {
		busy = v;
		[toggleBtn, rebuildBtn, restartBtn, saveBtn, resetBtn, regenTokenBtn].forEach(function(b) {
			b.disabled = v;
		});
		if (!v) restartBtn.disabled = !savedSnap.enabled;
		if (msg) saveStatusEl.textContent = msg;
	}

	function runAction(act) {
		if (busy) return;
		var msgMap = {
			start: '正在生成配置并启动订阅分发…',
			stop: '正在停止订阅分发服务…',
			restart: '正在重启订阅分发服务…',
			rebuild: '正在重新生成客户端配置快照…',
			regen_token: '正在重置订阅 Token…'
		};
		setBusy(true, msgMap[act] || '正在处理…');
		callSubAction(act).then(function(res) {
			if (!res || res.ok !== true) throw new Error((res && res.error) || '操作失败');
			applyState(res);
			if (act === 'rebuild') saveStatusEl.textContent = '客户端配置已重新生成';
			else if (act === 'regen_token') saveStatusEl.textContent = 'Token 已重置';
			else saveStatusEl.textContent = res.running ? '服务运行中' : '服务已停止';
			if (opts.onNotify) opts.onNotify(saveStatusEl.textContent);
		}).catch(function(err) {
			saveStatusEl.textContent = '操作失败';
			UI.error(err);
		}).finally(function() {
			setBusy(false);
		});
	}

	function saveSettings() {
		if (busy) return;
		var payload = readForm(savedSnap.enabled);
		if (!Number.isInteger(payload.listen_port) || payload.listen_port < 1 || payload.listen_port > 65535) {
			UI.error('监听端口必须在 1 到 65535 之间');
			return;
		}
		setBusy(true, '正在保存并应用配置…');
		callSubSave(JSON.stringify(payload)).then(function(res) {
			if (!res || res.ok !== true) throw new Error((res && res.error) || '保存失败');
			applyState(res);
			saveStatusEl.textContent = res.running ? '配置已保存并热生效' : '配置已保存';
			if (opts.onNotify) opts.onNotify(saveStatusEl.textContent);
		}).catch(function(err) {
			saveStatusEl.textContent = '保存失败';
			UI.error(err);
		}).finally(function() {
			setBusy(false);
		});
	}

	[profileSel, bindModeSel].forEach(function(el) { el.addEventListener('change', markDirty); });
	[subNameInput, portInput, publicUrlInput, tlsCertInput, tlsKeyInput].forEach(function(el) {
		el.addEventListener('input', markDirty);
	});

	applyState(state);
	return {
		element: E('div', { 'class': 'bb-sub-page' }, [heroPanel, linksPanel, formPanel]),
		refresh: function() {
			return callSubInfo().then(function(data) {
				if (data && data.ok === true) applyState(data);
			}).catch(function() {});
		}
	};
}

return baseclass.extend({
	create: function(opts) {
		var host = E('div', { 'class': 'bb-sub-host' });
		var panelObj = null, loaded = false, loading = null;

		function loadInfo(force) {
			if (loading) return loading;
			if (loaded && !force && panelObj) return panelObj.refresh();
			host.replaceChildren(UI.skeleton('cards'));
			loading = callSubInfo().then(function(data) {
				if (!data || data.ok !== true) throw new Error((data && data.error) || '无法读取订阅分发配置');
				loaded = true;
				panelObj = buildPanel(data, opts);
				host.replaceChildren(panelObj.element);
			}).catch(function(err) {
				host.replaceChildren(UI.panel('订阅分发（/sub）', 'link', [
					E('p', { 'class': 'bb-sub-warn', role: 'alert' }, '无法读取订阅分发状态：' + ((err && err.message) || err)),
					UI.button('重试', function() { return loadInfo(true); }, '', 'refresh')
				]));
			}).finally(function() {
				loading = null;
			});
			return loading;
		}

		return {
			element: host,
			activate: function() { return loadInfo(false); },
			reload: function() { return loadInfo(true); }
		};
	}
});
