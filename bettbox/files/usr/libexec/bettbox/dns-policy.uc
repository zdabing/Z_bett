'use strict';
// SPDX-License-Identifier: GPL-3.0
// Pure configuration checks: no DNS requests and no system configuration writes.

export function real_ip_domain(value) {
	if(type(value)!='string')return null;
	let domain=lc(trim(value));
	if(substr(domain,length(domain)-1)=='.')domain=substr(domain,0,length(domain)-1);
	if(length(domain)>253 || index(domain,'.')<0 || !match(domain,/^[a-z0-9][a-z0-9.-]*[a-z0-9]$/) || match(domain,/^[0-9.]+$/))return null;
	for(let label in split(domain,'.'))
		if(!length(label) || length(label)>63 || substr(label,0,1)=='-' || substr(label,length(label)-1)=='-')return null;
	return domain;
};

export function real_ip_rule(value) {
	if(type(value)!='string')return null;
	let text=trim(value),bullet=match(text,/^-[ \t]+/);
	if(bullet)text=trim(substr(text,length(bullet[0])));
	let parts=map(split(text,','),part=>trim(part)),kind='DOMAIN',domain;
	if(length(parts)==1) {
		if(substr(text,0,2)=='+.') {kind='DOMAIN-SUFFIX';text=substr(text,2);}
		domain=real_ip_domain(text);
	} else {
		kind=uc(parts[0]);
		let target=length(parts)==3?uc(parts[2]):null;
		if(!(kind in ['DOMAIN','DOMAIN-SUFFIX']) || length(parts)>3 ||
			(target!=null && !(target in ['DIRECT','直连','REAL-IP'])))return null;
		domain=real_ip_domain(parts[1]);
	}
	return domain==null?null:{kind:kind,domain:domain};
};

// Home DDNS must resolve to real addresses so fw4 can apply NAT reflection
// before transparent interception. DIRECT alone still creates a router-origin
// connection and cannot use a LAN prerouting reflection rule.
export function protect_real_ip(config, domains) {
	let names=[],seen={};
	for(let value in domains) {
		if(type(value)=='string' && (!length(trim(value)) || substr(trim(value),0,1)=='#'))continue;
		let rule=real_ip_rule(value);
		if(rule==null)die('真实 IP 域名支持完整域名、+.域名、DOMAIN 或 DOMAIN-SUFFIX；可带 DIRECT／直连／real-ip，不含协议和端口\n');
		let key=rule.kind+','+rule.domain;
		if(!seen[key]) { seen[key]=true;push(names,rule); }
	}
	if(!length(names) || type(config?.dns)!='object')return;
	let dns=config.dns;
	if(dns['enhanced-mode']=='fake-ip') {
		let mode=dns['fake-ip-filter-mode']??'blacklist';
		let filters=dns['fake-ip-filter']??[];
		if(type(filters)!='array')die('dns.fake-ip-filter 必须为列表\n');
		if(mode=='blacklist') {
			let result=map(filters,entry=>entry),entries={};
			for(let entry in filters)entries[entry]=true;
			for(let rule in names) {
				let pattern=(rule.kind=='DOMAIN-SUFFIX'?'+.':'')+rule.domain;
				if(!entries[pattern]){push(result,pattern);entries[pattern]=true;}
			}
			dns['fake-ip-filter']=result;
		} else {
			let rules=map(names,r=>r.kind+','+r.domain+',real-ip');
			if(mode=='rule') {
				let owned={};for(let rule in rules)owned[rule]=true;
				for(let rule in filters)if(!owned[rule])push(rules,rule);
			} else if(mode=='whitelist') {
				// Preserve domain-pattern matching exactly in an inline domain provider,
				// rather than approximating whitelist patterns with routing wildcards.
				let patterns=[];
				for(let entry in filters) {
					let kind=substr(entry,0,8)=='geosite:'?'GEOSITE':substr(entry,0,9)=='rule-set:'?'RULE-SET':null;
					if(kind)for(let name in split(substr(entry,kind=='GEOSITE'?8:9),','))push(rules,kind+','+name+',fake-ip');
					else push(patterns,entry);
				}
				if(length(patterns)) {
					let providers=config['rule-providers']??{},name='bettbox-dns-whitelist',n=0;
					while(providers[name]!=null)name='bettbox-dns-whitelist-'+(++n);
					providers[name]={type:'inline',behavior:'domain',payload:patterns};
					config['rule-providers']=providers;push(rules,'RULE-SET,'+name+',fake-ip');
				}
				push(rules,'MATCH,real-ip');dns['fake-ip-filter-mode']='rule';
			} else die('不支持的 fake-ip-filter-mode\n');
			dns['fake-ip-filter']=rules;
		}
	}
	let direct_dns=dns['direct-nameserver']??dns['default-nameserver'];
	let has_direct=(type(direct_dns)=='array'&&length(direct_dns)>0)||(type(direct_dns)=='string'&&length(trim(direct_dns))>0);
	if(dns.enable==true && has_direct) {
		if(type(dns['nameserver-policy'])!='object')dns['nameserver-policy']={};
		let policy=dns['nameserver-policy'];
		for(let rule in names) {
			let pattern=(rule.kind=='DOMAIN-SUFFIX'?'+.':'')+rule.domain;
			if(policy[pattern]==null)policy[pattern]=direct_dns;
		}
	}
};

function dns_values(value, path) {
	if (type(value) == 'string' && length(trim(value))) return [value];
	if (type(value) == 'array' && length(value)) {
		for (let entry in value)
			if (type(entry) != 'string' || !length(trim(entry)))
				die(path + ': DNS 地址必须为非空字符串\n');
		return value;
	}
	die(path + ': 请配置至少一个 DNS 上游\n');
}

function parse_ipv4_octets(addr) {
	if (type(addr) != 'string') return null;
	let parts = split(addr, '.');
	if (length(parts) != 4) return null;
	let octets = [];
	for (let part in parts) {
		if (!match(part, /^(0|[1-9][0-9]{0,2})$/)) return null;
		let n = int(part);
		if (n > 255) return null;
		push(octets, n);
	}
	return octets;
}

function parse_ipv6_groups(raw) {
	if (type(raw) != 'string') return null;
	let addr = lc(raw);
	let zone = index(addr, '%');
	if (zone >= 0) {
		if (zone == length(addr) - 1) return null;
		addr = substr(addr, 0, zone);
	}
	if (index(addr, ':') < 0) return null;
	let colon_parts = split(addr, ':');
	let tail = colon_parts[length(colon_parts) - 1];
	if (index(tail, '.') >= 0) {
		let octets = parse_ipv4_octets(tail);
		if (octets == null) return null;
		let prefix = substr(addr, 0, length(addr) - length(tail));
		addr = prefix + sprintf('%x:%x', (octets[0] * 256) + octets[1], (octets[2] * 256) + octets[3]);
	}
	let parse_side = (side) => {
		if (!length(side)) return [];
		let out = [];
		for (let p in split(side, ':')) {
			if (!match(p, /^[0-9a-f]{1,4}$/)) return null;
			push(out, hex(p));
		}
		return out;
	};
	let dcolon = index(addr, '::');
	if (dcolon >= 0) {
		let right_str = substr(addr, dcolon + 2);
		if (index(right_str, '::') >= 0) return null;
		let left = parse_side(substr(addr, 0, dcolon));
		let right = parse_side(right_str);
		if (left == null || right == null) return null;
		let missing = 8 - length(left) - length(right);
		if (missing < 1) return null;
		let groups = [];
		for (let n in left) push(groups, n);
		for (let i = 0; i < missing; i++) push(groups, 0);
		for (let n in right) push(groups, n);
		return groups;
	}
	let groups = parse_side(addr);
	return (groups != null && length(groups) == 8) ? groups : null;
}

function dns_endpoint(value) {
	let text = lc(trim(value));
	let scheme = match(text, /^([a-z0-9+]+):\/\//);
	if (scheme) {
		// Only the core's plain DNS listener can be a definite self-reference.
		if (!(scheme[1] in ['udp', 'tcp'])) return null;
		text = substr(text, length(scheme[0]));
	}
	text = split(split(split(text, '#')[0], '?')[0], '/')[0];
	let host, port = '53';
	if (substr(text, 0, 1) == '[') {
		let end = index(text, ']');
		if (end < 2) return null;
		host = substr(text, 1, end - 1);
		let tail = substr(text, end + 1);
		if (length(tail)) {
			if (!match(tail, /^:[0-9]+$/)) return null;
			port = substr(tail, 1);
		}
	} else {
		let parts = split(text, ':');
		if (length(parts) > 2) {
			if (parse_ipv6_groups(text) == null) return null;
			host = text;
		} else {
			if (!length(parts[0])) return null;
			host = parts[0];
			if (length(parts) == 2) port = parts[1];
		}
	}
	return match(port, /^[0-9]+$/) ? { host: host, port: int(port) } : null;
}

function dns_local(host) {
	if (type(host) != 'string') return false;
	let h = lc(host);
	if (h == 'localhost') return true;
	let v4 = parse_ipv4_octets(h);
	if (v4 != null) return v4[0] == 127 || (v4[0] == 0 && v4[1] == 0 && v4[2] == 0 && v4[3] == 0);
	let v6 = parse_ipv6_groups(h);
	if (v6 == null) return false;
	if (v6[0] == 0 && v6[1] == 0 && v6[2] == 0 && v6[3] == 0 && v6[4] == 0) {
		if (v6[5] == 0 && v6[6] == 0 && (v6[7] == 0 || v6[7] == 1)) return true;
		if (v6[5] == 0xffff && ((v6[6] >> 8) == 127 || (v6[6] == 0 && v6[7] == 0))) return true;
	}
	return false;
}

function dns_wildcard(host) {
	if (type(host) != 'string') return false;
	let h = lc(host);
	if (h == '0.0.0.0' || h == '::') return true;
	let v6 = parse_ipv6_groups(h);
	if (v6 == null) return false;
	return v6[0] == 0 && v6[1] == 0 && v6[2] == 0 && v6[3] == 0 && v6[4] == 0 &&
		v6[6] == 0 && v6[7] == 0 && (v6[5] == 0 || v6[5] == 0xffff);
}

function dns_match(key, domain) {
	key = lc(key);
	if (key == domain) return 100000 + length(key);
	let prefix = match(key, /^(\+\.|\*\.|\.)/);
	if (!prefix) return 0;
	let suffix = substr(key, length(prefix[0]));
	if (domain == suffix) return prefix[0] == '+.' ? 100000 + length(suffix) : 0;
	if (length(domain) <= length(suffix) || substr(domain, length(domain) - length(suffix) - 1) != '.' + suffix) return 0;
	let left = substr(domain, 0, length(domain) - length(suffix) - 1);
	if (prefix[0] == '*.' && index(left, '.') >= 0) return 0;
	return length(suffix) * 4 + (prefix[0] == '*.' ? 2 : 1);
}

// Copy only policies for actual inline node domains, and never override an
// explicit node policy. Do not expand geosite/rule-set/regexp selectors here.
export function preserve_node_dns(config) {
	let dns = config.dns;
	if (type(dns) != 'object' || type(dns['nameserver-policy']) != 'object' ||
		type(dns['proxy-server-nameserver']) != 'array' || !length(dns['proxy-server-nameserver'])) return;
	let explicit = dns['proxy-server-nameserver-policy'] ?? {};
	if (type(explicit) != 'object') die('dns.proxy-server-nameserver-policy: 必须为映射\n');
	// An explicit rule-set/geosite/complex wildcard may already own any node.
	// Its membership is unavailable offline: preserve it without adding rules.
	for (let key in keys(explicit))
		if (!match(key, /^(\+\.|\*\.|\.)?[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$/)) return;
	let result = {};
	for (let key in keys(explicit)) result[key] = explicit[key];
	for (let node in config.proxies ?? []) {
		if (type(node?.server) != 'string') continue;
		let domain = lc(node.server);
		if (!match(domain, /^[a-z0-9_-]+(\.[a-z0-9_-]+)+$/) || match(domain, /^[0-9.]+$/)) continue;
		let owned = false;
		for (let key in keys(explicit)) if (dns_match(key, domain)) owned = true;
		if (owned) continue;
		let best = 0, value;
		for (let key in keys(dns['nameserver-policy'])) {
			// Mihomo evaluates blocks separated by geosite/rule-set matchers in
			// order. Membership of an opaque block cannot be inferred offline.
			if (!match(key, /^(\+\.|\*\.|\.)?[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*$/)) break;
			let score = dns_match(key, domain);
			if (score > 0 && score >= best) { best = score; value = dns['nameserver-policy'][key]; }
		}
		if (best) result[domain] = value;
	}
	if (length(keys(result))) dns['proxy-server-nameserver-policy'] = result;
};

export function check_dns(config, forwards_dnsmasq) {
	let dns = config.dns;
	if (type(dns) != 'object' || dns.enable === false) return [];
	let warnings = [];
	let listen = dns.listen ?? '0.0.0.0:1053';
	if (type(listen) != 'string' || !match(listen, /:[0-9]+$/))
		die('dns.listen: 请输入有效的监听地址和端口\n');
	if (substr(listen, 0, 1) == ':') listen = '0.0.0.0' + listen;
	let listener = dns_endpoint(listen);
	if (!listener || listener.port < 1 || listener.port > 65535)
		die('dns.listen: 请输入有效的监听地址和端口\n');
	dns_values(dns.nameserver, 'dns.nameserver');
	if (dns['respect-rules'] === true &&
		(type(dns['proxy-server-nameserver']) != 'array' || !length(dns['proxy-server-nameserver'])))
		die('dns.proxy-server-nameserver: 开启 respect-rules 时必须配置节点域名 DNS\n');
	if (type(dns['proxy-server-nameserver-policy']) == 'object' && length(keys(dns['proxy-server-nameserver-policy'])) &&
		(type(dns['proxy-server-nameserver']) != 'array' || !length(dns['proxy-server-nameserver'])))
		die('dns.proxy-server-nameserver: 配置节点 DNS 策略时必须配置默认节点 DNS\n');
	let entries = [];
	for (let key in ['nameserver', 'fallback', 'default-nameserver', 'proxy-server-nameserver', 'direct-nameserver']) {
		if (dns[key] == null) continue;
		// Empty optional arrays are valid in Mihomo.
		if (type(dns[key]) == 'array' && !length(dns[key]) && key != 'nameserver') continue;
		for (let value in dns_values(dns[key], 'dns.' + key)) push(entries, { path: 'dns.' + key, value: value });
	}
	for (let key in ['nameserver-policy', 'proxy-server-nameserver-policy']) {
		if (dns[key] == null) continue;
		if (type(dns[key]) != 'object') die('dns.' + key + ': 必须为映射\n');
		let ordinal = 0;
		for (let domain in keys(dns[key])) {
			// Report an index, not private domain names or resolver credentials.
			let path = 'dns.' + key + '[' + ordinal++ + ']';
			for (let value in dns_values(dns[key][domain], path)) push(entries, { path: path, value: value });
		}
	}
	let wildcard = dns_wildcard(listener.host);
	for (let entry in entries) {
		let target = dns_endpoint(entry.value);
		if (target && target.port == listener.port &&
			(target.host == listener.host || (wildcard && dns_local(target.host)) ||
			(target.host == 'localhost' && dns_local(listener.host))))
			die(entry.path + ': DNS 上游指向核心自身监听端口，请修改该上游\n');
		if (forwards_dnsmasq && match(lc(trim(entry.value)), /^system(:\/\/)?([#?].*)?$/))
			push(warnings, entry.path + ': system DNS 与 dnsmasq 转发可能形成回环，需核对路由器 resolv.conf');
		else if (forwards_dnsmasq && target && target.port == 53 && dns_local(target.host))
			push(warnings, entry.path + ': 本地 53 端口可能经 dnsmasq 返回核心，需核对实际监听服务');
	}
	return warnings;
};

export function adapt_router_dns(config, forwards_dnsmasq, system_servers, local_domain, intercepts_dns) {
	let dns = config?.dns;
	if (type(dns) != 'object' || dns.enable === false) return;
	let dom = lc(trim(local_domain ?? ''));
	if (substr(dom, 0, 1) == '.') dom = substr(dom, 1);
	if (length(dom) > 0 && substr(dom, length(dom) - 1) == '.') dom = substr(dom, 0, length(dom) - 1);
	if (!length(dom) || !match(dom, /^[a-z0-9][a-z0-9.-]*$/)) dom = 'lan';

	let is_loop_entry = (value) => {
		if (type(value) != 'string') return false;
		if (match(lc(trim(value)), /^system(:\/\/)?([#?].*)?$/)) return true;
		let target = dns_endpoint(value);
		return target != null && target.port == 53 && dns_local(target.host);
	};

	if (forwards_dnsmasq) {
		let upstreams = [], seen_up = {};
		let add_up = (v) => {
			if (type(v) != 'string') return;
			let s = trim(v);
			if (!length(s) || is_loop_entry(s)) return;
			if (!seen_up[s]) { seen_up[s] = true; push(upstreams, s); }
		};
		if (type(system_servers) == 'array')
			for (let s in system_servers) add_up(s);
		if (!length(upstreams)) {
			for (let key in ['direct-nameserver', 'default-nameserver']) {
				let list = dns[key];
				if (type(list) == 'string') add_up(list);
				else if (type(list) == 'array') for (let s in list) add_up(s);
				if (length(upstreams)) break;
			}
		}
		if (!length(upstreams)) upstreams = ['223.5.5.5', '119.29.29.29'];

		let replace_loops = (val) => {
			if (type(val) == 'string') {
				if (!is_loop_entry(val)) return val;
				return length(upstreams) == 1 ? upstreams[0] : map(upstreams, x => x);
			}
			if (type(val) != 'array') return val;
			if (!length(val)) return val;
			let out = [], seen = {}, changed = false;
			for (let item in val) {
				if (is_loop_entry(item)) {
					changed = true;
					for (let u in upstreams)
						if (!seen[u]) { seen[u] = true; push(out, u); }
				} else if (type(item) == 'string' && !seen[item]) {
					seen[item] = true;
					push(out, item);
				} else if (type(item) != 'string') {
					push(out, item);
				}
			}
			return changed ? out : val;
		};

		for (let key in ['nameserver', 'fallback', 'default-nameserver', 'proxy-server-nameserver', 'direct-nameserver']) {
			if (dns[key] != null) dns[key] = replace_loops(dns[key]);
		}
		for (let key in ['nameserver-policy', 'proxy-server-nameserver-policy']) {
			if (type(dns[key]) != 'object') continue;
			for (let k in keys(dns[key])) dns[key][k] = replace_loops(dns[key][k]);
		}
		return;
	}

	if (!intercepts_dns) return;
	let listen = dns.listen ?? '0.0.0.0:1053';
	if (type(listen) == 'string' && substr(listen, 0, 1) == ':') listen = '0.0.0.0' + listen;
	let listener = type(listen) == 'string' ? dns_endpoint(listen) : null;
	if (listener && listener.port == 53) return;

	if (dns['enhanced-mode'] == 'fake-ip') {
		let mode = dns['fake-ip-filter-mode'] ?? 'blacklist';
		let filters = dns['fake-ip-filter'] ?? [];
		if (type(filters) == 'array') {
			let seen = {};
			for (let entry in filters)
				if (type(entry) == 'string') seen[entry] = true;
			if (mode == 'blacklist') {
				let out = map(filters, x => x);
				for (let pat in ['*', '+.' + dom, '+.local', '+.home.arpa']) {
					if (!seen[pat]) { seen[pat] = true; push(out, pat); }
				}
				dns['fake-ip-filter'] = out;
			} else if (mode == 'rule') {
				let extras = [];
				for (let d in [dom, 'local', 'home.arpa']) {
					let rule = 'DOMAIN-SUFFIX,' + d + ',real-ip';
					if (!seen[rule]) { seen[rule] = true; push(extras, rule); }
				}
				if (length(extras)) {
					for (let entry in filters) push(extras, entry);
					dns['fake-ip-filter'] = extras;
				}
			}
		}
	}

	if (type(dns['nameserver-policy']) != 'object') dns['nameserver-policy'] = {};
	let pol = dns['nameserver-policy'];
	if (pol['rule-set:private'] == null && pol['geosite:private'] == null &&
		pol['+.' + dom] == null && pol['*.' + dom] == null && pol['.' + dom] == null) {
		pol['+.' + dom] = '127.0.0.1';
	}
	if (pol['*'] == null) {
		pol['*'] = '127.0.0.1';
	}
};
