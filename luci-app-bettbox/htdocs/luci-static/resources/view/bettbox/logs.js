'use strict';
'require view';
'require rpc';
'require ui';
'require bettbox.ui as UI';

var callLogs = rpc.declare({ object: 'bettbox', method: 'get_logs' });
var CLEAR_KEY = 'bettbox.logs.cleared.v1';

function loadCleared() {
	try {
		var raw = window.sessionStorage && window.sessionStorage.getItem(CLEAR_KEY);
		var parsed = raw ? JSON.parse(raw) : [];
		return Array.isArray(parsed) ? parsed : [];
	} catch (_) {
		return [];
	}
}

function saveCleared(anchor) {
	try {
		if (!window.sessionStorage) return;
		if (anchor && anchor.length)
			window.sessionStorage.setItem(CLEAR_KEY, JSON.stringify(anchor));
		else
			window.sessionStorage.removeItem(CLEAR_KEY);
	} catch (_) {}
}

var ROUTINE_CRON_RE = /\bcrond(?:\[\d+\])?:\s+USER\b.*\bcmd \/usr\/bin\/bettbox (?:subscription )?cron\b/i;

function isRoutineCron(line) {
	return ROUTINE_CRON_RE.test(line);
}

function sliceAfterCleared(clean, anchor) {
	if (!anchor.length || !clean.length) return { lines: clean, reset: false };
	var len = anchor.length;
	for (var i = clean.length - len; i >= 0; i--) {
		var ok = true;
		for (var j = 0; j < len; j++) {
			if (clean[i + j] !== anchor[j]) { ok = false; break; }
		}
		if (ok) return { lines: clean.slice(i + len), reset: false };
	}
	var minKeep = len >= 3 ? 2 : 1;
	for (var keep = Math.min(len - 1, clean.length); keep >= minKeep; keep--) {
		var start = len - keep, match = true;
		for (var k = 0; k < keep; k++) {
			if (clean[k] !== anchor[start + k]) { match = false; break; }
		}
		if (match) return { lines: clean.slice(keep), reset: false };
	}
	return { lines: clean, reset: true };
}

function logLevel(line) {
	if (/\bcrond(?:\[\d+\])?:\s+USER\b/i.test(line)) {
		var cronLevel = line.match(/\b(?:kern|user|daemon|cron|auth|authpriv|syslog|lpr|mail|news|uucp|ftp|local[0-7])\.([a-z]+)\b/i);
		if (cronLevel && ['err', 'crit', 'alert', 'emerg', 'fatal', 'panic', 'warn'].indexOf(cronLevel[1].toLowerCase()) >= 0) {
			return cronLevel[1].toLowerCase() === 'warn' ? 'warning' : 'error';
		}
		return 'info';
	}
	// procd wraps core stdout as daemon.info; the core's level is authoritative.
	var match = line.match(/\blevel=(?:"([a-z]+)"|([a-z]+))/i);
	if (!match)
		match = line.match(/\b(?:kern|user|daemon|cron|auth|authpriv|syslog|lpr|mail|news|uucp|ftp|local[0-7])\.([a-z]+)\b/i);
	var level = match ? (match[1] || match[2]).toLowerCase() : '';
	if (level === 'warn') return 'warning';
	if (['err', 'crit', 'alert', 'emerg', 'fatal', 'panic'].indexOf(level) >= 0) return 'error';
	if (level === 'notice') return 'info';
	return level;
}
function logRecord(line) {
	var time = line.match(/\b\d\d:\d\d:\d\d\b/);
	var body = line.replace(/^(?:[A-Z][a-z]{2}\s+[A-Z][a-z]{2}\s+\d{1,2}\s+\d\d:\d\d:\d\d\s+\d{4}\s+)?(?:kern|user|daemon|cron|auth|authpriv|syslog|lpr|mail|news|uucp|ftp|local[0-7])\.[a-z]+\s+[^:]+:\s*/i, '');
	var message = body.match(/^time=(?:"[^"]*"|\S+)\s+level=(?:"[a-z]+"|[a-z]+)\s+msg=("(?:\\.|[^"\\])*")(.*)$/i);
	if (message) {
		try { body = JSON.parse(message[1]) + message[2]; } catch (_) {}
	}
	return {time:time ? time[0] : '—', level:logLevel(line), body:body};
}

return view.extend({
 render:function(){var lines=[],cleared=loadCleared(),filter='',level='',paused=false,busy=false,shown=[],list=E('div',{'class':'panel bb-log-list'}),state=E('span',{'class':'small muted'}),notice=E('p',{'class':'bb-update-note',role:'status'});
 function cleanLines(){return lines.filter(function(line){return line.trim()&&!isRoutineCron(line);});}
 function visibleBase(){var clean=cleanLines(),sliced=sliceAfterCleared(clean,cleared);if(sliced.reset&&cleared.length){cleared=[];saveCleared(cleared);}return sliced.lines;}
 function draw(){
	 var base=visibleBase();
	 shown=base.filter(function(line){return (!level||logLevel(line)===level)&&(!filter||line.toLowerCase().indexOf(filter)>=0);});
	 var entries=shown.map(function(line){
		 var record=logRecord(line);
		 return E('div',{'class':'log-entry','data-level':record.level},[
			 E('time',{'class':'log-time'},record.time),
			 E('span',{'class':'bb-log-level'},record.level ? record.level.toUpperCase() : '未分类'),
			 E('div',{'class':'log-body',title:line},record.body)
		 ]);
	 });
	 var empty=cleared.length&&!base.length?UI.empty('暂无新日志','已清空当前视图，后续新产生的日志会自动显示。',[UI.button('恢复显示历史',function(){cleared=[];saveCleared([]);draw();},'soft','refresh')],'list'):UI.empty('没有匹配日志','可切换级别或清除搜索条件。',[UI.button('重置筛选',function(){filter='';level='';Array.from(chips.children).forEach(function(c,idx){c.classList.toggle('active',idx===0);c.setAttribute('aria-pressed',String(idx===0));});var si=toolbar.querySelector('input[type="search"]');if(si)si.value='';draw();},'primary','refresh')],'search');
	 list.replaceChildren.apply(list,entries.length?entries:[empty]);
	 state.textContent=(paused?'已暂停 · ':'实时刷新 · ')+shown.length+' 条 / 最近 300 条';
 }
 function refresh(){if(busy)return Promise.resolve();busy=true;return callLogs().then(function(res){if(res.error)throw new Error(res.error);lines=(res.text||'').split('\n');notice.textContent='';draw();}).catch(function(err){notice.textContent='日志获取失败：'+err.message;}).finally(function(){busy=false;});}
 function clearView(){var clean=cleanLines();if(!clean.length)return;cleared=clean.slice(-20);saveCleared(cleared);draw();}
 var chips=E('div',{'class':'chips'},[['','全部'],['info','信息'],['warning','警告'],['error','错误'],['debug','调试']].map(function(v){var b=E('button',{type:'button','class':'chip'+(!v[0]?' active':''),'aria-pressed':String(!v[0])},v[1]);b.addEventListener('click',function(){level=v[0];Array.from(chips.children).forEach(function(c){c.classList.toggle('active',c===b);c.setAttribute('aria-pressed',String(c===b));});draw();});return b;}));
 var pause=UI.button('暂停',function(){paused=!paused;pause.replaceChildren(UI.icon(paused?'refresh':'pause'),E('span',{},paused?'继续':'暂停'));draw();if(!paused)return refresh();},'','pause');
 function download(){var blob=new Blob([shown.join('\n')+'\n'],{type:'text/plain;charset=utf-8'}),url=URL.createObjectURL(blob),a=E('a',{href:url,download:'bettbox-'+new Date().toISOString().slice(0,10)+'.log'});document.body.appendChild(a);a.click();a.remove();window.setTimeout(function(){URL.revokeObjectURL(url);},5000);}
 function openDiagnostics(){
	 return UI.job('support-bundle',[]).then(function(res){
		 var text=String((res&&res.text)||'')
			 .replace(/\b(https?|wss?|ss|ssr|vmess|vless|trojan|hysteria2?|hy2|tuic|anytls|mierus|wireguard|wg|masque|naive\+https|naive\+quic|socks5h?|socks):\/\/[^\s'"]+/gi,function(m,s){return s+'://***';})
			 .replace(/((?:secret|password|passwd|auth-key|authkey|token|private-key|pre-shared-key|psk|uuid|short-id|public-key|age_identity)\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;]+)/gi,'$1***')
			 .replace(/\bAGE-SECRET-KEY-[A-Za-z0-9]+/g,'AGE-SECRET-KEY-***')
			 .replace(/\bage1[a-z0-9]+/g,'age1***')
			 .replace(/\btskey-[A-Za-z0-9-]+/g,'tskey-***')
			 .replace(/\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi,'***-uuid')
			 .replace(/\b([0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}):[0-9a-f]{2}:[0-9a-f]{2}:[0-9a-f]{2}\b/gi,'$1:xx:xx:xx')
			 .replace(/\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b/g,function(m,a,b,c,d){
				 var x=Number(a),y=Number(b),z=Number(c),w=Number(d);
				 if(x>255||y>255||z>255||w>255)return m;
				 var local=x===10||x===127||x===0||(x===192&&y===168)||(x===172&&y>=16&&y<32)||(x===100&&y>=64&&y<128)||(x===169&&y===254)||(x===198&&(y===18||y===19))||x>=224;
				 return local?m:a+'.'+b+'.x.x';
			 })
			 .replace(/\b(?:2[0-9a-f]{3}|3[0-9a-f]{3}):[0-9a-f:]{4,}/gi,function(m){return m.split(':').slice(0,2).join(':')+':...';});
		 if(!text.trim())throw new Error('诊断信息为空');
		 var area=E('textarea',{'class':'field mono',rows:16,readonly:true,'aria-label':'脱敏诊断信息'},text);
		 function saveTxt(){var blob=new Blob([text],{type:'text/plain;charset=utf-8'}),url=URL.createObjectURL(blob),a=E('a',{href:url,download:'bettbox-diagnostics-'+new Date().toISOString().slice(0,10)+'.txt'});document.body.appendChild(a);a.click();a.remove();window.setTimeout(function(){URL.revokeObjectURL(url);},5000);}
		 UI.modal('脱敏诊断信息',[E('p',{'class':'small muted',style:'margin:0 0 10px'},'已自动打码订阅链接、密钥、UUID、MAC 后三段与公网 IP，可直接用于反馈问题。'),area],[
			 UI.button('复制全部',function(){return UI.copy(text);},'primary','copy'),
			 UI.button('下载 .txt',saveTxt,'','download'),
			 UI.button('关闭',ui.hideModal)
		 ]);
	 });
 }
 var toolbar=E('div',{'class':'log-toolbar'},[UI.search('搜索域名、IP 或日志内容…',function(v){filter=v.toLowerCase();draw();}),chips,E('div',{'class':'button-row'},[pause,UI.button('清空',clearView,'','close'),UI.button('导出',download,'','download'),UI.button('诊断信息',openDiagnostics,'soft','shield')])]);
 var root=UI.page('logs','日志',[],[toolbar,E('div',{'class':'bb-log-state'},state),notice,list]);
 UI.poll(root,function(){if(!paused)return refresh();},3);refresh();return root;
 },handleSaveApply:null,handleSave:null,handleReset:null
});
