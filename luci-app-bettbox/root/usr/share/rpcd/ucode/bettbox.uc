// SPDX-License-Identifier: GPL-3.0
//
// rpcd ucode backend for luci-app-bettbox.
// Loaded by rpcd's ucode plugin (rpcd-mod-ucode); exposes the "bettbox"
// ubus object. Shell work is delegated to /usr/bin/bettbox and friends.

'use strict';

import { access, lstat, lsdir, mkdtemp, popen, readfile, rename, rmdir, stat, unlink, writefile } from 'fs';
import { cursor } from 'uci';
import { valid_script_name, valid_script_rev, valid_script_url, script_info, save_script_source, write_script, delete_script, list_script_history, read_script_history, restore_script_history } from '/usr/libexec/bettbox/script-store.uc';

function shellquote(s) {
	return sprintf("'%s'", replace(s, /'/g, "'\\''"));
}

function run_result(cmd) {
	let fd = popen('timeout 55 sh -c ' + shellquote(cmd), 'r');
	let out = '';
	if (!fd)
		return { ok: false, code: 127, text: 'could not execute command' };
	out = fd.read('all') ?? '';
	let code = fd.close();
	return { ok: code == 0, code: code, text: out };
}

function run(cmd) {
	return run_result(cmd).text;
}

function valid_sid(sid) {
	// no {n,m} quantifiers: older ucode regex builds reject them
	return type(sid) == 'string' && length(sid) <= 64 && match(sid, /^[A-Za-z0-9_-]+$/);
}

function valid_path(p) {
	return type(p) == 'string' && length(p) <= 200 && match(p, /^\/[A-Za-z0-9._\/-]+$/);
}

function valid_controller_path(path) {
	return type(path) == 'string' && length(path) <= 2048 && match(path, /^\/[A-Za-z0-9_\/.?=&:%~-]*$/);
}

function api_raw(method, path, body) {
	if (!valid_controller_path(path))
		return { status: 400, body: null, raw: 'bad path' };
	let endpoint = split(path, '?')[0];
	if (method == 'GET' && endpoint in ['/traffic', '/memory', '/logs'])
		return { status: 400, body: null, raw: 'streaming endpoints cannot use RPC; use /connections snapshots' };
	let ctx = cursor();
	let hc = ctx.get('bettbox', 'config', 'external_controller') ?? '127.0.0.1:9097';
	let parts = split(hc, ':');
	let port = parts[length(parts) - 1] ?? '9097';
	let host = substr(hc, 0, length(hc) - length(port) - 1);
	if (host == '0.0.0.0' || host == '*' || !length(host)) host = '127.0.0.1';
	if (host == '[::]') host = '[::1]';
	let secret = ctx.get('bettbox', 'config', 'secret') ?? '';

	let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-api.XXXXXX'));
	if (!match(dir, /^\/tmp\/bettbox-api\.[A-Za-z0-9]+$/))
		return { status: 500, body: null, raw: 'could not create request workspace' };
	let bf = dir + '/body';
	let cf = dir + '/code';
	let rf = dir + '/req';
	// busybox timeout guard: a wedged curl inside rpcd blocks every ubus call
	let cmd = sprintf('timeout %d curl -sS -m %d -o %s -w "%%{http_code}" -X %s -H %s',
		(method == 'GET' ? 7 : 17),
		method == 'GET' ? 5 : 15,
		shellquote(bf), method, shellquote('Authorization: Bearer ' + secret));
	if (body != null && length(body) > 0) {
		if (writefile(rf, body) == null) {
			system('rmdir ' + shellquote(dir));
			return { status: 500, body: null, raw: 'could not stage request body' };
		}
		cmd += sprintf(" -H 'Content-Type: application/json' --data-binary %s", shellquote('@' + rf));
	}
	cmd += sprintf(' %s > %s 2>/dev/null', shellquote('http://' + host + ':' + port + path), shellquote(cf));
	system(cmd);

	let status = int(trim(readfile(cf) ?? '')) ?? 0;
	let raw = readfile(bf) ?? '';
	unlink(rf);
	unlink(cf);
	unlink(bf);
	system('rmdir ' + shellquote(dir));
	let parsed = null;
	try { parsed = json(raw); } catch (e) { parsed = null; }
	return { status: status, body: parsed, raw: (parsed == null) ? raw : null };
}

function profile_node_count(sid, s, file, cache) {
	if (s.merge_members && length(s.merge_members))
		return int(s.merge_proxies) ?? 0;
	let stored = int(s.node_count) ?? 0;
	if (stored > 0)
		return stored;
	let st = access(file) ? stat(file) : null;
	if (!st)
		return 0;
	let sig = sprintf('%s:%s', st.mtime ?? 0, st.size ?? 0);
	let hit = cache.data[sid];
	if (type(hit) == 'object' && hit.sig == sig && type(hit.count) == 'int')
		return hit.count;
	let count = 0;
	let res = run_result('timeout 4 yq -r ' + shellquote('(.proxies // []) | length') + ' ' + shellquote(file));
	if (res.ok) {
		let parsed = int(trim(res.text));
		if (parsed != null && parsed >= 0)
			count = parsed;
	}
	cache.data[sid] = { sig: sig, count: count };
	cache.dirty = true;
	return count;
}

function profile_list() {
	let profiles = [];
	let cache_path = '/tmp/bettbox-nodecount.json';
	let cache_data = {};
	try {
		let parsed = json(readfile(cache_path));
		if (type(parsed) == 'object') cache_data = parsed;
	} catch (e) {}
	let cache = { data: cache_data, dirty: false };
	cursor().foreach('bettbox', 'subscription', (s) => {
		let sid = s['.name'];
		let file = '/etc/bettbox/profiles/' + sid + '.yaml';
		push(profiles, {
			id: sid,
			label: s.label ?? sid,
			url: s.url ?? '',
			merge_members: s.merge_members ? split(s.merge_members, ' ') : [],
			merge_prefix: s.merge_prefix ?? '',
			merge_proxies: int(s.merge_proxies) ?? 0,
			merge_groups: int(s.merge_groups) ?? 0,
			node_count: profile_node_count(sid, s, file, cache),
			auto_update: (s.auto_update == '1'),
			update_interval: int(s.update_interval) ?? 1440,
			use_script: (s.use_script == '1'),
			use_managed: (s.use_managed == '1'),
			managed_routing: s.managed_routing ?? '{}',
			managed_options: s.managed_options ?? '{}',
			user_agent: s.user_agent ?? '',
			download_mode: s.download_mode ?? 'auto',
			skip_cert_verify: (s.skip_cert_verify == '1'),
			script: s.script ?? '',
			age_identity: s.age_identity ?? '',
			custom_options: s.custom_options ?? '{}',
			override_rules: s.override_rules ?? '',
			last_update: int(s.last_update) ?? 0,
			sub_upload: int(s.sub_upload) ?? 0,
			sub_download: int(s.sub_download) ?? 0,
			sub_total: int(s.sub_total) ?? 0,
			sub_expire: int(s.sub_expire) ?? 0,
			sub_metered: (s.sub_metered == '1'),
			file: access(file) ? file : null
		});
	});
	if (cache.dirty) {
		try { writefile(cache_path, sprintf('%J', cache.data)); } catch (e) {}
	}
	return profiles;
}

function status_obj() {
	let ctx = cursor();
	let service = null;
	let service_result = run_result('ubus -t 2 call service list ' + shellquote('{"name":"bettbox"}'));
	try { if (service_result.ok) service = json(service_result.text); } catch (e) {}
	let pid=service?.bettbox?.instances?.core?.pid, rss=null;
	let runtime=stat('/var/run/bettbox/config.yaml');
	let stamp=sprintf('%s:%s:%s',runtime?.mtime??0,runtime?.size??0,runtime?.ino??0), health=null, wd_state=null;
	try { health=json(readfile('/var/run/bettbox/health.json')); } catch(e) {}
	try { let w=json(readfile('/var/run/bettbox/watchdog-state.json')); if (type(w) == 'object' && type(w.state) == 'string') wd_state = w; } catch(e) {}
	if(health?.pid!=pid || health?.config_stamp!=stamp || type(health?.checked_at)!='int' || health.checked_at>time() || time()-health.checked_at>600)health=null;
	if(type(pid)=='int' && pid>0){let m=match(readfile('/proc/'+pid+'/status')??'',/VmRSS:\s+([0-9]+) kB/);if(m)rss=int(m[1])*1024;}
	/* instant by design: no internal curl here — views read live core state
	   straight from the external-controller (bettbox.core module) */
	return {
		enabled: (ctx.get('bettbox', 'config', 'enabled') == '1'),
		running: service?.bettbox?.instances?.core?.running == true,
		service_known: type(service) == 'object' && service.error == null,
		secret: ctx.get('bettbox', 'config', 'secret') ?? '',
		core: null,
		memory_rss: rss,
		pid: pid,
		config_stamp: stamp,
		health: health,
		watchdog_state: wd_state,
		mode: ctx.get('bettbox', 'config', 'mode') ?? 'rule',
		profile: ctx.get('bettbox', 'config', 'profile') ?? '',
		controller: ctx.get('bettbox', 'config', 'external_controller') ?? '127.0.0.1:9097',
		allow_lan: ctx.get('bettbox', 'config', 'allow_lan') == '1',
		transparent_mode: ctx.get('bettbox', 'config', 'transparent_mode') ?? 'tun',
		external_ui: (ctx.get('bettbox', 'config', 'external_ui') == '1') && access('/usr/share/bettbox/ui/index.html'),
		mixed_port: int(ctx.get('bettbox', 'config', 'mixed_port')) ?? 7893
	};
}

function network_info() {
	let lan = {}, wan = {};
	try { lan = json(run('ubus -t 2 call network.interface.lan status')); } catch(e) {}
	try { wan = json(run('ubus -t 2 call network.interface.wan status')); } catch(e) {}
	let ctx=cursor(), gateway='';
	for (let route in (wan.route ?? [])) if(route.target=='0.0.0.0') gateway=route.nexthop ?? '';
	return { lan: { address: lan['ipv4-address']?.[0]?.address ?? '', prefix: lan['ipv4-address']?.[0]?.mask ?? 24, device: lan.l3_device ?? '', ipv6: lan['ipv6-prefix-assignment']?.[0]?.['local-address']?.address ?? '' }, wan: { up: wan.up == true, device: wan.l3_device ?? '', address: wan['ipv4-address']?.[0]?.address ?? '', gateway: gateway, dns: wan['dns-server'] ?? [] }, mixed_port: int(ctx.get('bettbox','config','mixed_port')) ?? 0, allow_lan: ctx.get('bettbox','config','allow_lan')=='1', stack: ctx.get('bettbox','tun','stack') ?? 'mips' };
}

function valid_job(id) { return type(id)=='string' && match(id,/^bettbox-job\.[A-Za-z0-9]+$/); }
const APK_UPLOAD_FILES=['0.apk','1.apk','metadata-0.json','metadata-1.json'];
function remove_apk_upload(dir) {
	for(let file in APK_UPLOAD_FILES)unlink(dir+'/'+file);
	rmdir(dir);
}
function create_job(kind, args, upload, input_content) {
	let service = kind == 'service' || kind == 'core' || kind == 'package', active=0;
	for(let entry in (lsdir('/tmp') ?? [])){
		let name=type(entry)=='string'?entry:entry?.name;
		if(!valid_job(name))continue;
		let dir='/tmp/'+name, st=stat(dir);
		if(!st)continue;
		if(time()-st.mtime>3600){for(let file in ['request','output','code','input','worker.uc','runner.sh'])unlink(dir+'/'+file);remove_apk_upload(dir+'/apk');rmdir(dir);}
		else if(!access(dir+'/code') && time()-st.mtime<180){
			let old=null;
			try { old=json(readfile(dir+'/request')); } catch(e) {}
			if(old?.kind!='service' && old?.kind!='core' && old?.kind!='package')active++;
		}
	}
	if(!service && active>=3)return {ok:false,error:'已有三个诊断任务运行，请稍候'};
	let dir=trim(run('umask 077; mktemp -d /tmp/bettbox-job.XXXXXX'));
	let id=split(dir,'/')[2];
	if(!valid_job(id))return {ok:false,error:'could not create diagnostic workspace'};
	if(writefile(dir+'/request',sprintf('%J',{kind:kind,args:args}))==null)return {ok:false,error:'could not save diagnostic request'};
	if(input_content!=null && writefile(dir+'/input',input_content)==null)return {ok:false,error:'could not save job input'};
	if(service && writefile('/var/run/bettbox-service.lock/job',id)==null)return {ok:false,error:'could not save service job'};
	// Release admission when the worker actually finishes, even if its page was
	// closed. A completed job must not leave the watchdog disabled indefinitely.
	let unlock=service?'if [ "$(cat /var/run/bettbox-service.lock/job 2>/dev/null)" = '+shellquote(id)+' ]; then rm -f /var/run/bettbox-service.lock/job; rmdir /var/run/bettbox-service.lock 2>/dev/null || true; fi':'';
	let subscription = kind in ['profile-merge', 'profile-update', 'profile-regenerate'];
	let limit=kind=='package'?2400:kind=='core' || kind=='profile-update'?1200:service || subscription?600:kind=='warp-register'?60:kind=='script-dryrun'?45:kind=='node-test'?30:160;
	if(kind=='package'){
		let worker=readfile('/usr/libexec/bettbox/diagnostic.uc');
		let cleanup='';
		if(upload){
			cleanup='rm -f';
			for(let file in APK_UPLOAD_FILES)cleanup+=' '+shellquote(dir+'/apk/'+file);
			cleanup+='\nrmdir '+shellquote(dir+'/apk')+' 2>/dev/null || true\n';
		}
		let script='#!/bin/sh\numask 077\ntimeout 2400 ucode '+shellquote(dir+'/worker.uc')+' '+shellquote(dir)+' > '+shellquote(dir+'/output')+' 2>&1\nrc=$?\n'+cleanup+'printf "%s\\n" "$rc" > '+shellquote(dir+'/code')+'\n'+unlock+'\nexit "$rc"\n';
		if(!worker||writefile(dir+'/worker.uc',worker)==null||writefile(dir+'/runner.sh',script)==null)return {ok:false,error:'无法保存独立更新任务'};
		if(upload && !rename(upload,dir+'/apk'))return {ok:false,error:'无法接收上传的 APK'};
		let definition={name:'bettbox-package-update',instances:{worker:{command:['/bin/sh',dir+'/runner.sh'],stdout:false,stderr:false}}};
		if(system('ubus -t 5 call service set '+shellquote(sprintf('%J',definition))+' >/dev/null 2>&1')!=0){
			if(upload)remove_apk_upload(dir+'/apk');
			return {ok:false,error:'无法启动独立 APK 更新任务'};
		}
		return {ok:true,id:id,timeout_ms:2430000,reconnect:true};
	}
	// A diagnostic file-size limit must not be inherited by config/Geo/node writers.
	let filelimit=service || subscription || kind=='warp-register' || kind=='script-dryrun' ? '' : 'ulimit -f 2048; ';
	let cmd='(umask 077; '+filelimit+'timeout '+limit+' ucode /usr/libexec/bettbox/diagnostic.uc '+shellquote(dir)+' > '+shellquote(dir+'/output')+' 2>&1; echo $? > '+shellquote(dir+'/code')+'; '+(unlock||':')+') </dev/null >/dev/null 2>&1 &';
	if(system(cmd)!=0)return {ok:false,error:'could not start diagnostic'};
	return {ok:true,id:id,timeout_ms:(limit+30)*1000};
}

// Called ONLY by write-authorized apply/service_action/core_update RPCs. The
// read-only diagnostic_start allowlist rejects service and core mutations.
function service_job(action, upload) {
	let lock='/var/run/bettbox-service.lock', old=trim(readfile(lock+'/job')??''), st=stat(lock);
	let ttl=650, oldRequest=null;
	try { oldRequest=json(readfile('/tmp/'+old+'/request')); } catch(e) {}
	if(oldRequest?.kind=='core')ttl=1250;
	if(oldRequest?.kind=='package')ttl=2450;
	if(st && ((valid_job(old) && access('/tmp/'+old+'/code')) || time()-st.mtime>ttl)){
		unlink(lock+'/job'); system('rmdir '+shellquote(lock)+' 2>/dev/null');
	}
	if(system('umask 077; mkdir '+shellquote(lock)+' 2>/dev/null')!=0)
		return {ok:false,error:'服务正在切换，请稍后重试'};
	let core=action in ['core-update','core-rollback','core-package'];
	let result=create_job(action=='package-update'?'package':core?'core':'service',[action=='package-update'?(upload?'update-local':'update'):core?substr(action,5):action],upload);
	if(!result.ok){unlink(lock+'/job');system('rmdir '+shellquote(lock)+' 2>/dev/null');}
	return result;
}

function package_upload(request) {
	let action=request.args.action, dir=request.args.directory;
	if(action=='prepare'){
		for(let name in (lsdir('/var/run')??[])){
			if(!match(name,/^bettbox-ui-apk\.[A-Za-z0-9]+$/))continue;
			let old='/var/run/'+name, info=lstat(old);
			if(info?.type=='directory' && time()-info.mtime>1800)remove_apk_upload(old);
		}
		let total=request.args.size;
		let free=int(trim(run("df -Pk /var/run | tail -n 1 | awk '{print $4}'")))*1024;
		if(type(total)!='int'||total<=0||total>268435456||free<total+16777216)return {ok:false,error:'APK 文件大小无效或临时空间不足'};
		dir=mkdtemp('/var/run/bettbox-ui-apk.XXXXXX');
		return dir?{ok:true,directory:dir}:{ok:false,error:'无法创建 APK 上传目录'};
	}
	if(!match(dir??'',/^\/var\/run\/bettbox-ui-apk\.[A-Za-z0-9]+$/))return {ok:false,error:'无效的 APK 上传目录'};
	if(action=='remove'){
		if(lstat(dir)?.type=='directory')remove_apk_upload(dir);
		return {ok:true};
	}
	if(action!='install'||lstat(dir)?.type!='directory')return {ok:false,error:'APK 上传已过期，请重新选择文件'};
	for(let name in ['0.apk','1.apk']){
		let file=lstat(dir+'/'+name);
		if(file?.type!='file'||file.size<=0||file.size>134217728)return {ok:false,error:'请完整上传两个有效的 APK 文件'};
	}
	return service_job('package-update',dir);
}

function diagnostic_start(request) {
	let kind=request.args.kind, args=null;
	if (!(kind in ['exit','connectivity','delay','toolbox','health','support-bundle'])) return {ok:false,error:'invalid diagnostic kind'};
	try { args=json(request.args.args_json); } catch(e) {}
	if(type(args)!='array'||length(args)>8) return {ok:false,error:'invalid diagnostic arguments'};
	for(let arg in args) if(type(arg)!='string'||length(arg)>65536) return {ok:false,error:'invalid diagnostic argument'};
	if(kind=='exit' && !(args[0] in ['direct','proxy'])) return {ok:false,error:'invalid exit mode'};
	if(kind=='toolbox' && !(args[0] in ['dns','trace','probe','traffic-stats'])) return {ok:false,error:'invalid tool'};
	if(kind=='support-bundle' && length(args)!=0) return {ok:false,error:'invalid support-bundle arguments'};
	if(kind=='health' && (length(args)!=1 || type(args[0])!='string' || length(args[0])>253 || !match(args[0],/^[A-Za-z0-9_][A-Za-z0-9._-]*$/)))return {ok:false,error:'invalid health target'};
	return create_job(kind,args);
}

function resource_info() {
	let files=[];
	for(let item in [{name:'GeoSite',files:['geosite.dat']},{name:'GeoIP / MMDB',files:['geoip.metadb','country.mmdb']},{name:'GeoIP DAT',files:['geoip.dat']},{name:'ASN',files:['ASN.mmdb']}]){
		let found=null, matched=item.files[0];
		for(let f in item.files){
			for(let path in ['/etc/bettbox/'+f,'/etc/bettbox/geo/'+f]){let st=stat(path);if(st){found={path:path,size:st.size,modified:st.mtime};matched=f;break;}}
			if(found)break;
		}
		push(files,{name:item.name,file:matched,installed:found!=null,info:found});
	}
	return {files:files,dashboard:access('/usr/share/bettbox/ui/index.html')};
}

return {
	bettbox: {
		package_info: {call:function(){
			let result=run_result('/usr/bin/bettbox package status');if(!result.ok)return result;
			try {return json(result.text);}catch(e){return {ok:false,error:'无法读取 APK 版本信息'};}
		}},
		package_check: {call:function(){return create_job('package-check',[]);}},
		package_update: {call:function(){return service_job('package-update');}},
		package_upload: {args:{action:'',directory:'',size:0},call:package_upload},
		core_info: {call:function(){
			let result=run_result('/usr/bin/bettbox core status');
			if(!result.ok)return result;
			try { return json(result.text); } catch(e) {return {ok:false,error:'无法读取核心信息'};}
		}},
		core_check: {call:function(){return create_job('core-check',[]);}},
		core_update: {args:{action:''},call:function(request){
			let action=request.args.action;
			if(!(action in ['update','rollback','package']))return {ok:false,error:'invalid core action'};
			return service_job('core-'+action);
		}},
		get_network: {call:function(){return network_info();}},
		get_resources: {call:function(){return resource_info();}},
		managed_catalog: {
			call: function() {
				try {
					let catalog = json(readfile('/usr/libexec/bettbox/managed-routing.json'));
					let options = run_result('/usr/bin/bettbox-forge options --script /usr/libexec/bettbox/managed-routing.js 2>/dev/null');
					if (!options.ok) return { ok: false, error: '无法读取内置托管脚本开关' };
					return { ok: true, catalog: catalog, options: json(options.text).options };
				} catch (e) {
					return { ok: false, error: '无法读取内置分流目录' };
				}
			}
		},
		backup_file: {args:{action:'',file:''},call:function(request){
			if(request.args.action=='prepare'){let file=trim(run('umask 077; mktemp /tmp/bettbox-ui-backup.XXXXXX'));if(!match(file,/^\/tmp\/bettbox-ui-backup\.[A-Za-z0-9]+$/))return {ok:false,error:'could not create backup workspace'};return {ok:true,file:file};}
			if(request.args.action=='remove'&&match(request.args.file??'',/^\/tmp\/bettbox-ui-backup\.[A-Za-z0-9]+$/)){unlink(request.args.file);return {ok:true};}
			return {ok:false,error:'invalid backup workspace'};
		}},
		diagnostic_start: {args:{kind:'',args_json:'[]'},call:diagnostic_start},
		diagnostic_status: {
			args:{id:''},call:function(request){
				let id=request.args.id;if(!valid_job(id))return {error:'invalid job id'};
				let dir='/tmp/'+id;if(!access(dir+'/request'))return {error:'任务不存在或已过期'};
				let code=access(dir+'/code')?int(trim(readfile(dir+'/code')??'')):null;
				return {done:code!=null,ok:code==0,code:code,text:readfile(dir+'/output')??''};
			}
		},
		get_status: {
			call: function() {
				return status_obj();
			}
		},
		get_profiles: {
			call: function() {
				return { profiles: profile_list() };
			}
		},
		add_profile: {
			args: { url: '', label: '' },
			call: function(request) {
				let url = request.args.url ?? '';
				if (!(match(url, /^(https?|file):\/\/[A-Za-z0-9._~:\/?#@!$&()*+,;=%-]+$/)))
					return { error: 'bad url' };
				let label = request.args.label ?? '';
				let out = run('/usr/bin/bettbox add ' + shellquote(url) + ' ' + shellquote(label) + ' 2>&1');
				// sid is echoed on the last line only on success
				let lines = split(trim(out), '\n');
				let sid = trim(lines[length(lines) - 1] ?? '');
				if (match(sid, /^sub[A-Za-z0-9]+$/))
					return { ok: true, sid: sid, text: out };
				return { ok: false, text: out };
			}
		},
		import_profile: {
			args: { content: '', label: '' },
			call: function(request) {
				let content = request.args.content, label = request.args.label ?? '';
				if (type(content) != 'string' || !length(trim(content)) || length(content) > 1048576)
					return { ok: false, error: '导入内容为空或超过 1 MiB 上限' };
				if (type(label) != 'string' || length(label) > 256)
					return { ok: false, error: '订阅名称过长' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-import.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-import\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建导入工作区' };
				let result = { ok: false, text: '无法写入导入内容' };
				if (writefile(dir + '/input', content))
					result = run_result('/usr/bin/bettbox import ' + shellquote(dir + '/input') + ' ' + shellquote(label) + ' 2>&1');
				unlink(dir + '/input');
				system('rmdir ' + shellquote(dir));
				let lines = split(trim(result.text), '\n');
				let sid = trim(lines[length(lines) - 1] ?? '');
				if (result.ok && match(sid, /^sub[A-Za-z0-9]+$/))
					return { ok: true, sid: sid };
				return { ok: false, text: result.text };
			}
		},
		update_profile: {
			args: { sid: '', all: '0', background: '0', regenerate: '0' },
			call: function(request) {
				let all = (request.args.all == '1');
				if (!all && !valid_sid(request.args.sid))
					return { error: 'invalid sid' };
				if (!all && request.args.regenerate == '1')
					return create_job('profile-regenerate', [request.args.sid]);
				if (request.args.background == '1')
					return create_job('profile-update', all ? [] : [request.args.sid]);
				let cmd = all ? '/usr/bin/bettbox update-all' : '/usr/bin/bettbox update ' + shellquote(request.args.sid);
				return run_result(cmd + ' 2>&1');
			}
		},
		merge_profile: {
			args: { action: '', sid: '', label: '', members: '[]', script: '' },
			call: function(request) {
				let action = request.args.action, sid = request.args.sid, label = request.args.label, members;
				if (!(action in ['preview', 'create', 'edit']) || (sid && !valid_sid(sid)) || (action == 'edit' && !sid) ||
				    length(label) > 256 || length(request.args.members) > 1024)
					return { ok: false, error: '无效的合并请求' };
				let script = request.args.script;
				if (script != null) {
					if (type(script) != 'string')
						return { ok: false, error: '无效的脚本参数' };
					if (length(script) > 0) {
						if (!valid_script_name(script) || !access('/etc/bettbox/scripts/' + script + '.js'))
							return { ok: false, error: '所选覆写脚本不存在' };
					}
				}
				try { members = json(request.args.members); } catch(e) {}
				if (type(members) != 'array' || length(members) < 2 || length(members) > 8)
					return { ok: false, error: '请选择 2 至 8 份订阅' };
				for (let sid in members)
					if (!valid_sid(sid)) return { ok: false, error: '无效的成员订阅' };
				let job_args = script != null
					? ['--script', script, action, action == 'create' ? 'new' : sid || 'new', label, ...members]
					: [action, action == 'create' ? 'new' : sid || 'new', label, ...members];
				return create_job('profile-merge', job_args);
			}
		},
		del_profile: {
			args: { sid: '' },
			call: function(request) {
				if (!valid_sid(request.args.sid))
					return { error: 'invalid sid' };
				let ctx = cursor();
				let used = false;
				ctx.foreach('bettbox', 'subscription', s => {
					if (request.args.sid in split(s.merge_members ?? '', ' ')) used = true;
				});
				if (used) return { ok: false, error: '该订阅仍被合并订阅使用' };
				if (ctx.get('bettbox', 'config', 'profile') == request.args.sid)
					return { ok: false, error: 'select another profile before deleting the active profile' };
				ctx.delete('bettbox', request.args.sid);
				ctx.commit('bettbox');
				unlink('/etc/bettbox/profiles/' + request.args.sid + '.yaml');
				return { ok: true };
			}
		},
		get_scripts: {
			call: function() {
				let scripts = [];
				if (access('/etc/bettbox/scripts')) {
					// ucode builds differ: lsdir may return strings or {name,...} objects
					for (let ent in lsdir('/etc/bettbox/scripts')) {
						let name = (type(ent) == 'string') ? ent : ent?.name;
						if (name && match(name, /\.js$/)) {
							let info = script_info(substr(name, 0, length(name) - 3));
							if (info != null) push(scripts, info);
						}
					}
				}
				return { scripts: scripts };
			}
		},
		get_script: {
			args: { name: '' },
			call: function(request) {
				if (!valid_script_name(request.args.name))
					return { error: 'invalid name' };
				let path = '/etc/bettbox/scripts/' + request.args.name + '.js';
				if (!access(path))
					return { error: 'not found' };
				return { name: request.args.name, content: readfile(path) ?? '' };
			}
		},
		save_script: {
			args: { name: '', content: '', create_only: '0' },
			call: function(request) {
				if (!valid_script_name(request.args.name))
					return { error: 'invalid name' };
				try {
					let info = write_script(request.args.name, request.args.content, null, request.args.create_only == '1');
					return { ok: true, script: info };
				} catch (e) { return { ok: false, error: '' + e }; }
			}
		},
		del_script: {
			args: { name: '' },
			call: function(request) {
				if (!valid_script_name(request.args.name))
					return { error: 'invalid name' };
				let used = false;
				cursor().foreach('bettbox', 'subscription', (s) => { if (s.use_script == '1' && s.script == request.args.name) used = true; });
				if (used) return { ok: false, error: '脚本仍被订阅使用，请先修改关联' };
				try { delete_script(request.args.name); return { ok: true }; }
				catch (e) { return { ok: false, error: '' + e }; }
			}
		},
		script_options: {
			args: { name: '' },
			call: function(request) {
				if (!valid_script_name(request.args.name))
					return { error: 'invalid name' };
				let path = '/etc/bettbox/scripts/' + request.args.name + '.js';
				if (!access(path))
					return { error: 'not found' };
				if (!access('/usr/bin/bettbox-forge'))
					return { error: 'bettbox-forge not installed' };
				let out = run('/usr/bin/bettbox-forge options --script ' + shellquote(path) + ' 2>/dev/null');
				if (!length(out))
					return { error: 'options extraction failed' };
				try {
					return { ok: true, options: json(out) };
				} catch (e) {
					return { error: 'options parse failed' };
				}
			}
		},
		script_dry_run: {
			args: { content: '', sid: '' },
			call: function(request) {
				let content = request.args.content ?? '', sid = request.args.sid ?? '';
				if (type(content) != 'string' || !length(trim(content)) || length(content) > 524288)
					return { ok: false, error: '脚本内容必须为 1 B 至 512 KB' };
				if (length(sid) && !valid_sid(sid))
					return { ok: false, error: '无效的订阅 ID' };
				return create_job('script-dryrun', length(sid) ? [sid] : [], null, content);
			}
		},
		script_history: {
			args: { name: '', rev: '' },
			call: function(request) {
				if (!valid_script_name(request.args.name))
					return { ok: false, error: '脚本名称无效' };
				try {
					let rev = request.args.rev ?? '';
					if (length(rev)) {
						if (!valid_script_rev(rev)) return { ok: false, error: '无效的历史版本标识' };
						return { ok: true, entry: read_script_history(request.args.name, rev) };
					}
					return { ok: true, history: list_script_history(request.args.name) };
				} catch (e) {
					return { ok: false, error: '' + e };
				}
			}
		},
		script_restore: {
			args: { name: '', rev: '' },
			call: function(request) {
				if (!valid_script_name(request.args.name) || !valid_script_rev(request.args.rev))
					return { ok: false, error: '无效的脚本名称或版本标识' };
				try {
					let info = restore_script_history(request.args.name, request.args.rev);
					return { ok: true, script: info };
				} catch (e) {
					return { ok: false, error: '' + e };
				}
			}
		},
		api_proxy: {
			args: { method: 'GET', path: '/', body: '' },
			call: function(request) {
				let method = uc(request.args.method ?? 'GET');
				if (!(method in ['GET', 'PUT', 'PATCH', 'POST', 'DELETE']))
					return { error: 'bad method' };
				let res = api_raw(method, request.args.path ?? '/', request.args.body);
				return { status: res.status, data: res.body, raw: res.raw };
			}
		},
		apply: {
			call: function() {
				return service_job('apply');
			}
		},
		service_action: {
			args: { action: '' },
			call: function(request) {
				let action = request.args.action;
				if (!(action in ['start', 'stop', 'restart', 'enable', 'disable']))
					return { error: 'bad action' };
				if (action in ['start','stop','restart'])return service_job(action);
				let cmd = '/etc/init.d/bettbox ' + action;
				if (action == 'start' || action == 'restart')
					cmd = '/etc/init.d/bettbox enable && ' + cmd;
				return run_result(cmd + ' 2>&1');
			}
		},
		dashboard: {
			args: { action: 'install' },
			call: function(request) {
				let action = request.args.action;
				if (!(action in ['install', 'remove']))
					return { error: 'bad action' };
				return run_result('/usr/libexec/bettbox/dashboard.sh ' + action + ' 2>&1');
			}
		},
		geo_update: {
			call: function() {
				let res = api_raw('POST', '/configs/geo', '');
				return { ok: res.status >= 200 && res.status < 300,
					text: res.status >= 200 && res.status < 300 ? 'Geo resources updated' :
						'Geo update failed; check core logs', status: res.status };
			}
		},
		get_logs: {
			call: function() {
				return { text: run("logread | grep -E 'bettbox|mihomo' | grep -Ev 'crond(\\[[0-9]+\\])?: USER .* cmd /usr/bin/bettbox (subscription )?cron([[:space:]]|$)' | tail -n 300") };
			}
		},
		set_script_source: {
			args: { name: '', url: '' },
			call: function(request) {
				try { return { ok: true, script: save_script_source(request.args.name, request.args.url) }; }
				catch (e) { return { ok: false, error: '' + e }; }
			}
		},
		script_check: {
			args: { name: '' },
			call: function(request) {
				if (!valid_script_name(request.args.name)) return { ok: false, error: '脚本名称无效' };
				return create_job('script', ['check', request.args.name]);
			}
		},
		script_update: {
			args: { name: '', token: '' },
			call: function(request) {
				if (!valid_script_name(request.args.name) || !match(request.args.token ?? '', /^bettbox-script\.[A-Za-z0-9]+$/)) return { ok: false, error: '更新预览无效' };
				return create_job('script', ['update', request.args.name, request.args.token]);
			}
		},
		import_script_url: {
			args: { url: '', name: '' },
			call: function(request) {
				let url = request.args.url ?? '', name = request.args.name ?? '';
				if (!valid_script_url(url)) return { ok: false, error: '脚本链接无效' };
				if (!length(name)) name = replace(replace(replace(url, /^.*\//, ''), /[?#].*$/, ''), /\.js$/i, '');
				if (!valid_script_name(name)) return { ok: false, error: '脚本名称无效' };
				return create_job('script', ['import', name, url]);
			}
		},
		backup_call: {
			args: { action: '', file: '' },
			call: function(request) {
				let action = request.args.action;
				if (!(action in ['create', 'restore', 'push', 'pull', 'list']))
					return { error: 'bad action' };
				let f = request.args.file ?? '';
				if ((action == 'create' || action == 'restore') && !valid_path(f))
					return { error: 'invalid file path' };
				let cmd = '/usr/libexec/bettbox/backup.sh ' + action + ((f && (action == 'create' || action == 'restore')) ? ' ' + shellquote(f) : '');
				let res = run_result(cmd + ' 2>&1');
				if (action == 'restore') {
					let lines = split(trim(res.text ?? ''), '\n');
					if (length(lines) > 0) {
						try {
							let report = json(lines[length(lines) - 1]);
							if (type(report) == 'object')
								res.report = report;
						} catch (e) {}
					}
				}
				return res;
			}
		},
		get_nodes: {
			call: function() {
				let res = run_result('ucode /usr/libexec/bettbox/node-store.uc list');
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '无法读取节点库' };
			}
		},
		import_nodes: {
			args: { content: '' },
			call: function(request) {
				let content = request.args.content;
				if (type(content) != 'string' || !length(trim(content)) || length(content) > 524288)
					return { ok: false, error: '导入内容为空或超过 512 KiB 上限' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-nodes.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-nodes\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建节点导入工作区' };
				let res = { ok: false, text: '无法写入导入内容' };
				if (writefile(dir + '/input', content) != null)
					res = run_result('ucode /usr/libexec/bettbox/node-store.uc import ' + shellquote(dir + '/input'));
				unlink(dir + '/input');
				system('rmdir ' + shellquote(dir));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '节点导入失败' };
			}
		},
		save_node: {
			args: { node_json: '' },
			call: function(request) {
				let payload = request.args.node_json;
				if (type(payload) != 'string' || !length(trim(payload)) || length(payload) > 65536)
					return { ok: false, error: '节点配置大小无效' };
				let obj = null;
				try { obj = json(payload); } catch (e) { obj = null; }
				if (type(obj) != 'object' || !match(obj.id ?? '', /^node_[A-Za-z0-9_-]+$/))
					return { ok: false, error: '无效的节点配置格式' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-nodes.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-nodes\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建节点保存工作区' };
				let res = { ok: false, text: '无法写入节点数据' };
				if (writefile(dir + '/node.json', payload) != null)
					res = run_result('ucode /usr/libexec/bettbox/node-store.uc save ' + shellquote(dir + '/node.json'));
				unlink(dir + '/node.json');
				system('rmdir ' + shellquote(dir));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '保存节点失败' };
			}
		},
		del_node: {
			args: { id: '' },
			call: function(request) {
				let id = request.args.id ?? '';
				if (!match(id, /^node_[A-Za-z0-9_-]+$/))
					return { ok: false, error: '无效的节点 ID' };
				let res = run_result('ucode /usr/libexec/bettbox/node-store.uc delete ' + shellquote(id));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '删除节点失败' };
			}
		},
		del_nodes: {
			args: { ids_json: '' },
			call: function(request) {
				let payload = request.args.ids_json;
				if (type(payload) != 'string' || length(payload) > 32768)
					return { ok: false, error: '批量删除参数无效' };
				let ids = null;
				try { ids = json(payload); } catch (e) { ids = null; }
				if (type(ids) != 'array' || length(ids) == 0 || length(ids) > 512)
					return { ok: false, error: '批量删除列表必须为 1 至 512 项数组' };
				for (let id in ids)
					if (!match(id ?? '', /^node_[A-Za-z0-9_-]+$/))
						return { ok: false, error: '批量删除列表包含无效 ID' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-nodes.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-nodes\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建批量删除工作区' };
				let res = { ok: false, text: '无法写入批量删除数据' };
				if (writefile(dir + '/ids.json', payload) != null)
					res = run_result('ucode /usr/libexec/bettbox/node-store.uc delete-batch ' + shellquote(dir + '/ids.json'));
				unlink(dir + '/ids.json');
				system('rmdir ' + shellquote(dir));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '批量删除节点失败' };
			}
		},
		reorder_nodes: {
			args: { ids_json: '' },
			call: function(request) {
				let payload = request.args.ids_json;
				if (type(payload) != 'string' || length(payload) > 16384)
					return { ok: false, error: '排序参数无效' };
				let ids = null;
				try { ids = json(payload); } catch (e) { ids = null; }
				if (type(ids) != 'array')
					return { ok: false, error: '排序列表必须为数组' };
				for (let id in ids)
					if (!match(id ?? '', /^node_[A-Za-z0-9_-]+$/))
						return { ok: false, error: '排序列表包含无效 ID' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-nodes.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-nodes\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建排序工作区' };
				let res = { ok: false, text: '无法写入排序数据' };
				if (writefile(dir + '/ids.json', payload) != null)
					res = run_result('ucode /usr/libexec/bettbox/node-store.uc reorder ' + shellquote(dir + '/ids.json'));
				unlink(dir + '/ids.json');
				system('rmdir ' + shellquote(dir));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '排序节点失败' };
			}
		},
		register_warp: {
			call: function() {
				return create_job('warp-register', []);
			}
		},
		test_node: {
			args: { id: '', dialer: '' },
			call: function(request) {
				let id = request.args.id ?? '';
				if (!match(id, /^node_[A-Za-z0-9_-]+$/))
					return { ok: false, error: '无效的节点 ID' };
				let dialer = request.args.dialer;
				if (dialer != null && (type(dialer) != 'string' || length(dialer) > 256 || match(dialer, /[\r\n]/)))
					return { ok: false, error: '无效的前置代理名称' };
				return create_job('node-test', dialer != null ? [id, dialer] : [id]);
			}
		},
		home_info: {
			call: function() {
				let res = run_result('ucode /usr/libexec/bettbox/home.uc status');
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '无法读取内网回家状态' };
			}
		},
		home_save: {
			args: { config_json: '' },
			call: function(request) {
				let payload = request.args.config_json;
				if (type(payload) != 'string' || !length(trim(payload)) || length(payload) > 32768)
					return { ok: false, error: '配置大小无效' };
				let obj = null;
				try { obj = json(payload); } catch (e) { obj = null; }
				if (type(obj) != 'object')
					return { ok: false, error: '无效的配置格式' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-home.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-home\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建配置工作区' };
				let res = { ok: false, text: '无法写入配置文件' };
				if (writefile(dir + '/config.json', payload) != null)
					res = run_result('ucode /usr/libexec/bettbox/home.uc save ' + shellquote(dir + '/config.json'));
				unlink(dir + '/config.json');
				system('rmdir ' + shellquote(dir));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '保存内网回家配置失败' };
			}
		},
		home_action: {
			args: { action: '' },
			call: function(request) {
				let action = request.args.action ?? '';
				if (!(action in ['start', 'stop', 'restart']))
					return { ok: false, error: '无效的服务操作' };
				let res = run_result('ucode /usr/libexec/bettbox/home.uc action ' + shellquote(action));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '操作失败' };
			}
		},
		home_gen_cert: {
			args: { host: '' },
			call: function(request) {
				let host = trim('' + (request.args.host ?? ''));
				if (length(host) > 253 || (length(host) && !match(host, /^[]A-Za-z0-9._:[-]+$/)))
					return { ok: false, error: '证书域名或 IP 格式无效' };
				let cmd = 'ucode /usr/libexec/bettbox/home.uc gen-cert' + (length(host) ? (' ' + shellquote(host)) : '');
				let res = run_result(cmd);
				let cert = null;
				try { cert = json(res.text); } catch (e) { cert = null; }
				if (type(cert) != 'object' || cert.ok != true)
					return { ok: false, error: cert?.error || trim(res.text) || '生成证书失败' };
				let ctx = cursor();
				if (ctx.get('bettbox', 'home', 'enabled') == '1' && (ctx.get('bettbox', 'home', 'cert_mode') ?? 'self_signed') == 'self_signed')
					run_result('/etc/init.d/bettbox-home restart >/dev/null 2>&1');
				let st = run_result('ucode /usr/libexec/bettbox/home.uc status');
				try {
					let parsed = json(st.text);
					if (type(parsed) == 'object') {
						parsed.generated_cert = cert;
						return parsed;
					}
				} catch (e) {}
				return { ok: true, cert: cert };
			}
		},
		home_save_cert: {
			args: { cert_pem: '', key_pem: '' },
			call: function(request) {
				let cert_pem = request.args.cert_pem ?? '', key_pem = request.args.key_pem ?? '';
				if (type(cert_pem) != 'string' || type(key_pem) != 'string' || !length(trim(cert_pem)) || !length(trim(key_pem)) ||
					length(cert_pem) > 65536 || length(key_pem) > 65536 || index(cert_pem, 'BEGIN') < 0 || index(key_pem, 'BEGIN') < 0)
					return { ok: false, error: '证书或私钥 PEM 内容无效' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-home-cert.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-home-cert\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建证书校验工作区' };
				let res = { ok: false, text: '无法写入临时证书' };
				if (writefile(dir + '/cert.pem', cert_pem) != null && writefile(dir + '/key.pem', key_pem) != null)
					res = run_result('ucode /usr/libexec/bettbox/home.uc save-cert ' + shellquote(dir + '/cert.pem') + ' ' + shellquote(dir + '/key.pem'));
				unlink(dir + '/cert.pem');
				unlink(dir + '/key.pem');
				system('rmdir ' + shellquote(dir));
				let cert = null;
				try { cert = json(res.text); } catch (e) { cert = null; }
				if (type(cert) != 'object' || cert.ok != true)
					return { ok: false, error: cert?.error || trim(res.text) || '保存证书失败' };
				let ctx = cursor();
				if (ctx.get('bettbox', 'home', 'enabled') == '1' && ctx.get('bettbox', 'home', 'cert_mode') == 'upload')
					run_result('/etc/init.d/bettbox-home restart >/dev/null 2>&1');
				let st = run_result('ucode /usr/libexec/bettbox/home.uc status');
				try {
					let parsed = json(st.text);
					if (type(parsed) == 'object') {
						parsed.saved_cert = cert;
						return parsed;
					}
				} catch (e) {}
				return { ok: true, cert: cert };
			}
		},
		sub_info: {
			call: function() {
				let res = run_result('sh /usr/libexec/bettbox/sub-export.sh status');
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '无法读取订阅分发状态' };
			}
		},
		sub_save: {
			args: { config_json: '' },
			call: function(request) {
				let payload = request.args.config_json;
				if (type(payload) != 'string' || !length(trim(payload)) || length(payload) > 16384)
					return { ok: false, error: '配置大小无效' };
				let obj = null;
				try { obj = json(payload); } catch (e) { obj = null; }
				if (type(obj) != 'object')
					return { ok: false, error: '无效的配置格式' };
				let dir = trim(run('umask 077; mktemp -d /tmp/bettbox-sub.XXXXXX'));
				if (!match(dir, /^\/tmp\/bettbox-sub\.[A-Za-z0-9]+$/))
					return { ok: false, error: '无法创建配置工作区' };
				let res = { ok: false, text: '无法写入配置文件' };
				if (writefile(dir + '/config.json', payload) != null)
					res = run_result('sh /usr/libexec/bettbox/sub-export.sh save ' + shellquote(dir + '/config.json'));
				unlink(dir + '/config.json');
				system('rmdir ' + shellquote(dir));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '保存订阅分发配置失败' };
			}
		},
		sub_action: {
			args: { action: '' },
			call: function(request) {
				let action = request.args.action ?? '';
				if (!(action in ['start', 'stop', 'restart', 'rebuild', 'regen_token']))
					return { ok: false, error: '无效的服务操作' };
				let res = run_result('sh /usr/libexec/bettbox/sub-export.sh action ' + shellquote(action));
				try {
					let parsed = json(res.text);
					if (type(parsed) == 'object') return parsed;
				} catch (e) {}
				return { ok: false, error: trim(res.text) || '操作失败' };
			}
		}
	}
};
