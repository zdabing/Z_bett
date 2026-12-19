#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-3.0
// Render clean client-side Mihomo YAML + HTTP Subscription-Userinfo metadata.
// Usage: sub-render.uc <base.json> <out.yaml> <meta.json> <sid> [keep-markers]

'use strict';

import { popen, readfile, writefile } from 'fs';
import { cursor } from 'uci';

let argv = filter(ARGV, a => substr(a, 0, 1) != '-');
if (length(argv) < 4)
	die('usage: sub-render.uc <base.json> <out.yaml> <meta.json> <sid> [keep-markers]\n');

let base = json(readfile(argv[0]));
if (type(base) != 'object')
	die('profile JSON is not an object\n');

let out_yaml = argv[1];
let out_meta = argv[2];
let sid = argv[3];
let extra_flags = slice(argv, 4);
let keep_markers = ('keep-markers' in extra_flags);
let per_profile = ('per-profile' in extra_flags);

let ctx = cursor();
let uci = (section, option) => ctx.get('bettbox', section, option);

/* ---------- YAML emitter (character scan safety matching render.uc) ---------- */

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

function concat(a, b) {
	let out = [];
	for (let x in a)
		push(out, x);
	for (let x in b)
		push(out, x);
	return out;
}

/* ---------- rules & disabled-groups semantics ---------- */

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
	let targets = { DIRECT: true, REJECT: true, 'REJECT-DROP': true, COMPATIBLE: true, PASS: true };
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

let merge_members = uci(sid, 'merge_members');
let is_merged = type(merge_members) == 'array' ? length(merge_members) > 0 : length(merge_members ?? '') > 0;
let is_managed = (uci(sid, 'use_managed') == '1' || (is_merged && uci(sid, 'use_script') != '1'));

let prepend = [];
let preset = uci(sid, 'rule_preset');
if (preset) {
	let text = uci('config', 'rule_presets');
	let presets = text ? json(text) : {};
	let rules = presets?.[preset];
	if (type(rules) == 'array')
		prepend = concat(prepend, filter(rules, rule => type(rule) == 'string'));
}
let ov_text = uci(sid, 'override_rules');
if (ov_text) {
	let ov = null;
	try { ov = json(ov_text); } catch (e) { ov = null; }
	if (type(ov) == 'object' && type(ov.rules) == 'array')
		prepend = concat(prepend, ov.rules);
}
if (is_managed) {
	let shared_text = uci('config', 'shared_managed_rules');
	if (shared_text) {
		let shared = null;
		try { shared = json(shared_text); } catch (e) { shared = null; }
		if (type(shared) == 'object' && type(shared.rules) == 'array')
			prepend = concat(prepend, resolve_shared_rules(base, shared.rules, '默认代理'));
	}
}
let override = base['override-rules'] ?? null;
if (type(override) == 'object' && type(override.rules) == 'array')
	prepend = concat(prepend, override.rules);

if (type(base.rules) != 'array')
	base.rules = [];
base.rules = concat(prepend, base.rules);
delete base['override-rules'];

let disabled = base['disabled-groups'] ?? null;
if (type(disabled) == 'array' && length(disabled) > 0 && type(base['proxy-groups']) == 'array') {
	let is_disabled = {};
	for (let name in disabled)
		is_disabled[name] = true;
	base['proxy-groups'] = filter(base['proxy-groups'], g => !is_disabled[g?.name]);
	base.rules = map(base.rules, (rule) => {
		if (type(rule) != 'string')
			return rule;
		let parts = split(rule, ',');
		let action = uc(trim(parts[0])), idx = length(parts) - 1;
		if (action == 'SUB-RULE') return rule;
		while (idx > 1 && index(['src', 'no-resolve'], trim(parts[idx])) >= 0) idx--;
		let has_target = idx >= 2 || (idx == 1 && (action == 'MATCH' || action == 'FINAL'));
		if (!has_target || !is_disabled[trim(parts[idx])]) return rule;
		parts[idx] = 'PASS';
		return join(',', parts);
	});
	delete base['disabled-groups'];
}

/* ---------- strip router-only sections for mobile/desktop clients ---------- */

for (let k in [
	'tproxy-port', 'redir-port', 'mixed-port', 'socks-port', 'port',
	'bind-address', 'allow-lan', 'external-controller', 'secret',
	'external-ui', 'authentication', 'skip-auth-prefixes',
	'tun', 'listeners', 'ntp', 'iptables'
]) {
	delete base[k];
}

if (!length(base.mode ?? ''))
	base.mode = 'rule';

if (type(base.dns) == 'object')
	delete base.dns.listen;

base.profile = {
	'store-selected': true,
	'store-fake-ip': true
};

ensure_bettbox_rule_providers(base);
if (!keep_markers) {
	if (type(base['proxy-groups']) == 'array') {
		for (let g in base['proxy-groups']) {
			if (type(g) == 'object') {
				delete g['x-region'];
				delete g['x-region-nodes'];
			}
		}
	}
	if (type(base.proxies) == 'array') {
		for (let p in base.proxies) {
			if (type(p) == 'object')
				delete p['x-node'];
		}
	}
}

/* ---------- optional Homebound (内网回家) node + LAN rule injection ---------- */

let include_home = (uci('sub', 'include_home') ?? '1') != '0';
let home_injected = false;
if (include_home && uci('home', 'enabled') == '1') {
	let fd = popen('ucode /usr/libexec/bettbox/home.uc client-json 2>/dev/null', 'r');
	if (fd) {
		let txt = fd.read('all') ?? '';
		fd.close();
		let h = null;
		try { h = json(txt); } catch (e) { h = null; }
		if (type(h) == 'object' && h.ok == true && h.ready == true &&
			type(h.proxy) == 'object' && length(h.proxy.name ?? '')) {
			if (type(base.proxies) != 'array')
				base.proxies = [];
			base.proxies = filter(base.proxies, p => p?.name != h.proxy.name);
			push(base.proxies, h.proxy);

			let home_group = (h.proxy.name == '🏠 回家内网') ? '🏠 回家通道' : '🏠 回家内网';
			if (type(base['proxy-groups']) != 'array')
				base['proxy-groups'] = [];
			base['proxy-groups'] = filter(base['proxy-groups'], g => g?.name != home_group);
			let insert_at = length(base['proxy-groups']) > 0 ? 1 : 0;
			let home_grp = {
				name: home_group,
				type: 'select',
				proxies: [h.proxy.name, 'DIRECT']
			};
			let home_lan_ip = trim('' + (h.lan_ip ?? ''));
			if (length(home_lan_ip)) {
				let h_host = (index(home_lan_ip, ':') >= 0 && substr(home_lan_ip, 0, 1) != '[') ? ('[' + home_lan_ip + ']') : home_lan_ip;
				home_grp.url = 'http://' + h_host + '/';
				home_grp['expected-status'] = '200-499';
			}
			splice(base['proxy-groups'], insert_at, 0, home_grp);

			if (type(h.rules) == 'array' && length(h.rules) > 0) {
				let clean_rules = [];
				for (let raw_rule in h.rules) {
					if (type(raw_rule) != 'string' || !length(trim(raw_rule)))
						continue;
					let parsed = parse_shared_rule(raw_rule);
					if (parsed.has_target)
						parsed.target = home_group;
					push(clean_rules, format_shared_rule(parsed));
				}
				if (length(clean_rules) > 0)
					base.rules = concat(clean_rules, base.rules);
			}
			home_injected = true;
		}
	}
}

/* ---------- aggregate Subscription-Userinfo & update interval ---------- */

function to_nonneg(val) {
	let s = trim('' + (val ?? ''));
	if (!match(s, /^[0-9]+$/))
		return 0;
	let n = int(s);
	return n > 0 ? n : 0;
}

let member_ids = [];
if (is_merged) {
	if (type(merge_members) == 'array') {
		member_ids = filter(merge_members, m => length(trim('' + m)) > 0);
	} else {
		for (let m in split(trim('' + merge_members), /\s+/)) {
			if (length(m) > 0)
				push(member_ids, m);
		}
	}
} else {
	push(member_ids, sid);
}

let sum_up = 0, sum_down = 0, sum_total = 0, min_expire = 0, min_interval = 0;
for (let mid in member_ids) {
	let up = to_nonneg(uci(mid, 'sub_upload'));
	let down = to_nonneg(uci(mid, 'sub_download'));
	let tot = to_nonneg(uci(mid, 'sub_total'));
	let exp = to_nonneg(uci(mid, 'sub_expire'));
	let iv = to_nonneg(uci(mid, 'update_interval'));
	sum_up += up;
	sum_down += down;
	sum_total += tot;
	if (exp > 0 && (min_expire == 0 || exp < min_expire))
		min_expire = exp;
	if (iv > 0 && (min_interval == 0 || iv < min_interval))
		min_interval = iv;
}

let userinfo = (sum_up > 0 || sum_down > 0 || sum_total > 0 || min_expire > 0)
	? sprintf('upload=%d; download=%d; total=%d; expire=%d', sum_up, sum_down, sum_total, min_expire)
	: '';
let interval_hours = min_interval > 0 ? int((min_interval + 59) / 60) : 24;
if (interval_hours < 1) interval_hours = 1;

let sub_name = trim(uci('sub', 'sub_name') ?? '');
let profile_label = trim(uci(sid, 'label') ?? '') || sid;
let filename = (!per_profile && length(sub_name)) ? sub_name : profile_label;

let meta = {
	token: uci('sub', 'token') ?? '',
	userinfo: userinfo,
	interval_hours: interval_hours,
	filename: filename,
	updated_at: time(),
	profile: sid,
	profile_label: profile_label,
	proxies: type(base.proxies) == 'array' ? length(base.proxies) : 0,
	include_home: include_home,
	home_injected: home_injected,
	upload: sum_up,
	download: sum_down,
	total: sum_total,
	expire: min_expire
};

if (writefile(out_yaml, dump_yaml(base)) == null)
	die('无法写入客户端配置文件\n');
if (writefile(out_meta, sprintf('%J\n', meta)) == null)
	die('无法写入客户端订阅元数据\n');
