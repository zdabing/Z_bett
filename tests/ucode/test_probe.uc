'use strict';
// SPDX-License-Identifier: GPL-3.0

import { test, ok, eq, deep_eq, done } from './lib.uc';
import { parse_target, probe_host, format_http_status, parse_proc_tcp_port, parse_dial_log } from '../../bettbox/files/usr/libexec/bettbox/probe.uc';

test('parse_target handles host, host:port, URL, and IPv6', () => {
	deep_eq(parse_target('www.youtube.com'), { host: 'www.youtube.com', port: 443 });
	deep_eq(parse_target('github.com:8443'), { host: 'github.com', port: 8443 });
	deep_eq(parse_target('www.baidu.com', '80'), { host: 'www.baidu.com', port: 80 });
	deep_eq(parse_target('https://example.com/foo?bar=1'), { host: 'example.com', port: 443 });
	deep_eq(parse_target('http://example.com/foo'), { host: 'example.com', port: 80 });
	deep_eq(parse_target('[2001:db8::1]:8443'), { host: '2001:db8::1', port: 8443 });
	deep_eq(parse_target('2001:db8::1', '443'), { host: '2001:db8::1', port: 443 });
});

test('parse_target rejects malformed inputs', () => {
	eq(parse_target(''), null);
	eq(parse_target('-bad.host'), null);
	eq(parse_target('example.com:0'), null);
	eq(parse_target('example.com:70000'), null);
	eq(parse_target('bad host'), null);
});

test('probe_host resolves bind addresses to loopback when wildcard or LAN disabled', () => {
	eq(probe_host('0', '10.0.0.1'), '127.0.0.1');
	eq(probe_host('1', '*'), '127.0.0.1');
	eq(probe_host('1', '0.0.0.0'), '127.0.0.1');
	eq(probe_host('1', '[::]'), '127.0.0.1');
	eq(probe_host('1', '10.0.0.1'), '10.0.0.1');
});

test('format_http_status parses HTTP/1.x status lines', () => {
	eq(format_http_status('HTTP/1.1 200 Connection established\r\n\r\n'), 200);
	eq(format_http_status('HTTP/1.0 407 Proxy Authentication Required\r\n'), 407);
	eq(format_http_status('garbage'), 0);
});

test('parse_proc_tcp_port decodes little-endian IPv4 and big-endian port by inode', () => {
	let sample = join('\n', [
		'  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode',
		'   0: 00000000:1ED5 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 12345 1',
		'   1: 0100007F:C350 0100007F:1ED5 01 00000000:00000000 00:00000000 00000000     0        0 98765 1'
	]);
	deep_eq(parse_proc_tcp_port(sample, { '98765': true }, false), { ip: '127.0.0.1', port: 50000 });
	eq(parse_proc_tcp_port(sample, { '55555': true }, false), null);
});

test('parse_dial_log matches rule and fallback dial failures for target source port', () => {
	let logs = join('\n', [
		'daemon.info mihomo: time="2026-12-25T11:00:00+08:00" level=warning msg="[TCP] dial HK-01 (match RULE-SET/youtube) 127.0.0.1:41234 --> www.youtube.com:443 error: i/o timeout"',
		'daemon.info mihomo: time="2026-12-25T11:00:01+08:00" level=warning msg="[TCP] dial JP-02 (match GEOSITE/github) 127.0.0.1:50000 --> github.com:443 error: dial tcp: connection refused"',
		'daemon.info mihomo: time="2026-12-25T11:00:02+08:00" level=warning msg="[TCP] dial DIRECT 127.0.0.1:50001 --> example.com:443 error: network is unreachable"'
	]);
	deep_eq(parse_dial_log(logs, 50000), {
		proxy: 'JP-02',
		rule: 'GEOSITE',
		payload: 'github',
		error: 'dial tcp: connection refused'
	});
	deep_eq(parse_dial_log(logs, 50001), {
		proxy: 'DIRECT',
		rule: null,
		payload: null,
		error: 'network is unreachable'
	});
	eq(parse_dial_log(logs, 59999), null);
});

done('test_probe');
