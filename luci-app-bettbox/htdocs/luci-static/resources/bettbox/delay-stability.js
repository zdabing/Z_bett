'use strict';
'require baseclass';
'require ui';
'require bettbox.core as Core';
'require bettbox.ui as UI';

function scoreTier(score) {
	if (score >= 85) return 'good';
	if (score >= 65) return 'ok';
	if (score >= 40) return 'warn';
	return 'bad';
}

function formatTime(sec) {
	var d = new Date(sec * 1000);
	var m = d.getMonth() + 1, day = d.getDate(), h = d.getHours(), min = d.getMinutes();
	return (m < 10 ? '0' : '') + m + '-' + (day < 10 ? '0' : '') + day + ' ' +
		(h < 10 ? '0' : '') + h + ':' + (min < 10 ? '0' : '') + min;
}

function formatPct(val) {
	if (val == null || val < 0) return '—';
	return (val * 100).toFixed(1) + '%';
}

function buildChartSvg(points) {
	var width = 560, height = 180, padL = 44, padR = 14, padT = 14, padB = 26;
	var innerW = width - padL - padR, innerH = height - padT - padB;
	var svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
	svg.setAttribute('viewBox', '0 0 ' + width + ' ' + height);
	svg.setAttribute('class', 'bb-delay-svg');
	svg.setAttribute('role', 'img');
	svg.setAttribute('aria-label', '节点延迟历史走势图');

	if (!Array.isArray(points) || !points.length) {
		var emptyTxt = document.createElementNS('http://www.w3.org/2000/svg', 'text');
		emptyTxt.setAttribute('x', String(width / 2));
		emptyTxt.setAttribute('y', String(height / 2));
		emptyTxt.setAttribute('text-anchor', 'middle');
		emptyTxt.setAttribute('class', 'bb-delay-axis');
		emptyTxt.textContent = '暂无延迟样本';
		svg.appendChild(emptyTxt);
		return svg;
	}

	var valid = points.filter(function(p) { return p && p[1] > 0; });
	var maxDelay = valid.reduce(function(m, p) { return Math.max(m, p[1]); }, 100);
	maxDelay = Math.ceil(maxDelay / 50) * 50;
	var minTs = points[0][0], maxTs = points[points.length - 1][0];
	if (maxTs <= minTs) maxTs = minTs + 60;

	function sx(ts) { return padL + ((ts - minTs) / (maxTs - minTs)) * innerW; }
	function sy(val) { return padT + innerH - Math.min(1, Math.max(0, val / maxDelay)) * innerH; }

	[0, 0.5, 1].forEach(function(frac) {
		var y = padT + innerH * (1 - frac);
		var line = document.createElementNS('http://www.w3.org/2000/svg', 'line');
		line.setAttribute('x1', String(padL));
		line.setAttribute('x2', String(width - padR));
		line.setAttribute('y1', y.toFixed(1));
		line.setAttribute('y2', y.toFixed(1));
		line.setAttribute('class', 'bb-delay-grid');
		svg.appendChild(line);

		var label = document.createElementNS('http://www.w3.org/2000/svg', 'text');
		label.setAttribute('x', String(padL - 6));
		label.setAttribute('y', (y + 4).toFixed(1));
		label.setAttribute('text-anchor', 'end');
		label.setAttribute('class', 'bb-delay-axis');
		label.textContent = Math.round(maxDelay * frac) + 'ms';
		svg.appendChild(label);
	});

	var dParts = [];
	var penDown = false;
	points.forEach(function(p) {
		var ts = p[0], delay = p[1];
		if (delay > 0) {
			dParts.push((penDown ? 'L' : 'M') + sx(ts).toFixed(1) + ',' + sy(delay).toFixed(1));
			penDown = true;
		} else {
			penDown = false;
		}
	});
	if (dParts.length > 1) {
		var path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
		path.setAttribute('d', dParts.join(' '));
		path.setAttribute('class', 'bb-delay-line');
		svg.appendChild(path);
	}

	points.forEach(function(p) {
		var ts = p[0], delay = p[1], ok = p[2], total = p[3];
		var isFail = delay <= 0 || ok === 0;
		var dot = document.createElementNS('http://www.w3.org/2000/svg', 'circle');
		dot.setAttribute('cx', sx(ts).toFixed(1));
		dot.setAttribute('cy', (isFail ? (padT + innerH) : sy(delay)).toFixed(1));
		dot.setAttribute('r', isFail ? '3.5' : (points.length > 80 ? '2' : '3'));
		dot.setAttribute('class', isFail ? 'bb-delay-dot fail' : 'bb-delay-dot ok');
		var title = document.createElementNS('http://www.w3.org/2000/svg', 'title');
		title.textContent = formatTime(ts) + ' · ' + (isFail ? '失败/超时' : delay + ' ms') +
			(total > 1 ? ' (' + ok + '/' + total + ' 可用)' : '');
		dot.appendChild(title);
		svg.appendChild(dot);
	});

	[minTs, maxTs].forEach(function(ts, idx) {
		var t = document.createElementNS('http://www.w3.org/2000/svg', 'text');
		t.setAttribute('x', String(idx === 0 ? padL : width - padR));
		t.setAttribute('y', String(height - 6));
		t.setAttribute('text-anchor', idx === 0 ? 'start' : 'end');
		t.setAttribute('class', 'bb-delay-axis');
		t.textContent = formatTime(ts);
		svg.appendChild(t);
	});

	return svg;
}

return baseclass.extend({
	fetchRanking: function(members) {
		if (!Array.isArray(members) || !members.length)
			return Promise.resolve(new Map());
		return Core.post('/bettbox/delay-ranking', { members: members }).then(function(res) {
			var list = res && Array.isArray(res.data) ? res.data : [];
			var map = new Map();
			list.forEach(function(item) {
				if (item && item.name) map.set(item.name, item);
			});
			return map;
		}).catch(function() {
			return new Map();
		});
	},

	scoreBadge: function(stats, onClick, nodeName) {
		if (!stats) return null;
		var hasScore = typeof stats.score === 'number' && stats.score >= 0;
		var tests = stats.tests || 0;
		if (!hasScore && tests === 0) return null;
		var tier = hasScore ? scoreTier(stats.score) : 'pending';
		var text = hasScore ? String(stats.score) : '…';
		var title = hasScore
			? '健康度 ' + stats.score + ' · 可用率 ' + formatPct(stats.availability) + ' · 中位 ' + (stats.median || 0) + 'ms · 点击查看走势'
			: '样本不足（' + tests + '/3）· 点击查看记录';
		var btn = E('button', {
			type: 'button',
			'class': 'v4-health-badge ' + tier,
			title: title,
			'aria-label': '查看 ' + (nodeName || '') + ' 的延迟健康度历史'
		}, hasScore ? text + '分' : '采样');
		if (onClick) {
			btn.addEventListener('click', function(ev) {
				ev.stopPropagation();
				onClick();
			});
		}
		return btn;
	},

	openHistoryModal: function(opts) {
		var body = E('div', { 'class': 'bb-delay-modal' }, [
			E('div', { 'class': 'v4-loading', role: 'status' }, [UI.icon('refresh'), document.createTextNode('正在读取延迟历史…')])
		]);
		UI.modal('延迟历史与健康度 · ' + (opts.name || ''), [body], [
			UI.button('关闭', ui.hideModal)
		]);
		return Core.post('/bettbox/delay-history', {
			name: opts.name,
			url: opts.url || '',
			member: opts.member || opts.name,
			members: Array.isArray(opts.members) ? opts.members : []
		}).then(function(res) {
			var data = res && res.data;
			if (!data || typeof data !== 'object')
				throw new Error('未返回延迟历史数据');
			var stats = data.stats || {};
			var hasScore = typeof stats.score === 'number' && stats.score >= 0;
			var tier = hasScore ? scoreTier(stats.score) : 'pending';
			var rankText = data.rank > 0 && data['rank-total'] > 0 ? '#' + data.rank + ' / ' + data['rank-total'] : '—';
			var metrics = [
				['健康度评分', hasScore ? stats.score + ' 分' : '样本不足', tier],
				['可用率', stats.tests > 0 ? formatPct(stats.availability) : '—', ''],
				['中位延迟', stats.median > 0 ? stats.median + ' ms' : '—', ''],
				['延迟抖动', stats.swing >= 0 ? stats.swing + ' ms' : '—', ''],
				['尖峰率', stats['spike-rate'] >= 0 ? formatPct(stats['spike-rate']) : '—', ''],
				['组内排名', rankText, '']
			];
			var kpiGrid = E('div', { 'class': 'bb-delay-metrics' }, metrics.map(function(m) {
				return E('div', { 'class': 'bb-delay-metric' + (m[2] ? ' ' + m[2] : '') }, [
					E('span', { 'class': 'bb-delay-metric-label' }, m[0]),
					E('strong', { 'class': 'bb-delay-metric-val' }, m[1])
				]);
			}));
			var chartWrap = E('div', { 'class': 'bb-delay-chart' }, [buildChartSvg(data.points || [])]);
			var meta = E('p', { 'class': 'small muted', style: 'margin:0' },
				'累计测速 ' + (stats.tests || 0) + ' 次 · 覆盖 ' + (stats.samples || 0) + ' 个小时桶 · 测试地址：' + (opts.url || '默认'));
			body.replaceChildren(kpiGrid, chartWrap, meta);
		}).catch(function(err) {
			body.replaceChildren(E('p', { 'class': 'v4-state-error', style: 'margin:0' }, '读取失败：' + (err.message || err)));
		});
	},

	fetchUsage: function() {
		return Core.get('/bettbox/delay-usage').then(function(res) {
			return res && res.data ? res.data : { size: 0, points: 0 };
		}).catch(function() {
			return { size: 0, points: 0 };
		});
	},

	clearHistory: function() {
		return Core.del('/bettbox/delay-history');
	}
});
