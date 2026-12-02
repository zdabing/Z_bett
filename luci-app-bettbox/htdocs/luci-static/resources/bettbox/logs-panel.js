'use strict';
'require baseclass';
'require rpc';
'require bettbox.ui as UI';

var callLogs = rpc.declare({ object: 'bettbox', method: 'get_logs' });
var CLEAR_KEY = 'bettbox.logs.cleared.v1';
var ROUTINE_CRON_RE = /\bcrond(?:\[\d+\])?:\s+USER\b.*\bcmd \/usr\/bin\/bettbox (?:subscription )?cron\b/i;

function loadCleared() {
	try {
		var raw = window.sessionStorage && window.sessionStorage.getItem(CLEAR_KEY);
		var parsed = raw ? JSON.parse(raw) : [];
		return Array.isArray(parsed) ? parsed : [];
	} catch (_) {
		return [];
	}
}

function saveCleared(anchor) {
	try {
		if (!window.sessionStorage) return;
		if (anchor && anchor.length)
			window.sessionStorage.setItem(CLEAR_KEY, JSON.stringify(anchor));
		else
			window.sessionStorage.removeItem(CLEAR_KEY);
	} catch (_) {}
}

function isRoutineCron(line) {
	return ROUTINE_CRON_RE.test(line);
}

function sliceAfterCleared(clean, anchor) {
	if (!anchor.length || !clean.length) return { lines: clean, reset: false };
	var len = anchor.length;
	for (var i = clean.length - len; i >= 0; i--) {
		var ok = true;
		for (var j = 0; j < len; j++) {
			if (clean[i + j] !== anchor[j]) { ok = false; break; }
		}
		if (ok) return { lines: clean.slice(i + len), reset: false };
	}
	var minKeep = len >= 3 ? 2 : 1;
	for (var keep = Math.min(len - 1, clean.length); keep >= minKeep; keep--) {
		var start = len - keep, match = true;
		for (var k = 0; k < keep; k++) {
			if (clean[k] !== anchor[start + k]) { match = false; break; }
		}
		if (match) return { lines: clean.slice(keep), reset: false };
	}
	return { lines: clean, reset: true };
}

function logLevel(line) {
	if (/\bcrond(?:\[\d+\])?:\s+USER\b/i.test(line)) {
		var cronLevel = line.match(/\b(?:kern|user|daemon|cron|auth|authpriv|syslog|lpr|mail|news|uucp|ftp|local[0-7])\.([a-z]+)\b/i);
		if (cronLevel && ['err', 'crit', 'alert', 'emerg', 'fatal', 'panic', 'warn'].indexOf(cronLevel[1].toLowerCase()) >= 0) {
			return cronLevel[1].toLowerCase() === 'warn' ? 'warning' : 'error';
		}
		return 'info';
	}
	var match = line.match(/\blevel=(?:"([a-z]+)"|([a-z]+))/i);
	if (!match)
		match = line.match(/\b(?:kern|user|daemon|cron|auth|authpriv|syslog|lpr|mail|news|uucp|ftp|local[0-7])\.([a-z]+)\b/i);
	var level = match ? (match[1] || match[2]).toLowerCase() : '';
	if (level === 'warn') return 'warning';
	if (['err', 'crit', 'alert', 'emerg', 'fatal', 'panic'].indexOf(level) >= 0) return 'error';
	if (level === 'notice') return 'info';
	return level;
}

function logRecord(line) {
	var time = line.match(/\b\d\d:\d\d:\d\d\b/);
	var body = line.replace(/^(?:[A-Z][a-z]{2}\s+[A-Z][a-z]{2}\s+\d{1,2}\s+\d\d:\d\d:\d\d\s+\d{4}\s+)?(?:kern|user|daemon|cron|auth|authpriv|syslog|lpr|mail|news|uucp|ftp|local[0-7])\.[a-z]+\s+[^:]+:\s*/i, '');
	var message = body.match(/^time=(?:"[^"]*"|\S+)\s+level=(?:"[a-z]+"|[a-z]+)\s+msg=("(?:\\.|[^"\\])*")(.*)$/i);
	if (message) {
		try { body = JSON.parse(message[1]) + message[2]; } catch (_) {}
	}
	return { time: time ? time[0] : '—', level: logLevel(line), body: body };
}

return baseclass.extend({
	create: function(pollHost) {
		var lines = [], cleared = loadCleared(), filter = '', level = '', paused = false, busy = false, loaded = false, active = false, shown = [];
		var list = E('div', { 'class': 'panel bb-log-list' });
		var state = E('span', { 'class': 'small muted' }, '准备读取日志…');
		var notice = E('p', { 'class': 'bb-update-note', role: 'status', hidden: true });
		var searchWidget = UI.search('搜索域名、IP 或日志内容…', function(v) {
			filter = v.toLowerCase();
			draw();
		});
		var searchInput = searchWidget.querySelector('input');
		var chips = E('div', { 'class': 'chips' }, [['', '全部'], ['info', '信息'], ['warning', '警告'], ['error', '错误'], ['debug', '调试']].map(function(v) {
			var b = E('button', { type: 'button', 'class': 'chip' + (!v[0] ? ' active' : ''), 'data-level': v[0], 'aria-pressed': String(!v[0]) }, v[1]);
			b.addEventListener('click', function() {
				level = v[0];
				Array.from(chips.children).forEach(function(c) {
					var on = c === b;
					c.classList.toggle('active', on);
					c.setAttribute('aria-pressed', String(on));
				});
				draw();
			});
			return b;
		}));

		function cleanLines() {
			return lines.filter(function(line) { return line.trim() && !isRoutineCron(line); });
		}

		function visibleBase() {
			var clean = cleanLines(), sliced = sliceAfterCleared(clean, cleared);
			if (sliced.reset && cleared.length) { cleared = []; saveCleared(cleared); }
			return sliced.lines;
		}

		function resetFilters() {
			filter = '';
			level = '';
			if (searchInput) searchInput.value = '';
			Array.from(chips.children).forEach(function(c) {
				var on = c.dataset.level === '';
				c.classList.toggle('active', on);
				c.setAttribute('aria-pressed', String(on));
			});
			draw();
		}

		function draw() {
			if (!loaded) {
				list.replaceChildren(UI.skeleton('rows'));
				return;
			}
			var base = visibleBase();
			shown = base.filter(function(line) {
				return (!level || logLevel(line) === level) && (!filter || line.toLowerCase().indexOf(filter) >= 0);
			});
			var entries = shown.map(function(line) {
				var record = logRecord(line);
				return E('div', { 'class': 'log-entry', 'data-level': record.level }, [
					E('time', { 'class': 'log-time' }, record.time),
					E('span', { 'class': 'bb-log-level' }, record.level ? record.level.toUpperCase() : '未分类'),
					E('div', { 'class': 'log-body', title: line }, record.body)
				]);
			});
			if (entries.length) {
				list.replaceChildren.apply(list, entries);
			} else if (cleared.length && !base.length) {
				list.replaceChildren(UI.empty('暂无新日志', '已清空当前视图，后续新产生的日志会自动显示。', [
					UI.button('恢复显示历史', function() { cleared = []; saveCleared([]); draw(); }, 'soft', 'refresh')
				], 'list'));
			} else if (filter || level) {
				list.replaceChildren(UI.empty('没有匹配日志', '当前筛选条件下未找到日志记录，可清除筛选后查看全部。', [
					UI.button('清除筛选', resetFilters, 'primary', 'refresh')
				], 'search'));
			} else {
				list.replaceChildren(UI.empty('暂无运行日志', '当前系统缓冲区没有 Bettbox 或 Mihomo 日志。', [
					UI.button('立即刷新', refresh, '', 'refresh')
				], 'list'));
			}
			state.textContent = (paused ? '已暂停 · ' : '实时刷新 · ') + shown.length + ' 条 / 最近 300 条';
		}

		function refresh() {
			if (busy) return Promise.resolve();
			busy = true;
			return callLogs().then(function(res) {
				if (res.error) throw new Error(res.error);
				lines = (res.text || '').split('\n');
				loaded = true;
				notice.textContent = '';
				notice.hidden = true;
				draw();
			}).catch(function(err) {
				loaded = true;
				notice.textContent = '日志获取失败：' + err.message;
				notice.hidden = false;
				draw();
			}).finally(function() {
				busy = false;
			});
		}

		function clearView() {
			var clean = cleanLines();
			if (!clean.length) return;
			cleared = clean.slice(-20);
			saveCleared(cleared);
			draw();
		}

		var pauseBtn = UI.button('暂停', function() {
			paused = !paused;
			pauseBtn.replaceChildren(UI.icon(paused ? 'refresh' : 'pause'), E('span', {}, paused ? '继续' : '暂停'));
			draw();
			if (!paused) return refresh();
		}, '', 'pause');

		function download() {
			var blob = new Blob([shown.join('\n') + '\n'], { type: 'text/plain;charset=utf-8' });
			var url = URL.createObjectURL(blob);
			var a = E('a', { href: url, download: 'bettbox-' + new Date().toISOString().slice(0, 10) + '.log' });
			document.body.appendChild(a);
			a.click();
			a.remove();
			window.setTimeout(function() { URL.revokeObjectURL(url); }, 5000);
		}

		var toolbar = E('div', { 'class': 'log-toolbar' }, [
			searchWidget,
			chips,
			E('div', { 'class': 'button-row' }, [
				pauseBtn,
				UI.button('清空', clearView, '', 'close'),
				UI.button('导出', download, '', 'download')
			])
		]);

		var wrap = E('div', { 'class': 'stack' }, [
			toolbar,
			E('div', { 'class': 'bb-log-state' }, state),
			notice,
			list
		]);

		var pollWired = false;
		function activate() {
			active = true;
			draw();
			refresh();
			if (!pollWired && pollHost) {
				pollWired = true;
				UI.poll(pollHost, function() {
					if (active && !paused) return refresh();
				}, 3);
			}
		}

		function deactivate() {
			active = false;
		}

		return { element: wrap, activate: activate, deactivate: deactivate };
	}
});
