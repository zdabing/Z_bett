'use strict';
// SPDX-License-Identifier: GPL-3.0

function ipv4_bytes(text) {
	let parts = split(text, '.');
	if (length(parts) != 4) return null;
	let bytes = [];
	for (let p in parts) {
		if (!match(p, /^(0|[1-9][0-9]{0,2})$/) || int(p) > 255) return null;
		push(bytes, int(p));
	}
	return bytes;
}

function ipv6_bytes(text) {
	let halves = split(lc(text), '::');
	if (length(halves) > 2) return null;
	let sides = [];
	for (let half in halves) {
		let words = [];
		let tokens = half == '' ? [] : split(half, ':');
		for (let i = 0; i < length(tokens); i++) {
			let token = tokens[i];
			if (index(token, '.') >= 0) {
				if (i != length(tokens) - 1 || substr(text, length(text) - length(token)) != token) return null;
				let bytes = ipv4_bytes(token);
				if (bytes == null) return null;
				push(words, bytes[0] * 256 + bytes[1], bytes[2] * 256 + bytes[3]);
			} else {
				if (!match(token, /^[0-9a-f]{1,4}$/)) return null;
				let value = 0;
				for (let j = 0; j < length(token); j++) value = value * 16 + index('0123456789abcdef', substr(token, j, 1));
				push(words, value);
			}
		}
		push(sides, words);
	}
	let used = length(sides[0]) + (sides[1] == null ? 0 : length(sides[1]));
	if (length(halves) == 1 ? used != 8 : used >= 8) return null;
	let words = sides[0];
	if (length(halves) == 2) {
		for (let i = used; i < 8; i++) push(words, 0);
		for (let word in sides[1]) push(words, word);
	}
	let bytes = [];
	for (let word in words) push(bytes, int(word / 256), word % 256);
	return bytes;
}

function prefix(text) {
	if (type(text) != 'string') return null;
	let parts = split(trim(text), '/');
	if (length(parts) > 2) return null;
	let family = index(parts[0], ':') >= 0 ? 6 : 4;
	let bytes = family == 4 ? ipv4_bytes(parts[0]) : ipv6_bytes(parts[0]);
	let bits = family == 4 ? 32 : 128;
	if (bytes == null || (length(parts) == 2 && !match(parts[1], /^(0|[1-9][0-9]{0,2})$/))) return null;
	let size = length(parts) == 2 ? int(parts[1]) : bits;
	if (size > bits) return null;
	let masks = [0,128,192,224,240,248,252,254,255];
	for (let i = 0; i < length(bytes); i++) {
		let remain = size - i * 8;
		bytes[i] = bytes[i] & masks[remain < 0 ? 0 : remain > 8 ? 8 : remain];
	}
	let address;
	if (family == 4) address = join('.', map(bytes, v => '' + v));
	else {
		let words = [];
		for (let i = 0; i < 16; i += 2) push(words, sprintf('%x', bytes[i] * 256 + bytes[i+1]));
		address = join(':', words);
	}
	return { family: family, bytes: bytes, size: size, address: address + '/' + size };
}

function contains(a, b) {
	if (a.family != b.family || a.size > b.size) return false;
	let masks = [0,128,192,224,240,248,252,254,255];
	for (let i = 0; i < length(a.bytes); i++) {
		let remain = a.size - i * 8;
		let mask = masks[remain < 0 ? 0 : remain > 8 ? 8 : remain];
		if ((a.bytes[i] & mask) != (b.bytes[i] & mask)) return false;
	}
	return true;
}

export function device_access(ctx) {
	let mode = ctx.get('bettbox', 'config', 'device_mode') ?? 'off';
	if (mode != 'off' && mode != 'include' && mode != 'exclude') die('设备控制模式无效\n');
	let result = { mode: mode, enabled: mode != 'off', macs: [], ipv4: [], ipv6: [] };
	if (!result.enabled) return result;
	let macs = ctx.get('bettbox', 'config', 'device_macs') ?? [];
	if (type(macs) == 'string') macs = trim(macs) == '' ? [] : split(trim(macs), /\s+/);
	if (type(macs) != 'array' || length(macs) > 256) die('设备 MAC 列表最多 256 项\n');
	for (let mac in macs) {
		if (type(mac) != 'string' || !match(trim(mac), /^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$/))
			die('设备 MAC 地址无效：' + mac + '\n');
		let address = lc(trim(mac));
		if (index(result.macs, address) < 0) push(result.macs, address);
	}

	// Retain existing IP and CIDR policies until the user replaces them.
	let values = ctx.get('bettbox', 'config', 'device_ips') ?? [];
	if (type(values) == 'string') values = trim(values) == '' ? [] : split(trim(values), /\s+/);
	if (type(values) != 'array' || length(values) > 256) die('设备 IP 列表最多 256 项\n');
	let entries = [];
	for (let text in values) {
		let item = prefix(text);
		if (item == null) die('设备 IP 或网段无效：' + text + '\n');
		if (length(filter(entries, old => contains(old, item))) > 0) continue;
		entries = filter(entries, old => !contains(item, old));
		push(entries, item);
	}
	for (let item in entries) push(item.family == 4 ? result.ipv4 : result.ipv6, item.address);
	return result;
};

function parse_port(value) {
	if (value == null) return 0;
	let text = trim('' + value);
	if (index(text, ':') >= 0) text = substr(text, rindex(text, ':') + 1);
	if (!match(text, /^[0-9]+$/)) return 0;
	let port = int(text);
	return (port > 0 && port <= 65535) ? port : 0;
}

// Device-managed TUN keeps TCP on the kernel stack via redir-port (mirroring
// Mihomo's auto-redirect) while sending UDP to the TUN interface.
export function device_redir_spec(ctx) {
	let mode = ctx.get('bettbox', 'config', 'transparent_mode') ?? 'tun';
	let dmode = ctx.get('bettbox', 'config', 'device_mode') ?? 'off';
	if (mode != 'tun' || dmode == 'off') return { port: 0, ipv6: false };
	if (ctx.get('bettbox', 'config', 'allow_lan') != '1') return { port: 0, ipv6: false };
	let bind = trim(ctx.get('bettbox', 'config', 'bind_address') ?? '*');
	if (bind == '') bind = '*';
	let supports_v4 = (bind == '*' || bind == '0.0.0.0' || bind == '::' || bind == '[::]');
	let supports_v6 = (bind == '*' || bind == '::' || bind == '[::]');
	if (!supports_v4) return { port: 0, ipv6: false };

	let used = [];
	for (let opt in ['mixed_port', 'tproxy_port', 'socks_port', 'port']) {
		let p = parse_port(ctx.get('bettbox', 'config', opt));
		if (p > 0 && !(p in used)) push(used, p);
	}
	let dns_p = parse_port(ctx.get('bettbox', 'dns', 'listen') ?? '0.0.0.0:1053');
	if (dns_p > 0 && !(dns_p in used)) push(used, dns_p);
	let ctrl_p = parse_port(ctx.get('bettbox', 'config', 'external_controller') ?? '127.0.0.1:9097');
	if (ctrl_p > 0 && !(ctrl_p in used)) push(used, ctrl_p);

	let configured = parse_port(ctx.get('bettbox', 'config', 'redir_port'));
	let candidates = configured > 0
		? [configured, 7892, 7895, 7896, 7898, 7899, 17892, 17893, 17894]
		: [7892, 7895, 7896, 7898, 7899, 17892, 17893, 17894];
	for (let port in candidates) {
		if (!(port in used)) return { port: port, ipv6: supports_v6 && (ctx.get('bettbox', 'config', 'ipv6') == '1') };
	}
	return { port: 0, ipv6: false };
};

export function device_nft(access) {
	let lines = [];
	if (!access.enabled) return '';
	let include = access.mode == 'include';
	let mac_set = length(access.macs) ? '{ ' + join(', ', access.macs) + ' }' : '';
	if (mac_set && !include) push(lines, 'ether saddr ' + mac_set + ' return');
	if (mac_set && include && !length(access.ipv4) && !length(access.ipv6))
		return 'ether saddr != ' + mac_set + ' return';

	// A whitelist bypasses traffic only if neither the MAC nor its IP matches.
	let mac_miss = mac_set && include ? 'ether saddr != ' + mac_set + ' ' : '';
	for (let family in [4,6]) {
		let values = family == 4 ? access.ipv4 : access.ipv6;
		let field = family == 4 ? 'ip' : 'ip6';
		if (length(values)) push(lines, mac_miss + field + ' saddr ' + (include ? '!= ' : '') + '{ ' + join(', ', values) + ' } return');
		else if (include) push(lines, mac_miss + 'meta nfproto ipv' + family + ' return');
	}
	return join('\n', lines);
};

export function lan_ipv6_prefixes(text) {
	let reserved = map(['::1/128', 'fc00::/7', 'fe80::/10', 'ff00::/8', '2001:2::/48'], prefix);
	let extras = [];
	for (let line in split(text ?? '', '\n')) {
		let m = match(line, /(^|[ \t])inet6[ \t]+([^ \t\r\n]+)/);
		let raw = m ? m[2] : trim(line);
		if (!length(raw) || index(raw, ':') < 0) continue;
		let item = prefix(raw);
		if (item == null || item.family != 6 || item.size < 16) continue;
		if (length(filter(reserved, r => contains(r, item) || contains(item, r))) > 0) continue;
		if (length(filter(extras, old => contains(old, item))) > 0) continue;
		extras = filter(extras, old => !contains(item, old));
		push(extras, item);
	}
	let out = ['::1/128', 'fc00::/7', 'fe80::/10', 'ff00::/8'];
	for (let item in extras) push(out, item.address);
	return join(', ', out);
};

function sort_by_prefix_desc(list) {
	for (let i = 1; i < length(list); i++) {
		let cur = list[i];
		let j = i - 1;
		while (j >= 0 && list[j].size < cur.size) {
			list[j + 1] = list[j];
			j--;
		}
		list[j + 1] = cur;
	}
}

function src_clause(cidrs) {
	if (length(cidrs) == 1)
		return '(SRC-IP-CIDR,' + cidrs[0] + ')';
	return '(OR,(' + join(',', map(cidrs, c => '(SRC-IP-CIDR,' + c + ')')) + '))';
}

// Saved independently of subscriptions; priority rules run before subscription rules
// while fallback rules run right before MATCH/FINAL.
export function device_routing_rules(ctx, allowed, opts) {
	let saved = ctx.get('bettbox', 'config', 'device_fallbacks');
	if (saved == null || saved == '')
		return { priority: [], fallback: [], warnings: [] };
	let rows = null;
	try { rows = json(saved); } catch (e) { die('设备兜底策略格式无效\n'); }
	if (type(rows) != 'array' || length(rows) > 64)
		die('设备兜底策略最多 64 项\n');

	let seen_priority = {}, seen_fallback = {}, total_addrs = 0;
	let priority_entries = [], fallback_entries = [];
	let warnings = [], missing_warned = {};

	for (let row in rows) {
		if (type(row) != 'object' || type(row.addresses) != 'array' || !length(row.addresses) ||
			type(row.target) != 'string')
			die('设备兜底策略需要设备地址和出口\n');
		let rmode = (row.mode == null || row.mode == '') ? 'fallback' : row.mode;
		if (!(rmode in ['fallback', 'overseas', 'global']))
			die('设备分流模式无效：' + rmode + '\n');
		if (!length(trim(row.target)) || match(row.target, /[,\r\n]/))
			die('设备分流出口名称无效\n');

		let target_missing = (row.target != 'inherit' && !(row.target in allowed));
		if (target_missing && !missing_warned[row.target]) {
			missing_warned[row.target] = true;
			push(warnings, '设备分流出口「' + row.target + '」不存在于当前订阅，已跳过对应设备规则');
		}

		for (let address in row.addresses) {
			let item = prefix(address);
			if (item == null)
				die('设备兜底 IP 或网段无效：' + address + '\n');
			total_addrs++;
			if (total_addrs > 256)
				die('设备兜底地址最多 256 项\n');
			if (rmode == 'fallback') {
				if (seen_fallback[item.address])
					die('设备分流地址重复：' + address + '\n');
				seen_fallback[item.address] = true;
			} else {
				if (seen_priority[item.address])
					die('设备分流地址重复：' + address + '\n');
				seen_priority[item.address] = true;
			}
			if (row.target != 'inherit' && !target_missing) {
				let entry = { address: item.address, size: item.size, mode: rmode, target: row.target };
				if (rmode == 'fallback') push(fallback_entries, entry);
				else push(priority_entries, entry);
			}
		}
	}

	sort_by_prefix_desc(priority_entries);
	sort_by_prefix_desc(fallback_entries);

	let priority = [], fallback = [];
	if (length(priority_entries) > 0) {
		let cfg = type(opts) == 'object' ? opts : {};
		let private_set = cfg.private_set ?? 'private_bettbox';
		let private_ip_set = cfg.private_ip_set ?? 'private_ip_bettbox';
		let direct_target = cfg.direct_target ?? 'DIRECT';
		let cn_terms = (type(cfg.cn_terms) == 'array' && length(cfg.cn_terms) > 0)
			? cfg.cn_terms
			: [ '(RULE-SET,geolocation-cn_bettbox)', '(RULE-SET,cn_ip_bettbox,no-resolve)' ];
		let ads_set = cfg.ads_set;
		let ads_target = cfg.ads_target ?? '';

		let all_priority_cidrs = [], seen_all = {};
		for (let entry in priority_entries) {
			if (!seen_all[entry.address]) {
				seen_all[entry.address] = true;
				push(all_priority_cidrs, entry.address);
			}
		}

		if (length(all_priority_cidrs) > 0) {
			push(priority, 'AND,(' + src_clause(all_priority_cidrs) + ',(OR,((RULE-SET,' + private_set + '),(RULE-SET,' + private_ip_set + ',no-resolve)))),DIRECT');
			let cn_cond = length(cn_terms) == 1 ? cn_terms[0] : '(OR,(' + join(',', cn_terms) + '))';
			let idx = 0;
			while (idx < length(priority_entries)) {
				if (priority_entries[idx].mode == 'global') {
					push(priority, 'SRC-IP-CIDR,' + priority_entries[idx].address + ',' + priority_entries[idx].target);
					idx++;
					continue;
				}
				let run = [], run_cidrs = [], seen_run = {}, ads_cidrs = [], seen_ads = {};
				while (idx < length(priority_entries) && priority_entries[idx].mode == 'overseas') {
					let entry = priority_entries[idx];
					push(run, entry);
					if (!seen_run[entry.address]) {
						seen_run[entry.address] = true;
						push(run_cidrs, entry.address);
					}
					if (entry.target != 'REJECT' && !seen_ads[entry.address]) {
						seen_ads[entry.address] = true;
						push(ads_cidrs, entry.address);
					}
					idx++;
				}
				if (length(run_cidrs) > 0)
					push(priority, 'AND,(' + src_clause(run_cidrs) + ',' + cn_cond + '),' + direct_target);
				if (ads_set != null && length(ads_target) > 0) {
					if (length(ads_cidrs) > 0)
						push(priority, 'AND,(' + src_clause(ads_cidrs) + ',(RULE-SET,' + ads_set + ')),' + ads_target);
					for (let entry in run)
						push(priority, 'SRC-IP-CIDR,' + entry.address + ',' + entry.target);
				} else if (ads_set != null) {
					for (let entry in run) {
						if (entry.target != 'REJECT')
							push(priority, 'AND,((SRC-IP-CIDR,' + entry.address + '),(NOT,((RULE-SET,' + ads_set + ')))),' + entry.target);
						else
							push(priority, 'SRC-IP-CIDR,' + entry.address + ',' + entry.target);
					}
				} else {
					for (let entry in run)
						push(priority, 'SRC-IP-CIDR,' + entry.address + ',' + entry.target);
				}
			}
		}
	}

	for (let entry in fallback_entries)
		push(fallback, 'SRC-IP-CIDR,' + entry.address + ',' + entry.target);

	return { priority: priority, fallback: fallback, warnings: warnings };
};

export function device_fallback_rules(ctx, allowed) {
	return device_routing_rules(ctx, allowed, null).fallback;
};
