#!/usr/bin/ucode
// SPDX-License-Identifier: GPL-3.0
// Read-only sandbox dry-run & semantic diff evaluator for Bettbox JS scripts.
// Usage: ucode /usr/libexec/bettbox/script-dryrun.uc <script_input_path> [sid]
import { access, chmod, mkdtemp, popen, readfile, rmdir, unlink, writefile } from 'fs';
import { cursor } from 'uci';

function sq(s) {
	return sprintf("'%s'", replace('' + (s ?? ''), /'/g, "'\\''"));
}

function valid_sid(s) {
	return type(s) == 'string' && match(s, /^sub[A-Za-z0-9]+$/) != null;
}

function run_out(cmd) {
	let p = popen(cmd, 'r');
	if (!p) return { ok: false, text: '' };
	let text = p.read('all') ?? '';
	let rc = p.close();
	return { ok: rc == 0, code: rc, text: text };
}

function sample_base_config() {
	return {
		proxies: [
			{ name: 'HK-Sample-01', type: 'ss', server: '198.51.100.1', port: 443, cipher: 'aes-128-gcm', password: 'demo' },
			{ name: 'US-Sample-01', type: 'ss', server: '198.51.100.2', port: 443, cipher: 'aes-128-gcm', password: 'demo' },
			{ name: 'JP-Sample-01', type: 'ss', server: '198.51.100.3', port: 443, cipher: 'aes-128-gcm', password: 'demo' }
		],
		'proxy-groups': [
			{ name: '默认代理', type: 'select', proxies: ['自动选择', 'HK-Sample-01', 'US-Sample-01', 'JP-Sample-01', 'DIRECT'] },
			{ name: '自动选择', type: 'url-test', proxies: ['HK-Sample-01', 'US-Sample-01', 'JP-Sample-01'], url: 'https://www.gstatic.com/generate_204', interval: 300 }
		],
		rules: [
			'DOMAIN-SUFFIX,local,DIRECT',
			'GEOIP,CN,DIRECT',
			'MATCH,默认代理'
		]
	};
}

function name_set(list) {
	let map = {};
	if (type(list) == 'array') {
		for (let item in list) {
			if (type(item) == 'object' && type(item.name) == 'string' && length(item.name)) {
				map[item.name] = true;
			}
		}
	}
	return map;
}

function diff_names(before_list, after_list) {
	let b = name_set(before_list), a = name_set(after_list);
	let added = [], removed = [];
	for (let k in a) if (!b[k]) push(added, k);
	for (let k in b) if (!a[k]) push(removed, k);
	let bc = type(before_list) == 'array' ? length(before_list) : 0;
	let ac = type(after_list) == 'array' ? length(after_list) : 0;
	return {
		before: bc,
		after: ac,
		delta: ac - bc,
		added_count: length(added),
		removed_count: length(removed),
		added: slice(added, 0, 8),
		removed: slice(removed, 0, 8)
	};
}

function diff_rules(before_list, after_list) {
	let b = type(before_list) == 'array' ? before_list : [];
	let a = type(after_list) == 'array' ? after_list : [];
	let bmap = {}, amap = {};
	for (let r in b) if (type(r) == 'string') bmap[r] = true;
	for (let r in a) if (type(r) == 'string') amap[r] = true;
	let added = [], removed_count = 0;
	for (let r in a) if (type(r) == 'string' && !bmap[r]) push(added, r);
	for (let r in b) if (type(r) == 'string' && !amap[r]) removed_count++;
	return {
		before: length(b),
		after: length(a),
		delta: length(a) - length(b),
		added_count: length(added),
		removed_count: removed_count,
		added_preview: slice(added, 0, 6)
	};
}

function dry_run_script(content, sid) {
	if (type(content) != 'string' || !length(trim(content)) || length(content) > 524288)
		return { ok: false, error: '脚本内容必须为 1 B 至 512 KB' };
	if (!access('/usr/bin/bettbox-forge'))
		return { ok: false, error: '未安装 bettbox-forge 沙箱引擎' };

	let dir = mkdtemp('/tmp/bettbox-dryrun.XXXXXX');
	if (!dir) return { ok: false, error: '无法创建沙箱临时目录' };
	chmod(dir, 0700);

	let script_path = dir + '/script.js';
	let base_path = dir + '/base.json';
	let out_path = dir + '/out.json';
	let err_path = dir + '/forge.err';
	let sample_fallback = false;
	let profile_label = '内置示例配置';
	let custom_opts = '';

	let cleanup = () => {
		for (let f in [script_path, base_path, out_path, err_path]) unlink(f);
		rmdir(dir);
	};

	if (writefile(script_path, content) == null || !chmod(script_path, 0600)) {
		cleanup();
		return { ok: false, error: '无法写入临时脚本' };
	}

	let ctx = cursor();
	let target_sid = valid_sid(sid) ? sid : (ctx.get('bettbox', 'config', 'profile') ?? '');
	let profile_file = valid_sid(target_sid) ? ('/etc/bettbox/profiles/' + target_sid + '.yaml') : '';

	if (profile_file && access(profile_file)) {
		let conv = run_out('yq -o=json ' + sq('.') + ' ' + sq(profile_file) + ' > ' + sq(base_path) + ' 2>/dev/null');
		if (conv.ok && access(base_path)) {
			profile_label = ctx.get('bettbox', target_sid, 'label') || target_sid;
			let opts = ctx.get('bettbox', target_sid, 'custom_options') ?? '';
			if (type(opts) == 'string' && length(trim(opts))) custom_opts = opts;
		} else {
			sample_fallback = true;
		}
	} else {
		sample_fallback = true;
	}

	if (sample_fallback) {
		if (writefile(base_path, sprintf('%J', sample_base_config())) == null) {
			cleanup();
			return { ok: false, error: '无法生成示例基线配置' };
		}
	}

	let opts_count = null;
	let opts_probe = run_out('timeout 10 /usr/bin/bettbox-forge options --script ' + sq(script_path) + ' 2>/dev/null');
	if (opts_probe.ok && length(opts_probe.text)) {
		try {
			let parsed_opts = json(opts_probe.text);
			if (type(parsed_opts?.options) == 'object') opts_count = length(keys(parsed_opts.options));
		} catch (e) {}
	}

	let cmd = 'timeout 15 /usr/bin/bettbox-forge run --script ' + sq(script_path) +
		' --config ' + sq(base_path) +
		(length(custom_opts) ? (' --options ' + sq(custom_opts)) : '') +
		' --out ' + sq(out_path) + ' 2>' + sq(err_path);
	let t0 = clock(true);
	let res = run_out(cmd);
	let t1 = clock(true);
	let duration_ms = ((t1[0] - t0[0]) * 1000) + int((t1[1] - t0[1]) / 1000000);
	let stderr_text = trim(readfile(err_path) ?? '');

	if (!res.ok || !access(out_path)) {
		cleanup();
		return {
			ok: true,
			passed: false,
			duration_ms: duration_ms,
			profile_label: profile_label,
			sample_fallback: sample_fallback,
			options_count: opts_count,
			error: length(stderr_text) ? stderr_text : (res.code == 124 ? '脚本执行超时（> 15 秒）' : '脚本执行失败，请检查 main(config) 语法与返回值')
		};
	}

	let before_cfg = null, after_cfg = null;
	try { before_cfg = json(readfile(base_path)); } catch (e) {}
	try { after_cfg = json(readfile(out_path)); } catch (e) {}
	cleanup();

	if (type(after_cfg) != 'object') {
		return {
			ok: true,
			passed: false,
			duration_ms: duration_ms,
			profile_label: profile_label,
			sample_fallback: sample_fallback,
			options_count: opts_count,
			error: 'main(config) 未返回有效的配置对象'
		};
	}

	let proxies = diff_names(before_cfg?.proxies, after_cfg?.proxies);
	let groups = diff_names(before_cfg?.['proxy-groups'], after_cfg?.['proxy-groups']);
	let rules = diff_rules(before_cfg?.rules, after_cfg?.rules);

	let warnings = [];
	if (proxies.after == 0 && !(type(after_cfg?.['proxy-providers']) == 'object' && length(keys(after_cfg['proxy-providers'])) > 0))
		push(warnings, '输出配置未包含任何节点（proxies 为 0 且无 proxy-providers），启用后将无法代理。');
	if (groups.after == 0)
		push(warnings, '输出配置未包含代理组（proxy-groups 为 0）。');
	if (rules.after == 0)
		push(warnings, '输出配置规则列表为空（0 条规则）。');
	if (proxies.before > 0 && proxies.removed_count > 0 && proxies.after < proxies.before / 2)
		push(warnings, sprintf('脚本移除了 %d 个节点（保留 %d/%d），请确认过滤条件符合预期。', proxies.removed_count, proxies.after, proxies.before));
	let overridden_router_keys = [];
	for (let k in ['tun', 'external-controller', 'tproxy-port', 'redir-port']) {
		if (after_cfg[k] != null && before_cfg?.[k] == null) push(overridden_router_keys, k);
	}
	if (length(overridden_router_keys))
		push(warnings, '脚本写入了路由器托管字段（' + join(', ', overridden_router_keys) + '），实际应用时将由 UCI 路由器设置统一接管。');

	return {
		ok: true,
		passed: true,
		duration_ms: duration_ms,
		profile_label: profile_label,
		sample_fallback: sample_fallback,
		options_count: opts_count,
		summary: {
			proxies: proxies,
			proxy_groups: groups,
			rules: rules
		},
		warnings: warnings
	};
}

let input_path = ARGV[0] ?? '';
let sid = ARGV[1] ?? '';
if (!match(input_path, /^\/tmp\/bettbox-job\.[A-Za-z0-9]+\/input$/)) {
	print(sprintf('%J\n', { ok: false, error: '无效的试运行工作区' }));
	exit(0);
}
let body = readfile(input_path);
if (body == null) {
	print(sprintf('%J\n', { ok: false, error: '无法读取待测试脚本' }));
	exit(0);
}
print(sprintf('%J\n', dry_run_script(body, sid)));
exit(0);
