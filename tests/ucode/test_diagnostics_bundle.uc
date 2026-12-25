'use strict';
// SPDX-License-Identifier: GPL-3.0

import { test, ok, eq, done } from './lib.uc';
import { redact_text, redact_domains, sanitize_uci_lines } from '../../bettbox/files/usr/libexec/bettbox/diagnostics-bundle.uc';

test('redact_text masks URLs, secrets, keys, UUIDs, MACs, and public IPs while keeping private IPs and paths', () => {
	let input = join('\n', [
		'sub=https://airport.example.com/api/v1/client/subscribe?token=abc123',
		'node=vless://11111111-2222-3333-4444-555555555555@203.0.113.42:443?security=reality#HK',
		'wg=wireguard://privkey@203.0.113.42:51820?publickey=pubkey#WG naive=naive+https://u:p@example.com:443#N',
		'secret: my-super-secret-value',
		'password=hello_world_pass',
		'age=AGE-SECRET-KEY-1ABCDEF1234567890 age1qqqqqqqqqqqqqqq',
		'mac=02:42:0a:00:00:fa',
		'wan=203.0.113.42 lan=10.0.0.1 fake=198.18.0.1 cgnat=100.64.1.2 lo=127.0.0.1',
		'v6=2001:db8:1234:5678::1',
		'script=/usr/libexec/bettbox/subscription-normalize.sh'
	]);
	let out = redact_text(input);

	ok(index(out, 'airport.example.com') < 0, 'subscription URL should be redacted');
	ok(index(out, 'https://***') >= 0, 'scheme should remain visible');
	ok(index(out, 'vless://***') >= 0, 'share link should be redacted');
	ok(index(out, 'wireguard://***') >= 0 && index(out, 'privkey') < 0, 'wireguard share link should be redacted');
	ok(index(out, 'naive+https://***') >= 0 && index(out, 'u:p@example.com') < 0, 'naive share link should be redacted');
	ok(index(out, 'my-super-secret-value') < 0, 'secret value should be redacted');
	ok(index(out, 'hello_world_pass') < 0, 'password should be redacted');
	ok(index(out, 'AGE-SECRET-KEY-***') >= 0, 'age secret key redacted');
	ok(index(out, 'age1***') >= 0, 'age public key redacted');
	ok(index(out, '02:42:0a:xx:xx:xx') >= 0, 'MAC last 3 octets masked');
	ok(index(out, '203.0.113.42') < 0 && index(out, '203.0.x.x') >= 0, 'public IPv4 masked');
	ok(index(out, '10.0.0.1') >= 0 && index(out, '198.18.0.1') >= 0 && index(out, '127.0.0.1') >= 0 && index(out, '100.64.1.2') >= 0, 'private/fake/loopback IPs preserved');
	ok(index(out, '2001:db8:...') >= 0 && index(out, '5678::1') < 0, 'global IPv6 masked');
	ok(index(out, '/usr/libexec/bettbox/subscription-normalize.sh') >= 0, 'system script path preserved');
});

test('sanitize_uci_lines redacts sensitive options but retains diagnostic settings', () => {
	let sample = join('\n', [
		"bettbox.config.transparent_mode='tproxy'",
		"bettbox.config.secret='topsecret'",
		"bettbox.home.password='p@ss'",
		"bettbox.home.server_host='home.my-domain.xyz'",
		"bettbox.sub123.url='https://sub.example.com/x'",
		"bettbox.config.tproxy_port='7894'"
	]);
	let out = sanitize_uci_lines(sample);
	ok(index(out, "bettbox.config.transparent_mode='tproxy'") >= 0, 'transparent_mode preserved');
	ok(index(out, "bettbox.config.tproxy_port='7894'") >= 0, 'tproxy_port preserved');
	ok(index(out, "bettbox.config.secret='<redacted>'") >= 0, 'secret redacted');
	ok(index(out, "bettbox.home.password='<redacted>'") >= 0, 'home password redacted');
	ok(index(out, "bettbox.home.server_host='<redacted>'") >= 0, 'server_host redacted');
	ok(index(out, "bettbox.sub123.url='<redacted>'") >= 0, 'sub url redacted');
});

test('redact_domains scrubs configured personal DDNS domains and subdomains', () => {
	let out = redact_domains('cert for home.example-ddns.xyz and sub.example-ddns.xyz ok', ['+.example-ddns.xyz']);
	ok(index(out, 'example-ddns.xyz') < 0, 'personal domain should be scrubbed');
	eq(out, 'cert for <personal-domain> and <personal-domain> ok');
});

done('test_diagnostics_bundle');
