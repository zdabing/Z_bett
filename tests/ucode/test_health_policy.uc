'use strict';
// SPDX-License-Identifier: GPL-3.0

import { test, eq, done } from './lib.uc';
import { health_summary } from '../../bettbox/files/usr/libexec/bettbox/health-policy.uc';

test('health_summary reports stopped when core process is stopped', () => {
	let r = health_summary({ process: { status: 'stopped' } });
	eq(r.status, 'stopped');
	eq(r.issue, 'service_stopped');
	eq(r.action, 'none');
});

test('health_summary prioritizes controller and DNS degradation correctly', () => {
	let r1 = health_summary({
		process: { status: 'ok' },
		controller: { status: 'fail' },
		core_dns: { status: 'fail' }
	});
	eq(r1.status, 'degraded');
	eq(r1.issue, 'controller_failed');

	let r2 = health_summary({
		process: { status: 'ok' },
		controller: { status: 'ok' },
		core_dns: { status: 'fail' }
	});
	eq(r2.status, 'degraded');
	eq(r2.issue, 'core_dns_failed');
});

test('health_summary reports ok when all layers pass and partial when some are unknown', () => {
	let ok_res = health_summary({
		process: { status: 'ok' },
		controller: { status: 'ok' },
		core_dns: { status: 'ok' },
		dnsmasq: { status: 'ok' },
		explicit: { status: 'ok' }
	});
	eq(ok_res.status, 'ok');
	eq(ok_res.issue, 'none');

	let partial_res = health_summary({
		process: { status: 'ok' },
		controller: { status: 'ok' },
		core_dns: { status: 'ok' },
		upstream: { status: 'unknown' }
	});
	eq(partial_res.status, 'partial');
});

done('test_health_policy');
