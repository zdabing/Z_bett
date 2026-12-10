// SPDX-License-Identifier: GPL-3.0
// Serialize the same inputs as Bettbox's ManagedScript.script().
import { readfile, writefile } from 'fs';

const root = '/usr/libexec/bettbox/';
const props = json(readfile(ARGV[0]));
const catalog = json(readfile(root + 'managed-routing.json'));
const routes = [], ruleDeps = [], names = {};
const icons = 'https://cdn.jsdelivr.net/gh/appshubcc/Qure_Style_SVG@main/icon/svg/';
const directRules = [
	'RULE-SET,geolocation-cn,直连',
	'RULE-SET,microsoft_cn,直连',
	'RULE-SET,games_cn,直连',
	'RULE-SET,games_download_cn,直连',
	'RULE-SET,apple_cn,直连',
	'RULE-SET,nvidia_cn,直连',
	'RULE-SET,synology,直连'
];
const cnDirectTags = {
	'cn': true,
	'geolocation-cn': true,
	'microsoft@cn': true,
	'category-games@cn': true,
	'category-game-platforms-download@cn': true,
	'apple@cn': true,
	'nvidia@cn': true,
	'synology': true
};

function parse_local_ruleset(raw) {
	let path = raw;
	if (substr(path, 0, 7) == 'file://')
		path = substr(path, 7);
	if (substr(path, 0, 19) != '/etc/bettbox/rules/')
		return null;
	if (index(path, '..') >= 0 || !match(path, /^\/etc\/bettbox\/rules\/[A-Za-z0-9._\/-]+$/))
		return null;
	return path;
}

for (let route in props.routes ?? []) {
	let name = trim(route?.name ?? '');
	if (!route.enabled) continue;
	if (!name || name in catalog.reserved || name in names)
		die('分流名称为空、重复或为保留名称');
	names[name] = true;
	let sets = [], has_domain = false, has_ip = false;
	for (let set in route.sets ?? []) {
		let builtin = match(set, /^(geosite|geoip):([A-Za-z0-9_@.!-]+)$/);
		if (builtin) {
			let entry = { type: builtin[1], tag: builtin[2] };
			if (builtin[1] == 'geosite') {
				has_domain = true;
				if (cnDirectTags[builtin[2]]) entry.cn = true;
			} else {
				has_ip = true;
			}
			push(sets, entry);
			continue;
		}
		let custom = match(set, /^(domain|ipcidr):([^ \r\n]+)$/);
		if (!custom) die('无效的分流规则集');
		let kind = custom[1] == 'ipcidr' ? 'geoip' : 'geosite';
		if (kind == 'geoip') has_ip = true; else has_domain = true;
		let target = custom[2];
		let local_path = parse_local_ruleset(target);
		if (local_path != null) {
			let file = pop(split(local_path, '/'));
			let format = match(lc(file), /\.mrs$/) ? 'mrs' : match(lc(file), /\.ya?ml$/) ? 'yaml' : 'text';
			let tag = replace(replace(file, /\.(mrs|ya?ml|txt|list|conf)$/i, ''), /[^A-Za-z0-9_-]/g, '_');
			if (!tag) die('本地规则集路径缺少文件名');
			push(sets, { type: kind, tag: tag, path: local_path, format: format });
			continue;
		}
		if (!match(target, /^https?:\/\//))
			die('自定义规则集仅支持 http(s):// 地址或 /etc/bettbox/rules/ 下的本地文件');
		let path = split(split(target, '?')[0], '#')[0];
		let file = pop(split(path, '/'));
		let format = match(lc(file), /\.mrs$/) ? 'mrs' : match(lc(file), /\.ya?ml$/) ? 'yaml' : 'text';
		let tag = replace(replace(file, /\.(mrs|ya?ml|txt|list|conf)$/i, ''), /[^A-Za-z0-9_-]/g, '_');
		if (!tag) die('自定义规则集地址缺少文件名');
		push(sets, { type: kind, tag: tag, url: target, format: format });
	}
	if (!length(sets)) continue;
	let entry = { name: name, sets: sets };
	if (route.icon in catalog.icons)
		entry.icon = icons + (index(route.icon, '/') >= 0 ? route.icon : 'common/' + route.icon);
	if (route.target) {
		if (!(route.target in catalog.targets)) die('无效的分流目标');
		entry.target = route.target;
	}
	push(routes, entry);
	// Bettbox v1.20.4 (b81ff54): order custom routes before built-in direct rules.
	if (has_domain) {
		for (let dr in directRules)
			push(ruleDeps, [ name, dr ]);
	}
	if (has_ip)
		push(ruleDeps, [ name, 'RULE-SET,cn_ip,直连' ]);
}

let source = readfile(root + 'managed-routing.js');
if (!source) die('内置托管脚本缺失');
let prelude = sprintf('const bettboxRoutes = %J;\n', routes);
if (length(ruleDeps) > 0) prelude += sprintf('const bettboxRuleDeps = %J;\n', ruleDeps);
if (type(props.regions) == 'array') prelude += sprintf('const bettboxRegions = %J;\n', props.regions);
if (type(props.customRegions) == 'array') prelude += sprintf('const bettboxCustomRegions = %J;\n', props.customRegions);
if (type(props.order) == 'array') prelude += sprintf('const bettboxOrder = %J;\n', props.order);
if (length(ARGV) > 2 && ARGV[2]) {
	let nodes = null;
	try { nodes = json(readfile(ARGV[2]) ?? '[]'); } catch (e) { nodes = null; }
	if (type(nodes) == 'array' && length(nodes) > 0) {
		let clean_names = filter(nodes, n => type(n) == 'string' && length(n) > 0);
		if (length(clean_names) > 0)
			prelude += sprintf('const bettboxNodeNames = %J;\n', clean_names);
	}
}
if (writefile(ARGV[1], prelude + source) == null) die('无法写入托管脚本');
