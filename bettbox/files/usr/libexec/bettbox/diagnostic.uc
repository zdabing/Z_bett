#!/usr/bin/ucode
// Private, bounded background diagnostics; rpcd only starts/polls this worker.
import { readfile, popen, writefile } from 'fs';
let dir = ARGV[0];
if (!match(dir ?? '', /^\/tmp\/bettbox-job\.[A-Za-z0-9]+$/)) die('invalid diagnostic workspace');
let request = json(readfile(dir + '/request'));
function q(s) { return sprintf("'%s'", replace('' + s, /'/g, "'\\''")); }
let args = request.args ?? [];
let command;
if (request.kind == 'exit') {
	if (!(args[0] in ['direct', 'proxy'])) die('bad exit mode');
	command = '/usr/libexec/bettbox/network-check.sh exit ' + q(args[0]);
} else if (request.kind == 'connectivity') {
	command = '/usr/libexec/bettbox/network-check.sh connectivity';
} else if (request.kind == 'health') {
	if(length(args)!=1 || type(args[0])!='string' || length(args[0])>253 || !match(args[0],/^[A-Za-z0-9_][A-Za-z0-9._-]*$/))die('invalid health target');
	command='/usr/libexec/bettbox/health-check.sh '+q(args[0]);
} else if (request.kind == 'delay') {
	if(length(args)!=2 || !match(args[0],/^[A-Za-z0-9_.~%\/-]+$/) || !match(args[1],/^[A-Za-z0-9_.~%\/-]+$/))die('bad delay target');
	command='/usr/libexec/bettbox/network-check.sh delay '+q(args[0])+' '+q(args[1]);
} else if (request.kind == 'toolbox') {
	let tool = args[0];
	if (!(tool in ['dns','trace','probe','traffic-stats'])) die('bad diagnostic tool');
	command = '/usr/libexec/bettbox/toolbox.sh ' + q(tool);
	for (let i = 1; i < length(args); i++) {
		command += ' ' + q(args[i]);
	}
} else if (request.kind == 'support-bundle') {
	if (length(args) != 0) die('bad support-bundle args');
	command = '/usr/bin/bettbox diagnostics';
} else if (request.kind == 'service') {
	if(length(args)!=1 || !(args[0] in ['start','stop','restart','apply']))die('bad service action');
	if (args[0] == 'start') {
		let check_running = "ubus -t 2 call service list '{\"name\":\"bettbox\"}' 2>/dev/null | ucode -e 'import { readfile } from \"fs\"; let s=null; try { s=json(readfile(\"/dev/stdin\")); } catch(e) {} exit(s?.bettbox?.instances?.core?.running == true ? 0 : 1);'";
		command = '/etc/init.d/bettbox enable && uci set bettbox.config.enabled=1 && uci commit bettbox && { /etc/init.d/bettbox start; rc=$?; if [ "$rc" != 0 ] && ! (' + check_running + '); then uci set bettbox.config.enabled=0 && uci commit bettbox; fi; exit "$rc"; }';
	} else if (args[0] == 'stop') {
		command = 'uci set bettbox.config.enabled=0 && uci commit bettbox && /etc/init.d/bettbox stop';
	} else if (args[0] == 'restart') {
		command = '/etc/init.d/bettbox enable && /etc/init.d/bettbox restart';
	} else {
		command = '/usr/bin/bettbox apply-service';
	}
} else if(request.kind=='script') {
	if(!(args[0] in ['import','check','update']) || length(args)!=(args[0]=='check'?2:3))die('bad script action');
	command='ucode /usr/libexec/bettbox/script-update.uc';
	for(let arg in args)command+=' '+q(arg);
} else if (request.kind == 'script-dryrun') {
	if (length(args) > 1) die('bad script dryrun args');
	let sid = args[0] ?? '';
	if (length(sid) && !match(sid, /^sub[A-Za-z0-9]+$/)) die('bad script dryrun sid');
	command = 'ucode /usr/libexec/bettbox/script-dryrun.uc ' + q(dir + '/input') + (length(sid) ? (' ' + q(sid)) : '');
} else if (request.kind == 'profile-merge') {
	let m_args = args;
	if (args[0] == '--script') {
		if (length(args) < 2 || type(args[1]) != 'string' || length(args[1]) > 192 || match(args[1], /[\/\r\n]/))
			die('bad profile merge script');
		m_args = [];
		for (let i = 2; i < length(args); i++) push(m_args, args[i]);
	}
	if (!(m_args[0] in ['preview', 'create', 'edit']) || length(m_args) < 5 || length(m_args) > 11)
		die('bad profile merge action');
	command = 'sh /usr/libexec/bettbox/profile-merge.sh ' + join(' ', map(args, q));
} else if (request.kind == 'profile-update') {
	if (length(args) > 1) die('bad profile update action');
	command = length(args) ? '/usr/bin/bettbox update ' + q(args[0]) : '/usr/bin/bettbox update-all';
} else if (request.kind == 'profile-regenerate') {
	if (length(args) != 1) die('bad profile regeneration action');
	command = 'sh /usr/libexec/bettbox/profile-merge.sh refresh ' + q(args[0]) + " ''";
} else if(request.kind=='package' || request.kind=='package-check') {
	if(request.kind=='package-check' && length(args)==0)command='/usr/bin/bettbox package check';
	else if(request.kind=='package' && length(args)==1 && args[0]=='update')command='/usr/bin/bettbox package update';
	else if(request.kind=='package' && length(args)==1 && args[0]=='update-local')command='/usr/bin/bettbox package update-local '+q(dir+'/apk');
	else die('bad package action');
} else if(request.kind=='core' || request.kind=='core-check') {
	let action=request.kind=='core-check'?'check':args[0];
	if((request.kind=='core-check' && length(args)!=0) || (request.kind=='core' && (length(args)!=1 || !(action in ['update','rollback','package']))))die('bad core action');
	command='/usr/bin/bettbox core '+action;
} else if (request.kind == 'warp-register') {
	if (length(args) != 0) die('bad warp action');
	command = 'ucode /usr/libexec/bettbox/node-store.uc warp';
} else if (request.kind == 'node-test') {
	if (length(args) < 1 || length(args) > 2 || type(args[0]) != 'string' || !match(args[0], /^node_[A-Za-z0-9_-]+$/))
		die('invalid node id');
	command = 'ucode /usr/libexec/bettbox/node-store.uc test ' + q(args[0]);
	if (length(args) == 2) {
		if (type(args[1]) != 'string' || length(args[1]) > 256 || match(args[1], /[\r\n]/))
			die('invalid dialer');
		command += ' ' + q(args[1]);
	}
} else die('bad diagnostic kind');
let fd = popen(command + ' 2>&1', 'r');
if (!fd) die('could not start diagnostic');
let output = '', chunk, truncated=false;
while ((chunk=fd.read(4096)) != null && length(chunk)) {
	output += chunk;
	if(length(output)>1048576){output=substr(output,length(output)-1048576);truncated=true;}
}
let code = fd.close();
if(chunk==null)die('could not read worker output');
if(truncated && !(request.kind in ['service','core','package']))die('diagnostic output exceeded 1MB limit');
print(output);
exit(code == 0 ? 0 : 1);
