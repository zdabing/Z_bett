'use strict';
// SPDX-License-Identifier: GPL-3.0

import { test, ok, eq, deep_eq, done } from './lib.uc';
import { capture_snapshot, runtime_patch_delta, restore_snapshot } from '../../bettbox/files/usr/libexec/bettbox/uci-snapshot.uc';

function make_mock_uci(initial) {
	let db = {};
	for (let k in keys(initial)) {
		db[k] = { ...initial[k] };
	}
	let committed = 0;
	return {
		db: db,
		committed: () => committed,
		get_all: (pkg, sec) => (pkg == 'bettbox' && db[sec]) ? { ...db[sec] } : null,
		delete: (pkg, sec) => { if (pkg == 'bettbox') delete db[sec]; },
		set: (pkg, sec, opt, val) => {
			if (pkg != 'bettbox') return;
			if (val == null) {
				db[sec] = { '.name': sec, '.type': opt };
			} else {
				db[sec] ??= { '.name': sec };
				db[sec][opt] = val;
			}
		},
		commit: (pkg) => { if (pkg == 'bettbox') { committed++; return true; } return false; }
	};
}

function base_db() {
	return {
		config: { '.name': 'config', '.type': 'core', enabled: '1', mode: 'rule', log_level: 'warning', transparent_mode: 'tproxy', tproxy_port: '7894', device_macs: ['02:42:0a:00:00:fa'] },
		tun: { '.name': 'tun', '.type': 'tun', stack: 'mips', mtu: '9000' },
		dns: { '.name': 'dns', '.type': 'dns', listen: '0.0.0.0:1053' },
		quic: { '.name': 'quic', '.type': 'quic', block: '1' },
		sniffer: { '.name': 'sniffer', '.type': 'sniffer', enabled: '0' },
		experimental: { '.name': 'experimental', '.type': 'experimental', quic_gso: '1' },
		sub_keep: { '.name': 'sub_keep', '.type': 'subscription', label: 'MySub', url: 'https://example.com' },
		home: { '.name': 'home', '.type': 'home', enabled: '1', listen_port: '34433' }
	};
}

test('capture_snapshot records only runtime sections and strips dot keys', () => {
	let ctx = make_mock_uci(base_db());
	let snap = capture_snapshot(ctx);
	eq(snap.version, 1);
	eq(snap.sections.config.transparent_mode, 'tproxy');
	eq(snap.sections.config['.type'], null);
	eq(snap.sections.sub_keep, null);
	eq(snap.sections.home, null);
});

test('runtime_patch_delta allows mode and log_level only changes without restart', () => {
	let ctx = make_mock_uci(base_db());
	let snap1 = capture_snapshot(ctx);

	deep_eq(runtime_patch_delta(snap1, snap1), { patchable: true, delta: {} });

	ctx.db.config.log_level = 'debug';
	let snap2 = capture_snapshot(ctx);
	deep_eq(runtime_patch_delta(snap1, snap2), { patchable: true, delta: { 'log-level': 'debug' } });

	ctx.db.config.mode = 'global';
	let snap3 = capture_snapshot(ctx);
	deep_eq(runtime_patch_delta(snap1, snap3), { patchable: true, delta: { 'log-level': 'debug', mode: 'global' } });
});

test('runtime_patch_delta requires full restart for port, mode, tun, dns, or device changes', () => {
	let ctx = make_mock_uci(base_db());
	let snap1 = capture_snapshot(ctx);

	ctx.db.config.tproxy_port = '7899';
	eq(runtime_patch_delta(snap1, capture_snapshot(ctx)), null);

	ctx = make_mock_uci(base_db());
	ctx.db.dns.listen = '0.0.0.0:1054';
	eq(runtime_patch_delta(snap1, capture_snapshot(ctx)), null);

	ctx = make_mock_uci(base_db());
	ctx.db.config.device_macs = ['aa:bb:cc:dd:ee:ff'];
	eq(runtime_patch_delta(snap1, capture_snapshot(ctx)), null);
});

test('restore_snapshot rolls back runtime sections while preserving subscriptions and homebound', () => {
	let ctx = make_mock_uci(base_db());
	let snap = capture_snapshot(ctx);

	// Mutate both runtime settings (broken) and user subscription/home data.
	ctx.db.config.tproxy_port = '99999';
	ctx.db.config.transparent_mode = 'redir';
	ctx.db.dns.listen = 'invalid';
	ctx.db.sub_keep.label = 'UpdatedSub';
	ctx.db.home.listen_port = '44444';

	ok(restore_snapshot(ctx, snap), 'restore_snapshot should return true');
	eq(ctx.committed(), 1);
	eq(ctx.db.config.tproxy_port, '7894');
	eq(ctx.db.config.transparent_mode, 'tproxy');
	eq(ctx.db.dns.listen, '0.0.0.0:1053');
	eq(ctx.db.sub_keep.label, 'UpdatedSub', 'subscription must not be overwritten');
	eq(ctx.db.home.listen_port, '44444', 'homebound must not be overwritten');
});

done('test_uci_snapshot');
