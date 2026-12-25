'use strict';
// SPDX-License-Identifier: GPL-3.0
// Real-connection rule probe: sends an HTTP CONNECT through Mihomo's local
// mixed-port, matches the live connection in /connections by local source port,
// and falls back to dial-failure log lines when the outbound dial fails.

import { access, lsdir, popen, readfile, readlink, rmdir, stat, unlink, writefile } from 'fs';
import { cursor } from 'uci';

const TIMEOUT_MS = 5000;
const DIAL_MATCH_RE = regexp('[]] dial (.+) \\(match ([^/)]+)/([^)]*)\\) .* error: (.*)$');
const DIAL_RE = regexp('[]] dial (.+) [^ ]+:[0-9]+(\\([^)]*\\))? --> .* error: (.*)$');

function shq(s) {
	return sprintf("'%s'", replace('' + (s ?? ''), /'/g, "'\\''"));
}

function now_ms() {
	let c = clock(true);
	return c[0] * 1000 + int(c[1] / 1000000);
}

function run_cmd(cmd) {
	let fd = popen(cmd + ' 2>&1', 'r');
	if (!fd) return { code: 127, out: '' };
	let out = fd.read('all') ?? '';
	let code = fd.close();
	return { code: code, out: out };
}

export function parse_target(s, default_port) {
	if (type(s) != 'string') return null;
	s = trim(s);
	if (!length(s) || length(s) > 512) return null;

	// Strip optional http(s):// URL wrapper so users can paste full URLs.
	let url_m = match(s, /^[A-Za-z][A-Za-z0-9+.-]*:\/\/([^\/?#]+)/);
	if (url_m) {
		let scheme = lc(split(s, '://')[0]);
		if (default_port == null && scheme == 'http') default_port = 80;
		s = url_m[1];
		let at = rindex(s, '@');
		if (at >= 0) s = substr(s, at + 1);
	}

	let host = null;
	let port = (default_port != null && '' + default_port != '') ? ('' + default_port) : '443';
	let m;
	if ((m = match(s, /^\[([0-9A-Fa-f:.]+)\]:([0-9]+)$/))) {
		host = m[1];
		port = m[2];
	} else if ((m = match(s, /^\[([0-9A-Fa-f:.]+)\]$/))) {
		host = m[1];
	} else if (match(s, /^[0-9A-Fa-f:.]+$/) && length(split(s, ':')) > 2) {
		host = s;
	} else if ((m = match(s, /^([A-Za-z0-9._-]+):([0-9]+)$/))) {
		host = m[1];
		port = m[2];
	} else if (match(s, /^[A-Za-z0-9._-]+$/)) {
		host = s;
	}
	if (host == null || !length(host) || length(host) > 253 || substr(host, 0, 1) == '-')
		return null;
	if (!match(port, /^[0-9]+$/) || length(port) > 5)
		return null;
	let n = int(port);
	if (n < 1 || n > 65535) return null;
	return { host: host, port: n };
};

export function probe_host(allow_lan, bind_address) {
	let b = trim('' + (bind_address ?? '*'));
	if (allow_lan === false || allow_lan === '0' || allow_lan === 'false' ||
		b == '' || b == '*' || b == '0.0.0.0' || b == '::' || b == '[::]')
		return '127.0.0.1';
	let bm = match(b, /^\[(.+)\]$/);
	return bm ? bm[1] : b;
};

export function format_http_status(head) {
	if (type(head) != 'string') return 0;
	let m = match(head, /^HTTP\/1\.[01] ([0-9]{3})/);
	return m ? int(m[1]) : 0;
};

export function parse_proc_tcp_port(proc_text, inodes, is_v6) {
	if (type(proc_text) != 'string' || type(inodes) != 'object') return null;
	for (let line in split(proc_text, '\n')) {
		let f = split(trim(line), /[ \t]+/);
		if (length(f) < 10 || !inodes[f[9]]) continue;
		let lp = split(f[1], ':');
		if (length(lp) != 2) continue;
		let port = hex(lp[1]);
		if (!(port > 0 && port <= 65535)) continue;
		let ip = null;
		if (!is_v6 && length(lp[0]) == 8) {
			let b1 = hex(substr(lp[0], 6, 2));
			let b2 = hex(substr(lp[0], 4, 2));
			let b3 = hex(substr(lp[0], 2, 2));
			let b4 = hex(substr(lp[0], 0, 2));
			ip = sprintf('%d.%d.%d.%d', b1, b2, b3, b4);
		} else if (is_v6 && length(lp[0]) == 32) {
			ip = (lp[0] == '00000000000000000000000001000000') ? '::1' : null;
		}
		return { ip: ip, port: port };
	}
	return null;
};

export function parse_dial_log(text, port) {
	if (type(text) != 'string' || !(int(port) > 0)) return null;
	let src = regexp(':' + int(port) + '[ (]');
	let found = null;
	for (let line in split(text, '\n')) {
		if (index(line, '] dial ') < 0 || !match(line, src)) continue;
		line = replace(line, /"[ \t]*$/, '');
		let m = match(line, DIAL_MATCH_RE);
		if (m) {
			found = { proxy: m[1], rule: m[2], payload: m[3], error: m[4] };
			continue;
		}
		m = match(line, DIAL_RE);
		if (m)
			found = { proxy: m[1], rule: null, payload: null, error: m[3] };
	}
	return found;
};

function controller_info(ctx) {
	let hc = trim(ctx.get('bettbox', 'config', 'external_controller') ?? '127.0.0.1:9097');
	let parts = split(hc, ':');
	let port = parts[length(parts) - 1] ?? '9097';
	let host = substr(hc, 0, length(hc) - length(port) - 1);
	if (host == '0.0.0.0' || host == '*' || !length(host)) host = '127.0.0.1';
	if (host == '[::]') host = '[::1]';
	return { host_port: host + ':' + port, secret: ctx.get('bettbox', 'config', 'secret') ?? '' };
}

function api_get(ctl, path) {
	let r = run_cmd(sprintf('curl -fsS --connect-timeout 2 -m 3 -H %s %s',
		shq('Authorization: Bearer ' + ctl.secret),
		shq('http://' + ctl.host_port + path)));
	if (r.code != 0) return null;
	try { return json(r.out); } catch (e) { return null; }
}

function api_delete(ctl, path) {
	run_cmd(sprintf('curl -fsS --connect-timeout 2 -m 2 -X DELETE -H %s %s >/dev/null',
		shq('Authorization: Bearer ' + ctl.secret),
		shq('http://' + ctl.host_port + path)));
}

function find_conn(ctl, local) {
	let d = api_get(ctl, '/connections');
	for (let c in (d?.connections ?? [])) {
		if (c.metadata?.sourcePort != '' + local.port) continue;
		if (local.ip && c.metadata?.sourceIP && c.metadata.sourceIP != local.ip) continue;
		return c;
	}
	return null;
}

function pid_alive(pid) {
	return pid > 0 && stat('/proc/' + pid) != null;
}

function find_pid_socket(pid) {
	let fds = lsdir('/proc/' + pid + '/fd') ?? [];
	let inodes = {};
	let count = 0;
	for (let ent in fds) {
		let name = type(ent) == 'string' ? ent : ent?.name;
		if (!name) continue;
		let link = readlink('/proc/' + pid + '/fd/' + name);
		let m = match(link ?? '', /^socket:\[([0-9]+)\]$/);
		if (m) {
			inodes[m[1]] = true;
			count++;
		}
	}
	if (!count) return null;
	let hit = parse_proc_tcp_port(readfile('/proc/net/tcp') ?? '', inodes, false);
	if (hit) return hit;
	return parse_proc_tcp_port(readfile('/proc/net/tcp6') ?? '', inodes, true);
}

function cleanup_probe(dir, helper_pid, nc_pid) {
	if (nc_pid > 0) system('kill ' + nc_pid + ' 2>/dev/null');
	if (helper_pid > 0) system('kill ' + helper_pid + ' 2>/dev/null');
	for (let f in ['in', 'resp', 'nc.pid', 'helper.pid'])
		unlink(dir + '/' + f);
	rmdir(dir);
}

export function run_probe(target_str, port_str) {
	let t = parse_target(target_str, port_str);
	if (!t) return { ok: false, error: '目标格式无效，请输入域名、IP 或 host:port' };

	let ctx = cursor();
	let mp = int(ctx.get('bettbox', 'config', 'mixed_port') ?? 0);
	if (!(mp > 0 && mp <= 65535))
		return { ok: false, error: 'Mixed 端口未开启，无法发起真实连接探测' };

	let ctl = controller_info(ctx);
	if (!api_get(ctl, '/version'))
		return { ok: false, error: '无法连接核心控制接口，请确认 Bettbox 正在运行' };

	let phost = probe_host(ctx.get('bettbox', 'config', 'allow_lan'), ctx.get('bettbox', 'config', 'bind_address'));
	let hp = (index(t.host, ':') >= 0 ? '[' + t.host + ']' : t.host) + ':' + t.port;

	let dir = trim(run_cmd('umask 077; mktemp -d /tmp/bettbox-probe.XXXXXX').out);
	if (!match(dir, /^\/tmp\/bettbox-probe\.[A-Za-z0-9]+$/))
		return { ok: false, error: '无法创建探测临时目录' };

	let nc_pid = 0;
	let helper_pid = 0;
	let start = now_ms();
	let deadline = start + TIMEOUT_MS;
	let done = (obj) => {
		cleanup_probe(dir, helper_pid, nc_pid);
		return obj;
	};

	try {
		// Launch BusyBox nc via FIFO so we know nc's exact PID and hold the
		// CONNECT socket open long enough to inspect /connections reliably.
		let helper = 'echo $$ > "$1/helper.pid"; mkfifo "$1/in" || exit 1; ' +
			'nc "$2" "$3" < "$1/in" > "$1/resp" 2>/dev/null & echo $! > "$1/nc.pid"; ' +
			'exec 3>"$1/in"; printf "CONNECT %s HTTP/1.1\\r\\nHost: %s\\r\\n\\r\\n" "$4" "$4" >&3; ' +
			'sleep 6; exec 3>&-; wait 2>/dev/null';
		let launch = sprintf('sh -c %s _ %s %s %s %s </dev/null >/dev/null 2>&1 &',
			shq(helper), shq(dir), shq(phost), shq('' + mp), shq(hp));
		if (system(launch) != 0)
			return done({ ok: false, error: '无法启动探测连接（请确认系统包含 nc）' });

		let local = null;
		let http_code = 0;
		let found = null;
		let closed = false;

		while (now_ms() < deadline) {
			if (!helper_pid) helper_pid = int(trim(readfile(dir + '/helper.pid') ?? '') || '0');
			if (!nc_pid) nc_pid = int(trim(readfile(dir + '/nc.pid') ?? '') || '0');
			if (nc_pid > 0 && !local) local = find_pid_socket(nc_pid);

			let resp = readfile(dir + '/resp') ?? '';
			if (!http_code && index(resp, '\r\n') >= 0) {
				http_code = format_http_status(resp);
				if (http_code == 407)
					return done({ ok: false, error: 'Mixed 端口启用了代理认证，暂不支持自动探测' });
				if (http_code > 0 && http_code != 200)
					return done({ ok: false, error: 'Mixed 端口返回 HTTP ' + http_code });
			}

			if (local) {
				found = find_conn(ctl, local);
				if (found) break;
			}
			if (nc_pid > 0 && !pid_alive(nc_pid)) {
				closed = true;
				if (local) found = find_conn(ctl, local);
				break;
			}
			system('sleep 0.1');
		}

		let elapsed = now_ms() - start;
		let res = { ok: true, host: t.host, port: t.port, elapsed_ms: elapsed };

		if (found) {
			if (match(found.id ?? '', /^[0-9A-Za-z-]+$/))
				api_delete(ctl, '/connections/' + found.id);
			let md = found.metadata ?? {};
			let chains = found.chains ?? [];
			let ip = md.destinationIP || ((chains[0] == 'DIRECT') ? md.remoteDestination : null) || null;
			return done({
				...res,
				rule: found.rule ?? '',
				payload: found.rulePayload ?? '',
				chains: chains,
				ip: ip,
				via: 'connections'
			});
		}

		if (local) {
			system('sleep 0.3');
			let lg = parse_dial_log(run_cmd("logread | grep -iE 'bettbox|mihomo' | tail -n 250").out, local.port);
			if (lg) {
				return done({
					...res,
					rule: lg.rule ?? '',
					payload: lg.payload ?? '',
					chains: [lg.proxy],
					ip: null,
					via: 'log',
					dial_error: lg.error
				});
			}
		}

		return done({
			ok: false,
			error: closed
				? '核心已关闭探测连接（可能命中 REJECT 或节点拨号失败）；若需查看拨号失败命中的规则，请将日志级别调至 warning 或 info'
				: '5 秒内未在连接列表中捕获到探测连接（请检查 Mixed 端口监听或目标连通性）'
		});
	} catch (e) {
		return done({ ok: false, error: '探测异常：' + e });
	}
};
