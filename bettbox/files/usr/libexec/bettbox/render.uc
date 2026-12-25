#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-3.0
//
// bettbox config renderer: profile JSON (+ bettbox-forge output) + UCI ->
// /var/run/bettbox/config.yaml, adapting Bettbox's configuration patches:
//   - router general/dns/tun/sniffer/experimental/geox patches
//   - loopback protection + QUIC-block prepend rules (exact upstream strings)
//   - per-profile rule additions and disabled groups -> PASS
//   - profile.store-selected / store-fake-ip
//
// usage: render.uc <base.json> <out.yaml>

'use strict';

import { readfile, readlink, writefile } from 'fs';
import { cursor } from 'uci';
import { device_access, device_routing_rules, device_redir_spec } from '/usr/libexec/bettbox/device-access.uc';
import { preserve_node_dns, check_dns, protect_real_ip, real_ip_domain, adapt_router_dns } from '/usr/libexec/bettbox/dns-policy.uc';

const BETT_RULES = 'https://github.com/appshubcc/bett-rules/releases/latest/download';

let argv = filter(ARGV, a => substr(a, 0, 1) != '-');
if (length(argv) < 2) {
	die('usage: render.uc <base.json> <out.yaml> [subscription-sid]\n');
}

let base = json(readfile(argv[0]));
if (type(base) != 'object')
	die('profile JSON is not an object\n');

let sid = (length(argv) > 2 && length(argv[2])) ? argv[2] : null;
let keep_markers = (length(argv) > 3 && argv[3] == 'keep-markers');
let active_names_path = (length(argv) > 4 && length(argv[4])) ? argv[4] : null;

let ctx = cursor();
let devices = device_access(ctx);
let uci = (section, option) => ctx.get('bettbox', section, option);
let uci_list = (section, option) => {
	let all = ctx.get_all('bettbox') ?? {};
	let sec = all[section] ?? {};
	return sec[option] ?? [];
};

/* ---------- YAML emitter (subset: maps / arrays / scalars) ---------- */

function plain_safe(s) {
	if (s == null || length(s) == 0)
		return false;
	// Character scan instead of a regex class: some ucode builds silently
	// never match escaped or \s sequences inside [...] classes.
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

function yaml(v, indent, out) {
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
				yaml(val, indent + '  ', out);
			} else if (type(val) == 'array' && length(val) > 0) {
				push(out, sprintf('%s%s:', indent, key));
				yaml(val, indent + '  ', out);
			} else if (type(val) == 'object' || type(val) == 'array') {
				push(out, sprintf('%s%s: %s', indent, key, length(val) == 0 ? (type(val) == 'object' ? '{}' : '[]') : scalar(val)));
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
				yaml(item, '', sub);
				let first = true;
				for (let line in sub) {
					push(out, first ? sprintf('%s- %s', indent, line) : sprintf('%s  %s', indent, line));
					first = false;
				}
			} else if (type(item) == 'array') {
				let sub = [];
				yaml(item, '', sub);
				for (let line in sub)
					push(out, sprintf('%s  %s', indent, line));
			} else {
				push(out, sprintf('%s- %s', indent, scalar(item)));
			}
		}
		return;
	}
	push(out, sprintf('%s%s', indent, scalar(v)));
}

function dump_yaml(v) {
	let out = [];
	yaml(v, '', out);
	return join('\n', out) + '\n';
}

/* ---------- merge helpers ---------- */

function merge(base, patch) {
	if (type(base) == 'object' && type(patch) == 'object') {
		let out = {};
		for (let k in keys(base))
			out[k] = base[k];
		for (let k in keys(patch))
			out[k] = merge(base[k], patch[k]);
		return out;
	}
	return patch;
}

function concat(a, b) {
	let out = [];
	for (let x in a)
		push(out, x);
	for (let x in b)
		push(out, x);
	return out;
}

function clean(v) {
	// drop null/'' values produced from unset UCI options
	if (type(v) == 'object') {
		let out = {};
		for (let k in keys(v)) {
			let c = clean(v[k]);
			if (c !== null && c !== '')
				out[k] = c;
		}
		return out;
	}
	if (type(v) == 'array') {
		let out = [];
		for (let item in v)
			push(out, clean(item));
		return out;
	}
	return v;
}

let num = (v, d) => {
	let n = int(v);
	return n > 0 ? n : d;
};

/* ---------- UCI -> patch ---------- */

let mode = uci('config', 'transparent_mode') ?? 'tun';
let tproxy_port = (mode == 'tproxy') ? num(uci('config', 'tproxy_port'), 0) : 0;
let device_redir = device_redir_spec(ctx);
let redir_port = (mode == 'redir') ? num(uci('config', 'redir_port'), 0) : device_redir.port;

let enabled_ports = [];
let add_port = (p) => {
	p = num(p, 0);
	if (p > 0 && !(p in enabled_ports))
		push(enabled_ports, p);
};

add_port(uci('config', 'mixed_port'));
add_port(tproxy_port);
add_port(redir_port);
add_port(uci('config', 'socks_port'));
add_port(uci('config', 'port'));

let controller = uci('config', 'external_controller') ?? '127.0.0.1:9097';
let allow_lan = (uci('config', 'allow_lan') == '1');
let bind_address = allow_lan ? (uci('config', 'bind_address') ?? '*') : '127.0.0.1';

let geox_defaults = {
	mmdb: BETT_RULES + '/geoip.metadb',
	geoip: BETT_RULES + '/geoip.metadb',
	geosite: BETT_RULES + '/geosite.dat',
	asn: BETT_RULES + '/GeoLite2-ASN.mmdb'
};

let quic_block = (uci('quic', 'block') == '1');
let quic_bypass_direct = (uci('quic', 'bypass_direct') != '0');
let core_link = readlink('/etc/bettbox/core/current');
let external_core = (core_link != null && core_link != 'package');

let patch = {
	mode: uci('config', 'mode') ?? 'rule',
	'log-level': uci('config', 'log_level') ?? 'info',
	ipv6: (uci('config', 'ipv6') == '1'),
	'tcp-concurrent': (uci('config', 'tcp_concurrent') == '1'),
	'unified-delay': (uci('config', 'unified_delay') == '1'),
	'keep-alive-interval': num(uci('config', 'keep_alive_interval'), 30),
	// Track local processes when statistics is enabled. Forwarded devices have no local process.
	'find-process-mode': uci('config', 'traffic_history') == '1' ? 'strict' : 'off',
	'global-ua': uci('config', 'global_ua') ?? 'clash.meta/v1.19.36',
	'allow-lan': allow_lan,
	'bind-address': bind_address,
	'external-controller': allow_lan ? replace(controller, /^127\.0\.0\.1/, '0.0.0.0') : controller,
	'geodata-loader': 'memconservative',
	'geodata-mode': false,
	profile: {
		'store-selected': true,
		'store-fake-ip': true,
		'bettbox-traffic-profile': uci('config', 'traffic_history') == '1' ? sid ?? '' : '',
		'bettbox-traffic-retention': num(uci('config', 'traffic_retention'), 7),
		'bettbox-block-quic': quic_block ? (quic_bypass_direct ? 'proxy' : 'all') : 'off',
		'bettbox-delay-profile': uci('config', 'delay_history') != '0' ? (sid ?? '') : '',
		'bettbox-delay-history': (uci('config', 'delay_history') != '0'),
		'bettbox-smart-pick': (uci('config', 'smart_pick') == '1'),
		'bettbox-smart-sensitivity': (uci('config', 'smart_sensitivity') in ['lazy', 'balanced', 'active']) ? uci('config', 'smart_sensitivity') : 'balanced'
	}
};

if (uci('config', 'secret'))
	patch.secret = uci('config', 'secret');

// Zero explicitly disables an inbound, overriding any subscription value.
patch['mixed-port'] = num(uci('config', 'mixed_port'), 0);
patch['tproxy-port'] = tproxy_port;
patch['redir-port'] = redir_port;
patch['socks-port'] = num(uci('config', 'socks_port'), 0);
patch.port = num(uci('config', 'port'), 0);

let auth = filter(uci_list('config', 'authentication'), v => length(v) > 0);
if (length(auth) > 0)
	patch.authentication = auth;
let skips = filter(uci_list('config', 'skip_auth_prefixes'), v => length(v) > 0);
if (length(skips) > 0)
	patch['skip-auth-prefixes'] = skips;

// external-ui (zashboard)
if (uci('config', 'external_ui') == '1' && readfile('/usr/share/bettbox/ui/index.html') != null)
	patch['external-ui'] = '/usr/share/bettbox/ui';

// geox
let geo_update = {
	'geo-auto-update': (uci('config', 'geo_auto_update') == '1'),
	'geo-update-interval': num(uci('config', 'geo_update_interval'), 24)
};
patch = merge(patch, geo_update);
let geox = {};
for (let k in keys(geox_defaults))
	geox[k] = geox_defaults[k];
for (let k in ['mmdb', 'geosite', 'asn']) {
	let v = uci('config', 'geox_' + k);
	if (v) {
		geox[k] = v;
		if (k == 'mmdb')
			geox.geoip = v;
	}
}
patch['geox-url'] = geox;

// Keep subscription or script DNS by default and set the router's listener.
let ipv6_enabled = (uci('config', 'ipv6') == '1');
let raw_dns_listen = uci('dns', 'listen') ?? '0.0.0.0:1053';
let dns_listen = (ipv6_enabled && substr(raw_dns_listen, 0, 8) == '0.0.0.0:')
	? ('[::]:' + substr(raw_dns_listen, 8))
	: raw_dns_listen;
if (devices.enabled && mode != 'off' && !match(dns_listen, /^(0\.0\.0\.0|\[::\]):[0-9]+$/))
	die('设备控制需要 DNS 监听 0.0.0.0:端口 或 [::]:端口\n');
if (type(base?.dns) == 'object' && base.dns.enable !== false) {
	// keep the profile DNS; only ensure it serves on the router listener
	patch.dns = {
		enable: true,
		ipv6: ipv6_enabled,
		listen: dns_listen
	};
} else {
	// profile has no usable DNS: keep name resolution alive like upstream
	patch.dns = {
		enable: true,
		ipv6: ipv6_enabled,
		listen: dns_listen,
		'enhanced-mode': 'redir-host',
		// dnsmasq may forward to us; using system:// here would form a loop.
		nameserver: [ '223.5.5.5', '119.29.29.29' ]
	};
}

// Router TUN: keep LAN/loopback out of the tunnel. Stack and forwarding
// parameters are core networking features, not desktop application settings.
if (mode == 'tun') {
	let dns_hijack = trim(uci('tun', 'dns_hijack') ?? 'any:53');
	let raw_tun_cc = base?.tun?.['congestion-controller'];
	let tun_cc = type(raw_tun_cc) == 'string' ? trim(raw_tun_cc) : '';
	if (!external_core && !length(tun_cc))
		tun_cc = 'bbr3';
	patch.tun = {
		enable: true,
		stack: uci('tun', 'stack') ?? 'mips',
		device: uci('tun', 'device') ?? 'bettbox',
		'congestion-controller': length(tun_cc) > 0 ? tun_cc : null,
		// Device access uses source-filtered policy routing, including with
		// official cores; do not also install the core's all-device takeover.
		'auto-route': !devices.enabled && (uci('tun', 'auto_route') != '0'),
		'auto-redirect': !devices.enabled && (uci('tun', 'auto_redirect') != '0'),
		'strict-route': (uci('tun', 'strict_route') == '1'),
		'auto-detect-interface': true,
		'dns-hijack': length(dns_hijack) > 0 ? [ dns_hijack ] : [],
		'endpoint-independent-nat': (uci('tun', 'endpoint_independent_nat') == '1'),
		mtu: num(uci('tun', 'mtu'), 9000),
		'route-exclude-address': [
			'127.0.0.0/8', '::1/128',
			'10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '169.254.0.0/16',
			'fd00::/8', 'fe80::/10'
		],
		'disable-icmp-forwarding': true
	};
} else {
	// A subscription or override must not retain a second, all-device TUN
	// takeover when the router is configured for TPROXY or REDIR.
	patch.tun = { enable: false, 'auto-route': false, 'auto-redirect': false };
}

// sniffer
if (uci('sniffer', 'enabled') == '1') {
	let override_dest = (uci('sniffer', 'override_destination') == '1');
	patch.sniffer = {
		enable: true,
		'parse-pure-ip': true,
		'override-destination': override_dest,
		sniff: {
			HTTP: { ports: [ 80, '8080-8880' ], 'override-destination': override_dest },
			TLS: { ports: [ 443, 8443 ] },
			QUIC: { ports: [ 443, 8443 ] }
		}
	};
}

// OpenWrt's system time service owns router clock synchronization. Do not
// inherit an app/profile NTP client that could also write the system clock.
delete base.ntp;

// experimental
patch.experimental = {
	'quic-go-disable-gso': (uci('experimental', 'quic_gso') != '0'),
	'quic-go-disable-ecn': (uci('experimental', 'quic_ecn') != '0')
};

/* ---------- rules assembly (upstream prepend-rules semantics) ---------- */

let prepend = [];

// loopback protection, one rule per enabled inbound port
for (let p in enabled_ports) {
	push(prepend, 'AND,((DST-PORT,' + p + '),(IP-CIDR,127.0.0.0/8,no-resolve)),REJECT');
	push(prepend, 'AND,((DST-PORT,' + p + '),(IP-CIDR6,::1/128,no-resolve)),REJECT');
}

// QUIC block: bundled Bettbox v1.20.4 core handles kernel-level QUIC blocking
// via profile.bettbox-block-quic (tunnel/patch_block_quic.go). Keep the rule
// fallback only when running an external official Mihomo binary.
let merge_members = sid != null ? uci(sid, 'merge_members') : null;
let is_merged = type(merge_members) == 'array' ? length(merge_members) > 0 : length(merge_members ?? '') > 0;
let is_managed = sid != null && (uci(sid, 'use_managed') == '1' || (is_merged && uci(sid, 'use_script') != '1'));
if (quic_block && external_core) {
	if (quic_bypass_direct && is_managed)
		push(prepend, 'AND,((NETWORK,UDP),(DST-PORT,443),(NOT,((OR,((RULE-SET,cn),(RULE-SET,cn_ip,no-resolve)))))),REJECT');
	else
		push(prepend, 'AND,((NETWORK,UDP),(DST-PORT,443)),REJECT');
}

if (sid != null) {
	let preset = uci(sid, 'rule_preset');
	let text = uci('config', 'rule_presets');
	if (preset) {
		let presets = text ? json(text) : {};
		let rules = presets?.[preset];
		if (type(rules) != 'array' || length(filter(rules, rule => type(rule) != 'string')))
			die('所选分流预设无效或已删除');
		prepend = concat(prepend, rules);
	}
}
function parse_shared_rule(value) {
	let raw = trim(value ?? '');
	let no_resolve = false, src = false;
	while (true) {
		if (substr(raw, -11) == ',no-resolve') {
			no_resolve = true;
			raw = trim(substr(raw, 0, length(raw) - 11));
		} else if (substr(raw, -4) == ',src') {
			src = true;
			raw = trim(substr(raw, 0, length(raw) - 4));
		} else {
			break;
		}
	}
	let first = index(raw, ',');
	if (first < 0)
		return { action: raw, content: '', target: '', has_target: false, sub_rule: '', no_resolve: no_resolve, src: src };
	let action = trim(substr(raw, 0, first));
	let rest = trim(substr(raw, first + 1));
	if (action == 'MATCH' || action == 'FINAL')
		return { action: action, content: '', target: rest, has_target: true, sub_rule: '', no_resolve: no_resolve, src: src };
	let last = rindex(rest, ',');
	if (last < 0)
		return { action: action, content: rest, target: '', has_target: false, sub_rule: '', no_resolve: no_resolve, src: src };
	let content = trim(substr(rest, 0, last));
	let target = trim(substr(rest, last + 1));
	if (action == 'SUB-RULE')
		return { action: action, content: content, target: '', has_target: false, sub_rule: target, no_resolve: no_resolve, src: src };
	return { action: action, content: content, target: target, has_target: true, sub_rule: '', no_resolve: no_resolve, src: src };
}

function format_shared_rule(r) {
	if (r.action == 'MATCH' || r.action == 'FINAL')
		return length(r.target) ? r.action + ',' + r.target : r.action;
	let parts = [ r.action ];
	if (length(r.content)) push(parts, r.content);
	if (r.has_target && length(r.target)) push(parts, r.target);
	if (!r.has_target && length(r.sub_rule)) push(parts, r.sub_rule);
	if (r.no_resolve) push(parts, 'no-resolve');
	if (r.src) push(parts, 'src');
	return join(',', parts);
}

function resolve_shared_rules(base_cfg, rules, fallback) {
	if (type(rules) != 'array' || length(rules) == 0)
		return [];
	let targets = { DIRECT: true, REJECT: true, 'REJECT-DROP': true, COMPATIBLE: true, PASS: true, 'PASS-RULE': true };
	for (let proxy in (base_cfg.proxies ?? [])) {
		if (type(proxy?.name) == 'string' && length(proxy.name))
			targets[proxy.name] = true;
	}
	for (let group in (base_cfg['proxy-groups'] ?? [])) {
		if (type(group?.name) == 'string' && length(group.name) && group.name != 'GLOBAL')
			targets[group.name] = true;
	}
	let sub_rules = type(base_cfg['sub-rules']) == 'object' ? base_cfg['sub-rules'] : {};
	let rule_providers = type(base_cfg['rule-providers']) == 'object' ? base_cfg['rule-providers'] : {};
	let out = [];
	for (let raw_rule in rules) {
		if (type(raw_rule) != 'string' || !length(trim(raw_rule)))
			continue;
		let r = parse_shared_rule(raw_rule);
		if (r.action == 'SUB-RULE') {
			if (sub_rules[r.sub_rule] == null) continue;
		} else if (r.action == 'RULE-SET') {
			let is_bettbox_rs = length(r.content) > 8 && substr(r.content, -8) == '_bettbox';
			if (rule_providers[r.content] == null && !is_bettbox_rs) continue;
		}
		if (r.has_target && !targets[r.target]) {
			if (!targets[fallback]) continue;
			r.target = fallback;
			raw_rule = format_shared_rule(r);
		}
		push(out, raw_rule);
	}
	return out;
}

// per-subscription rule override (UCI, LuCI profiles page)
if (sid != null) {
	let ov_text = uci(sid, 'override_rules');
	if (ov_text) {
		let ov = null;
		try { ov = json(ov_text); } catch (e) { ov = null; }
		if (type(ov) == 'object' && type(ov.rules) == 'array') {
			prepend = concat(prepend, ov.rules);
		}
	}
}
// global shared rules across all managed/merged profiles
if (is_managed) {
	let shared_text = uci('config', 'shared_managed_rules');
	if (shared_text) {
		let shared = null;
		try { shared = json(shared_text); } catch (e) { shared = null; }
		if (type(shared) == 'object' && type(shared.rules) == 'array') {
			prepend = concat(prepend, resolve_shared_rules(base, shared.rules, '默认代理'));
		}
	}
}
// Profile-carried rule additions.
let override = base['override-rules'] ?? null;
if (type(override) == 'object' && type(override.rules) == 'array') {
	prepend = concat(prepend, override.rules);
}

if (type(base.rules) != 'array')
	base.rules = [];
let prepend_count = length(prepend);
base.rules = concat(prepend, base.rules);
delete base['override-rules'];

/* ---------- disabled groups -> PASS (upstream disabled-groups) ---------- */

let disabled = base['disabled-groups'] ?? null;
if (type(disabled) == 'array' && length(disabled) > 0 && type(base['proxy-groups']) == 'array') {
	let groups = base['proxy-groups'];
	let is_disabled = {};
	for (let name in disabled)
		is_disabled[name] = true;
	base['proxy-groups'] = filter(groups, g => !is_disabled[g?.name]);
	base.rules = map(base.rules, (rule) => {
		if (type(rule) != 'string')
			return rule;
		let parts = split(rule, ',');
		let action = uc(trim(parts[0])), idx = length(parts) - 1;
		if (action == 'SUB-RULE') return rule;
		// Logical rules contain commas inside their expression. The target
		// follows it, before any optional src/no-resolve suffixes.
		while (idx > 1 && index(['src', 'no-resolve'], trim(parts[idx])) >= 0) idx--;
		let has_target = idx >= 2 || (idx == 1 && (action == 'MATCH' || action == 'FINAL'));
		if (!has_target || !is_disabled[trim(parts[idx])]) return rule;
		parts[idx] = 'PASS';
		return join(',', parts);
	});
	delete base['disabled-groups'];
}

function ensure_bettbox_rule_providers(cfg) {
	let names = {};
	let add_name = (raw) => {
		let n = trim(raw ?? '');
		if (length(n) > 8 && substr(n, -8) == '_bettbox' && match(n, /^[A-Za-z0-9._@-]+$/))
			names[n] = true;
	};
	for (let rule in (cfg.rules ?? [])) {
		if (type(rule) != 'string')
			continue;
		let rest = rule;
		while (length(rest) > 0) {
			let m = match(rest, /(^|[^A-Za-z0-9_-])RULE-SET,[ \t]*([^,() \t\r\n]+)/i);
			if (!m)
				break;
			add_name(m[2]);
			let pos = index(rest, m[0]);
			if (pos < 0)
				break;
			rest = substr(rest, pos + length(m[0]));
		}
	}
	let add_entry = (entry) => {
		if (type(entry) != 'string')
			return;
		let s = trim(entry);
		if (length(s) <= 9 || lc(substr(s, 0, 9)) != 'rule-set:')
			return;
		for (let part in split(substr(s, 9), ','))
			add_name(part);
	};
	if (type(cfg.dns?.['fake-ip-filter']) == 'array') {
		for (let entry in cfg.dns['fake-ip-filter'])
			add_entry(entry);
	}
	for (let pk in ['nameserver-policy', 'proxy-server-nameserver-policy']) {
		if (type(cfg.dns?.[pk]) != 'object')
			continue;
		for (let k in keys(cfg.dns[pk]))
			add_entry(k);
	}
	if (length(keys(names)) == 0)
		return;
	if (type(cfg['rule-providers']) != 'object')
		cfg['rule-providers'] = {};
	for (let name in keys(names)) {
		if (cfg['rule-providers'][name] != null)
			continue;
		let tag = substr(name, 0, length(name) - 8);
		let kind = 'geosite', behavior = 'domain';
		if (length(tag) > 3 && substr(tag, -3) == '_ip') {
			tag = substr(tag, 0, length(tag) - 3);
			kind = 'geoip';
			behavior = 'ipcidr';
		}
		let file = kind + '/' + tag + '.mrs';
		cfg['rule-providers'][name] = {
			type: 'http',
			behavior: behavior,
			format: 'mrs',
			interval: 86400,
			url: 'https://cdn.jsdelivr.net/gh/appshubcc/bett-rules@meta/geo/' + file,
			path: './rules/' + name + '.mrs',
			'path-in-bundle': 'geo/' + file
		};
	}
}

/* ---------- output ---------- */

let final = merge(base, clean(patch));
let test_interval = num(uci('config', 'test_interval'), 0);
let test_tolerance = num(uci('config', 'test_tolerance'), 0);
let override_test_url = (uci('config', 'override_test_url') == '1');
let global_test_url = trim(uci('config', 'test_url') ?? '');
let force_url = override_test_url && match(global_test_url, /^https?:\/\//);
if ((test_interval > 0 || test_tolerance > 0 || force_url) && type(final['proxy-groups']) == 'array') {
	for (let g in final['proxy-groups']) {
		if (type(g) != 'object') continue;
		let gt = g.type;
		if (gt == 'url-test' && test_tolerance > 0)
			g.tolerance = test_tolerance;
		if (gt == 'url-test' || gt == 'fallback' || gt == 'load-balance') {
			if (test_interval > 0)
				g.interval = test_interval;
			if (force_url)
				g.url = global_test_url;
		}
	}
}
let allowed_targets = { DIRECT: true, REJECT: true };
for (let group in (final['proxy-groups'] ?? [])) {
	if (type(group?.name) == 'string' && length(group.name) && group.name != 'GLOBAL')
		allowed_targets[group.name] = true;
}
for (let proxy in (final.proxies ?? [])) {
	if (type(proxy?.name) == 'string' && length(proxy.name))
		allowed_targets[proxy.name] = true;
}
if (active_names_path != null) {
	let raw_names = null;
	try { raw_names = json(readfile(active_names_path)); } catch (e) { raw_names = null; }
	if (type(raw_names) == 'array') {
		let used = {
			DIRECT: true, REJECT: true, 'REJECT-DROP': true,
			COMPATIBLE: true, PASS: true, 'PASS-RULE': true, GLOBAL: true
		};
		for (let k in keys(allowed_targets))
			used[k] = true;
		for (let n in raw_names) {
			if (type(n) != 'string' || !length(n))
				continue;
			let cand = n, idx = 2;
			while (used[cand]) {
				cand = n + ' ' + idx;
				idx++;
			}
			used[cand] = true;
			allowed_targets[cand] = true;
		}
	}
}

let rp = type(final['rule-providers']) == 'object' ? final['rule-providers'] : {};
let cn_terms = [ '(RULE-SET,' + (rp['geolocation-cn'] != null ? 'geolocation-cn' : 'geolocation-cn_bettbox') + ')' ];
for (let extra in ['microsoft_cn', 'games_cn', 'games_download_cn', 'apple_cn', 'nvidia_cn', 'synology']) {
	if (rp[extra] != null)
		push(cn_terms, '(RULE-SET,' + extra + ')');
}
if (rp.synology != null) {
	push(cn_terms, '(DOMAIN-SUFFIX,ug.link)', '(DOMAIN-SUFFIX,ugnas.com)', '(DOMAIN-SUFFIX,ugreen.com)');
}
push(cn_terms, '(RULE-SET,' + (rp.cn_ip != null ? 'cn_ip' : 'cn_ip_bettbox') + ',no-resolve)');

let ads_set = null;
let ads_target = null;
let rules_out = type(final.rules) == 'array' ? final.rules : [];
for (let i = prepend_count; i < length(rules_out); i++) {
	let rule = rules_out[i];
	if (type(rule) != 'string')
		continue;
	let m = match(rule, /^[ \t]*RULE-SET,[ \t]*(category-ads(_bettbox)?)[ \t]*,[ \t]*([^, \t\r\n]+)/);
	if (m && !(m[3] in ['PASS', 'DIRECT', '直连'])) {
		ads_set = (m[1] == 'category-ads' && rp['category-ads'] != null) ? 'category-ads' : 'category-ads_bettbox';
		ads_target = m[3];
		break;
	}
}

let routing_opts = {
	private_set: rp.private != null ? 'private' : 'private_bettbox',
	private_ip_set: rp.private_ip != null ? 'private_ip' : 'private_ip_bettbox',
	direct_target: allowed_targets['直连'] ? '直连' : 'DIRECT',
	cn_terms: cn_terms,
	ads_set: ads_set,
	ads_target: ads_target
};
let dev_routing = (uci('config', 'device_control_enabled') == '0')
	? { priority: [], fallback: [], warnings: [] }
	: device_routing_rules(ctx, allowed_targets, routing_opts);
for (let w in dev_routing.warnings)
	warn('设备分流检查: ' + w + '\n');

if (length(dev_routing.priority) > 0) {
	let head = [], tail = [];
	let split_at = prepend_count < length(rules_out) ? prepend_count : length(rules_out);
	for (let i = 0; i < split_at; i++)
		push(head, rules_out[i]);
	for (let i = split_at; i < length(rules_out); i++)
		push(tail, rules_out[i]);
	rules_out = concat(concat(head, dev_routing.priority), tail);
}
if (length(dev_routing.fallback) > 0) {
	let ordered = [], inserted = false;
	for (let rule in rules_out) {
		if (!inserted && type(rule) == 'string' && match(rule, /^[ \t]*(MATCH|FINAL)[ \t]*,/)) {
			ordered = concat(ordered, dev_routing.fallback);
			inserted = true;
		}
		push(ordered, rule);
	}
	rules_out = inserted ? ordered : concat(ordered, dev_routing.fallback);
}
final.rules = rules_out;
ensure_bettbox_rule_providers(final);
if (!keep_markers) {
	if (type(final['proxy-groups']) == 'array') {
		for (let g in final['proxy-groups']) {
			if (type(g) == 'object') {
				delete g['x-region'];
				delete g['x-region-nodes'];
			}
		}
	}
	if (type(final.proxies) == 'array') {
		for (let p in final.proxies) {
			if (type(p) == 'object')
				delete p['x-node'];
		}
	}
}
let real_domains=uci_list('dns','real_ip_domains');
if(type(real_domains)=='string')real_domains=[real_domains];
else real_domains=map(real_domains,d=>d);
ctx.foreach('ddns','service',s=>{
	if(s.enabled!='1')return;
	let domain=real_ip_domain(s.lookup_host??s.domain);
	if(domain!=null)push(real_domains,domain);
});
protect_real_ip(final,real_domains);
preserve_node_dns(final);
let forwards_dnsmasq = (uci('config', 'hijack_dnsmasq') == '1') && !devices.enabled && mode != 'off';
let local_domain = 'lan', resolv_path = '/tmp/resolv.conf.d/resolv.conf.auto';
ctx.foreach('dhcp', 'dnsmasq', s => {
	if (s.disabled == '1') return;
	if (type(s.domain) == 'string' && length(trim(s.domain))) local_domain = trim(s.domain);
	if (type(s.resolvfile) == 'string' && substr(s.resolvfile, 0, 1) == '/') resolv_path = s.resolvfile;
});
let system_servers = [];
for (let line in split(readfile(resolv_path) ?? '', '\n')) {
	let m = match(line, /^[ \t]*nameserver[ \t]+([^ \t#\r\n]+)/);
	if (m && !(m[1] in system_servers)) push(system_servers, m[1]);
}
adapt_router_dns(final, forwards_dnsmasq, system_servers, local_domain, mode != 'off');
let dns_warnings = check_dns(final, forwards_dnsmasq);
for (let message in dns_warnings) warn('DNS 配置检查: ' + message + '\n');
if (!ipv6_enabled && type(final.hosts) == 'object') {
	let is_ipv6_val = (v) => type(v) == 'string' && index(v, ':') >= 0 && match(trim(v), /^\[?[0-9A-Fa-f:.]+\]?$/) != null;
	let hosts = {};
	for (let k in keys(final.hosts)) {
		let val = final.hosts[k];
		if (type(val) == 'array') {
			let kept = filter(val, item => !is_ipv6_val(item));
			if (length(kept) > 0)
				hosts[k] = kept;
		} else if (!is_ipv6_val(val)) {
			hosts[k] = val;
		}
	}
	if (length(keys(hosts)) > 0)
		final.hosts = hosts;
	else
		delete final.hosts;
}
writefile(argv[1], dump_yaml(final));
writefile(argv[1] + '.sig', sprintf('%J\n', [
	final.dns?.['enhanced-mode'] ?? '',
	final.dns?.['fake-ip-filter-mode'] ?? 'blacklist',
	final.dns?.['fake-ip-filter'] ?? []
]));
