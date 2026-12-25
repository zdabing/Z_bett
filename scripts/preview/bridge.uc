'use strict';
// SPDX-License-Identifier: GPL-3.0
// Persistent stdin/stdout JSON-line ubus bridge executed on the router over SSH.

import * as fs from 'fs';
import * as ubus from 'ubus';

let conn = ubus.connect();
if (!conn) {
	fs.stderr.write('ubus connect failed\n');
	exit(1);
}

for (let line = fs.stdin.read('line'); line != null && line != ''; line = fs.stdin.read('line')) {
	let req;
	try {
		req = json(line);
	} catch (e) {
		continue;
	}
	let data = conn.call(req.object, req.method, req.args ?? {});
	let err = (data == null) ? ubus.error(true) : null;
	fs.stdout.write(sprintf('%J\n', { id: req.id, code: err ?? 0, data: data }));
	fs.stdout.flush();
}
