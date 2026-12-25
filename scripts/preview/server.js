#!/usr/bin/env node
'use strict';
// SPDX-License-Identifier: GPL-3.0
// Local LuCI hot-reload preview server for luci-app-bettbox.
//
// Live router (read-only by default):
//   ROUTER=root@10.0.0.1 node scripts/preview/server.js
//
// Live router with write RPCs enabled:
//   ROUTER=root@10.0.0.1 BETTBOX_PREVIEW_WRITE=1 node scripts/preview/server.js
//
// Zero-setup offline mock mode:
//   BETTBOX_PREVIEW_MOCK=1 node scripts/preview/server.js

const http = require('http');
const fs = require('fs');
const path = require('path');
const readline = require('readline');
const { spawn } = require('child_process');
const mock = require('./mock');

const PORT = Number(process.env.PORT) || 8377;
const ROUTER = process.env.ROUTER || 'root@10.0.0.1';
const ROUTER_HOST = ROUTER.replace(/^.*@/, '');
const ROUTER_HTTP_PORT = Number(process.env.ROUTER_HTTP_PORT) || 80;
const SSH = process.env.SSH || 'ssh';
const SH = process.env.SH || 'sh';
const MOCK = process.env.BETTBOX_PREVIEW_MOCK === '1';
const WRITE = MOCK || process.env.BETTBOX_PREVIEW_WRITE === '1';
const THEME = process.env.THEME || 'bootstrap';

const REPO_ROOT = path.resolve(__dirname, '../..');
const LUCI_ROOT = path.join(REPO_ROOT, 'luci-app-bettbox');
const HTDOCS = path.join(LUCI_ROOT, 'htdocs');
const CACHE_WWW = path.join(__dirname, '.cache/www');

const MENU_PATH = path.join(LUCI_ROOT, 'root/usr/share/luci/menu.d/luci-app-bettbox.json');
const ACL_PATH = path.join(LUCI_ROOT, 'root/usr/share/rpcd/acl.d/luci-app-bettbox.json');

const MENU = Object.entries(JSON.parse(fs.readFileSync(MENU_PATH, 'utf8')))
	.filter(([, node]) => node.action && node.action.type === 'view' && String(node.action.path || '').startsWith('bettbox/'))
	.sort((a, b) => (a[1].order || 999) - (b[1].order || 999));

const VIEWS = MENU.map(([key]) => key.split('/').pop());
const TITLES = Object.fromEntries(MENU.map(([key, node]) => [key.split('/').pop(), node.title || key.split('/').pop()]));

const LOCAL_PREFIXES = [
	'/luci-static/resources/bettbox/',
	'/luci-static/resources/view/bettbox/',
	'/luci-static/resources/icons/bettbox.svg'
];

const LUCI_READS = new Set([
	'uci.get',
	'uci.changes',
	'luci.getFeatures',
	'file.list',
	'luci-rpc.getHostHints'
]);

const MIME = {
	'.js': 'application/javascript; charset=utf-8',
	'.css': 'text/css; charset=utf-8',
	'.json': 'application/json; charset=utf-8',
	'.svg': 'image/svg+xml',
	'.png': 'image/png',
	'.ico': 'image/x-icon',
	'.woff2': 'font/woff2'
};

function aclMethods() {
	const acl = JSON.parse(fs.readFileSync(ACL_PATH, 'utf8'))['luci-app-bettbox'];
	const read = (acl.read && acl.read.ubus && acl.read.ubus.bettbox) || [];
	const write = (acl.write && acl.write.ubus && acl.write.ubus.bettbox) || [];
	return { read, write, allowed: new Set(read.concat(WRITE ? write : [])) };
}

/* ---------- Persistent SSH ubus bridge ---------- */

let bridgePromise = null;
let nextReqId = 1;
const pending = new Map();
const CALL_TIMEOUT = 40000;

function sh(cmd, input) {
	return new Promise((resolve, reject) => {
		const p = spawn(SH, ['-c', cmd], { stdio: ['pipe', 'pipe', 'inherit'] });
		let out = '';
		p.on('error', reject);
		p.stdout.on('data', d => { out += d; });
		p.on('close', code => code === 0 ? resolve(out) : reject(new Error(`${cmd} exited ${code}`)));
		p.stdin.end(input || '');
	});
}

function startBridge() {
	if (bridgePromise) return bridgePromise;
	const bridgeSrc = fs.readFileSync(path.join(__dirname, 'bridge.uc'), 'utf8');
	bridgePromise = sh(`${SSH} ${ROUTER} 'cat > /tmp/bettbox-preview-bridge.uc'`, bridgeSrc).then(() => {
		const p = spawn(SH, ['-c', `${SSH} ${ROUTER} ucode /tmp/bettbox-preview-bridge.uc`], { stdio: ['pipe', 'pipe', 'inherit'] });
		p.on('error', () => { bridgePromise = null; });
		readline.createInterface({ input: p.stdout }).on('line', line => {
			let msg;
			try { msg = JSON.parse(line); } catch (_) { return; }
			const cb = pending.get(msg.id);
			if (cb) {
				pending.delete(msg.id);
				cb(msg);
			}
		});
		p.on('close', () => {
			bridgePromise = null;
			for (const cb of pending.values()) cb({ code: 4, data: null });
			pending.clear();
		});
		return p;
	}, err => {
		bridgePromise = null;
		throw err;
	});
	return bridgePromise;
}

function ubusCall(object, method, args) {
	return startBridge().then(p => new Promise(resolve => {
		const id = nextReqId++;
		const timer = setTimeout(() => {
			if (!pending.has(id)) return;
			console.log(`timeout ${object}.${method}; resetting ubus bridge`);
			pending.delete(id);
			resolve({ code: 7, data: null });
			p.kill();
		}, CALL_TIMEOUT);
		pending.set(id, msg => { clearTimeout(timer); resolve(msg); });
		p.stdin.write(JSON.stringify({ id, object, method, args: args || {} }) + '\n');
	}));
}

/* ---------- JSON-RPC /ubus handler ---------- */

function handleCall(req, acl) {
	const reply = result => ({ jsonrpc: '2.0', id: req.id, result });
	if (req.method === 'list') return Promise.resolve(reply({}));
	const [, object, method, args] = req.params || [];
	if (object === 'session' && method === 'access') return Promise.resolve(reply([0, { access: true }]));

	const full = `${object}.${method}`;
	const allowed = LUCI_READS.has(full) || (object === 'bettbox' && acl.allowed.has(method)) || (WRITE && object === 'uci');
	if (!allowed) {
		console.log(`deny  ${full}`);
		return Promise.resolve(reply([6]));
	}
	if (MOCK) {
		const data = mock.handleRpc(object, method, args || {});
		console.log(`mock  ${full}`);
		return Promise.resolve(reply(data == null ? [0] : [0, data]));
	}
	const t0 = Date.now();
	return ubusCall(object, method, args).then(r => {
		console.log(`call  ${full} -> ${r.code} (${Date.now() - t0} ms)`);
		return reply(r.code === 0 ? (r.data == null ? [0] : [0, r.data]) : [r.code]);
	}, err => {
		console.error(`err   ${full}: ${err.message}`);
		return reply([4]);
	});
}

function handleUbus(body, res) {
	let req;
	try { req = JSON.parse(body); } catch (_) { res.writeHead(400); return res.end(); }
	const acl = aclMethods();
	const list = Array.isArray(req) ? req : [req];
	Promise.all(list.map(r => handleCall(r, acl))).then(out => {
		res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
		res.end(JSON.stringify(Array.isArray(req) ? out : out[0]));
	});
}

/* ---------- Built-in minimal LuCI shim for zero-setup offline mock ---------- */

const LUCI_SHIM_JS = `
(function(){
	'use strict';
	window._ = function(s){ return s; };
	window.E = function(tag, attrs, children){
		var el = document.createElement(tag);
		if (attrs && typeof attrs === 'object') {
			Object.keys(attrs).forEach(function(k){
				var v = attrs[k];
				if (v == null || v === false) return;
				if (k === 'class') el.className = v;
				else if (typeof v === 'function') el.addEventListener(k, v);
				else if (v === true) el.setAttribute(k, '');
				else el.setAttribute(k, String(v));
			});
		}
		function add(c){
			if (c == null || c === false) return;
			if (Array.isArray(c)) c.forEach(add);
			else if (c instanceof Node) el.appendChild(c);
			else el.appendChild(document.createTextNode(String(c)));
		}
		add(children);
		return el;
	};
	function extendClass(proto){
		var base = this;
		function Sub(){ if (this.__init__) this.__init__.apply(this, arguments); }
		Sub.prototype = Object.create(base.prototype || base);
		Object.assign(Sub.prototype, proto || {});
		Sub.prototype.constructor = Sub;
		Sub.extend = extendClass;
		return Sub;
	}
	var BaseClass = function(){};
	BaseClass.extend = extendClass;
	var ubusSeq = 1;
	function ubusRaw(object, method, params){
		return fetch('/ubus/', {
			method: 'POST',
			headers: { 'Content-Type': 'application/json' },
			body: JSON.stringify({ jsonrpc: '2.0', id: ubusSeq++, method: 'call', params: ['00000000000000000000000000000000', object, method, params || {}] })
		}).then(function(r){ return r.json(); }).then(function(j){
			var res = j && j.result;
			if (!Array.isArray(res) || res[0] !== 0) throw new Error('ubus ' + object + '.' + method + ' code=' + (res && res[0]));
			return res.length > 1 ? res[1] : null;
		});
	}
	var rpcMod = {
		declare: function(spec){
			return function(){
				var args = {}, names = spec.params || [];
				for (var i = 0; i < names.length; i++) if (arguments[i] !== undefined) args[names[i]] = arguments[i];
				return ubusRaw(spec.object, spec.method, args).then(function(d){
					return (spec.expect && d && Object.prototype.hasOwnProperty.call(d, Object.keys(spec.expect)[0])) ? d[Object.keys(spec.expect)[0]] : d;
				});
			};
		}
	};
	var uciCache = {};
	var uciMod = {
		load: function(cfg){
			return ubusRaw('uci', 'get', { config: cfg }).then(function(r){ uciCache[cfg] = (r && r.values) || {}; return uciCache[cfg]; });
		},
		unload: function(cfg){ delete uciCache[cfg]; },
		get: function(cfg, sec, opt){
			var c = uciCache[cfg] || {};
			if (!sec) return c;
			var s = c[sec];
			if (!s) return null;
			return opt ? (s[opt] !== undefined ? s[opt] : null) : s;
		},
		set: function(cfg, sec, opt, val){ uciCache[cfg] = uciCache[cfg] || {}; uciCache[cfg][sec] = uciCache[cfg][sec] || {}; uciCache[cfg][sec][opt] = val; },
		unset: function(cfg, sec, opt){ if (uciCache[cfg] && uciCache[cfg][sec]) delete uciCache[cfg][sec][opt]; },
		sections: function(cfg, type){
			var c = uciCache[cfg] || {};
			return Object.keys(c).map(function(k){ return c[k]; }).filter(function(s){ return !type || s['.type'] === type; });
		},
		save: function(){ return Promise.resolve(); }
	};
	var pollTimers = new Map();
	var pollMod = {
		add: function(fn, sec){
			var id = window.setInterval(function(){ Promise.resolve().then(fn).catch(function(){}); }, (sec || 5) * 1000);
			pollTimers.set(fn, id);
		},
		remove: function(fn){
			if (pollTimers.has(fn)) { window.clearInterval(pollTimers.get(fn)); pollTimers.delete(fn); }
		}
	};
	var modalEl = null;
	var uiMod = {
		addNotification: function(title, content, cls){
			var host = document.getElementById('bb-preview-toasts');
			if (!host) { host = E('div', { id: 'bb-preview-toasts', style: 'position:fixed;top:14px;right:14px;z-index:9999;display:grid;gap:8px;max-width:360px' }); document.body.appendChild(host); }
			var item = E('div', { style: 'padding:10px 14px;border-radius:10px;background:#1d232a;color:#fff;font-size:13px;box-shadow:0 8px 24px rgba(0,0,0,.22)' }, content);
			if (cls === 'error') item.style.background = '#c62828';
			host.appendChild(item);
			window.setTimeout(function(){ item.remove(); }, 3200);
		},
		showModal: function(title, children){
			uiMod.hideModal();
			modalEl = E('div', { 'class': 'modal-overlay', style: 'position:fixed;inset:0;background:rgba(15,23,42,.48);z-index:9000;display:flex;align-items:center;justify-content:center;padding:16px' }, [
				E('div', { 'class': 'modal', style: 'width:min(680px,96vw);max-height:88vh;overflow:auto;border-radius:14px' }, [E('h4', {}, title)].concat(children || []))
			]);
			document.body.appendChild(modalEl);
			return modalEl;
		},
		hideModal: function(){ if (modalEl) { modalEl.remove(); modalEl = null; } },
		instantiateView: function(viewPath){
			var modName = 'view.' + viewPath.replace(/\\//g, '.');
			return window.L.require(modName).then(function(inst){
				var host = document.getElementById('view');
				return Promise.resolve(inst.load ? inst.load() : null).then(function(data){ return inst.render(data); }).then(function(dom){
					host.replaceChildren(dom);
				});
			});
		}
	};
	var loaded = {
		baseclass: BaseClass,
		view: BaseClass,
		rpc: rpcMod,
		uci: uciMod,
		poll: pollMod,
		ui: uiMod,
		dom: { content: function(el, kids){ el.replaceChildren(); (Array.isArray(kids) ? kids : [kids]).forEach(function(k){ if (k) el.appendChild(k instanceof Node ? k : document.createTextNode(String(k))); }); } }
	};
	function requireMod(name){
		if (Object.prototype.hasOwnProperty.call(loaded, name)) return Promise.resolve(loaded[name]);
		var url = '/luci-static/resources/' + name.replace(/\\./g, '/') + '.js';
		return fetch(url, { cache: 'no-store' }).then(function(r){
			if (!r.ok) throw new Error('HTTP ' + r.status + ' loading ' + url);
			return r.text();
		}).then(function(src){
			var deps = [], aliases = [];
			var re = /^'require\\s+([^']+)'\\s*;?\\s*$/gm, m;
			while ((m = re.exec(src)) !== null) {
				var parts = m[1].trim().split(/\\s+as\\s+/);
				deps.push(parts[0].trim());
				aliases.push((parts[1] || parts[0].split('.').pop()).trim());
			}
			var clean = src.replace(/^'require\\s+[^']+'\\s*;?\\s*$/gm, '');
			return Promise.all(deps.map(requireMod)).then(function(vals){
				var fn = new Function(aliases.join(','), clean);
				var res = fn.apply(null, vals);
				var inst = (typeof res === 'function' && res.prototype && res.extend) ? new res() : res;
				loaded[name] = inst;
				return inst;
			});
		});
	}
	window.LuCI = function(env){
		this.env = env || {};
		this.ui = uiMod;
		this.url = function(){ return '/cgi-bin/luci/' + Array.prototype.slice.call(arguments).join('/'); };
		this.resource = function(p){ return '/luci-static/resources/' + p; };
		this.require = requireMod;
	};
})();
`;

/* ---------- Page rendering & static serving ---------- */

function hasCacheLuci() {
	return fs.existsSync(path.join(CACHE_WWW, 'luci-static/resources/luci.js'));
}

function renderPage(view) {
	const p = ['admin', 'services', 'bettbox', view];
	const env = {
		media: `/luci-static/${THEME}`,
		resource: '/luci-static/resources',
		scriptname: '/cgi-bin/luci',
		pathinfo: '/' + p.join('/'),
		documentroot: '/www',
		requestpath: p,
		dispatchpath: p,
		pollinterval: 5,
		ubuspath: '/ubus/',
		sessionid: '00000000000000000000000000000000',
		token: 'preview',
		nodespec: { title: TITLES[view] || view, action: { type: 'view', path: 'bettbox/' + view } },
		apply_rollback: 90,
		apply_holdoff: 4,
		apply_timeout: 5,
		apply_display: 1.5,
		rollback_token: null
	};
	const useShim = MOCK && !hasCacheLuci();
	const modeLabel = MOCK ? '<b>离线样例数据</b>' : (WRITE ? '<b>写操作已放行</b>' : '只读真机预览');
	const themeLink = useShim ? '' : `<link rel="stylesheet" href="/luci-static/${THEME}/cascade.css">`;
	const luciScript = useShim ? '/__preview/luci-shim.js' : '/luci-static/resources/luci.js?v=preview';
	return `<!DOCTYPE html>
<html lang="zh-cn">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${TITLES[view] || view} - Bettbox 本地预览</title>
${themeLink}
<style>
body{margin:0;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;background:#f5f6f8}
.bb-preview-bar{padding:7px 14px;font-size:12px;background:#fffbe6;color:#4a3b00;border-bottom:1px solid #eadca6;display:flex;flex-wrap:wrap;gap:10px;align-items:center}
#maincontent{padding:12px}
</style>
</head>
<body class="lang_zh_Hans" data-page="${p.join('-')}">
<div class="bb-preview-bar">
<span>Bettbox 本地热重载预览（${modeLabel}）</span>
<span>·</span>
<span>修改 <code>luci-app-bettbox/htdocs/</code> 后刷新即可生效</span>
</div>
<div id="maincontent" class="container"><div id="view">加载中…</div></div>
<script src="${luciScript}"></script>
<script>
window.L = new LuCI(${JSON.stringify(env)});
L.require('ui').then(function(ui) { return ui.instantiateView('bettbox/${view}'); }).catch(function(e){
	document.getElementById('view').textContent = '预览加载失败: ' + (e && e.message || e);
});
</script>
</body>
</html>`;
}

function serveFile(baseDir, reqPath, res, noStore) {
	const rel = path.normalize(reqPath).replace(/^([/\\])+/, '');
	const file = path.join(baseDir, rel);
	if (!file.startsWith(baseDir)) { res.writeHead(403); return res.end(); }
	fs.readFile(file, (err, data) => {
		if (err) { res.writeHead(404); return res.end('Not found'); }
		const headers = { 'Content-Type': MIME[path.extname(file)] || 'application/octet-stream' };
		if (noStore) headers['Cache-Control'] = 'no-store';
		res.writeHead(200, headers);
		res.end(data);
	});
}

function proxyRouter(reqUrl, res) {
	if (MOCK) return serveFile(CACHE_WWW, reqUrl.split('?')[0], res, false);
	http.get({ host: ROUTER_HOST, port: ROUTER_HTTP_PORT, path: reqUrl }, up => {
		res.writeHead(up.statusCode, { 'Content-Type': up.headers['content-type'] || 'application/octet-stream' });
		up.pipe(res);
	}).on('error', err => {
		res.writeHead(502);
		res.end('Router static proxy error: ' + err.message);
	});
}

function resolveView(urlPath) {
	if (urlPath === '/' || urlPath === '/cgi-bin/luci/admin/services/bettbox' || urlPath === '/cgi-bin/luci/admin/services/bettbox/')
		return 'overview';
	const m = urlPath.match(/^(?:\/cgi-bin\/luci\/admin\/services\/bettbox)?\/([a-z0-9_-]+)\/?$/);
	return (m && VIEWS.includes(m[1])) ? m[1] : null;
}

const server = http.createServer((req, res) => {
	const urlPath = req.url.split('?')[0];
	if (req.method === 'POST' && urlPath.startsWith('/ubus')) {
		let body = '';
		req.on('data', chunk => { body += chunk; });
		req.on('end', () => handleUbus(body, res));
		return;
	}
	if (urlPath === '/__preview/luci-shim.js') {
		res.writeHead(200, { 'Content-Type': MIME['.js'], 'Cache-Control': 'no-store' });
		return res.end(LUCI_SHIM_JS);
	}
	const view = resolveView(urlPath);
	if (view) {
		res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
		return res.end(renderPage(view));
	}
	if (LOCAL_PREFIXES.some(prefix => urlPath.startsWith(prefix))) {
		return serveFile(HTDOCS, urlPath, res, true);
	}
	if (urlPath.startsWith('/luci-static/')) {
		return proxyRouter(req.url, res);
	}
	if (urlPath.startsWith('/cgi-bin/luci/admin/translations')) {
		res.writeHead(200, { 'Content-Type': MIME['.js'] });
		return res.end('');
	}
	res.writeHead(404);
	res.end('Not found');
});

server.listen(PORT, '127.0.0.1', () => {
	const acl = aclMethods();
	if (MOCK) {
		console.log(`Bettbox 离线预览已启动: http://127.0.0.1:${PORT}/`);
		return;
	}
	console.log(`Bettbox 本地预览已启动: http://127.0.0.1:${PORT}/`);
	console.log(`路由器: ${ROUTER}  模式: ${WRITE ? '可写' : '只读'}  放行 bettbox 方法数: ${acl.allowed.size}`);
});
