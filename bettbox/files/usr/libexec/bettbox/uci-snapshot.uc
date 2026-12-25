'use strict';
// SPDX-License-Identifier: GPL-3.0
// Snapshot, runtime-only diff, and rollback for Bettbox's core/network UCI
// sections. Subscription, backup, homebound, and sub-export sections are
// intentionally untouched so rollback never discards user data.

import { chmod, readfile, rename, unlink, writefile } from 'fs';

const RUNTIME_SECTIONS = ['config', 'tun', 'dns', 'quic', 'sniffer', 'experimental'];
const RUNTIME_TYPES = {
	config: 'core',
	tun: 'tun',
	dns: 'dns',
	quic: 'quic',
	sniffer: 'sniffer',
	experimental: 'experimental'
};
const VALID_MODES = ['rule', 'global', 'direct'];
const VALID_LOG_LEVELS = ['silent', 'error', 'warning', 'info', 'debug'];

export function normalize_section(sec) {
	if (type(sec) != 'object') return null;
	let out = {};
	let ks = sort(keys(sec));
	for (let k in ks) {
		if (substr(k, 0, 1) == '.') continue;
		let v = sec[k];
		if (type(v) == 'array') {
			out[k] = map(v, (item) => '' + item);
		} else if (v != null) {
			out[k] = '' + v;
		}
	}
	return out;
};

export function capture_snapshot(ctx) {
	let sections = {};
	for (let name in RUNTIME_SECTIONS) {
		sections[name] = normalize_section(ctx.get_all('bettbox', name));
	}
	return { version: 1, sections: sections };
};

function canonical_json(v) {
	return sprintf('%J', v);
}

export function runtime_patch_delta(old_snap, new_snap) {
	if (type(old_snap) != 'object' || old_snap.version != 1 || type(old_snap.sections) != 'object')
		return null;
	if (type(new_snap) != 'object' || new_snap.version != 1 || type(new_snap.sections) != 'object')
		return null;

	for (let name in RUNTIME_SECTIONS) {
		if (name == 'config') continue;
		if (canonical_json(old_snap.sections[name] ?? null) != canonical_json(new_snap.sections[name] ?? null))
			return null;
	}

	let old_cfg = old_snap.sections.config ?? {};
	let new_cfg = new_snap.sections.config ?? {};
	let seen = {};
	for (let k in keys(old_cfg)) seen[k] = true;
	for (let k in keys(new_cfg)) seen[k] = true;

	let delta = {};
	for (let k in sort(keys(seen))) {
		let ov = old_cfg[k];
		let nv = new_cfg[k];
		if (canonical_json(ov ?? null) == canonical_json(nv ?? null))
			continue;
		if (k == 'mode') {
			let m = lc('' + (nv ?? 'rule'));
			if (!(m in VALID_MODES)) return null;
			delta.mode = m;
		} else if (k == 'log_level') {
			let l = lc('' + (nv ?? 'info'));
			if (!(l in VALID_LOG_LEVELS)) return null;
			delta['log-level'] = l;
		} else {
			return null;
		}
	}
	return { patchable: true, delta: delta };
};

export function restore_snapshot(ctx, snap) {
	if (type(snap) != 'object' || snap.version != 1 || type(snap.sections) != 'object')
		return false;
	for (let name in RUNTIME_SECTIONS) {
		let data = snap.sections[name];
		ctx.delete('bettbox', name);
		if (type(data) != 'object') continue;
		ctx.set('bettbox', name, RUNTIME_TYPES[name]);
		for (let k in sort(keys(data))) {
			if (substr(k, 0, 1) == '.') continue;
			ctx.set('bettbox', name, k, data[k]);
		}
	}
	return ctx.commit('bettbox') == true;
};

export function save_snapshot_file(path) {
	let snap = capture_snapshot(require('uci').cursor());
	let tmp = path + '.tmp';
	if (writefile(tmp, sprintf('%J\n', snap)) == null) {
		unlink(tmp);
		return false;
	}
	chmod(tmp, 0o600);
	if (!rename(tmp, path)) {
		unlink(tmp);
		return false;
	}
	return true;
};

export function check_runtime_delta_file(path) {
	let raw = readfile(path);
	if (raw == null) return null;
	let old_snap = null;
	try { old_snap = json(raw); } catch (e) { return null; }
	let cur_snap = capture_snapshot(require('uci').cursor());
	return runtime_patch_delta(old_snap, cur_snap);
};

export function restore_snapshot_file(path) {
	let raw = readfile(path);
	if (raw == null) return false;
	let snap = null;
	try { snap = json(raw); } catch (e) { return false; }
	return restore_snapshot(require('uci').cursor(), snap);
};
