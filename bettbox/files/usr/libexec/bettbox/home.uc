#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-3.0
// Decoupled Homebound (内网回家) controller: UCI validation, cert orchestration,
// minimal Mihomo YAML rendering, and client export generation.
// Note: ucode supports try/catch, not finally, and rejects {n,m} regex quantifiers.

'use strict';

import { access, chmod, dirname, lstat, mkdir, mkdtemp, open, popen, readfile, readlink, rename, rmdir, stat, unlink, writefile } from 'fs';
import { cursor } from 'uci';

const HOME_ETC = '/etc/bettbox/homebound';
const HOME_RUN = '/var/run/bettbox-home';
const MIHOMO_PKG = '/usr/bin/mihomo';
const SELF_CERT = HOME_ETC + '/self-cert.pem';
const SELF_KEY = HOME_ETC + '/self-key.pem';
const UPLOAD_CERT = HOME_ETC + '/upload-cert.pem';
const UPLOAD_KEY = HOME_ETC + '/upload-key.pem';

const PROTOCOLS = ['anytls', 'trojan', 'shadowsocks'];
const SS_CIPHERS = [
	'2022-blake3-aes-128-gcm',
	'2022-blake3-aes-256-gcm',
	'2022-blake3-chacha20-poly1305',
	'aes-256-gcm',
	'chacha20-ietf-poly1305'
];
const CERT_MODES = ['self_signed', 'path', 'upload'];
const EXIT_MODES = ['reject', 'main_proxy', 'direct'];

function q(s) {
	return sprintf("'%s'", replace('' + s, /'/g, "'\\''"));
}

function cmd_exec(cmd) {
	let fd = popen(cmd + ' 2>&1', 'r');
	if (!fd)
		return { ok: false, code: 127, text: '无法执行命令' };
	let text = '', chunk;
	while ((chunk = fd.read(4096)) != null && length(chunk)) {
		text += chunk;
		if (length(text) > 1048576)
			text = substr(text, length(text) - 1048576);
	}
	let code = fd.close();
	return { ok: code == 0 && chunk != null, code: code, text: trim(text) };
}

function core_binary() {
	let cur = '/etc/bettbox/core/current';
	let target = readlink(cur);
	if (access(cur + '/mihomo') || (target != null && target != 'package'))
		return cur + '/mihomo';
	return MIHOMO_PKG;
}

function ensure_dir(path, mode) {
	if (!access(path)) {
		if (!mkdir(path, mode))
			die('无法创建目录：' + path);
	}
	let st = lstat(path);
	if (readlink(path) != null || st?.type != 'directory')
		die('目录路径无效：' + path);
	chmod(path, mode);
}

function valid_abs_file(p) {
	if (type(p) != 'string' || length(p) < 2 || length(p) > 256)
		return false;
	if (substr(p, 0, 1) != '/' || index(p, '..') >= 0 || index(p, '//') >= 0)
		return false;
	return match(p, /^\/[A-Za-z0-9._\/-]+$/) != null;
}

function valid_host_or_empty(s) {
	if (type(s) != 'string')
		return false;
	let v = trim(s);
	if (!length(v))
		return true;
	if (length(v) > 253 || substr(v, 0, 1) == '-')
		return false;
	const allowed = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:[]-';
	for (let i = 0; i < length(v); i++) {
		if (index(allowed, substr(v, i, 1)) < 0)
			return false;
	}
	return true;
}

function parse_port(v, fallback) {
	let s = trim('' + (v ?? ''));
	if (!length(s))
		return fallback;
	if (!match(s, /^[0-9]+$/))
		return null;
	let n = int(s);
	return (n >= 1 && n <= 65535) ? n : null;
}

function ipv4_to_int(ip) {
	let parts = split(ip ?? '', '.');
	if (length(parts) != 4)
		return null;
	let out = 0;
	for (let p in parts) {
		if (!match(p, /^[0-9]+$/))
			return null;
		let oct = int(p);
		if (oct < 0 || oct > 255)
			return null;
		out = (out * 256) + oct;
	}
	return out;
}

function int_to_ipv4(n) {
	let a = int(n / 16777216) % 256;
	let b = int(n / 65536) % 256;
	let c = int(n / 256) % 256;
	let d = int(n) % 256;
	return sprintf('%d.%d.%d.%d', a, b, c, d);
}

function normalize_ipv4_cidr(addr, mask) {
	let ip_num = ipv4_to_int(addr);
	if (ip_num == null)
		return null;
	let m = int(mask);
	if (m < 0 || m > 32)
		return null;
	let net_num = 0;
	if (m == 32) {
		net_num = ip_num;
	} else if (m > 0) {
		let host_bits = 1;
		for (let i = 0; i < (32 - m); i++)
			host_bits = host_bits * 2;
		net_num = ip_num - (ip_num % host_bits);
	}
	return int_to_ipv4(net_num) + '/' + m;
}

function validate_cidr(raw) {
	let s = trim('' + (raw ?? ''));
	if (!length(s) || length(s) > 64)
		return null;
	for (let i = 0; i < length(s); i++) {
		if (index(" \t\r\n,", substr(s, i, 1)) >= 0)
			return null;
	}
	let slash = index(s, '/');
	if (slash <= 0)
		return null;
	let addr = substr(s, 0, slash);
	let prefix_s = substr(s, slash + 1);
	if (!match(prefix_s, /^[0-9]+$/))
		return null;
	let prefix = int(prefix_s);
	if (index(addr, ':') < 0) {
		if (prefix < 0 || prefix > 32)
			return null;
		let norm = normalize_ipv4_cidr(addr, prefix);
		return norm ? { kind: 'ipv4', cidr: norm } : null;
	}
	if (prefix < 0 || prefix > 128)
		return null;
	if (!match(addr, /^[0-9A-Fa-f:]+$/) || index(addr, ':::') >= 0)
		return null;
	return { kind: 'ipv6', cidr: s };
}

function detect_network() {
	let ctx = cursor();
	let lan = {}, wan = {}, wan6 = {};
	try { lan = json(cmd_exec('ubus -t 2 call network.interface.lan status').text); } catch (e) {}
	try { wan = json(cmd_exec('ubus -t 2 call network.interface.wan status').text); } catch (e) {}
	try { wan6 = json(cmd_exec('ubus -t 2 call network.interface.wan6 status').text); } catch (e) {}

	let lan_cidrs = [];
	let seen = {};
	for (let entry in (lan['ipv4-address'] ?? [])) {
		let c = normalize_ipv4_cidr(entry?.address, entry?.mask ?? 24);
		if (c && !seen[c]) {
			seen[c] = true;
			push(lan_cidrs, { kind: 'ipv4', cidr: c });
		}
	}
	let lan_ip = lan['ipv4-address']?.[0]?.address ?? '';
	for (let entry in (lan['ipv6-prefix-assignment'] ?? [])) {
		let a = entry?.address, m = entry?.mask;
		if (type(a) == 'string' && type(m) == 'int') {
			let c6 = a + '/' + m;
			if (!seen[c6]) {
				seen[c6] = true;
				push(lan_cidrs, { kind: 'ipv6', cidr: c6 });
			}
		}
	}

	let wan_ipv4 = wan['ipv4-address']?.[0]?.address ?? '';
	let wan_ipv6 = wan6['ipv6-address']?.[0]?.address ?? '';
	let mixed_port = parse_port(ctx.get('bettbox', 'config', 'mixed_port'), 0) ?? 0;

	return {
		lan_ip: lan_ip,
		lan_cidrs: lan_cidrs,
		wan_ipv4: wan_ipv4,
		wan_ipv6: wan_ipv6,
		has_ipv6: access('/proc/net/if_inet6'),
		mixed_port: mixed_port
	};
}

function read_config() {
	let ctx = cursor();
	let all = ctx.get_all('bettbox') ?? {};
	let h = all.home ?? {};
	let proto = (h.protocol in PROTOCOLS) ? h.protocol : 'anytls';
	let cipher = (h.ss_cipher in SS_CIPHERS) ? h.ss_cipher : '2022-blake3-aes-128-gcm';
	let cert_mode = (h.cert_mode in CERT_MODES) ? h.cert_mode : 'self_signed';
	let exit_mode = (h.exit_mode in EXIT_MODES) ? h.exit_mode : 'reject';
	let extra = [];
	if (type(h.extra_cidrs) == 'array')
		extra = h.extra_cidrs;
	else if (type(h.extra_cidrs) == 'string' && length(trim(h.extra_cidrs)))
		extra = split(trim(h.extra_cidrs), ' ');

	return {
		enabled: h.enabled == '1',
		protocol: proto,
		listen_port: parse_port(h.listen_port, 48443) ?? 48443,
		listen_ipv6: h.listen_ipv6 != '0',
		password: '' + (h.password ?? ''),
		ss_cipher: cipher,
		ss_udp: h.ss_udp == '1',
		cert_mode: cert_mode,
		cert_path: '' + (h.cert_path ?? ''),
		key_path: '' + (h.key_path ?? ''),
		server_host: trim('' + (h.server_host ?? '')),
		sni: trim('' + (h.sni ?? '')),
		node_name: trim('' + (h.node_name ?? '')) || '回家',
		exit_mode: exit_mode,
		auto_lan: h.auto_lan != '0',
		extra_cidrs: extra,
		fw4_auto: h.fw4_auto != '0'
	};
}

function random_bytes(n) {
	let fd = open('/dev/urandom', 'r');
	if (!fd)
		die('无法读取系统随机数源');
	let data = fd.read(n);
	fd.close();
	if (type(data) != 'string' || length(data) != n)
		die('系统随机数生成失败');
	return data;
}

function gen_random_password(protocol, cipher) {
	if (protocol == 'shadowsocks' && substr(cipher ?? '', 0, 5) == '2022-') {
		let size = (cipher == '2022-blake3-aes-128-gcm') ? 16 : 32;
		return b64enc(random_bytes(size));
	}
	const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
	let raw = random_bytes(24);
	let out = '';
	for (let i = 0; i < 24; i++)
		out += substr(alphabet, ord(raw, i) % length(alphabet), 1);
	return out;
}

function valid_ss2022_key(cipher, pwd) {
	let expected = (cipher == '2022-blake3-aes-128-gcm') ? 16 : 32;
	let decoded = null;
	try { decoded = b64dec(pwd); } catch (e) { decoded = null; }
	return type(decoded) == 'string' && length(decoded) == expected;
}

function resolve_cert_paths(cfg) {
	if (cfg.cert_mode == 'self_signed')
		return { cert: SELF_CERT, key: SELF_KEY, safe_paths: '' };
	if (cfg.cert_mode == 'upload')
		return { cert: UPLOAD_CERT, key: UPLOAD_KEY, safe_paths: '' };
	let d1 = dirname(cfg.cert_path);
	let d2 = dirname(cfg.key_path);
	let safe = (d1 == d2) ? d1 : (d1 + ':' + d2);
	return { cert: cfg.cert_path, key: cfg.key_path, safe_paths: safe };
}

function inspect_cert(cert_path, key_path) {
	if (!valid_abs_file(cert_path) || !access(cert_path))
		return { ok: false, error: '证书文件不存在' };
	if (length(key_path) && (!valid_abs_file(key_path) || !access(key_path)))
		return { ok: false, error: '私钥文件不存在' };
	let cmd = q(MIHOMO_PKG) + ' bettbox-cert inspect --cert ' + q(cert_path);
	if (length(key_path))
		cmd += ' --key ' + q(key_path);
	let res = cmd_exec(cmd);
	let parsed = null;
	try { parsed = json(res.text); } catch (e) { parsed = null; }
	if (type(parsed) == 'object')
		return parsed;
	return { ok: false, error: res.text || '证书解析失败' };
}

function generate_self_cert(host) {
	ensure_dir(HOME_ETC, 0o700);
	let h = trim(host ?? '');
	if (length(h) && !valid_host_or_empty(h))
		die('证书域名 / IP 格式无效');
	let cmd = q(MIHOMO_PKG) + ' bettbox-cert generate --cert ' + q(SELF_CERT) + ' --key ' + q(SELF_KEY) + ' --days 3650';
	if (length(h))
		cmd += ' --host ' + q(h);
	let res = cmd_exec(cmd);
	let parsed = null;
	try { parsed = json(res.text); } catch (e) { parsed = null; }
	if (type(parsed) != 'object' || parsed.ok != true)
		die(parsed?.error || res.text || '生成自签证书失败');
	return parsed;
}

/* ---------- YAML emitter (char-scan quoting for ucode safety) ---------- */

function plain_safe(s) {
	if (s == null || length(s) == 0)
		return false;
	for (let i = 0; i < length(s); i++) {
		if (index(" \t:#{}[],&*!|>'\"%@`?", substr(s, i, 1)) >= 0)
			return false;
	}
	if (substr(s, 0, 1) == '-' || substr(s, 0, 1) == '?' || substr(s, 0, 1) == '+')
		return false;
	let lower = lc(s);
	if (lower in ['true', 'false', 'yes', 'no', 'on', 'off', 'null', '~', 'nan'])
		return false;
	if (match(s, /^[-+]?[0-9][0-9_]*$/))
		return false;
	if (match(s, /^[-+]?[0-9]*\.?[0-9]+([eE][-+]?[0-9]+)?$/))
		return false;
	return true;
}

function scalar(v) {
	switch (type(v)) {
	case 'bool':
		return v ? 'true' : 'false';
	case 'int':
	case 'double':
		return sprintf('%J', v);
	case 'string':
		return plain_safe(v) ? v : sprintf('%J', v);
	default:
		return 'null';
	}
}

function emit_yaml(v, indent, out) {
	if (type(v) == 'object') {
		let klist = keys(v);
		if (length(klist) == 0) {
			push(out, indent == '' ? '{}' : sprintf('%s{}', indent));
			return;
		}
		for (let k in klist) {
			let key = plain_safe(k) ? k : sprintf('%J', k);
			let val = v[k];
			if (type(val) == 'object' && length(keys(val)) > 0) {
				push(out, sprintf('%s%s:', indent, key));
				emit_yaml(val, indent + '  ', out);
			} else if (type(val) == 'array' && length(val) > 0) {
				push(out, sprintf('%s%s:', indent, key));
				emit_yaml(val, indent + '  ', out);
			} else if (type(val) == 'object' || type(val) == 'array') {
				push(out, sprintf('%s%s: %s', indent, key, type(val) == 'object' ? '{}' : '[]'));
			} else {
				push(out, sprintf('%s%s: %s', indent, key, scalar(val)));
			}
		}
		return;
	}
	if (type(v) == 'array') {
		for (let item in v) {
			if (type(item) == 'object') {
				let sub = [];
				emit_yaml(item, '', sub);
				let first = true;
				for (let line in sub) {
					push(out, first ? sprintf('%s- %s', indent, line) : sprintf('%s  %s', indent, line));
					first = false;
				}
			} else {
				push(out, sprintf('%s- %s', indent, scalar(item)));
			}
		}
	}
}

function to_yaml(obj) {
	let lines = [];
	emit_yaml(obj, '', lines);
	return join('\n', lines) + '\n';
}

/* ---------- URI encoding & client export builders ---------- */

function pct_encode(s) {
	let str = '' + (s ?? '');
	let out = '';
	for (let i = 0; i < length(str); i++) {
		let c = substr(str, i, 1);
		let b = ord(str, i);
		if ((b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || c == '-' || c == '_' || c == '.' || c == '~')
			out += c;
		else
			out += sprintf('%%%02X', b);
	}
	return out;
}

function b64url_nopad(s) {
	let b = b64enc(s);
	b = replace(b, /\+/g, '-');
	b = replace(b, /\//g, '_');
	return replace(b, /=+$/, '');
}

function is_ip_literal(s) {
	if (ipv4_to_int(s) != null)
		return true;
	return index(s ?? '', ':') >= 0;
}

function format_host_port(host, port) {
	let h = host;
	if (index(h, ':') >= 0 && substr(h, 0, 1) != '[')
		h = '[' + h + ']';
	return h + ':' + port;
}

function collect_active_cidrs(cfg, net) {
	let list = [];
	let seen = {};
	if (cfg.auto_lan) {
		for (let item in net.lan_cidrs) {
			if (!seen[item.cidr]) {
				seen[item.cidr] = true;
				push(list, item);
			}
		}
	}
	for (let raw in cfg.extra_cidrs) {
		let parsed = validate_cidr(raw);
		if (parsed && !seen[parsed.cidr]) {
			seen[parsed.cidr] = true;
			push(list, parsed);
		}
	}
	return list;
}

function build_exports(cfg, net, cert_info, cidrs) {
	let host = cfg.server_host;
	if (!length(host))
		host = net.wan_ipv4 || 'YOUR_DDNS_OR_IP';

	let sni = cfg.sni;
	if (!length(sni)) {
		if (!is_ip_literal(host) && host != 'YOUR_DDNS_OR_IP')
			sni = host;
		else if (length(cert_info?.dns_names) && cert_info.dns_names[0]) {
			let dn = trim('' + cert_info.dns_names[0]);
			sni = (substr(dn, 0, 2) == '*.') ? ('home.' + substr(dn, 2)) : dn;
		} else
			sni = 'home.bettbox.local';
	}

	let pin_fp = (cfg.protocol != 'shadowsocks' && cert_info?.ok == true && length(cert_info?.fingerprint ?? '') &&
		(cfg.cert_mode == 'self_signed' || cert_info.self_signed == true));

	let proxy = {
		name: cfg.node_name,
		type: cfg.protocol == 'shadowsocks' ? 'ss' : cfg.protocol,
		server: host,
		port: cfg.listen_port
	};

	if (cfg.protocol == 'anytls') {
		proxy.password = cfg.password;
		proxy['client-fingerprint'] = 'chrome';
		if (length(sni))
			proxy.sni = sni;
		if (pin_fp)
			proxy.fingerprint = cert_info.fingerprint;
		proxy.udp = true;
	} else if (cfg.protocol == 'trojan') {
		proxy.password = cfg.password;
		proxy['client-fingerprint'] = 'chrome';
		if (length(sni))
			proxy.sni = sni;
		if (pin_fp)
			proxy.fingerprint = cert_info.fingerprint;
		proxy.udp = true;
	} else {
		proxy.cipher = cfg.ss_cipher;
		proxy.password = cfg.password;
		proxy.udp = cfg.ss_udp;
	}

	let rule_items = [];
	for (let c in cidrs) {
		let rtype = c.kind == 'ipv6' ? 'IP-CIDR6' : 'IP-CIDR';
		push(rule_items, sprintf('%s,%s,%s,no-resolve', rtype, c.cidr, cfg.node_name));
	}

	let proxy_yaml = to_yaml({ proxies: [proxy] });
	let rules_yaml = length(rule_items) ? to_yaml({ rules: rule_items }) : "rules: []\n";
	let combined_yaml = proxy_yaml + '\n' + rules_yaml;

	let hp = format_host_port(host, cfg.listen_port);
	let frag = pct_encode(cfg.node_name);
	let share_uri = '';
	if (cfg.protocol == 'anytls') {
		let qparts = [];
		if (length(sni))
			push(qparts, 'sni=' + pct_encode(sni));
		if (pin_fp)
			push(qparts, 'hpkp=' + pct_encode(cert_info.fingerprint));
		let qs = length(qparts) ? ('?' + join('&', qparts)) : '';
		share_uri = sprintf('anytls://%s@%s/%s#%s', pct_encode(cfg.password), hp, qs, frag);
	} else if (cfg.protocol == 'trojan') {
		let qparts = [];
		if (length(sni))
			push(qparts, 'sni=' + pct_encode(sni));
		push(qparts, 'fp=chrome');
		if (pin_fp)
			push(qparts, 'pcs=' + pct_encode(cert_info.fingerprint));
		let qs = length(qparts) ? ('?' + join('&', qparts)) : '';
		share_uri = sprintf('trojan://%s@%s%s#%s', pct_encode(cfg.password), hp, qs, frag);
	} else {
		let userinfo = (substr(cfg.ss_cipher, 0, 5) == '2022-')
			? (pct_encode(cfg.ss_cipher) + ':' + pct_encode(cfg.password))
			: b64url_nopad(cfg.ss_cipher + ':' + cfg.password);
		share_uri = sprintf('ss://%s@%s#%s', userinfo, hp, frag);
	}

	return {
		host_placeholder: !length(cfg.server_host) && !length(net.wan_ipv4),
		proxy: proxy,
		rules: rule_items,
		proxy_yaml: proxy_yaml,
		rules_yaml: rules_yaml,
		combined_yaml: combined_yaml,
		share_uri: share_uri
	};
}

/* ---------- Runtime config rendering & validation ---------- */

function check_port_conflicts(port) {
	let ctx = cursor();
	let ports = [
		['Mixed 端口', parse_port(ctx.get('bettbox', 'config', 'mixed_port'), 0)],
		['TPROXY 端口', parse_port(ctx.get('bettbox', 'config', 'tproxy_port'), 0)],
		['REDIR 端口', parse_port(ctx.get('bettbox', 'config', 'redir_port'), 0)],
		['SOCKS 端口', parse_port(ctx.get('bettbox', 'config', 'socks_port'), 0)],
		['HTTP 端口', parse_port(ctx.get('bettbox', 'config', 'port'), 0)]
	];
	let dns_listen = ctx.get('bettbox', 'dns', 'listen') ?? '0.0.0.0:1053';
	let dns_parts = split(dns_listen, ':');
	push(ports, ['DNS 监听端口', parse_port(dns_parts[length(dns_parts) - 1], 0)]);
	let hc = ctx.get('bettbox', 'config', 'external_controller') ?? '127.0.0.1:9097';
	let hc_parts = split(hc, ':');
	push(ports, ['控制 API 端口', parse_port(hc_parts[length(hc_parts) - 1], 0)]);
	for (let entry in ports) {
		if (entry[1] != null && entry[1] > 0 && entry[1] == port)
			die(sprintf('监听端口 %d 与主服务 %s 冲突', port, entry[0]));
	}
}

function build_runtime_model(cfg, net, cidrs) {
	let use_v6 = cfg.listen_ipv6 && net.has_ipv6;
	let listener = {
		name: 'bettbox-home',
		type: cfg.protocol,
		listen: use_v6 ? '::' : '0.0.0.0',
		port: cfg.listen_port
	};

	let safe_paths = '';
	if (cfg.protocol == 'anytls' || cfg.protocol == 'trojan') {
		let certs = resolve_cert_paths(cfg);
		if (!valid_abs_file(certs.cert) || !valid_abs_file(certs.key))
			die('请提供有效的证书与私钥绝对路径');
		if (!access(certs.cert) || !access(certs.key))
			die('证书或私钥文件不存在');
		let ci = inspect_cert(certs.cert, certs.key);
		if (ci.ok != true)
			die(ci.error || '证书与私钥校验失败');
		safe_paths = certs.safe_paths;
		if (cfg.protocol == 'anytls') {
			listener.users = { home: cfg.password };
		} else {
			listener.users = [{ username: 'home', password: cfg.password }];
		}
		listener.certificate = certs.cert;
		listener['private-key'] = certs.key;
	} else {
		if (substr(cfg.ss_cipher, 0, 5) == '2022-' && !valid_ss2022_key(cfg.ss_cipher, cfg.password))
			die('SS-2022 密钥必须为有效的 Base64 编码（128 位需 16 字节，256/ChaCha20 需 32 字节）');
		listener.password = cfg.password;
		listener.cipher = cfg.ss_cipher;
		listener.udp = cfg.ss_udp;
	}

	let rules = [];
	for (let c in cidrs) {
		let rtype = c.kind == 'ipv6' ? 'IP-CIDR6' : 'IP-CIDR';
		push(rules, sprintf('%s,%s,DIRECT', rtype, c.cidr));
	}

	let doc = {
		mode: 'rule',
		'log-level': 'warning',
		ipv6: use_v6,
		'allow-lan': false,
		'mixed-port': 0,
		port: 0,
		'socks-port': 0,
		'redir-port': 0,
		'tproxy-port': 0,
		'external-controller': '',
		dns: {
			enable: true,
			ipv6: use_v6,
			'enhanced-mode': 'normal',
			'use-hosts': true,
			'use-system-hosts': true,
			nameserver: ['223.5.5.5', '119.29.29.29'],
			'nameserver-policy': {
				'+.lan': 'system',
				'+.local': 'system',
				'+.home.arpa': 'system'
			}
		},
		profile: { 'store-selected': false, 'store-fake-ip': false },
		listeners: [listener]
	};

	if (cfg.exit_mode == 'main_proxy') {
		if (net.mixed_port <= 0)
			die('启用“允许走主代理出公网”前，请先在「网络与代理」中开启 Mixed 端口');
		doc.proxies = [{
			name: 'MAIN-PROXY',
			type: 'socks5',
			server: '127.0.0.1',
			port: net.mixed_port
		}];
		push(rules, 'MATCH,MAIN-PROXY');
	} else if (cfg.exit_mode == 'direct') {
		push(rules, 'MATCH,DIRECT');
	} else {
		push(rules, 'MATCH,REJECT');
	}
	doc.rules = rules;

	return {
		yaml_text: to_yaml(doc),
		safe_paths: safe_paths,
		udp: (cfg.protocol == 'shadowsocks' && cfg.ss_udp) ? 1 : 0,
		port: cfg.listen_port,
		fw4_auto: cfg.fw4_auto ? 1 : 0,
		protocol: cfg.protocol
	};
}

function cmd_render(write_files) {
	ensure_dir(HOME_ETC, 0o700);
	ensure_dir(HOME_RUN, 0o700);
	let cfg = read_config();
	let net = detect_network();

	if (!length(cfg.password)) {
		cfg.password = gen_random_password(cfg.protocol, cfg.ss_cipher);
		cmd_exec('uci set bettbox.home=home && uci set bettbox.home.password=' + q(cfg.password) + ' && uci commit bettbox');
	}
	if ((cfg.protocol == 'anytls' || cfg.protocol == 'trojan') && cfg.cert_mode == 'self_signed') {
		if (!access(SELF_CERT) || !access(SELF_KEY))
			generate_self_cert(cfg.sni || cfg.server_host || 'home.bettbox.local');
	}

	check_port_conflicts(cfg.listen_port);
	let cidrs = collect_active_cidrs(cfg, net);
	let model = build_runtime_model(cfg, net, cidrs);
	if (!write_files) {
		let sum_res = cmd_exec('printf %s ' + q(model.yaml_text + '|' + model.safe_paths + '|' + model.fw4_auto) + ' | sha256sum');
		print(substr(sum_res.text, 0, 64));
		return;
	}

	let cand = HOME_RUN + '/config.yaml.new';
	if (writefile(cand, model.yaml_text) == null)
		die('无法写入运行时配置');
	chmod(cand, 0o600);

	let env_prefix = length(model.safe_paths) ? ('SAFE_PATHS=' + q(model.safe_paths) + ' ') : '';
	let val = cmd_exec(env_prefix + 'timeout 30 ' + q(core_binary()) + ' -t -d ' + q(HOME_RUN) + ' -f ' + q(cand));
	if (!val.ok) {
		unlink(cand);
		die('核心配置校验失败：' + val.text);
	}
	if (!rename(cand, HOME_RUN + '/config.yaml')) {
		unlink(cand);
		die('无法安装运行时配置');
	}

	let sum_res = cmd_exec('printf %s ' + q(model.yaml_text + '|' + model.safe_paths + '|' + model.fw4_auto) + ' | sha256sum');
	let meta = {
		port: model.port,
		protocol: model.protocol,
		udp: model.udp,
		fw4_auto: model.fw4_auto,
		safe_paths: model.safe_paths,
		config_hash: substr(sum_res.text, 0, 64)
	};
	let meta_tmp = HOME_RUN + '/meta.json.new';
	if (writefile(meta_tmp, sprintf('%J', meta)) == null || !rename(meta_tmp, HOME_RUN + '/meta.json')) {
		unlink(meta_tmp);
		die('无法写入运行时元数据');
	}
	chmod(HOME_RUN + '/meta.json', 0o600);
}

function cmd_status() {
	let cfg = read_config();
	let net = detect_network();
	let cidrs = collect_active_cidrs(cfg, net);
	let svc = null;
	try { svc = json(cmd_exec('ubus -t 2 call service list ' + q('{"name":"bettbox-home"}')).text); } catch (e) {}
	let inst = svc?.['bettbox-home']?.instances?.home;
	let pid = inst?.pid;
	let rss = null;
	if (type(pid) == 'int' && pid > 0) {
		let m = match(readfile('/proc/' + pid + '/status') ?? '', /VmRSS:\s+([0-9]+) kB/);
		if (m)
			rss = int(m[1]) * 1024;
	}
	let fw4_res = cmd_exec('/usr/libexec/bettbox/home-firewall.sh status');

	let certs = resolve_cert_paths(cfg);
	let cert_info = null;
	if (access(certs.cert))
		cert_info = inspect_cert(certs.cert, access(certs.key) ? certs.key : '');
	else
		cert_info = { ok: false, error: cfg.cert_mode == 'self_signed' ? '尚未生成（首次启动时自动生成，或点击立即生成）' : '未配置或未找到证书文件', cert_path: certs.cert, key_path: certs.key };

	let exports = build_exports(cfg, net, cert_info, cidrs);
	print(sprintf('%J', {
		ok: true,
		running: inst?.running == true,
		pid: pid ?? null,
		memory_rss: rss,
		enabled: cfg.enabled,
		fw4_active: trim(fw4_res.text) == 'active',
		config: cfg,
		network: net,
		active_cidrs: cidrs,
		cert: cert_info,
		exports: exports
	}));
}

function cmd_save(json_path) {
	if (!json_path || !access(json_path))
		die('缺少配置输入文件');
	let raw = null;
	try { raw = json(readfile(json_path)); } catch (e) { raw = null; }
	if (type(raw) != 'object')
		die('配置格式无效');

	let protocol = raw.protocol;
	if (!(protocol in PROTOCOLS))
		die('不支持的协议：' + protocol);
	let port = parse_port(raw.listen_port, null);
	if (port == null)
		die('监听端口必须在 1 到 65535 之间');
	check_port_conflicts(port);

	let ss_cipher = raw.ss_cipher ?? '2022-blake3-aes-128-gcm';
	if (!(ss_cipher in SS_CIPHERS))
		die('不支持的 Shadowsocks 加密方式');

	let password = '' + (raw.password ?? '');
	if (!length(password))
		password = gen_random_password(protocol, ss_cipher);
	if (length(password) > 256 || match(password, /[\r\n]/))
		die('密码格式无效');
	if (protocol == 'shadowsocks' && substr(ss_cipher, 0, 5) == '2022-' && !valid_ss2022_key(ss_cipher, password))
		die('SS-2022 密钥长度无效（aes-128 需 16 字节 Base64，aes-256 / chacha20 需 32 字节 Base64）');

	let cert_mode = raw.cert_mode ?? 'self_signed';
	if (!(cert_mode in CERT_MODES))
		die('无效的证书模式');
	let cert_path = trim('' + (raw.cert_path ?? ''));
	let key_path = trim('' + (raw.key_path ?? ''));
	if ((protocol == 'anytls' || protocol == 'trojan') && cert_mode == 'path') {
		if (!valid_abs_file(cert_path) || !valid_abs_file(key_path))
			die('自定义证书与私钥必须为安全的绝对路径');
		if (!access(cert_path) || !access(key_path))
			die('指定的证书或私钥文件不存在');
		let check = inspect_cert(cert_path, key_path);
		if (check.ok != true)
			die(check.error || '指定证书与私钥校验证明无效');
	}
	if ((protocol == 'anytls' || protocol == 'trojan') && cert_mode == 'upload') {
		if (!access(UPLOAD_CERT) || !access(UPLOAD_KEY))
			die('请先上传并保存有效的 PEM 证书与私钥');
	}

	let server_host = trim('' + (raw.server_host ?? ''));
	let sni = trim('' + (raw.sni ?? ''));
	if (!valid_host_or_empty(server_host) || !valid_host_or_empty(sni))
		die('公网域名或 SNI 格式无效');
	let node_name = trim('' + (raw.node_name ?? '')) || '回家';
	if (length(node_name) > 64 || match(node_name, /[\r\n]/))
		die('导出节点名称无效');

	let exit_mode = raw.exit_mode ?? 'reject';
	if (!(exit_mode in EXIT_MODES))
		die('无效的默认出站策略');
	if (exit_mode == 'main_proxy') {
		let net = detect_network();
		if (net.mixed_port <= 0)
			die('主代理模式需要主 Bettbox 服务已配置 Mixed 端口（> 0）');
	}

	let extra_in = type(raw.extra_cidrs) == 'array' ? raw.extra_cidrs : [];
	let extra_clean = [];
	let seen = {};
	for (let item in extra_in) {
		let s = trim('' + (item ?? ''));
		if (!length(s))
			continue;
		let parsed = validate_cidr(s);
		if (!parsed)
			die('额外放行网段格式无效：' + s);
		if (!seen[parsed.cidr]) {
			seen[parsed.cidr] = true;
			push(extra_clean, parsed.cidr);
		}
	}

	let enabled = (raw.enabled == true || raw.enabled == '1' || raw.enabled == 1);
	let listen_ipv6 = (raw.listen_ipv6 != false && raw.listen_ipv6 != '0' && raw.listen_ipv6 != 0);
	let ss_udp = (raw.ss_udp == true || raw.ss_udp == '1' || raw.ss_udp == 1);
	let auto_lan = (raw.auto_lan != false && raw.auto_lan != '0' && raw.auto_lan != 0);
	let fw4_auto = (raw.fw4_auto != false && raw.fw4_auto != '0' && raw.fw4_auto != 0);

	let ctx = cursor();
	ctx.set('bettbox', 'home', 'home');
	ctx.set('bettbox', 'home', 'enabled', enabled ? '1' : '0');
	ctx.set('bettbox', 'home', 'protocol', protocol);
	ctx.set('bettbox', 'home', 'listen_port', '' + port);
	ctx.set('bettbox', 'home', 'listen_ipv6', listen_ipv6 ? '1' : '0');
	ctx.set('bettbox', 'home', 'password', password);
	ctx.set('bettbox', 'home', 'ss_cipher', ss_cipher);
	ctx.set('bettbox', 'home', 'ss_udp', ss_udp ? '1' : '0');
	ctx.set('bettbox', 'home', 'cert_mode', cert_mode);
	ctx.set('bettbox', 'home', 'cert_path', cert_path);
	ctx.set('bettbox', 'home', 'key_path', key_path);
	ctx.set('bettbox', 'home', 'server_host', server_host);
	ctx.set('bettbox', 'home', 'sni', sni);
	ctx.set('bettbox', 'home', 'node_name', node_name);
	ctx.set('bettbox', 'home', 'exit_mode', exit_mode);
	ctx.set('bettbox', 'home', 'auto_lan', auto_lan ? '1' : '0');
	ctx.set('bettbox', 'home', 'fw4_auto', fw4_auto ? '1' : '0');
	if (length(extra_clean))
		ctx.set('bettbox', 'home', 'extra_cidrs', extra_clean);
	else
		ctx.delete('bettbox', 'home', 'extra_cidrs');
	ctx.commit('bettbox');

	if (enabled) {
		let res = cmd_exec('/etc/init.d/bettbox-home enable && /etc/init.d/bettbox-home restart');
		if (!res.ok)
			die('配置已保存，但内网回家服务启动失败：' + res.text);
	} else {
		cmd_exec('/etc/init.d/bettbox-home stop; /etc/init.d/bettbox-home disable');
	}
	cmd_exec('(sh /usr/libexec/bettbox/sub-export.sh refresh-if-enabled >/dev/null 2>&1) &');
	cmd_status();
}

function cmd_client_json() {
	let cfg = read_config();
	let net = detect_network();
	let cidrs = collect_active_cidrs(cfg, net);
	let certs = resolve_cert_paths(cfg);
	let cert_info = access(certs.cert)
		? inspect_cert(certs.cert, access(certs.key) ? certs.key : '')
		: { ok: false };
	let exports = build_exports(cfg, net, cert_info, cidrs);
	print(sprintf('%J', {
		ok: true,
		enabled: cfg.enabled,
		ready: (cfg.enabled && length(cfg.password) > 0),
		proxy: exports.proxy,
		rules: exports.rules,
		host_placeholder: exports.host_placeholder,
		node_name: cfg.node_name,
		lan_ip: net.lan_ip
	}));
}

function cmd_action(act) {
	if (!(act in ['start', 'stop', 'restart']))
		die('无效的服务操作');
	if (act == 'start') {
		cmd_exec('uci set bettbox.home=home && uci set bettbox.home.enabled=1 && uci commit bettbox && /etc/init.d/bettbox-home enable');
		let res = cmd_exec('/etc/init.d/bettbox-home start');
		if (!res.ok) {
			let svc = null;
			try { svc = json(cmd_exec('ubus -t 2 call service list ' + q('{"name":"bettbox-home"}')).text); } catch (e) {}
			if (svc?.['bettbox-home']?.instances?.home?.running != true)
				cmd_exec('uci set bettbox.home.enabled=0 && uci commit bettbox && /etc/init.d/bettbox-home disable');
			die('启动失败：' + res.text);
		}
	} else if (act == 'stop') {
		cmd_exec('uci set bettbox.home=home && uci set bettbox.home.enabled=0 && uci commit bettbox');
		let res = cmd_exec('/etc/init.d/bettbox-home stop && /etc/init.d/bettbox-home disable');
		if (!res.ok)
			die('停止失败：' + res.text);
	} else {
		let cfg = read_config();
		if (!cfg.enabled)
			die('内网回家服务未启用，请先开启');
		let res = cmd_exec('/etc/init.d/bettbox-home restart');
		if (!res.ok)
			die('重启失败：' + res.text);
	}
	cmd_exec('(sh /usr/libexec/bettbox/sub-export.sh refresh-if-enabled >/dev/null 2>&1) &');
	cmd_status();
}

function cmd_save_cert(cert_tmp, key_tmp) {
	if (!valid_abs_file(cert_tmp) || !valid_abs_file(key_tmp))
		die('临时证书路径无效');
	let info = inspect_cert(cert_tmp, key_tmp);
	if (info.ok != true)
		die(info.error || '上传的证书与私钥无效或不匹配');
	ensure_dir(HOME_ETC, 0o700);
	let cdata = readfile(cert_tmp);
	let kdata = readfile(key_tmp);
	if (cdata == null || kdata == null)
		die('无法读取上传的证书数据');
	let c_new = UPLOAD_CERT + '.new', k_new = UPLOAD_KEY + '.new';
	if (writefile(c_new, cdata) == null || writefile(k_new, kdata) == null) {
		unlink(c_new);
		unlink(k_new);
		die('无法写入证书文件');
	}
	chmod(c_new, 0o600);
	chmod(k_new, 0o600);
	if (!rename(c_new, UPLOAD_CERT) || !rename(k_new, UPLOAD_KEY)) {
		unlink(c_new);
		unlink(k_new);
		die('无法保存证书文件');
	}
	print(sprintf('%J', inspect_cert(UPLOAD_CERT, UPLOAD_KEY)));
}

let cmd = ARGV[0] ?? 'status';
try {
	if (cmd == 'status')
		cmd_status();
	else if (cmd == 'client-json')
		cmd_client_json();
	else if (cmd == 'render')
		cmd_render(true);
	else if (cmd == 'hash')
		cmd_render(false);
	else if (cmd == 'save')
		cmd_save(ARGV[1]);
	else if (cmd == 'action')
		cmd_action(ARGV[1]);
	else if (cmd == 'gen-cert')
		print(sprintf('%J', generate_self_cert(ARGV[1] ?? '')));
	else if (cmd == 'save-cert')
		cmd_save_cert(ARGV[1], ARGV[2]);
	else if (cmd == 'gen-password')
		print(sprintf('%J', { ok: true, password: gen_random_password(ARGV[1] ?? 'anytls', ARGV[2] ?? '2022-blake3-aes-128-gcm') }));
	else
		die('unknown homebound command: ' + cmd);
} catch (e) {
	print(sprintf('%J', { ok: false, error: '' + e }));
	exit(1);
}
