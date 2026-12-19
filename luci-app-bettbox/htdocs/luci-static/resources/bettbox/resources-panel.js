'use strict';
'require baseclass';
'require rpc';
'require ui';
'require bettbox.ui as UI';

var getResources = rpc.declare({ object: 'bettbox', method: 'get_resources' });
var geoUpdate = rpc.declare({ object: 'bettbox', method: 'geo_update' });
var dashboard = rpc.declare({ object: 'bettbox', method: 'dashboard', params: ['action'] });
var backup = rpc.declare({ object: 'bettbox', method: 'backup_call', params: ['action', 'file'] });
var backupFile = rpc.declare({ object: 'bettbox', method: 'backup_file', params: ['action', 'file'] });
var getStatus = rpc.declare({ object: 'bettbox', method: 'get_status' });
var getCore = rpc.declare({ object: 'bettbox', method: 'core_info' });
var checkCore = rpc.declare({ object: 'bettbox', method: 'core_check' });
var changeCore = rpc.declare({ object: 'bettbox', method: 'core_update', params: ['action'] });
var getPackage = rpc.declare({ object: 'bettbox', method: 'package_info' });
var checkPackage = rpc.declare({ object: 'bettbox', method: 'package_check' });
var updatePackage = rpc.declare({ object: 'bettbox', method: 'package_update' });
var packageUpload = rpc.declare({ object: 'bettbox', method: 'package_upload', params: ['action', 'directory', 'size'] });

function download(blob, name) {
	var url = URL.createObjectURL(blob);
	var a = E('a', { href: url, download: name });
	document.body.appendChild(a);
	a.click();
	a.remove();
	window.setTimeout(function() { URL.revokeObjectURL(url); }, 5000);
}

function uploadFile(file, path) {
	var form = new FormData();
	form.append('sessionid', L.env.sessionid);
	form.append('filename', path);
	form.append('filedata', file);
	return fetch(L.env.cgi_base + '/cgi-upload', { method: 'POST', credentials: 'same-origin', body: form }).then(function(res) {
		if (!res.ok) throw new Error('上传失败：HTTP ' + res.status);
		return res.json();
	}).then(function(reply) {
		if (reply.failure) throw new Error(reply.message || reply.failure);
	});
}

function renderContent(data) {
	var resources = data[0] || {}, status = data[1] || {}, core = data[2] || {}, packages = data[3] || {};
	var coreBusy = false, packageBusy = false, list = E('div', { 'class': 'bb-geo-grid' }), message = E('div', { 'class': 'bb-operation-state', role: 'status' });
	var coreValues = E('dl', { 'class': 'definition-list bb-core-details' }), coreState = E('div', { 'class': 'bb-operation-state', role: 'status' });
	var checkButton = UI.button('检查更新', function() { coreAction('check'); }, '', 'refresh');
	var updateButton = UI.button('更新核心', function() { coreAction('update'); }, 'primary', 'download');
	var rollbackButton = UI.button('回退上一版', function() { coreAction('rollback'); }, '', 'refresh');
	var packagedButton = UI.button('切回随包核心', function() { coreAction('package'); }, '', 'refresh');

	function coreDraw() {
		function row(label, value) { return E('div', { 'class': 'definition-row' }, [E('dt', {}, label), E('dd', {}, value)]); }
		coreValues.replaceChildren(
			row('当前版本', [E('span', { 'class': 'mono' }, core.current || '未知'), core.source ? UI.tag(core.source === 'managed' ? '独立更新' : '随包核心', 'neutral') : document.createTextNode('')]),
			row('最新稳定版', [E('span', { 'class': 'mono' }, core.latest || '未检查'), core.latest ? UI.tag(core.available ? '有新版本' : core.latest === core.current ? '已是最新' : '无需更新', core.available ? '' : 'neutral') : document.createTextNode('')]),
			row('设备架构', core.architecture || '未知'),
			row('可回退版本', core.rollback ? (core.previous || '上一版') : '无')
		);
		updateButton.querySelector('span').textContent = status.running ? '更新并重启' : '更新核心';
		rollbackButton.querySelector('span').textContent = core.previous_source === 'package' ? (status.running ? '恢复随包并重启' : '恢复随包核心') : (status.running ? '回退并重启' : '回退上一版');
		checkButton.disabled = coreBusy || packageBusy || packages.updating || core.supported === false;
		updateButton.disabled = coreBusy || packageBusy || packages.updating || !core.supported || !!(core.latest && !core.available);
		rollbackButton.disabled = coreBusy || packageBusy || packages.updating || !core.rollback;
		packagedButton.hidden = core.source !== 'managed' || core.previous_source === 'package';
		packagedButton.disabled = coreBusy || packageBusy || packages.updating;
		if (!coreBusy && !coreState.textContent && core.ok === false) coreState.textContent = core.error || core.text || '无法读取核心信息';
		if (!coreBusy && !coreState.textContent && core.supported === false) coreState.textContent = '当前架构暂不支持一键更新';
		coreState.hidden = !coreState.textContent;
	}

	function refreshCore() {
		return Promise.all([getCore(), getStatus()]).then(function(result) {
			core = UI.checked(result[0]);
			status = result[1];
			coreDraw();
		});
	}

	function coreAction(action) {
		if (coreBusy || packageBusy) return;
		coreBusy = true;
		coreDraw();
		packageDraw();
		coreState.textContent = action === 'check' ? '正在检查稳定版…' : action === 'rollback' ? '正在回退核心…' : action === 'package' ? '正在切回随包核心…' : '正在下载、校验并更新核心…';
		coreState.hidden = false;
		(action === 'check' ? checkCore() : changeCore(action)).then(UI.operation).then(function(result) {
			if (action === 'check') {
				core = UI.checked(JSON.parse(result.text));
				coreState.textContent = core.available ? '发现新版本 ' + core.latest : '检查完成';
				coreDraw();
			} else {
				coreState.textContent = action === 'rollback' ? '核心已回退' : action === 'package' ? '已切回随包核心' : '核心更新完成';
				return refreshCore();
			}
		}).catch(function(err) {
			return refreshCore().catch(function() {}).then(function() {
				coreState.textContent = (action === 'check' ? '检查失败：' : '操作失败：') + err.message;
				UI.error(err);
			});
		}).finally(function() {
			coreBusy = false;
			coreDraw();
			packageDraw();
		});
	}

	var corePanel = UI.panel('Mihomo 核心', 'chip', [coreValues, E('div', { 'class': 'button-row' }, [checkButton, updateButton, rollbackButton, packagedButton]), coreState]);
	coreDraw();

	var packageValues = E('dl', { 'class': 'definition-list bb-core-details' }), packageState = E('div', { 'class': 'bb-operation-state', role: 'status' });
	var packageCheck = UI.button('检查更新', function() { packageAction('check'); }, '', 'refresh');
	var packageUpdate = UI.button('更新 APK', function() { packageAction('update'); }, 'primary', 'download');
	var localUpdate = UI.button('上传 APK 更新', localDialog, '', 'file');
	var packageReload = UI.button('刷新页面', function() { window.location.reload(); }, '', 'refresh');
	packageReload.hidden = true;

	function packageDraw() {
		function row(label, value) { return E('div', { 'class': 'definition-row' }, [E('dt', {}, label), E('dd', {}, value)]); }
		function versions(name) {
			var current = packages.current && packages.current[name];
			var next = (packages.latest && packages.latest.packages || []).filter(function(p) { return p.name === name; })[0];
			return E('span', { 'class': 'mono' }, (current && current.version || '未知') + (next && next.version !== (current && current.version) ? ' → ' + next.version : ''));
		}
		packageValues.replaceChildren(
			row('Bettbox', versions('bettbox')),
			row('LuCI', versions('luci-app-bettbox')),
			row('设备架构', packages.architecture || '未知'),
			row('最新发布', packages.latest ? packages.latest.tag : '未检查')
		);
		packageUpdate.querySelector('span').textContent = status.running ? '更新并重启服务' : '更新 APK';
		packageCheck.disabled = coreBusy || packageBusy || packages.updating || packages.supported === false;
		packageUpdate.disabled = coreBusy || packageBusy || packages.updating || !packages.supported || packages.blocked === true || !!(packages.latest && !packages.available);
		localUpdate.disabled = coreBusy || packageBusy || packages.updating || !packages.supported;
		if (!packageState.textContent && packages.updating) { packageState.textContent = 'APK 更新正在运行，请稍后刷新'; packageReload.hidden = false; }
		if (!packageState.textContent && packages.last && packages.last.phase === 'failed') packageState.textContent = '上次 APK 更新未完成：' + (packages.last.error || '请检查版本和服务');
		if (!packageState.textContent && packages.last && packages.last.phase === 'installing' && !packages.updating) packageState.textContent = '上次 APK 更新中断，请检查版本和服务后重试';
		if (!packageState.textContent && packages.blocked) packageState.textContent = '发布包包含较旧版本，无法自动更新';
		if (!packageState.textContent && (packages.ok === false || packages.supported === false)) packageState.textContent = packages.error || packages.text || '无法读取 APK 更新信息';
		packageState.hidden = !packageState.textContent;
	}

	function packageAction(action, submit) {
		if (packageBusy || coreBusy) return;
		packageBusy = true;
		packageDraw();
		coreDraw();
		packageState.textContent = action === 'check' ? '正在检查 APK 更新…' : '正在更新 APK，后台重连时可能需要重新登录…';
		packageState.hidden = false;
		return (submit ? submit() : action === 'check' ? checkPackage() : updatePackage()).then(UI.operation).then(function(result) {
			if (action === 'check') {
				packages = UI.checked(JSON.parse(result.text));
				packageState.textContent = packages.available ? '发现 APK 更新' : packages.blocked ? '发布版本需要手动处理' : '当前 APK 已是最新版本';
			} else {
				var outcome = UI.checked(JSON.parse(result.text));
				packageState.textContent = outcome.text || 'APK 更新完成，请刷新页面';
				packageReload.hidden = false;
				return getPackage().then(UI.checked).then(function(value) { packages = value; }).catch(function() {});
			}
		}).catch(function(err) {
			packageState.textContent = err.unconfirmed ? err.message : (action === 'check' ? '检查失败：' : 'APK 更新失败：') + err.message;
			if (action === 'update') packageReload.hidden = false;
			UI.error(err);
			return getPackage().then(UI.checked).then(function(value) { packages = value; }).catch(function() {});
		}).finally(function() {
			packageBusy = false;
			packageDraw();
			coreDraw();
		});
	}

	function localDialog() {
		var inputs = ['Bettbox APK', 'LuCI APK'].map(function() { return E('input', { 'class': 'field', type: 'file', accept: '.apk' }); });
		UI.modal('上传 APK 更新', [
			E('p', {}, '请选择同一个官方 Release 里的 Bettbox 和 LuCI 两个 OpenWrt APK。离线更新无法核验官方发布来源，请确认文件可信。安装前会备份配置，运行中的服务会重启。'),
			E('p', { 'class': 'small muted' }, '当前设备架构 ' + packages.architecture + '。每个文件最大 128 MiB。'),
			UI.field('Bettbox APK', inputs[0]),
			UI.field('LuCI APK', inputs[1])
		], [
			UI.button('上传并更新', function() {
				if (coreBusy || packageBusy || packages.updating) throw new Error('已有更新任务，请稍后重试');
				var files = inputs.map(function(input) { return input.files[0]; });
				if (files.some(function(file) { return !file || !/\.apk$/i.test(file.name) || !file.size || file.size > 134217728; }))
					throw new Error('请选择两个有效的 .apk 文件，每个不超过 128 MiB');
				ui.hideModal();
				return packageAction('update', function() {
					var directory;
					packageState.textContent = '正在上传两个 APK…';
					return packageUpload('prepare', '', files[0].size + files[1].size).then(UI.checked).then(function(result) {
						directory = result.directory;
						return uploadFile(files[0], directory + '/0.apk');
					}).then(function() {
						return uploadFile(files[1], directory + '/1.apk');
					}).then(function() {
						packageState.textContent = '正在检查本地 APK 并安装…';
						return packageUpload('install', directory, 0);
					}).then(UI.checked).catch(function(err) {
						if (!directory) throw err;
						return packageUpload('remove', directory, 0).catch(function() {}).then(function() { throw err; });
					});
				});
			}, 'primary', 'file'),
			UI.button('取消', ui.hideModal)
		]);
	}

	var packagePanel = UI.panel('Bettbox 更新', 'download', [packageValues, E('div', { 'class': 'button-row' }, [packageCheck, packageUpdate, localUpdate, packageReload]), packageState]);
	packageDraw();

	var geoState = E('div', { 'class': 'bb-operation-state', role: 'status', hidden: true });
	function draw() {
		var tints = ['blue', 'green', 'purple', 'orange'];
		list.replaceChildren.apply(list, (resources.files || []).map(function(r, idx) {
			var info = r.info || {};
			return E('div', { 'class': 'resource-row bb-geo-card' }, [
				E('div', { 'class': 'bb-geo-top' }, [
					E('div', { 'class': 'resource-file' }, [UI.badge('file', 'file-icon', tints[idx % tints.length]), E('div', {}, [E('strong', {}, r.name), E('small', {}, r.file)])]),
					UI.tag(r.installed ? '已安装' : '未下载', r.installed ? '' : 'neutral')
				]),
				E('div', { 'class': 'bb-geo-foot' }, [
					E('span', { 'class': 'mono' }, r.installed ? UI.bytes(info.size) : '—'),
					E('small', { 'class': 'muted' }, info.modified ? new Date(info.modified * 1000).toLocaleString() : '—')
				])
			]);
		}));
	}
	function refresh() { return getResources().then(function(result) { resources = result; draw(); }); }
	function update() {
		geoState.hidden = false;
		geoState.textContent = '正在请求核心更新 Geo 数据…';
		return geoUpdate().then(UI.checked).then(function() {
			geoState.textContent = 'Geo 数据已更新';
			return refresh();
		}).catch(function(err) {
			geoState.textContent = '更新失败，保留现有资源：' + err.message;
			throw err;
		});
	}
	function exportBackup() {
		var file;
		message.textContent = '正在创建备份…';
		return backupFile('prepare', '').then(UI.checked).then(function(res) {
			file = res.file;
			return backup('create', file);
		}).then(UI.checked).then(function() {
			return fetch(L.env.cgi_base + '/cgi-download', {
				method: 'POST', credentials: 'same-origin',
				headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
				body: 'sessionid=' + encodeURIComponent(L.env.sessionid) + '&path=' + encodeURIComponent(file)
			});
		}).then(function(res) {
			if (!res.ok) throw new Error('备份下载失败：HTTP ' + res.status);
			if ((res.headers.get('content-type') || '').indexOf('json') >= 0) throw new Error('下载接口拒绝了备份文件');
			return res.blob();
		}).then(function(blob) {
			download(blob, 'bettbox-backup-' + new Date().toISOString().slice(0, 10) + '.tar');
			message.textContent = '备份已创建并下载';
		}).finally(function() {
			if (file) return backupFile('remove', file);
		});
	}
	function restoreDialog() {
		var file = E('input', { 'class': 'field', type: 'file', accept: '.tar,application/x-tar' }), result = E('div', { 'class': 'small muted' }, '');
		function parseReport(res) {
			if (res && res.report && typeof res.report === 'object') return res.report;
			var text = String((res && res.text) || '').trim();
			if (!text) return null;
			var lines = text.split('\n');
			for (var i = lines.length - 1; i >= 0; i--) {
				var line = lines[i].trim();
				if (line.charAt(0) === '{') {
					try { return JSON.parse(line); } catch (e) {}
				}
			}
			return null;
		}
		var cancelBtn = UI.button('取消', ui.hideModal);
		var uploadBtn = UI.button('上传并恢复', function() {
			var f = file.files && file.files[0], remote;
			if (!f) throw new Error('请选择备份文件');
			if (f.size > 64 * 1024 * 1024) throw new Error('备份不能超过 64MB');
			result.textContent = '正在上传…';
			return backupFile('prepare', '').then(UI.checked).then(function(res) {
				remote = res.file;
				var form = new FormData();
				form.append('sessionid', L.env.sessionid);
				form.append('filename', remote);
				form.append('filedata', f);
				return fetch(L.env.cgi_base + '/cgi-upload', { method: 'POST', credentials: 'same-origin', body: form });
			}).then(function(res) {
				if (!res.ok) throw new Error('上传失败：HTTP ' + res.status);
				return res.json();
			}).then(function(reply) {
				if (reply.failure) throw new Error(reply.message || reply.failure);
				result.textContent = '归档已上传，正在校验并应用…';
				return backup('restore', remote);
			}).then(UI.checked).then(function(res) {
				var report = parseReport(res);
				var skipped = (report && Array.isArray(report.skipped)) ? report.skipped : [];
				var warnings = (report && Array.isArray(report.warnings)) ? report.warnings : [];
				var applyFailed = report && report.applied === false;
				if (!skipped.length && !warnings.length && !applyFailed) {
					ui.hideModal();
					window.location.reload();
					return;
				}
				var items = [E('p', { style: 'margin:0 0 8px;font-weight:600' }, applyFailed ? '备份已写入，但服务应用遇到问题：' : '恢复已完成，以下条目已跳过或需要留意：')];
				if (skipped.length) {
					items.push(E('div', { style: 'margin-bottom:8px' }, [
						E('strong', {}, '已跳过的文件（' + skipped.length + '）：'),
						E('ul', { style: 'margin:4px 0 0 18px;padding:0' }, skipped.map(function(s) {
							return E('li', {}, (s.file || '未知文件') + '：' + (s.reason || '已跳过'));
						}))
					]));
				}
				if (warnings.length) {
					items.push(E('div', { style: 'margin-bottom:8px' }, [
						E('strong', {}, '警告：'),
						E('ul', { style: 'margin:4px 0 0 18px;padding:0' }, warnings.map(function(w) { return E('li', {}, w); }))
					]));
				}
				if (applyFailed && report.apply_error) {
					items.push(E('pre', { 'class': 'mono', style: 'margin:6px 0 0;padding:8px 10px;border:1px solid var(--bb-line);border-radius:8px;max-height:160px;overflow:auto;white-space:pre-wrap;font-size:11.5px' }, report.apply_error));
				}
				result.replaceChildren.apply(result, items);
				var actionBar = uploadBtn.closest ? uploadBtn.closest('.bb-dialog-actions') : uploadBtn.parentNode;
				if (actionBar) actionBar.replaceChildren(UI.button('刷新页面', function() { ui.hideModal(); window.location.reload(); }, 'primary', 'refresh'));
			}).catch(function(err) {
				result.replaceChildren(E('pre', { 'class': 'mono', style: 'margin:0;padding:8px 10px;border:1px solid var(--bb-line);border-radius:8px;max-height:180px;overflow:auto;white-space:pre-wrap;color:var(--bb-danger);font-size:12px' }, '恢复失败：' + (err.message || err)));
				throw err;
			}).finally(function() {
				if (remote) return backupFile('remove', remote);
			});
		}, 'danger', 'refresh');
		UI.modal('恢复备份', [
			E('p', {}, '恢复将替换 Bettbox 配置和归档中的有效订阅、脚本、规则（损坏的订阅将自动跳过并展示详情），并按配置启停服务。建议先导出当前备份。'),
			UI.field('本地备份文件', file, 'tar 格式，最大 64MB。'),
			result
		], [uploadBtn, cancelBtn]);
	}
	function panelInstall() {
		message.textContent = '正在安装 / 更新面板…';
		return dashboard('install').then(UI.checked).then(function() { window.location.reload(); }).catch(function(err) {
			message.textContent = '面板安装失败：' + err.message;
			throw err;
		});
	}

	var open = UI.button('打开面板', function() {
		var ctl = status.controller || '', port = ctl.substring(ctl.lastIndexOf(':') + 1) || '9097', host = window.location.hostname;
		if (host.indexOf(':') >= 0 && host.charAt(0) !== '[') host = '[' + host + ']';
		window.open('http://' + host + ':' + port + '/ui/', '_blank', 'noopener');
	}, '', 'arrow');
	open.disabled = !resources.dashboard;

	var geo = UI.panel('Geo 数据', 'globe', [list, geoState], [UI.button('更新 Geo 数据', update, 'primary small', 'refresh')]);
	draw();

	return [
		message,
		E('div', { 'class': 'stack' }, [
			E('div', { 'class': 'grid-two' }, [packagePanel, corePanel]),
			geo,
			E('div', { 'class': 'grid-two' }, [
				UI.panel('控制面板', 'grid', [E('p', { 'class': 'small muted' }, resources.dashboard ? '已安装' : '未安装'), E('div', { 'class': 'button-row' }, [open, UI.button('安装 / 更新', panelInstall, '', 'refresh')])]),
				UI.panel('配置备份', 'layers', [E('p', { 'class': 'small muted' }, '导出或恢复配置、订阅与脚本归档'), E('div', { 'class': 'button-row' }, [UI.button('导出备份', exportBackup, '', 'download'), UI.button('恢复备份', restoreDialog, '', 'refresh')])])
			])
		])
	];
}

return baseclass.extend({
	create: function() {
		var host = E('div', { 'class': 'settings-resources-host' });
		var loaded = false, loading = null;
		function activate() {
			if (loaded || loading) return loading || Promise.resolve();
			host.replaceChildren(UI.skeleton('cards'));
			loading = Promise.all([
				getResources(),
				getStatus(),
				getCore().catch(function(err) { return { ok: false, error: err.message }; }),
				getPackage().catch(function(err) { return { ok: false, error: err.message }; })
			]).then(function(data) {
				loaded = true;
				host.replaceChildren.apply(host, renderContent(data));
			}).catch(function(err) {
				host.replaceChildren(UI.panel('资源与维护', 'layers', [
					E('p', { 'class': 'bb-update-note', role: 'alert' }, '无法读取资源信息：' + (err && err.message || err)),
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
