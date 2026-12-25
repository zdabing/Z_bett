'use strict';
// SPDX-License-Identifier: GPL-3.0

import { test, ok, eq, deep_eq, throws, done } from './lib.uc';
import { device_access, device_redir_spec, device_nft, lan_ipv6_prefixes } from '../../bettbox/files/usr/libexec/bettbox/device-access.uc';

function make_ctx(map_cfg) {
	return {
		get: (pkg, sec, opt) => (pkg == 'bettbox' && map_cfg[sec]) ? map_cfg[sec][opt] : null
	};
}

test('device_access normalizes MACs and deduplicates overlapping CIDRs', () => {
	let ctx = make_ctx({
		config: {
			device_mode: 'exclude',
			device_macs: ['02:42:0A:00:00:FA', '02:42:0a:00:00:fa'],
			device_ips: ['10.0.0.10', '10.0.0.0/24', '10.0.1.5']
		}
	});
	let acc = device_access(ctx);
	eq(acc.enabled, true);
	eq(acc.mode, 'exclude');
	deep_eq(acc.macs, ['02:42:0a:00:00:fa']);
	deep_eq(acc.ipv4, ['10.0.0.0/24', '10.0.1.5/32']);
});

test('device_access rejects invalid MAC addresses', () => {
	let ctx = make_ctx({
		config: {
			device_mode: 'include',
			device_macs: ['not-a-mac']
		}
	});
	throws(() => device_access(ctx), 'MAC');
});

test('device_redir_spec picks non-conflicting redirect port only for device-managed TUN', () => {
	let ctx = make_ctx({
		config: {
			transparent_mode: 'tun',
			device_mode: 'exclude',
			allow_lan: '1',
			bind_address: '*',
			mixed_port: '7892',
			tproxy_port: '7894',
			external_controller: '127.0.0.1:9097',
			ipv6: '0'
		},
		dns: { listen: '0.0.0.0:1053' }
	});
	deep_eq(device_redir_spec(ctx), { port: 7895, ipv6: false });

	let tproxy_ctx = make_ctx({
		config: { transparent_mode: 'tproxy', device_mode: 'exclude', allow_lan: '1' }
	});
	deep_eq(device_redir_spec(tproxy_ctx), { port: 0, ipv6: false });
});

test('device_nft generates clean exclude and include nftables guards', () => {
	eq(device_nft({ enabled: false }), '');
	eq(device_nft({ enabled: true, mode: 'exclude', macs: ['02:42:0a:00:00:fa'], ipv4: [], ipv6: [] }),
		'ether saddr { 02:42:0a:00:00:fa } return');
	eq(device_nft({ enabled: true, mode: 'include', macs: ['02:42:0a:00:00:fa'], ipv4: [], ipv6: [] }),
		'ether saddr != { 02:42:0a:00:00:fa } return');
});

test('lan_ipv6_prefixes extracts global prefixes and preserves reserved ranges', () => {
	let out = lan_ipv6_prefixes('4: br-lan inet6 240e:3b4:1234::1/64 scope global\n');
	ok(index(out, '::1/128') >= 0, 'contains loopback');
	ok(index(out, '240e:3b4:1234:0:0:0:0:0/64') >= 0, 'contains LAN global /64 prefix');
});

done('test_device_access');
