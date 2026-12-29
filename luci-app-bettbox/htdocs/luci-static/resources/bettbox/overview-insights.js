'use strict';
'require baseclass';
'require uci';
'require bettbox.core as Core';
'require bettbox.ui as UI';
'require bettbox.delay-stability as DelayStability';

var GROUP_TYPES = {
	Selector: '手动选择',
	URLTest: '自动测速',
	Fallback: '故障转移',
	LoadBalance: '负载均衡',
	Relay: '链式代理'
};

var BAR_COLORS = [
	'var(--bb-accent, #2563eb)',
	'#0d9488',
	'#7c3aed',
	'#ea580c',
	'#0284c7',
	'#64748b'
];

var ARTWORK_HINTS = [
	[/openai|chatgpt|gpt/i, 'chatgpt'],
	[/claude/i, 'claude'],
	[/gemini/i, 'gemini'],
	[/grok/i, 'grok'],
	[/\bai\b|人工智能|智能/i, 'ai'],
	[/netflix|奈飞/i, 'netflix'],
	[/disney|迪士尼/i, 'disney'],
	[/youtube|油管/i, 'youtube'],
	[/tiktok|抖音/i, 'tiktok'],
	[/spotify/i, 'spotify'],
	[/bilibili|哔哩/i, 'bilibili'],
	[/telegram|电报/i, 'telegram'],
	[/discord/i, 'discord'],
	[/twitter|\bx\b/i, 'twitter'],
	[/github/i, 'github'],
	[/google|谷歌/i, 'google'],
	[/apple|苹果/i, 'apple'],
	[/microsoft|微软/i, 'microsoft'],
	[/steam/i, 'steam'],
	[/game|游戏/i, 'game'],
	[/ad|广告|拦截|reject/i, 'adblock'],
	[/direct|直连|国内/i, 'direct'],
	[/auto|自动|测速/i, 'auto'],
	[/final|漏网|兜底/i, 'final'],
	[/proxy|代理|节点/i, 'proxy']
];

function inferArtwork(name) {
	var text = String(name || '');
	for (var i = 0; i < ARTWORK_HINTS.length; i++) {
		if (ARTWORK_HINTS[i][0].test(text)) return ARTWORK_HINTS[i][1];
	}
	return 'route';
}

function lastDelay(item) {
	if (!item || !Array.isArray(item.history) || !item.history.length) return 0;
	for (var i = item.history.length - 1; i >= 0; i--) {
		var d = item.history[i] && Number(item.history[i].delay);
		if (d > 0) return d;
	}
	return 0;
}

function unwrapExit(proxies, name) {
	var seen = Object.create(null);
	var cur = name;
	var hops = [];
	while (cur && !seen[cur]) {
		seen[cur] = true;
		var obj = proxies && proxies[cur];
		if (!obj) {
			hops.push({ name: cur, type: '' });
			break;
		}
		hops.push({ name: cur, type: obj.type || '', delay: lastDelay(obj) });
		if (obj.now && obj.now !== cur && proxies[obj.now]) {
			cur = obj.now;
		} else {
			break;
		}
	}
	return {
		leaf: hops.length ? hops[hops.length - 1] : { name: name || '—', type: '', delay: 0 },
		hops: hops
	};
}

function isGroup(item) {
	return item && Array.isArray(item.all) && item.all.length > 0 && item.name !== 'GLOBAL' && !item.hidden;
}

function delayTone(ms) {
	if (!ms || ms <= 0) return 'muted';
	if (ms < 120) return 'good';
	if (ms < 300) return 'ok';
	if (ms < 500) return 'warn';
	return 'bad';
}

function scoreTier(score) {
	if (score >= 85) return 'good';
	if (score >= 65) return 'ok';
	if (score >= 40) return 'warn';
	return 'bad';
}

function buildRingSvg(score, tier) {
	var svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
	svg.setAttribute('viewBox', '0 0 40 40');
	svg.setAttribute('width', '40');
	svg.setAttribute('height', '40');
	svg.setAttribute('class', 'bb-health-ring ' + (tier || 'pending'));
	svg.setAttribute('aria-hidden', 'true');
	var track = document.createElementNS('http://www.w3.org/2000/svg', 'circle');
	track.setAttribute('cx', '20');
	track.setAttribute('cy', '20');
	track.setAttribute('r', '16');
	track.setAttribute('class', 'bb-health-ring-track');
	svg.appendChild(track);
	if (typeof score === 'number' && score >= 0) {
		var pct = Math.max(0, Math.min(100, score));
		var arc = document.createElementNS('http://www.w3.org/2000/svg', 'circle');
		arc.setAttribute('cx', '20');
		arc.setAttribute('cy', '20');
		arc.setAttribute('r', '16');
		arc.setAttribute('pathLength', '100');
		arc.setAttribute('stroke-dasharray', pct + ' ' + (100 - pct));
		arc.setAttribute('transform', 'rotate(-90 20 20)');
		arc.setAttribute('class', 'bb-health-ring-arc');
		svg.appendChild(arc);
	}
	return svg;
}

function formatModeLabel(mode) {
	if (mode === 'global') return '全局代理 (Global)';
	if (mode === 'direct') return '全部直连 (Direct)';
	return '规则分流 (Rule)';
}

function formatDeviceLabel() {
	var mode = uci.get('bettbox', 'config', 'device_mode') || 'off';
	var macs = uci.get('bettbox', 'config', 'device_macs');
	var count = Array.isArray(macs) ? macs.length : (macs ? 1 : 0);
	if (mode === 'include') return '白名单 · ' + count + ' 台设备';
	if (mode === 'exclude') return '排除 · ' + count + ' 台设备';
	return '全网设备透明接管';
}

return baseclass.extend({
	create: function(opts) {
		opts = opts || {};
		var state = {
			status: {},
			net: {},
			proxies: null,
			connections: [],
			exits: { direct: null, proxy: null },
			ranking: new Map(),
			lastRankAt: 0,
			rankPending: false,
			showAllGroups: false,
			selectedGroup: '',
			traceMode: false,
			traceTarget: '',
			traceResult: null,
			traceBusy: false,
			traceError: ''
		};

		/* ── Card 1: 策略出口一览 + 实时流量占比 + 主出口健康度 ── */
		var groupCountTag = UI.tag('0 组', 'neutral');
		var healthStrip = E('div', { 'class': 'bb-health-strip', hidden: true });
		var ratioMeta = E('span', { 'class': 'bb-ratio-meta' }, '等待活跃流量…');
		var ratioBar = E('div', { 'class': 'bb-ratio-bar', role: 'img', 'aria-label': '策略组实时流量占比' });
		var ratioWrap = E('div', { 'class': 'bb-ratio-wrap' }, [
			E('div', { 'class': 'bb-ratio-head' }, [E('span', { 'class': 'small muted' }, '实时流量占比'), ratioMeta]),
			ratioBar
		]);
		var groupList = E('div', { 'class': 'bb-exit-group-list' });
		var expandBtn = UI.button('展开全部', function() {
			state.showAllGroups = !state.showAllGroups;
			renderPolicyCard();
		}, 'text small');
		expandBtn.hidden = true;
		var groupFooter = E('div', { 'class': 'bb-exit-group-foot' }, [expandBtn]);

		var policyCard = E('section', { 'class': 'panel bb-policy-overview-card' }, [
			E('div', { 'class': 'panel-head' }, [
				E('div', { 'class': 'bb-panel-title-group' }, [
					E('h2', {}, [UI.badge('route', 'bb-section-icon', 'green'), document.createTextNode('策略出口与健康度')]),
					groupCountTag
				]),
				UI.button('管理代理', function() {
					if (typeof opts.onNavigateProxy === 'function') opts.onNavigateProxy('');
				}, 'small', 'chevron')
			]),
			healthStrip,
			ratioWrap,
			groupList,
			groupFooter
		]);

		/* ── Card 2: 7 步流量转发路径可视化 ── */
		var groupSelect = E('select', { 'class': 'field bb-select-compact', 'aria-label': '选择要查看的策略组' });
		groupSelect.addEventListener('change', function() {
			state.selectedGroup = groupSelect.value;
			state.traceMode = false;
			state.traceResult = null;
			state.traceError = '';
			renderTraceCard();
		});
		var traceInput = E('input', {
			type: 'search',
			'class': 'field bb-trace-input',
			placeholder: '输入域名/IP 追踪，如 openai.com',
			'aria-label': '输入域名或 IP 实时追踪转发路径'
		});
		var traceResetBtn = UI.button('返回总览', function() {
			state.traceMode = false;
			state.traceResult = null;
			state.traceError = '';
			traceInput.value = '';
			renderTraceCard();
		}, 'small');
		traceResetBtn.hidden = true;

		function runLiveTrace() {
			var target = String(traceInput.value || '').trim();
			if (!target) {
				state.traceMode = false;
				state.traceResult = null;
				state.traceError = '';
				renderTraceCard();
				return Promise.resolve();
			}
			if (!state.status || !state.status.running) {
				state.traceMode = true;
				state.traceTarget = target;
				state.traceResult = null;
				state.traceError = '代理核心未运行，启动后可实时追踪。';
				renderTraceCard();
				return Promise.resolve();
			}
			state.traceMode = true;
			state.traceTarget = target;
			state.traceBusy = true;
			state.traceError = '';
			renderTraceCard();
			return Core.get('/bettbox/trace?target=' + encodeURIComponent(target) + '&network=tcp&port=443').then(function(res) {
				state.traceResult = res && res.data ? res.data : null;
				if (!state.traceResult || state.traceResult.error) {
					state.traceError = (state.traceResult && state.traceResult.error) || '追踪未返回结果';
				}
			}).catch(function(err) {
				state.traceResult = null;
				state.traceError = (err && err.message) || '核心暂不支持或追踪失败';
			}).finally(function() {
				state.traceBusy = false;
				renderTraceCard();
			});
		}

		traceInput.addEventListener('keydown', function(ev) {
			if (ev.key === 'Enter') {
				ev.preventDefault();
				runLiveTrace();
			}
		});
		var traceRunBtn = UI.button('追踪', runLiveTrace, 'primary small', 'search');
		var traceSummary = E('div', { 'class': 'bb-trace-summary' });
		var tracePipeline = E('div', { 'class': 'bb-trace-pipeline' });

		var traceCard = E('section', { 'class': 'panel section-gap bb-trace-card' }, [
			E('div', { 'class': 'panel-head bb-trace-head' }, [
				E('div', { 'class': 'bb-panel-title-group' }, [
					E('h2', {}, [UI.badge('activity', 'bb-section-icon', 'blue'), document.createTextNode('流量转发路径')]),
					E('span', { 'class': 'small muted bb-trace-subtitle' }, '选择策略组总览，或输入域名实时追踪核心命中链路')
				]),
				E('div', { 'class': 'bb-trace-controls' }, [
					groupSelect,
					E('div', { 'class': 'bb-trace-search' }, [traceInput, traceRunBtn, traceResetBtn])
				])
			]),
			traceSummary,
			tracePipeline
		]);

		var wrap = E('div', { 'class': 'bb-overview-insights' }, [policyCard, traceCard]);

		function collectGroupMetrics() {
			var proxies = state.proxies || {};
			var conns = Array.isArray(state.connections) ? state.connections : [];
			var groups = Object.values(proxies).filter(isGroup);
			var groupMap = Object.create(null);
			groups.forEach(function(g) { groupMap[g.name] = g; });

			var statsByGroup = Object.create(null);
			var directBytes = 0, directConns = 0, rejectConns = 0, totalBytes = 0;

			conns.forEach(function(c) {
				var bytes = (Number(c.upload) || 0) + (Number(c.download) || 0);
				var chains = Array.isArray(c.chains) ? c.chains : [];
				var leaf = chains[0] || '';
				if (/^REJECT/i.test(leaf)) {
					rejectConns++;
					return;
				}
				totalBytes += bytes;
				if (/^DIRECT$/i.test(leaf)) {
					directBytes += bytes;
					directConns++;
					return;
				}
				var matchedGroup = '';
				for (var i = chains.length - 1; i >= 0; i--) {
					if (groupMap[chains[i]]) {
						matchedGroup = chains[i];
						break;
					}
				}
				if (!matchedGroup && chains.length) {
					matchedGroup = chains[chains.length - 1];
				}
				if (matchedGroup) {
					if (!statsByGroup[matchedGroup]) statsByGroup[matchedGroup] = { bytes: 0, conns: 0 };
					statsByGroup[matchedGroup].bytes += bytes;
					statsByGroup[matchedGroup].conns += 1;
				}
			});

			var rows = groups.map(function(g) {
				var st = statsByGroup[g.name] || { bytes: 0, conns: 0 };
				var resolved = unwrapExit(proxies, g.now || '');
				var weight = (st.bytes > 0 ? 1e12 + st.bytes : 0) + (st.conns > 0 ? 1e8 + st.conns * 1e4 : 0);
				if (/默认代理|^PROXY$|^Proxy$|节点选择/i.test(g.name)) weight += 5e11;
				return {
					name: g.name,
					type: g.type || 'Selector',
					now: g.now || '—',
					leaf: resolved.leaf,
					hops: resolved.hops,
					all: g.all || [],
					bytes: st.bytes,
					conns: st.conns,
					pct: totalBytes > 0 ? (st.bytes / totalBytes * 100) : 0,
					weight: weight
				};
			});

			rows.sort(function(a, b) {
				if (b.weight !== a.weight) return b.weight - a.weight;
				return a.name.localeCompare(b.name);
			});

			return {
				rows: rows,
				directBytes: directBytes,
				directConns: directConns,
				rejectConns: rejectConns,
				totalBytes: totalBytes
			};
		}

		function refreshRanking(rows) {
			if (!state.status || !state.status.running || !rows.length) return;
			var now = Date.now();
			if (state.rankPending || now - state.lastRankAt < 25000) return;
			var targets = [];
			var seen = Object.create(null);
			rows.slice(0, 6).forEach(function(r) {
				var nodeName = r.leaf && r.leaf.name;
				if (nodeName && !seen[nodeName] && !/^(DIRECT|REJECT)/i.test(nodeName)) {
					seen[nodeName] = true;
					targets.push({ name: nodeName });
				}
			});
			if (!targets.length) return;
			state.rankPending = true;
			DelayStability.fetchRanking(targets).then(function(map) {
				state.ranking = map;
				state.lastRankAt = Date.now();
				renderPolicyCard();
			}).finally(function() {
				state.rankPending = false;
			});
		}

		function resolvePrimaryRow(rows) {
			if (!rows.length) return null;
			var hit = rows.find(function(r) { return (/^(默认代理|PROXY|Proxy|节点选择)$/i).test(r.name); });
			return hit || rows[0];
		}

		function renderHealthStrip(rows) {
			if (!state.status || !state.status.running || state.status.mode === 'direct') {
				healthStrip.hidden = true;
				return;
			}
			var primary = resolvePrimaryRow(rows);
			if (!primary || !primary.leaf || !primary.leaf.name) {
				healthStrip.hidden = true;
				return;
			}
			var nodeName = primary.leaf.name;
			var info = state.ranking.get(nodeName);
			var hasScore = info && typeof info.score === 'number' && info.score >= 0;
			var tier = hasScore ? scoreTier(info.score) : 'pending';
			var median = info && info.median > 0 ? Math.round(info.median) + ' ms' : (primary.leaf.delay > 0 ? primary.leaf.delay + ' ms' : '—');
			var swing = info && typeof info.swing === 'number' && info.swing >= 0 ? Math.round(info.swing) + ' ms' : '—';
			var loss = info && typeof info.availability === 'number' && info.availability >= 0
				? ((1 - info.availability) * 100).toFixed(info.availability === 1 ? 0 : 1) + '%'
				: '—';
			var avail = info && typeof info.availability === 'number' && info.availability >= 0
				? (info.availability * 100).toFixed(info.availability === 1 ? 0 : 1) + '%'
				: '—';

			var scoreBox = E('div', { 'class': 'bb-health-score-box' }, [
				buildRingSvg(hasScore ? info.score : null, tier),
				E('div', { 'class': 'bb-health-score-text' }, [
					E('span', { 'class': 'bb-health-kpi-label' }, '主出口健康度'),
					E('strong', { 'class': 'bb-health-kpi-val ' + tier }, hasScore ? (info.score + ' 分') : '采样中')
				])
			]);

			function kpi(label, val, sub) {
				return E('div', { 'class': 'bb-health-kpi' }, [
					E('span', { 'class': 'bb-health-kpi-label' }, label),
					E('strong', { 'class': 'bb-health-kpi-val mono' }, val),
					sub ? E('span', { 'class': 'bb-health-kpi-sub' }, sub) : document.createTextNode('')
				]);
			}

			var historyBtn = UI.button('走势', function() {
				DelayStability.openHistoryModal({
					name: nodeName,
					member: nodeName,
					members: primary.all
				});
			}, 'text small', 'activity');

			healthStrip.hidden = false;
			healthStrip.replaceChildren(
				scoreBox,
				kpi('中位延迟', median, nodeName),
				kpi('延迟抖动', swing, ''),
				kpi('丢包 / 可用率', loss + ' / ' + avail, ''),
				E('div', { 'class': 'bb-health-action' }, [historyBtn])
			);
		}

		function renderPolicyCard() {
			if (!state.status || !state.status.running) {
				groupCountTag.textContent = '未运行';
				healthStrip.hidden = true;
				ratioBar.replaceChildren(E('span', { 'class': 'bb-ratio-seg is-empty', style: 'width:100%' }));
				ratioMeta.textContent = '代理核心未运行';
				groupList.replaceChildren(E('div', { 'class': 'bb-insights-empty muted small' }, '启动核心服务后自动汇总各策略组出口、实时延迟与流量占比。'));
				expandBtn.hidden = true;
				return;
			}

			var m = collectGroupMetrics();
			var rows = m.rows;
			groupCountTag.textContent = rows.length + ' 组';
			refreshRanking(rows);
			renderHealthStrip(rows);

			/* Stacked traffic ratio bar */
			var segs = [];
			if (m.totalBytes > 0) {
				var shownPct = 0;
				rows.filter(function(r) { return r.bytes > 0; }).slice(0, 5).forEach(function(r, idx) {
					var pct = Math.max(1.5, r.pct);
					shownPct += pct;
					segs.push(E('span', {
						'class': 'bb-ratio-seg',
						style: 'width:' + r.pct.toFixed(2) + '%;background:' + BAR_COLORS[idx % BAR_COLORS.length],
						title: r.name + ' · ' + r.pct.toFixed(1) + '% (' + UI.bytes(r.bytes) + ')'
					}));
				});
				var directPct = m.directBytes / m.totalBytes * 100;
				if (directPct > 0.5) {
					segs.push(E('span', {
						'class': 'bb-ratio-seg is-direct',
						style: 'width:' + directPct.toFixed(2) + '%',
						title: '直连 DIRECT · ' + directPct.toFixed(1) + '% (' + UI.bytes(m.directBytes) + ')'
					}));
				}
				ratioMeta.textContent = '直连 ' + directPct.toFixed(0) + '% · 拦截 ' + m.rejectConns + ' 次';
			} else {
				segs.push(E('span', { 'class': 'bb-ratio-seg is-empty', style: 'width:100%' }));
				ratioMeta.textContent = '直连 ' + m.directConns + ' 连接 · 拦截 ' + m.rejectConns + ' 次';
			}
			ratioBar.replaceChildren.apply(ratioBar, segs);

			if (!rows.length) {
				groupList.replaceChildren(E('div', { 'class': 'bb-insights-empty muted small' }, '当前配置暂无可见策略组。'));
				expandBtn.hidden = true;
				return;
			}

			var limit = state.showAllGroups ? rows.length : 5;
			var visible = rows.slice(0, limit);
			expandBtn.hidden = rows.length <= 5;
			expandBtn.querySelector('span').textContent = state.showAllGroups ? '收起策略组' : ('展开全部 ' + rows.length + ' 组');

			groupList.replaceChildren.apply(groupList, visible.map(function(r, idx) {
				var color = BAR_COLORS[idx % BAR_COLORS.length];
				var delayMs = r.leaf && r.leaf.delay > 0 ? r.leaf.delay : 0;
				var delayText = delayMs > 0 ? (delayMs + ' ms') : '—';
				var proto = r.leaf && r.leaf.type ? r.leaf.type : '';
				var subMeta = (GROUP_TYPES[r.type] || r.type) + (r.conns > 0 ? (' · ' + r.conns + ' 连接') : '');
				var pctText = m.totalBytes > 0 ? (r.pct >= 0.5 ? r.pct.toFixed(0) + '%' : (r.bytes > 0 ? '<1%' : '0%')) : '—';
				var item = E('button', {
					type: 'button',
					'class': 'bb-exit-group-row',
					title: '点击前往代理页管理「' + r.name + '」'
				}, [
					E('span', { 'class': 'bb-exit-group-accent', style: 'background:' + color, 'aria-hidden': 'true' }),
					E('span', { 'class': 'bb-exit-group-icon' }, UI.artwork(inferArtwork(r.name), 'route')),
					E('span', { 'class': 'bb-exit-group-name' }, [
						E('strong', {}, r.name),
						E('small', {}, subMeta)
					]),
					E('span', { 'class': 'bb-exit-group-node' }, [
						E('strong', {}, r.leaf ? r.leaf.name : r.now),
						proto ? E('span', { 'class': 'bb-exit-proto mono' }, proto) : document.createTextNode('')
					]),
					E('span', { 'class': 'bb-exit-group-right' }, [
						E('span', { 'class': 'bb-exit-delay mono ' + delayTone(delayMs) }, delayText),
						E('span', { 'class': 'bb-exit-pct mono' }, pctText)
					]),
					UI.icon('chevron')
				]);
				item.addEventListener('click', function() {
					if (typeof opts.onNavigateProxy === 'function') opts.onNavigateProxy(r.name);
				});
				return item;
			}));
		}

		function syncGroupSelect(rows) {
			var names = rows.map(function(r) { return r.name; });
			var existing = Array.from(groupSelect.options).map(function(o) { return o.value; });
			var same = names.length === existing.length && names.every(function(n, i) { return n === existing[i]; });
			if (!same) {
				groupSelect.replaceChildren.apply(groupSelect, names.length ? names.map(function(n) {
					return E('option', { value: n }, n);
				}) : [E('option', { value: '' }, '暂无策略组')]);
			}
			if (names.length) {
				if (!state.selectedGroup || names.indexOf(state.selectedGroup) < 0) {
					var primary = resolvePrimaryRow(rows);
					state.selectedGroup = primary ? primary.name : names[0];
				}
				groupSelect.value = state.selectedGroup;
			}
		}

		function stepCard(num, title, primary, sub, tone) {
			return E('div', { 'class': 'bb-trace-step' + (tone ? ' is-' + tone : '') }, [
				E('div', { 'class': 'bb-trace-step-head' }, [
					E('span', { 'class': 'bb-trace-num mono' }, num),
					E('span', { 'class': 'bb-trace-title' }, title)
				]),
				E('div', { 'class': 'bb-trace-primary', title: primary || '' }, primary || '—'),
				E('div', { 'class': 'bb-trace-sub', title: sub || '' }, sub || '—')
			]);
		}

		function renderTraceCard() {
			var st = state.status || {};
			var net = state.net || {};
			var lan = net.lan || {};
			var tmode = String(st.transparent_mode || 'tun').toUpperCase();
			var stack = net.stack || 'mips';
			var snifferOn = uci.get('bettbox', 'sniffer', 'enabled') === '1';
			var lanText = lan.address ? (lan.address + '/' + (lan.prefix || 24)) : 'LAN';
			var deviceText = formatDeviceLabel();

			traceResetBtn.hidden = !state.traceMode;

			if (state.traceMode) {
				if (state.traceBusy) {
					traceSummary.replaceChildren(UI.tag('实时追踪中…', 'neutral'), E('span', { 'class': 'small muted' }, '正在通过核心模拟匹配 ' + state.traceTarget));
					tracePipeline.replaceChildren(E('div', { 'class': 'bb-insights-empty muted small' }, '正在查询路由决策…'));
					return;
				}
				if (state.traceError || !state.traceResult) {
					traceSummary.replaceChildren(UI.tag('追踪异常', 'warn'), E('span', { 'class': 'small muted' }, state.traceError || '无返回数据'));
					tracePipeline.replaceChildren(E('div', { 'class': 'bb-insights-empty muted small' }, state.traceError || '无法追踪目标域名'));
					return;
				}
				var tr = state.traceResult;
				var chains = Array.isArray(tr.chains) ? tr.chains : [];
				var leafChain = chains.length ? chains[chains.length - 1] : null;
				var groupChain = chains.length > 1 ? chains[0] : leafChain;
				var isDirect = (leafChain && /^DIRECT$/i.test(leafChain.name)) || tr['fallback-direct'];
				var isReject = leafChain && /^REJECT/i.test(leafChain.name);
				var exitInfo = isDirect ? state.exits.direct : state.exits.proxy;
				var exitIp = exitInfo && exitInfo.ip ? exitInfo.ip : (isReject ? '已拦截' : '待检测');
				var exitRegion = exitInfo && exitInfo.region ? exitInfo.region : (isReject ? '不发出站请求' : '点上方网络检查获取');
				var resolvedText = tr['dst-ip'] || (Array.isArray(tr['resolved-ips']) && tr['resolved-ips'][0]) || '域名直匹（未触发解析）';
				var matchedText = tr.matched ? (tr.matched.type + (tr.matched.payload ? ' · ' + tr.matched.payload : '')) : (tr.mode === 'global' ? '全局代理' : '默认兜底');
				var totalMs = ((Number(tr['resolve-time']) || 0) + (Number(tr['match-time']) || 0)).toFixed(1);
				var leafDelay = leafChain && state.proxies && state.proxies[leafChain.name] ? lastDelay(state.proxies[leafChain.name]) : 0;

				traceSummary.replaceChildren(
					UI.tag(isReject ? '规则拦截' : (isDirect ? '直连放行' : '代理转发'), isReject ? 'warn' : (isDirect ? 'neutral' : '')),
					E('span', { 'class': 'small muted mono' }, (tr.host || tr.target) + ':' + (tr.port || 443)),
					E('span', { 'class': 'small muted' }, '规则遍历 ' + (tr.checked || 0) + '/' + (tr.total || 0) + ' · 决策耗时 ' + totalMs + ' ms')
				);

				var traceSteps = [
					stepCard('01', '局域网入口', lanText, deviceText),
					stepCard('02', '流量接管', tmode, tmode === 'TUN' ? ('虚拟网卡 · ' + stack + ' 栈') : '策略路由透明接管'),
					stepCard('03', '域名识别', (tr['dns-mode'] || 'DNS') + (snifferOn ? ' + Sniff' : ''), resolvedText),
					stepCard('04', '路由匹配', matchedText, '模式：' + formatModeLabel(tr.mode), 'accent'),
					stepCard('05', '策略组', groupChain ? groupChain.name : '—', groupChain ? (GROUP_TYPES[groupChain.type] || groupChain.type || '直出') : '—'),
					stepCard('06', '当前出口', leafChain ? leafChain.name : '—', (leafChain && leafChain.type ? leafChain.type : '出站') + (leafDelay > 0 ? (' · ' + leafDelay + ' ms') : ''), isReject ? 'warn' : 'good'),
					stepCard('07', '出口 IP', exitIp, exitRegion)
				];
				paintSteps(traceSteps);
				return;
			}

			/* Overview mode by selected policy group */
			var m = collectGroupMetrics();
			syncGroupSelect(m.rows);
			var row = m.rows.find(function(r) { return r.name === state.selectedGroup; }) || resolvePrimaryRow(m.rows);

			if (!st.running) {
				traceSummary.replaceChildren(UI.tag('核心未运行', 'neutral'), E('span', { 'class': 'small muted' }, '启动服务后展示实时策略转发链路'));
				paintSteps([
					stepCard('01', '局域网入口', lanText, deviceText),
					stepCard('02', '流量接管', tmode, '待启动'),
					stepCard('03', '域名识别', snifferOn ? 'Sniff + DNS' : 'DNS 解析', '待启动'),
					stepCard('04', '路由匹配', formatModeLabel(st.mode), '未接管'),
					stepCard('05', '策略组', '—', '—'),
					stepCard('06', '当前出口', '未运行', '—'),
					stepCard('07', '出口 IP', state.exits.direct ? state.exits.direct.ip : '—', '直连出口')
				]);
				return;
			}

			var isDirectMode = st.mode === 'direct' || (row && row.leaf && /^DIRECT$/i.test(row.leaf.name));
			var isRejectMode = row && row.leaf && /^REJECT/i.test(row.leaf.name);
			var activeExit = isDirectMode ? state.exits.direct : state.exits.proxy;
			var nodeDelay = row && row.leaf && row.leaf.delay > 0 ? row.leaf.delay : 0;

			traceSummary.replaceChildren(
				UI.tag(isRejectMode ? '拦截策略' : (isDirectMode ? '直连链路' : '链路正常'), isRejectMode ? 'warn' : (isDirectMode ? 'neutral' : '')),
				E('span', { 'class': 'small muted' }, row ? ('当前预览策略组：' + row.name) : '当前全局/直连预览'),
				nodeDelay > 0 ? E('span', { 'class': 'small mono muted' }, '出口延迟 ' + nodeDelay + ' ms') : document.createTextNode('')
			);

			paintSteps([
				stepCard('01', '局域网入口', lanText, deviceText),
				stepCard('02', '流量接管', tmode, tmode === 'TUN' ? ('虚拟网卡 · ' + stack + ' 栈') : (tmode === 'OFF' ? '仅代理端口' : '透明代理接管')),
				stepCard('03', '域名识别', snifferOn ? 'Sniff + Fake-IP' : 'Fake-IP / DNS', snifferOn ? 'TLS SNI / HTTP 嗅探已启用' : '默认 DNS 分流解析'),
				stepCard('04', '路由匹配', formatModeLabel(st.mode), row && row.conns > 0 ? ('当前活跃 ' + row.conns + ' 条连接') : '按托管分流/订阅规则匹配'),
				stepCard('05', '策略组', row ? row.name : (st.mode === 'direct' ? 'DIRECT' : 'GLOBAL'), row ? ((GROUP_TYPES[row.type] || row.type) + ' · ' + row.all.length + ' 候选项') : '全局模式'),
				stepCard('06', '当前出口', row && row.leaf ? row.leaf.name : (isDirectMode ? 'DIRECT' : '—'), (row && row.leaf && row.leaf.type ? row.leaf.type : '出站') + (nodeDelay > 0 ? (' · ' + nodeDelay + ' ms') : ''), isRejectMode ? 'warn' : 'good'),
				stepCard('07', '出口 IP', activeExit && activeExit.ip ? activeExit.ip : '未检测', activeExit && activeExit.region ? activeExit.region : '点「网络检查」刷新')
			]);
		}

		function paintSteps(nodes) {
			var children = [];
			nodes.forEach(function(node, idx) {
				if (idx > 0) children.push(E('span', { 'class': 'bb-trace-arrow', 'aria-hidden': 'true' }, '→'));
				children.push(node);
			});
			tracePipeline.replaceChildren.apply(tracePipeline, children);
		}

		function renderAll() {
			renderPolicyCard();
			renderTraceCard();
		}

		return {
			element: wrap,
			update: function(ctx) {
				if (!ctx) return;
				if (ctx.status) state.status = ctx.status;
				if (ctx.net) state.net = ctx.net;
				if (ctx.proxies !== undefined) state.proxies = ctx.proxies;
				if (Array.isArray(ctx.connections)) state.connections = ctx.connections;
				renderAll();
			},
			setExitInfo: function(via, info) {
				state.exits[via] = info || null;
				renderTraceCard();
			},
			reset: function() {
				state.proxies = null;
				state.connections = [];
				state.ranking = new Map();
				state.lastRankAt = 0;
				renderAll();
			}
		};
	}
});
