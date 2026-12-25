'use strict';
// SPDX-License-Identifier: GPL-3.0
// Read-only support diagnostics collector with automatic secret/PII redaction.

import { access, popen, readfile, stat } from 'fs';
import { cursor } from 'uci';

const SENSITIVE_UCI_RE = /\.(secret|password|passwd|token|url|username|age_identity|server_host|sni|real_ip_domains|device_macs|device_ips|device_fallbacks|override_rules|shared_managed_rules|custom_options|managed_routing|managed_options|rule_presets|cert_path|key_path)=/i;

function run_cmd(cmd) {
	let fd = popen(cmd + ' 2>&1', 'r');
	if (!fd) return { code: 127, out: '' };
	let out = fd.read('all') ?? '';
	let code = fd.close();
	return { code: code, out: out };
}

function tail_lines(text, n) {
	let lines = split(rtrim(text ?? '', '\n'), '\n');
	if (length(lines) <= n) return join('\n', lines);
	return join('\n', slice(lines, length(lines) - n));
}

function is_private_ipv4(a, b) {
	if (a == 10 || a == 127 || a == 0 || a >= 224) return true;
	if (a == 192 && b == 168) return true;
	if (a == 172 && b >= 16 && b < 32) return true;
	if (a == 100 && b >= 64 && b < 128) return true;
	if (a == 169 && b == 254) return true;
	if (a == 198 && (b == 18 || b == 19)) return true;
	return false;
}

export function redact_text(text) {
	let s = '' + (text ?? '');
	// 1. Protocol URLs (subscriptions, share links, webhooks, WebDAV, etc.)
	s = replace(s, /(https?|wss?|ss|ssr|vmess|vless|trojan|hysteria2?|hy2|tuic|anytls|mierus|wireguard|wg|masque|naive\+https|naive\+quic|socks5h?|socks):\/\/[^ \t\r\n'"]+/gi, (m, scheme) => scheme + '://***');
	// 2. Named secret/key fields
	s = replace(s, /((secret|password|passwd|auth-key|authkey|token|private-key|pre-shared-key|psk|uuid|short-id|public-key|age_identity)[ \t]*[:=][ \t]*)("[^"]*"|'[^']*'|[^ \t\r\n,;]+)/gi, '$1***');
	// 3. Age keys and Tailscale keys
	s = replace(s, /AGE-SECRET-KEY-[A-Za-z0-9]+/g, 'AGE-SECRET-KEY-***');
	s = replace(s, /age1[a-z0-9]+/g, 'age1***');
	s = replace(s, /tskey-[A-Za-z0-9-]+/g, 'tskey-***');
	// 4. Standard UUIDs (avoid {n,m} quantifiers for older ucode regex builds)
	s = replace(s, /[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]/g, '***-uuid');
	// 5. MAC addresses -> preserve OUI vendor prefix only
	s = replace(s, /([0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]):[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]/g, '$1:xx:xx:xx');
	// 6. Long opaque tokens (>= 44 base64url chars, excluding paths containing '/')
	s = replace(s, /[A-Za-z0-9+_-]+/g, (m) => (length(m) >= 44 && !match(m, /^[-_]+$/)) ? '***' : m);
	// 7. Public IPv4 -> keep first two octets
	s = replace(s, /([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)/g, (m, a, b, c, d) => {
		let na = int(a), nb = int(b), nc = int(c), nd = int(d);
		if (na > 255 || nb > 255 || nc > 255 || nd > 255) return m;
		return is_private_ipv4(na, nb) ? m : sprintf('%d.%d.x.x', na, nb);
	});
	// 8. Global IPv6 (2000::/3) -> keep first two hextets
	s = replace(s, /(2[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]|3[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]):[0-9a-fA-F:]+/g, (m) => {
		let parts = split(m, ':');
		if (length(parts) < 3) return m;
		return parts[0] + ':' + parts[1] + ':...';
	});
	return s;
};

export function sanitize_uci_lines(text) {
	let out = [];
	for (let line in split(text ?? '', '\n')) {
		let trimmed = trim(line);
		if (!length(trimmed)) continue;
		if (match(trimmed, SENSITIVE_UCI_RE)) {
			let eq = index(trimmed, '=');
			push(out, substr(trimmed, 0, eq + 1) + "'<redacted>'");
		} else {
			push(out, trimmed);
		}
	}
	return join('\n', out);
};

export function redact_domains(text, domains) {
	let s = '' + (text ?? '');
	for (let raw in (domains ?? [])) {
		let d = lc(trim('' + (raw ?? '')));
		d = replace(d, /^(\+\.|\*\.|\.)+/, '');
		if (length(d) < 4 || index(d, '.') < 0 || !match(d, /^[a-z0-9._-]+$/)) continue;
		let esc = replace(d, /\./g, '\\.');
		s = replace(s, regexp('([A-Za-z0-9-]+\\.)*' + esc, 'gi'), '<personal-domain>');
	}
	return s;
};

function collect_personal_domains() {
	let out = [];
	try {
		let ctx = cursor();
		for (let item in [['home', 'server_host'], ['home', 'sni']]) {
			let v = ctx.get('bettbox', item[0], item[1]);
			if (type(v) == 'string' && length(trim(v))) push(out, trim(v));
		}
		let real_ips = ctx.get('bettbox', 'dns', 'real_ip_domains');
		if (type(real_ips) == 'string') real_ips = split(real_ips, /[ \t\r\n]+/);
		if (type(real_ips) == 'array') {
			for (let d in real_ips)
				if (type(d) == 'string' && length(trim(d))) push(out, trim(d));
		}
	} catch (e) {}
	return out;
}

export function collect_bundle() {
	let out = [];
	let section = (title) => push(out, '', '== ' + title + ' ==');
	let append_cmd = (cmd, max_lines) => {
		let r = run_cmd(cmd);
		let t = rtrim(r.out ?? '', '\n');
		if (length(t)) push(out, tail_lines(t, max_lines ?? 40));
	};

	push(out, '# Bettbox 脱敏诊断报告');

	section('系统');
	let rel = readfile('/etc/openwrt_release') ?? '';
	let desc = match(rel, /DISTRIB_DESCRIPTION='([^']*)'/);
	push(out, '系统: ' + (desc ? desc[1] : '未知'));
	append_cmd('uname -srm', 2);
	let model = trim(split(readfile('/tmp/sysinfo/model') ?? '', '\n')[0] ?? '');
	if (length(model)) push(out, '型号: ' + model);
	append_cmd('head -n 3 /proc/meminfo', 3);
	append_cmd('df -h / /overlay /tmp 2>/dev/null', 6);

	section('软件包');
	if (access('/usr/bin/apk', 'x'))
		append_cmd("apk list -I 2>/dev/null | grep -iE 'bettbox|mihomo|firewall4|kmod-nft|kmod-tun|yq|ucode|curl|zen' | sort", 50);
	else if (access('/bin/opkg', 'x'))
		append_cmd("opkg list-installed 2>/dev/null | grep -iE 'bettbox|mihomo|firewall4|kmod-nft|kmod-tun|yq|ucode|curl|zen' | sort", 50);

	section('核心与服务');
	append_cmd('. /usr/libexec/bettbox/common.sh && bin=$(core_binary); echo "core_bin=$bin"; [ -x "$bin" ] && "$bin" -v || echo core_missing', 4);
	append_cmd('ubus -t 2 call service list \'{"name":"bettbox"}\' 2>/dev/null', 30);
	let cfg_st = stat('/var/run/bettbox/config.yaml');
	push(out, '运行配置: ' + (cfg_st ? (cfg_st.size + ' 字节') : '不存在'));
	let uci_res = run_cmd('uci show bettbox 2>/dev/null');
	if (uci_res.code == 0 && length(trim(uci_res.out)))
		push(out, tail_lines(sanitize_uci_lines(uci_res.out), 120));

	section('网络与防火墙');
	append_cmd("ip -o addr show 2>/dev/null | awk '{print $2, $3, $4}'", 40);
	push(out, '-- ip rule --');
	append_cmd('ip rule show 2>/dev/null', 20);
	push(out, '-- default routes --');
	append_cmd("ip route show table all 2>/dev/null | grep -E '^default'", 12);
	push(out, '-- nft tables --');
	append_cmd('nft list tables 2>/dev/null', 20);
	push(out, '-- nft table inet bettbox --');
	append_cmd('nft list table inet bettbox 2>/dev/null', 80);

	section('最近日志');
	let log_res = run_cmd("logread 2>/dev/null | grep -iE 'bettbox|mihomo' | tail -n 120");
	if (length(trim(log_res.out ?? ''))) {
		let clipped = [];
		for (let line in split(rtrim(log_res.out, '\n'), '\n')) {
			push(clipped, length(line) > 400 ? (substr(line, 0, 400) + ' ...') : line);
		}
		push(out, join('\n', clipped));
	}

	let text = redact_domains(join('\n', out), collect_personal_domains());
	return redact_text(text) + '\n';
};
