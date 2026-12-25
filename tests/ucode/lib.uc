'use strict';
// SPDX-License-Identifier: GPL-3.0
// Minimal assertion library for Z_bett ucode unit tests.

let passed = 0;
let failed = 0;

export function test(name, fn) {
	try {
		fn();
		passed++;
	} catch (e) {
		failed++;
		warn(sprintf('FAIL %s: %s\n', name, '' + e));
	}
};

export function ok(cond, msg) {
	if (!cond) die(msg ?? 'expected truthy value');
};

export function eq(actual, expected, msg) {
	if (actual !== expected)
		die(sprintf('%s: got %J, want %J', msg ?? 'eq failed', actual, expected));
};

export function deep_eq(actual, expected, msg) {
	let a = sprintf('%J', actual);
	let b = sprintf('%J', expected);
	if (a != b)
		die(sprintf('%s:\n  got:  %s\n  want: %s', msg ?? 'deep_eq failed', a, b));
};

export function throws(fn, pattern, msg) {
	let caught = null;
	try {
		fn();
	} catch (e) {
		caught = '' + e;
	}
	if (caught == null)
		die(msg ?? 'expected exception, none thrown');
	if (pattern != null && index(caught, pattern) < 0)
		die(sprintf('%s: error %J does not contain %J', msg ?? 'throws mismatch', caught, pattern));
};

export function done(suite) {
	printf('%s: %d passed, %d failed\n', suite, passed, failed);
	if (failed > 0) exit(1);
};
