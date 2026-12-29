'use strict';
'require baseclass';
'require rpc';
'require uci';
'require ui';
'require bettbox.core as Core';

var callService = rpc.declare({ object: 'bettbox', method: 'service_action', params: ['action'] });
var callProfiles = rpc.declare({ object: 'bettbox', method: 'get_profiles' });
var callScripts = rpc.declare({ object: 'bettbox', method: 'get_scripts' });
var callCommit = rpc.declare({ object: 'uci', method: 'commit', params: ['config'] });

var activeOverlay = null;
var wiredShortcut = false;

function matchesQuery(item, tokens) {
	if (!tokens.length) return true;
	var hay = item.haystack;
	for (var i = 0; i < tokens.length; i++) {
		if (hay.indexOf(tokens[i]) < 0) return false;
	}
	return true;
}

function makeItem(opts) {
	var parts = [opts.title || '', opts.subtitle || '', opts.group || '', opts.keywords || ''];
	return {
		id: opts.id || '',
		group: opts.group || '快捷项',
		title: opts.title || '',
		subtitle: opts.subtitle || '',
		badge: opts.badge || '',
		icon: opts.icon || 'search',
		tint: opts.tint || 'blue',
		priority: opts.priority || 0,
		haystack: parts.join(' ').toLowerCase(),
		run: opts.run
	};
}

function buildStaticItems(deps) {
	var items = [];
	function navItem(id, title, subtitle, pageId, query, iconName, tint, kw) {
		var href = L.url('admin', 'services', 'bettbox', pageId) + (query || '');
		items.push(makeItem({
			id: id,
			group: '页面导航',
			title: title,
			subtitle: subtitle,
			icon: iconName,
			tint: tint,
			keywords: kw || '',
			priority: 10,
			run: function() { return deps.navigate(pageId, href, false); }
		}));
	}

	navItem('p-overview', '概览', '运行状态、策略出口占比、7 步转发路径与连通性', 'overview', '', 'grid', 'blue', 'home dashboard status overview 首页');
	navItem('p-proxies', '代理', '策略组与节点测速、选择出口', 'proxies', '', 'route', 'green', 'nodes proxy group 节点 测速');
	navItem('p-connections', '连接', '活跃连接列表、按连接一键建规则', 'connections', '', 'link', 'purple', 'conn active rule 连接 规则');
	navItem('p-profiles', '配置（订阅与脚本）', '订阅导入、合并订阅、JS 脚本与自建节点库', 'profiles', '', 'file', 'orange', 'sub subscription script node 订阅 脚本 节点库');
	navItem('p-toolbox', '诊断工具箱', '网络健康检查、路由追踪、解锁与测速', 'toolbox', '', 'terminal', 'blue', 'tools health ping speedtest 工具');
	navItem('p-logs', '实时日志', '查看核心运行日志与过滤级别', 'toolbox', '?tool=logs', 'list', 'orange', 'log debug error 日志');
	navItem('p-trace', '路由追踪', '按域名或 IP 模拟核心完整规则命中', 'toolbox', '?tool=trace', 'activity', 'blue', 'route trace 规则 追踪');
	navItem('p-settings-general', '设置 · 常规与外观', '日志级别、看门狗自愈、主题风格与配色', 'settings', '?category=general', 'settings', 'teal', 'theme appearance watchdog 外观 主题 看门狗');
	navItem('p-settings-network', '设置 · 网络与代理', 'TUN / TPROXY / DNS / 端口与 Sniffer', 'settings', '?category=network', 'globe', 'blue', 'tun tproxy dns port sniffer 透明代理');
	navItem('p-settings-devices', '设置 · 设备控制', '局域网设备 MAC 白名单 / 黑名单分流', 'settings', '?category=devices', 'lan', 'teal', 'mac device lan 设备 控制');
	navItem('p-settings-resources', '设置 · 资源与维护', 'Geo 数据更新、内核/软件包升级与备份恢复', 'settings', '?category=resources', 'download', 'teal', 'geo update backup upgrade 更新 备份');

	function modeAction(mode, label, desc) {
		items.push(makeItem({
			id: 'act-mode-' + mode,
			group: '快捷操作',
			title: '切换模式：' + label,
			subtitle: desc,
			icon: 'bolt',
			tint: 'orange',
			keywords: 'mode ' + mode + ' 模式 切换',
			priority: 8,
			run: function() {
				return Core.patch('/configs', { mode: mode }).catch(function() {}).then(function() {
					return uci.load('bettbox');
				}).then(function() {
					uci.set('bettbox', 'config', 'mode', mode);
					return uci.save();
				}).then(function() {
					return callCommit('bettbox');
				}).then(function() {
					ui.addNotification(null, E('p', {}, '已切换为' + label), 'info');
				});
			}
		}));
	}
	modeAction('rule', '规则分流 (Rule)', '按分流规则智能决定代理或直连');
	modeAction('global', '全局代理 (Global)', '所有出站流量均通过 GLOBAL 代理组');
	modeAction('direct', '全部直连 (Direct)', '绕过代理节点，全部流量直接出站');

	items.push(makeItem({
		id: 'act-restart',
		group: '快捷操作',
		title: '重启代理核心服务',
		subtitle: '重新渲染配置并重启 Mihomo 服务',
		icon: 'refresh',
		tint: 'green',
		keywords: 'restart reload service 重启 重载 服务',
		priority: 7,
		run: function() {
			return callService('restart').then(deps.operation).then(function() {
				ui.addNotification(null, E('p', {}, 'Bettbox 服务已重启'), 'info');
			});
		}
	}));
	items.push(makeItem({
		id: 'act-toggle-scheme',
		group: '快捷操作',
		title: '切换浅色 / 深色模式',
		subtitle: '立即切换当前浏览器外观明暗配色',
		icon: 'eye',
		tint: 'purple',
		keywords: 'dark light theme 暗色 浅色 深色 主题',
		priority: 6,
		run: function() {
			var dark = document.body.dataset.bbScheme === 'dark';
			deps.setAppearance({ mode: dark ? 'light' : 'dark' });
		}
	}));
	items.push(makeItem({
		id: 'act-theme-picker',
		group: '快捷操作',
		title: '打开主题与风格设置',
		subtitle: '调整 Meridian / Apple / 跟随宿主 与 5 种主题色',
		icon: 'palette',
		tint: 'purple',
		keywords: 'style accent meridian apple host 风格 配色 主题色',
		priority: 6,
		run: function() { deps.themePicker(); }
	}));

	return items;
}

function closePalette(restoreFocus) {
	if (!activeOverlay) return;
	var cur = activeOverlay;
	activeOverlay = null;
	if (cur.onKey) document.removeEventListener('keydown', cur.onKey, true);
	if (cur.backdrop && cur.backdrop.parentNode) cur.backdrop.parentNode.removeChild(cur.backdrop);
	if (restoreFocus && cur.opener && typeof cur.opener.focus === 'function' && cur.opener.isConnected) {
		try { cur.opener.focus(); } catch (_) {}
	}
}

function openPalette(deps) {
	if (activeOverlay) {
		closePalette(true);
		return;
	}
	var host = document.querySelector('.bb-app[data-bb-page]') || document.body;
	var opener = document.activeElement;
	var staticItems = buildStaticItems(deps);
	var dynamicItems = [];
	var filtered = [];
	var selectedIdx = 0;
	var loadingDynamic = true;

	var input = E('input', {
		type: 'search',
		'class': 'bb-cmdk-input',
		placeholder: '搜索页面、节点（回车即切）、订阅、脚本或快捷操作…',
		'aria-label': '全局命令搜索',
		autocomplete: 'off',
		spellcheck: 'false'
	});
	var statusEl = E('span', { 'class': 'bb-cmdk-status muted' }, '正在索引节点与配置…');
	var listEl = E('div', { 'class': 'bb-cmdk-list', role: 'listbox', 'aria-label': '搜索结果' });
	var escHint = E('kbd', { 'class': 'bb-cmdk-kbd' }, 'ESC');

	var panel = E('div', { 'class': 'bb-cmdk-panel', role: 'dialog', 'aria-modal': 'true', 'aria-label': '全局命令面板' }, [
		E('div', { 'class': 'bb-cmdk-head' }, [
			deps.icon('search'),
			input,
			escHint
		]),
		listEl,
		E('div', { 'class': 'bb-cmdk-foot' }, [
			E('span', { 'class': 'bb-cmdk-hints' }, [
				E('kbd', { 'class': 'bb-cmdk-kbd' }, '↑↓'), document.createTextNode(' 选择 '),
				E('kbd', { 'class': 'bb-cmdk-kbd' }, '↵'), document.createTextNode(' 执行')
			]),
			statusEl
		])
	]);
	var backdrop = E('div', { 'class': 'bb-cmdk-backdrop' }, [panel]);
	backdrop.addEventListener('mousedown', function(ev) {
		if (ev.target === backdrop) closePalette(true);
	});

	function execute(item) {
		if (!item || typeof item.run !== 'function') return;
		closePalette(false);
		try {
			var res = item.run();
			if (res && typeof res.then === 'function') {
				res.catch(function(err) { deps.error(err); });
			}
		} catch (err) {
			deps.error(err);
		}
	}

	function renderList() {
		var raw = String(input.value || '').trim().toLowerCase();
		var tokens = raw ? raw.split(/\s+/).filter(Boolean) : [];
		var pool = staticItems.concat(dynamicItems);
		var matched = pool.filter(function(item) {
			if (!tokens.length && item.group === '切换节点') return false;
			return matchesQuery(item, tokens);
		});
		if (tokens.length) {
			matched = matched.slice(0, 48);
		}
		filtered = matched;
		if (selectedIdx >= filtered.length) selectedIdx = 0;

		if (!filtered.length) {
			listEl.replaceChildren(E('div', { 'class': 'bb-cmdk-empty muted small' }, '没有找到匹配项，试试输入节点地区、页面名或设置关键词。'));
			return;
		}

		var nodes = [];
		var lastGroup = '';
		filtered.forEach(function(item, idx) {
			if (item.group !== lastGroup) {
				lastGroup = item.group;
				nodes.push(E('div', { 'class': 'bb-cmdk-group' }, lastGroup));
			}
			var btn = E('button', {
				type: 'button',
				role: 'option',
				'class': 'bb-cmdk-item' + (idx === selectedIdx ? ' is-active' : ''),
				'aria-selected': String(idx === selectedIdx),
				'data-idx': String(idx)
			}, [
				deps.badge(item.icon, 'bb-cmdk-ico', item.tint),
				E('span', { 'class': 'bb-cmdk-text' }, [
					E('strong', {}, item.title),
					item.subtitle ? E('small', {}, item.subtitle) : document.createTextNode('')
				]),
				item.badge ? E('span', { 'class': 'bb-cmdk-badge mono' }, item.badge) : document.createTextNode('')
			]);
			btn.addEventListener('mouseenter', function() {
				if (selectedIdx === idx) return;
				selectedIdx = idx;
				highlightOnly();
			});
			btn.addEventListener('click', function() { execute(item); });
			nodes.push(btn);
		});
		listEl.replaceChildren.apply(listEl, nodes);
	}

	function highlightOnly() {
		var buttons = listEl.querySelectorAll('.bb-cmdk-item');
		Array.prototype.forEach.call(buttons, function(btn) {
			var on = Number(btn.dataset.idx) === selectedIdx;
			btn.classList.toggle('is-active', on);
			btn.setAttribute('aria-selected', String(on));
			if (on && typeof btn.scrollIntoView === 'function') {
				btn.scrollIntoView({ block: 'nearest' });
			}
		});
	}

	input.addEventListener('input', function() {
		selectedIdx = 0;
		renderList();
	});

	function onKey(ev) {
		if (!activeOverlay) return;
		if (ev.key === 'Escape') {
			ev.preventDefault();
			ev.stopPropagation();
			closePalette(true);
		} else if (ev.key === 'ArrowDown') {
			ev.preventDefault();
			if (filtered.length) {
				selectedIdx = (selectedIdx + 1) % filtered.length;
				highlightOnly();
			}
		} else if (ev.key === 'ArrowUp') {
			ev.preventDefault();
			if (filtered.length) {
				selectedIdx = (selectedIdx - 1 + filtered.length) % filtered.length;
				highlightOnly();
			}
		} else if (ev.key === 'Enter') {
			if (filtered[selectedIdx]) {
				ev.preventDefault();
				execute(filtered[selectedIdx]);
			}
		}
	}

	document.addEventListener('keydown', onKey, true);
	host.appendChild(backdrop);
	activeOverlay = { backdrop: backdrop, onKey: onKey, opener: opener };
	renderList();
	window.setTimeout(function() { try { input.focus(); } catch (_) {} }, 10);

	/* Async index: proxies + profiles + scripts */
	Promise.all([
		Core.get('/proxies').catch(function() { return null; }),
		callProfiles().catch(function() { return null; }),
		callScripts().catch(function() { return null; })
	]).then(function(results) {
		if (!activeOverlay || activeOverlay.backdrop !== backdrop) return;
		var extra = [];
		var proxiesRes = results[0];
		var proxies = proxiesRes && proxiesRes.data && proxiesRes.data.proxies;
		var nodeCount = 0;
		if (proxies && typeof proxies === 'object') {
			var selectors = Object.values(proxies).filter(function(g) {
				return g && g.type === 'Selector' && !g.hidden && g.name !== 'GLOBAL' && Array.isArray(g.all);
			});
			selectors.forEach(function(g) {
				extra.push(makeItem({
					id: 'grp-' + g.name,
					group: '策略组',
					title: g.name,
					subtitle: '当前出口：' + (g.now || '—') + ' · 共 ' + g.all.length + ' 项',
					badge: '代理组',
					icon: 'route',
					tint: 'green',
					keywords: 'group proxy ' + g.name + ' ' + (g.now || ''),
					run: function() {
						return deps.navigate('proxies', L.url('admin', 'services', 'bettbox', 'proxies') + '?group=' + encodeURIComponent(g.name), false);
					}
				}));
				g.all.slice(0, 120).forEach(function(nodeName) {
					if (nodeCount >= 400) return;
					nodeCount++;
					var nodeObj = proxies[nodeName];
					var delay = 0;
					if (nodeObj && Array.isArray(nodeObj.history) && nodeObj.history.length) {
						var last = nodeObj.history[nodeObj.history.length - 1];
						delay = last && Number(last.delay) || 0;
					}
					extra.push(makeItem({
						id: 'sw-' + g.name + '-' + nodeName,
						group: '切换节点',
						title: nodeName,
						subtitle: '切换策略组「' + g.name + '」出口' + (g.now === nodeName ? '（当前使用中）' : ''),
						badge: delay > 0 ? (delay + ' ms') : (nodeObj && nodeObj.type || ''),
						icon: 'bolt',
						tint: g.now === nodeName ? 'green' : 'blue',
						keywords: g.name + ' ' + nodeName + ' ' + (nodeObj && nodeObj.type || ''),
						run: function() {
							return Core.put('/proxies/' + encodeURIComponent(g.name), { name: nodeName }).then(function() {
								ui.addNotification(null, E('p', {}, '已将「' + g.name + '」切换至 ' + nodeName), 'info');
							});
						}
					}));
				});
			});
		}
		var profiles = results[1] && Array.isArray(results[1].profiles) ? results[1].profiles : [];
		profiles.forEach(function(p) {
			extra.push(makeItem({
				id: 'sub-' + p.id,
				group: '订阅与脚本',
				title: p.label || p.id,
				subtitle: '订阅配置 · ' + p.id,
				badge: '订阅',
				icon: 'file',
				tint: 'orange',
				keywords: 'profile sub ' + (p.label || '') + ' ' + p.id,
				run: function() { return deps.navigate('profiles', L.url('admin', 'services', 'bettbox', 'profiles'), false); }
			}));
		});
		var scripts = results[2] && Array.isArray(results[2].scripts) ? results[2].scripts : [];
		scripts.forEach(function(s) {
			extra.push(makeItem({
				id: 'scr-' + s.name,
				group: '订阅与脚本',
				title: s.name + '.js',
				subtitle: 'JS 覆写脚本',
				badge: '脚本',
				icon: 'code',
				tint: 'purple',
				keywords: 'script js ' + s.name,
				run: function() { return deps.navigate('profiles', L.url('admin', 'services', 'bettbox', 'profiles'), false); }
			}));
		});

		dynamicItems = extra;
		loadingDynamic = false;
		statusEl.textContent = nodeCount ? ('已索引 ' + nodeCount + ' 个节点切换项 · 输入关键词过滤') : '输入关键词筛选页面、设置或快捷操作';
		renderList();
	});
}

function wireShortcut(deps) {
	if (wiredShortcut || typeof document === 'undefined') return;
	wiredShortcut = true;
	document.addEventListener('keydown', function(ev) {
		if (!(ev.metaKey || ev.ctrlKey) || ev.altKey || ev.shiftKey) return;
		if (String(ev.key || '').toLowerCase() !== 'k') return;
		if (!document.querySelector('.bb-app[data-bb-page]')) return;
		var target = ev.target;
		if (target && target.tagName === 'TEXTAREA') return;
		ev.preventDefault();
		openPalette(deps);
	});
}

return baseclass.extend({
	open: openPalette,
	close: closePalette,
	wire: wireShortcut
});
