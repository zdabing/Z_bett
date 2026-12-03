#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-3.0
// Subscription distributor control-plane helper: token generation, status JSON,
// and UCI configuration validation/save.
// Usage: sub.uc <gen-token|status|save <json_file>>

'use strict';

import { access, open, popen, readfile } from 'fs';
import { cursor } from 'uci';

function q(s) {
	return sprintf("'%s'", replace('' + s, /'/g, "'\\''"));
}

function exec_out(cmd) {
	let fd = popen(cmd + ' 2>/dev/null', 'r');
	if (!fd) return '';
	let t = fd.read('all') ?? '';
	fd.close();
	return trim(t);
}

function cmd_gen_token() {
	let fd = open('/dev/urandom', 'r');
	if (!fd) die('random unavailable\n');
	let raw = fd.read(16);
	fd.close();
	if (type(raw) != 'string' || length(raw) != 16)
		die('short random read\n');
	let out = '';
	for (let i = 0; i < 16; i++)
		out += sprintf('%02x', ord(raw, i));
	print(out);
}

function to_nonneg(val) {
	let s = trim('' + (val ?? ''));
	if (!match(s, /^[0-9]+$/))
		return 0;
	let n = int(s);
	return n > 0 ? n : 0;
}

function cmd_status() {
	let ctx = cursor();
	let u = (s, o, d) => ctx.get('bettbox', s, o) ?? d;
	let enabled = u('sub', 'enabled', '0') == '1';
	let port_raw = trim('' + u('sub', 'listen_port', '8790'));
	let port = match(port_raw, /^[0-9]+$/) ? int(port_raw) : 8790;
	if (port < 1 || port > 65535) port = 8790;
	let bind_mode = u('sub', 'bind_mode', 'lan');
	if (!(bind_mode in ['lan', 'local', 'wan'])) bind_mode = 'lan';
	let token = u('sub', 'token', '');
	let profile = u('sub', 'profile', '');
	let include_home = u('sub', 'include_home', '1') != '0';
	let sub_name = u('sub', 'sub_name', '');
	let public_url = trim(u('sub', 'public_url', ''));
	let tls_cert = trim(u('sub', 'tls_cert', ''));
	let tls_key = trim(u('sub', 'tls_key', ''));

	let svc = null;
	try { svc = json(exec_out('ubus -t 2 call service list ' + q('{"name":"bettbox-sub"}'))); } catch (e) {}
	let inst = svc?.['bettbox-sub']?.instances?.sub;
	let running = inst?.running == true;
	let pid = inst?.pid ?? null;
	let rss = null;
	if (type(pid) == 'int' && pid > 0) {
		let m = match(readfile('/proc/' + pid + '/status') ?? '', /VmRSS:\s+([0-9]+) kB/);
		if (m) rss = int(m[1]) * 1024;
	}

	let lan_ip = '10.0.0.1';
	try {
		let lan = json(exec_out('ubus -t 2 call network.interface.lan status'));
		if (type(lan?.['ipv4-address']) == 'array' && length(lan['ipv4-address']) > 0 && length(lan['ipv4-address'][0]?.address ?? ''))
			lan_ip = lan['ipv4-address'][0].address;
	} catch (e) {}

	let wan_ip = '';
	try {
		let wan = json(exec_out('ubus -t 2 call network.interface.wan status'));
		if (type(wan?.['ipv4-address']) == 'array' && length(wan['ipv4-address']) > 0)
			wan_ip = wan['ipv4-address'][0].address ?? '';
	} catch (e) {}

	let fw4_active = exec_out('/usr/libexec/bettbox/sub-firewall.sh status') == 'active';

	let meta = null;
	if (access('/var/run/bettbox-sub/meta.json')) {
		try { meta = json(readfile('/var/run/bettbox-sub/meta.json')); } catch (e) { meta = null; }
	}

	let scheme = (length(tls_cert) && length(tls_key)) ? 'https' : 'http';
	let host_lan = (bind_mode == 'local') ? '127.0.0.1' : lan_ip;
	let lan_url = length(token) ? sprintf('%s://%s:%d/sub/%s', scheme, host_lan, port, token) : '';
	let pub_url = '';
	if (length(token)) {
		if (length(public_url)) {
			let base = replace(public_url, /\/+$/, '');
			pub_url = sprintf('%s/sub/%s', base, token);
		} else if (bind_mode == 'wan') {
			let h = trim(u('home', 'server_host', '')) || wan_ip;
			if (length(h)) {
				if (index(h, ':') >= 0 && substr(h, 0, 1) != '[') h = '[' + h + ']';
				pub_url = sprintf('%s://%s:%d/sub/%s', scheme, h, port, token);
			}
		}
	}

	let profiles = [];
	let all = ctx.get_all('bettbox') ?? {};
	let active_profile = u('config', 'profile', '');
	for (let sid in keys(all)) {
		let sec = all[sid];
		if (sec?.['.type'] != 'subscription') continue;
		let is_merged = length(sec.merge_members ?? '') > 0;
		let member_ids = [];
		if (is_merged) {
			if (type(sec.merge_members) == 'array') {
				member_ids = filter(sec.merge_members, m => length(trim('' + m)) > 0);
			} else {
				for (let m in split(trim('' + sec.merge_members), /\s+/)) {
					if (length(m) > 0)
						push(member_ids, m);
				}
			}
		} else {
			push(member_ids, sid);
		}
		let sum_up = 0, sum_down = 0, sum_total = 0, min_expire = 0;
		for (let mid in member_ids) {
			let m = all[mid];
			if (type(m) != 'object') continue;
			sum_up += to_nonneg(m.sub_upload);
			sum_down += to_nonneg(m.sub_download);
			sum_total += to_nonneg(m.sub_total);
			let exp = to_nonneg(m.sub_expire);
			if (exp > 0 && (min_expire == 0 || exp < min_expire))
				min_expire = exp;
		}
		push(profiles, {
			id: sid,
			label: sec.label || sid,
			is_merged: is_merged,
			active: sid == active_profile,
			lan_url: length(lan_url) ? sprintf('%s/%s', lan_url, sid) : '',
			public_url: length(pub_url) ? sprintf('%s/%s', pub_url, sid) : '',
			upload: sum_up,
			download: sum_down,
			total: sum_total,
			expire: min_expire
		});
	}

	let nginx_snippet = sprintf(
		'location /sub {\n    proxy_pass %s://127.0.0.1:%d;\n    proxy_set_header Host $host;\n    proxy_set_header X-Real-IP $remote_addr;\n    proxy_buffering off;\n}',
		scheme, port
	);

	print(sprintf('%J', {
		ok: true,
		running: running,
		pid: pid,
		memory_rss: rss,
		enabled: enabled,
		fw4_active: fw4_active,
		lan_ip: lan_ip,
		config: {
			enabled: enabled,
			listen_port: port,
			bind_mode: bind_mode,
			token: token,
			profile: profile,
			include_home: include_home,
			sub_name: sub_name,
			public_url: public_url,
			tls_cert: tls_cert,
			tls_key: tls_key
		},
		meta: meta,
		urls: {
			lan: lan_url,
			public: pub_url
		},
		nginx_snippet: nginx_snippet,
		home_enabled: u('home', 'enabled', '0') == '1',
		home_host_ready: length(trim(u('home', 'server_host', ''))) > 0 || length(wan_ip) > 0,
		profiles: profiles
	}));
}

function cmd_save(json_path) {
	if (!json_path || !access(json_path))
		die('缺少配置输入文件\n');
	let raw = null;
	try { raw = json(readfile(json_path)); } catch (e) { raw = null; }
	if (type(raw) != 'object')
		die('配置格式无效\n');

	let p_str = trim('' + (raw.listen_port ?? '8790'));
	if (!match(p_str, /^[0-9]+$/))
		die('监听端口必须在 1 到 65535 之间\n');
	let port = int(p_str);
	if (port < 1 || port > 65535)
		die('监听端口必须在 1 到 65535 之间\n');

	let ctx = cursor();
	let check_port = (label, v) => {
		let s = trim('' + (v ?? ''));
		if (!match(s, /^[0-9]+$/)) return;
		let n = int(s);
		if (n > 0 && n == port)
			die(sprintf('监听端口 %d 与 %s 冲突\n', port, label));
	};
	for (let pair in [
		['Mixed 端口', ctx.get('bettbox', 'config', 'mixed_port')],
		['TPROXY 端口', ctx.get('bettbox', 'config', 'tproxy_port')],
		['REDIR 端口', ctx.get('bettbox', 'config', 'redir_port')],
		['SOCKS 端口', ctx.get('bettbox', 'config', 'socks_port')],
		['HTTP 端口', ctx.get('bettbox', 'config', 'port')],
		['内网回家端口', ctx.get('bettbox', 'home', 'listen_port')]
	]) check_port(pair[0], pair[1]);
	let dns_l = ctx.get('bettbox', 'dns', 'listen') ?? '0.0.0.0:1053';
	let dp = split(dns_l, ':');
	check_port('DNS 监听端口', dp[length(dp) - 1]);
	let hc = ctx.get('bettbox', 'config', 'external_controller') ?? '127.0.0.1:9097';
	let hp = split(hc, ':');
	check_port('控制 API 端口', hp[length(hp) - 1]);

	let bind_mode = raw.bind_mode ?? 'lan';
	if (!(bind_mode in ['lan', 'local', 'wan']))
		die('无效的访问范围\n');

	let profile = trim('' + (raw.profile ?? ''));
	if (length(profile)) {
		if (!match(profile, /^[A-Za-z0-9_-]+$/))
			die('无效的订阅 ID\n');
		if (ctx.get('bettbox', profile) != 'subscription')
			die('所选导出订阅不存在\n');
	}

	let sub_name = trim('' + (raw.sub_name ?? ''));
	if (length(sub_name) > 64 || match(sub_name, /[\r\n\/\\]/))
		die('客户端订阅名称无效\n');

	let public_url = trim('' + (raw.public_url ?? ''));
	if (length(public_url)) {
		if (length(public_url) > 256 || !match(public_url, /^https?:\/\/[^ \r\n]+$/))
			die('公网反代地址必须以 http:// 或 https:// 开头\n');
	}

	let tls_cert = trim('' + (raw.tls_cert ?? ''));
	let tls_key = trim('' + (raw.tls_key ?? ''));
	if ((length(tls_cert) > 0) != (length(tls_key) > 0))
		die('启用直连 HTTPS 需同时填写证书与私钥路径\n');
	if (length(tls_cert)) {
		let valid_abs = (p) => type(p) == 'string' && length(p) >= 2 && length(p) <= 256 &&
			substr(p, 0, 1) == '/' && index(p, '..') < 0 && index(p, '//') < 0 &&
			match(p, /^\/[A-Za-z0-9._\/-]+$/) != null;
		if (!valid_abs(tls_cert) || !valid_abs(tls_key))
			die('证书或私钥路径格式无效\n');
		if (!access(tls_cert) || !access(tls_key))
			die('指定的证书或私钥文件不存在\n');
		let fd = popen('/usr/bin/mihomo bettbox-cert inspect --cert ' + q(tls_cert) + ' --key ' + q(tls_key) + ' 2>&1', 'r');
		let txt = fd ? (fd.read('all') ?? '') : '';
		if (fd) fd.close();
		let info = null;
		try { info = json(txt); } catch (e) { info = null; }
		if (type(info) != 'object' || info.ok != true)
			die(((info && info.error) ? info.error : 'TLS 证书与私钥校验证明无效') + '\n');
	}

	let enabled = (raw.enabled == true || raw.enabled == '1' || raw.enabled == 1);
	let include_home = (raw.include_home != false && raw.include_home != '0' && raw.include_home != 0);

	ctx.set('bettbox', 'sub', 'sub');
	ctx.set('bettbox', 'sub', 'enabled', enabled ? '1' : '0');
	ctx.set('bettbox', 'sub', 'listen_port', '' + port);
	ctx.set('bettbox', 'sub', 'bind_mode', bind_mode);
	ctx.set('bettbox', 'sub', 'profile', profile);
	ctx.set('bettbox', 'sub', 'include_home', include_home ? '1' : '0');
	ctx.set('bettbox', 'sub', 'sub_name', sub_name);
	ctx.set('bettbox', 'sub', 'public_url', public_url);
	ctx.set('bettbox', 'sub', 'tls_cert', tls_cert);
	ctx.set('bettbox', 'sub', 'tls_key', tls_key);
	ctx.commit('bettbox');
}

let cmd = ARGV[0] ?? 'status';
if (cmd == 'gen-token')
	cmd_gen_token();
else if (cmd == 'status')
	cmd_status();
else if (cmd == 'save')
	cmd_save(ARGV[1]);
else
	die('usage: sub.uc <gen-token|status|save <json>>\n');
