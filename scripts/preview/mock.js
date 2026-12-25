'use strict';
// SPDX-License-Identifier: GPL-3.0
// Offline mock data provider for scripts/preview/server.js (BETTBOX_PREVIEW_MOCK=1).

const jobs = new Map();
let jobSeq = 1;

const SAMPLE_UCI = {
	bettbox: {
		config: {
			'.name': 'config',
			'.type': 'core',
			enabled: '1',
			profile: 'sub_demo_1',
			mode: 'rule',
			log_level: 'warning',
			ipv6: '0',
			allow_lan: '1',
			bind_address: '*',
			mixed_port: '7893',
			tproxy_port: '7894',
			redir_port: '0',
			transparent_mode: 'tproxy',
			hijack_dnsmasq: '1',
			external_controller: '127.0.0.1:9097',
			secret: '',
			external_ui: '0',
			watchdog: '1',
			watchdog_interval: '30',
			health_interval: '300',
			traffic_history: '1',
			traffic_retention: '7',
			delay_history: '1',
			smart_pick: '0',
			smart_sensitivity: 'balanced',
			close_connections: '1',
			device_mode: 'exclude',
			device_control_enabled: '1',
			device_macs: ['02:42:0a:00:00:fa']
		},
		tun: {
			'.name': 'tun',
			'.type': 'tun',
			stack: 'mips',
			device: 'bettbox',
			auto_route: '1',
			auto_redirect: '1',
			strict_route: '0',
			mtu: '9000',
			dns_hijack: 'any:53'
		},
		dns: {
			'.name': 'dns',
			'.type': 'dns',
			listen: '0.0.0.0:1053'
		},
		quic: {
			'.name': 'quic',
			'.type': 'quic',
			block: '1',
			bypass_direct: '1'
		},
		sniffer: {
			'.name': 'sniffer',
			'.type': 'sniffer',
			enabled: '0',
			override_destination: '0'
		},
		experimental: {
			'.name': 'experimental',
			'.type': 'experimental',
			quic_gso: '1',
			quic_ecn: '0'
		}
	},
	dhcp: {}
};

function sampleApiProxy(method, reqPath) {
	const cleanPath = String(reqPath || '/').split('?')[0];
	if (cleanPath === '/version') {
		return { status: 200, data: { meta: true, version: 'v1.19.36' }, raw: null };
	}
	if (cleanPath === '/configs') {
		return { status: 200, data: { mode: 'rule', 'log-level': 'warning', 'mixed-port': 7893, 'tproxy-port': 7894 }, raw: null };
	}
	if (cleanPath === '/proxies') {
		return {
			status: 200,
			data: {
				proxies: {
					GLOBAL: { name: 'GLOBAL', type: 'Selector', now: '节点选择', all: ['节点选择', '香港自动', '日本节点', 'DIRECT'] },
					'节点选择': { name: '节点选择', type: 'Selector', now: '香港自动', all: ['香港自动', '日本节点', '新加坡 01', 'DIRECT'] },
					'香港自动': { name: '香港自动', type: 'URLTest', now: '香港 01', all: ['香港 01', '香港 02'] },
					'日本节点': { name: '日本节点', type: 'Selector', now: '东京 01', all: ['东京 01'] },
					'香港 01': { name: '香港 01', type: 'Shadowsocks', alive: true, history: [{ delay: 32 }] },
					'香港 02': { name: '香港 02', type: 'Trojan', alive: true, history: [{ delay: 48 }] },
					'东京 01': { name: '东京 01', type: 'VLESS', alive: true, history: [{ delay: 65 }] },
					'新加坡 01': { name: '新加坡 01', type: 'Hysteria2', alive: true, history: [{ delay: 54 }] },
					DIRECT: { name: 'DIRECT', type: 'Direct', alive: true, history: [] }
				}
			},
			raw: null
		};
	}
	if (cleanPath === '/connections') {
		return {
			status: 200,
			data: {
				downloadTotal: 1428192000,
				uploadTotal: 215040000,
				memory: 42 * 1024 * 1024,
				connections: [
					{
						id: 'demo-conn-1',
						metadata: { network: 'tcp', type: 'TProxy', sourceIP: '10.0.0.18', sourcePort: '53214', host: 'github.com', destinationIP: '20.205.243.166', destinationPort: '443' },
						upload: 124800,
						download: 2450120,
						start: new Date(Date.now() - 45000).toISOString(),
						chains: ['香港 01', '香港自动', '节点选择'],
						rule: 'RULE-SET',
						rulePayload: 'github'
					},
					{
						id: 'demo-conn-2',
						metadata: { network: 'tcp', type: 'TProxy', sourceIP: '10.0.0.22', sourcePort: '61008', host: 'www.baidu.com', destinationIP: '110.242.68.66', destinationPort: '443' },
						upload: 8192,
						download: 65536,
						start: new Date(Date.now() - 12000).toISOString(),
						chains: ['DIRECT'],
						rule: 'GEOSITE',
						rulePayload: 'cn'
					}
				]
			},
			raw: null
		};
	}
	if (cleanPath === '/providers/proxies' || cleanPath === '/providers/rules') {
		return { status: 200, data: { providers: {} }, raw: null };
	}
	return { status: 200, data: {}, raw: null };
}

function runMockJob(kind, args) {
	const id = 'bettbox-job.mock' + (jobSeq++);
	let text = '';
	if (kind === 'health') {
		const target = (args && args[0]) || 'www.baidu.com';
		text = JSON.stringify({
			status: 'ok',
			target: target,
			checked_at: Math.floor(Date.now() / 1000),
			message: '已完成的链路检测通过（离线样例）',
			layers: {
				process: { status: 'ok', detail: 'mihomo 运行中' },
				controller: { status: 'ok', detail: '127.0.0.1:9097 正常' },
				core_dns: { status: 'ok', detail: '1053 返回有效记录' },
				dnsmasq: { status: 'ok', detail: '转发正常' },
				upstream: { status: 'ok', detail: '223.5.5.5 正常' },
				explicit: { status: 'ok', detail: 'Mixed 7893 可用' },
				router_access: { status: 'ok', detail: '本机可达' }
			}
		});
	} else if (kind === 'toolbox' && args && args[0] === 'probe') {
		const target = args[1] || 'www.youtube.com';
		const port = Number(args[2]) || 443;
		text = JSON.stringify({
			ok: true,
			host: target,
			port: port,
			elapsed_ms: 42,
			rule: 'RULE-SET',
			payload: 'youtube',
			chains: ['香港 01', '香港自动', '节点选择'],
			ip: '142.250.199.78',
			via: 'connections'
		});
	} else if (kind === 'toolbox' && args && args[0] === 'trace') {
		const target = args[1] || 'www.youtube.com';
		const net = args[2] || 'tcp';
		const port = Number(args[3]) || 443;
		text = JSON.stringify({
			target: target,
			host: target,
			network: net,
			port: port,
			mode: 'rule',
			'support-udp': true,
			'match-time': 0.38,
			'dns-mode': 'fake-ip',
			'resolved-ips': ['198.18.0.42'],
			checked: 12,
			total: 64,
			matched: { index: 11, type: 'RULE-SET', payload: 'youtube', adapter: '节点选择', duration: 95 },
			chains: [
				{ name: '节点选择', type: 'Selector' },
				{ name: '香港自动', type: 'URLTest' },
				{ name: '香港 01', type: 'Shadowsocks' }
			],
			steps: [
				{ index: 11, type: 'RULE-SET', payload: 'youtube', adapter: '节点选择', matched: true, duration: 95 }
			]
		});
	} else if (kind === 'toolbox' && args && args[0] === 'dns') {
		text = JSON.stringify({
			Status: 0,
			Answer: [{ name: (args[1] || 'www.baidu.com') + '.', type: 1, TTL: 120, data: '110.242.68.66' }]
		});
	} else if (kind === 'toolbox' && args && args[0] === 'traffic-stats') {
		text = JSON.stringify({ upload: 215040000, download: 1428192000, hosts: [], proxies: [], rules: [] });
	} else if (kind === 'support-bundle') {
		text = [
			'# Bettbox 脱敏诊断报告（离线样例）',
			'',
			'== 系统 ==',
			'系统: OpenWrt 25.12-SNAPSHOT',
			'型号: FriendlyElec NanoPi R5C',
			'',
			'== 核心与服务 ==',
			'core_bin=/usr/bin/mihomo',
			'Mihomo Meta v1.19.36 linux arm64',
			"bettbox.config.transparent_mode='tproxy'",
			"bettbox.config.secret='<redacted>'",
			'',
			'== 最近日志 ==',
			'daemon.info mihomo: time="2026-12-25T11:00:00+08:00" level=info msg="RESTful API listening at: 127.0.0.1:9097"'
		].join('\n');
	} else {
		text = JSON.stringify({ ok: true, kind: kind, args: args || [] });
	}
	jobs.set(id, { done: true, ok: true, code: 0, text: text });
	return { ok: true, id: id, timeout_ms: 15000 };
}

function handleRpc(object, method, args) {
	if (object === 'uci' && method === 'get') {
		const cfg = SAMPLE_UCI[args && args.config] || {};
		if (args && args.section) {
			const sec = cfg[args.section];
			if (!sec) return {};
			if (args.option) return { value: sec[args.option] };
			return { values: sec };
		}
		return { values: cfg };
	}
	if (object === 'uci' && method === 'changes') return { changes: {} };
	if (object === 'luci' && method === 'getFeatures') return {};
	if (object === 'file' && method === 'list') return { entries: [] };
	if (object === 'luci-rpc' && method === 'getHostHints') {
		return {
			'02:42:0A:00:00:FA': { name: 'apple-tv', ipaddrs: ['10.0.0.250'], ip6addrs: [] },
			'AA:BB:CC:11:22:33': { name: 'macbook-pro', ipaddrs: ['10.0.0.18'], ip6addrs: [] }
		};
	}
	if (object !== 'bettbox') return {};

	switch (method) {
	case 'get_status':
		return {
			enabled: true,
			running: true,
			service_known: true,
			secret: '',
			core: null,
			memory_rss: 38 * 1024 * 1024,
			pid: 26290,
			config_stamp: 'mock:1:1',
			health: null,
			mode: 'rule',
			profile: 'sub_demo_1',
			controller: '127.0.0.1:9097',
			allow_lan: true,
			transparent_mode: 'tproxy',
			external_ui: false,
			mixed_port: 7893
		};
	case 'get_profiles':
		return {
			profiles: [{
				id: 'sub_demo_1',
				label: '示例机场订阅',
				url: 'https://example.invalid/sub',
				merge_members: [],
				node_count: 42,
				auto_update: true,
				update_interval: 1440,
				use_script: false,
				use_managed: true,
				managed_routing: '{}',
				managed_options: '{}',
				last_update: Math.floor(Date.now() / 1000) - 3600,
				sub_upload: 12 * 1024 * 1024 * 1024,
				sub_download: 88 * 1024 * 1024 * 1024,
				sub_total: 500 * 1024 * 1024 * 1024,
				sub_expire: Math.floor(Date.now() / 1000) + 86400 * 30,
				sub_metered: true
			}]
		};
	case 'get_scripts':
		return { scripts: [] };
	case 'get_nodes':
		return { ok: true, nodes: [] };
	case 'get_network':
		return {
			lan: { address: '10.0.0.1', prefix: 24, device: 'br-lan', ipv6: '' },
			wan: { up: true, device: 'pppoe-wan', address: '198.51.100.9', gateway: '198.51.100.1', dns: ['223.5.5.5'] },
			mixed_port: 7893,
			allow_lan: true,
			stack: 'mips'
		};
	case 'get_resources':
		return {
			files: [
				{ name: 'GeoSite', file: 'geosite.dat', installed: true, info: { path: '/etc/bettbox/geosite.dat', size: 7800000, modified: Math.floor(Date.now() / 1000) } },
				{ name: 'GeoIP / MMDB', file: 'geoip.metadb', installed: true, info: { path: '/etc/bettbox/geoip.metadb', size: 6200000, modified: Math.floor(Date.now() / 1000) } }
			],
			dashboard: false
		};
	case 'get_logs':
		return {
			text: [
				'Fri Dec 25 11:00:01 2026 daemon.info bettbox: service started (mode=tproxy)',
				'Fri Dec 25 11:00:02 2026 daemon.info mihomo: time="2026-12-25T11:00:02+08:00" level=info msg="RESTful API listening at: 127.0.0.1:9097"',
				'Fri Dec 25 11:01:15 2026 daemon.info mihomo: time="2026-12-25T11:01:15+08:00" level=warning msg="[TCP] dial 香港 01 (match RULE-SET/youtube) 10.0.0.18:54321 --> www.youtube.com:443"'
			].join('\n')
		};
	case 'home_info':
		return { ok: true, enabled: false, running: false, protocol: 'anytls', listen_port: 48443 };
	case 'sub_info':
		return { ok: true, enabled: false, running: false, listen_port: 8790 };
	case 'package_info':
		return { ok: true, current: { bettbox: '1.19.36-r1', luci: '1.20.6-r1' } };
	case 'core_info':
		return { ok: true, active: 'package', version: 'v1.19.36' };
	case 'api_proxy':
		return sampleApiProxy(args && args.method, args && args.path);
	case 'diagnostic_start': {
		let parsedArgs = [];
		try { parsedArgs = JSON.parse((args && args.args_json) || '[]'); } catch (_) {}
		return runMockJob(args && args.kind, parsedArgs);
	}
	case 'diagnostic_status':
		return jobs.get(args && args.id) || { error: '任务不存在或已过期' };
	default:
		return { ok: true };
	}
}

module.exports = { handleRpc };
