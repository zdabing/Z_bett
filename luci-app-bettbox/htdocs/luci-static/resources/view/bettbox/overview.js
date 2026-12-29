'use strict';
'require view';
'require rpc';
'require uci';
'require ui';
'require bettbox.core as Core';
'require bettbox.ui as UI';
'require bettbox.overview-insights as Insights';

var callStatus=rpc.declare({object:'bettbox',method:'get_status'});
var callNetwork=rpc.declare({object:'bettbox',method:'get_network'});
var callService=rpc.declare({object:'bettbox',method:'service_action',params:['action']});
var callProfiles=rpc.declare({object:'bettbox',method:'get_profiles'});
var commit=rpc.declare({object:'uci',method:'commit',params:['config']});
function svg(tag,attrs){var el=document.createElementNS('http://www.w3.org/2000/svg',tag);Object.keys(attrs||{}).forEach(function(k){el.setAttribute(k,attrs[k]);});return el;}
var historyLimit = 12;
var siteHistoryKey = 'bettbox.connectivity.v1';
function siteSample(result, time){
	var good = result.code === 0 && result.http >= 200 && result.http < 400;
	var retried = (result.attempts || []).length > 1;
	var label;
	if (good) label = retried ? '复测可达' : '可达';
	else if (result.code === 28) label = '超时';
	else if (result.code === 6) label = '解析失败';
	else label = result.http ? 'HTTP ' + result.http : '连接失败';
	return {
		time:time, label:label, latency:result.latency_ms > 0 ? Math.round(result.latency_ms) + ' ms' : '—',
		tone:good ? (retried ? 'warn' : 'good') : (result.http >= 400 ? 'warn' : 'failed'),
		note:retried ? '首次超时，复测' + (good ? '可达' : '失败') : ''
	};
}
function siteRow(site, saved){
	var samples = Array.isArray(saved) ? saved.slice(-historyLimit).filter(function(s){
		return s && Number.isFinite(s.time) && typeof s.label === 'string' && typeof s.latency === 'string' &&
			['good','warn','failed'].includes(s.tone);
	}) : [];
	var result = E('div', {'class':'test-result'}, '未检测');
	var bars = E('summary');
	var list = E('ol');
	var details = E('details', {'class':'site-history'}, [bars,list]);
	function paint(){
		var last = samples[samples.length - 1];
		details.hidden = !last;
		if (!last) return;
		result.className = 'test-result ' + (last.tone === 'failed' ? 'warn failed' : last.tone);
		result.title = last.note || '';
		result.replaceChildren(E('span', {}, last.label), E('b', {}, last.latency));
		var title = site[1] + '最近 ' + samples.length + ' 次检测记录';
		bars.setAttribute('aria-label', title); bars.title = title;
		var marks = [], rows = [];
		for (var i = samples.length; i < historyLimit; i++) marks.push(E('i', {'aria-hidden':'true'}));
		samples.forEach(function(sample){
			var text = new Date(sample.time).toLocaleTimeString() + ' · ' + sample.label + ' · ' + sample.latency;
			marks.push(E('i', {'class':sample.tone, title:text, 'aria-hidden':'true'}));
			rows.unshift(E('li', {}, text));
		});
		bars.replaceChildren.apply(bars, marks);
		list.replaceChildren.apply(list, rows);
	}
	paint();
	return {
		element:E('div', {'class':'test-row'}, [E('div', {'class':'test-left'}, [
			E('span', {'class':'site-icon'}, UI.artwork(site[0]==='openai'?'chatgpt':site[0], 'globe')),
			E('div', {}, [E('div', {'class':'site-name'}, site[1]), E('div', {'class':'site-domain'}, site[2])])
		]), result, details]),
		samples:samples,
		status:function(text){ result.textContent = text; result.title = ''; result.className = 'test-result'; },
		record:function(sample){ samples.push(sample); if (samples.length > historyLimit) samples.shift(); paint(); }
	};
}
function traffic(upload,download,available){
	var total=upload+download,up=total?upload/total*100:0,down=total?100-up:0,ring=svg('svg',{viewBox:'0 0 128 128',width:128,height:128,fill:'none',role:'img','aria-label':available?(total?'上传 '+up.toFixed(1)+'%，下载 '+down.toFixed(1)+'%':'暂无累计流量'):'核心未运行'});
	ring.appendChild(svg('circle',{'class':'traffic-track',cx:64,cy:64,r:51}));
	if(total&&available){var g=svg('g',{transform:'rotate(-90 64 64)'});g.appendChild(svg('circle',{'class':'download-arc',cx:64,cy:64,r:51,pathLength:100,'stroke-dasharray':down+' '+up,'stroke-dashoffset':-up}));g.appendChild(svg('circle',{'class':'upload-arc',cx:64,cy:64,r:51,pathLength:100,'stroke-dasharray':up+' '+down}));ring.appendChild(g);}
	var sum=available?UI.bytes(total).split(' '):['—',''];return E('div',{'class':'traffic-body'},[E('div',{'class':'traffic-donut'},[ring,E('div',{'class':'traffic-total'},[E('small',{},'累计总量'),E('strong',{},sum[0]),E('span',{},sum[1]||'')])]),E('div',{'class':'traffic-legend'},[['up','上传',upload,up,'upload'],['down','下载',download,down,'download']].map(function(row){var value=available?UI.bytes(row[2]).split(' '):['—',''];return E('div',{'class':'traffic-entry '+row[4]},[E('div',{'class':'traffic-entry-label'},[E('i'),document.createTextNode(row[1]),E('span',{},total&&available?row[3].toFixed(1)+'%':'—')]),E('div',{'class':'traffic-value'},[UI.icon(row[0]),E('strong',{},value[0]),E('small',{},value[1]||'')])]);}))]);
}
return view.extend({
	load:function(){return Promise.all([callStatus(),callNetwork(),uci.load('bettbox'),callProfiles().catch(function(){return null;})]);},
	render:function(data){
		var st=data[0]||{},net=data[1]||{},profiles=(data[3]&&data[3].profiles)||[],last=null,busy=false,lastStatus=0,lastProxy=0,latestProxies=null,servicePending='',serviceTarget=null,serviceGeneration=0,refreshSequence=0;
		function switchOn(){return serviceTarget!==null?serviceTarget:!!st.running;}
		var note=E('div',{'class':'bb-update-note','role':'status',hidden:true}),stateTag=UI.tag(st.running?'运行中':'已停止',st.running?'':'neutral'),serviceTitle=E('span',{},st.running?'Bettbox 正在运行':'Bettbox 已停止');
		function setNote(text){note.textContent=text;note.hidden=!text;}
		function currentProfileName(){
			var pid=(st&&st.profile)||uci.get('bettbox','config','profile')||'';
			var found=profiles.find(function(p){return p.id===pid;});
			return (found&&found.label)||pid||'未选用';
		}
		var serviceProfileText=E('strong',{},currentProfileName());
		var serviceExitText=E('span',{},!st.running?'未运行':st.mode==='direct'?'直连 (Direct)':'读取中…');
		var meta=E('div',{'class':'service-meta'},[
			document.createTextNode('Mihomo · '+(st.transparent_mode||'tun').toUpperCase()+' / '+(net.stack||'mips')+' · 订阅：'),
			serviceProfileText,
			document.createTextNode(' · 出口：'),
			serviceExitText
		]);
		var serviceSwitch=E('button',{type:'button','class':'switch'+(st.running?'':' off'),role:'switch','aria-checked':String(!!st.running),'aria-label':'启动服务'});
		serviceSwitch.addEventListener('click',function(){
			if(servicePending)return;
			var on=!st.running;
			serviceGeneration++;refreshSequence++;busy=false;resetTrend();proxyGeneration++;
			serviceSwitch.disabled=true;serviceTarget=on;servicePending=on?'正在启动…':'正在停止…';setNote('');paintService();
			callService(on?'start':'stop').then(UI.operation).then(function(){return waitForService(on);}).catch(function(err){
				serviceTarget=null;UI.error(err);return refreshStatus().catch(function(){paintService();});
			}).finally(function(){
				serviceTarget=null;servicePending='';paintService();serviceSwitch.disabled=false;refresh();
				if(st.running){proxyGeneration++;checkExit('proxy');}
			});
		});
		var modes=E('div',{'class':'segmented','aria-label':'运行模式'});
		[['rule','规则'],['global','全局'],['direct','直连']].forEach(function(m){var b=E('button',{type:'button','class':st.mode===m[0]?'active':'','aria-pressed':String(st.mode===m[0])},m[1]);b.addEventListener('click',function(){if(m[0]===st.mode)return;var old=st.mode,coreChanged=false;Array.from(modes.children).forEach(function(x){x.disabled=true;});(st.running?Core.patch('/configs',{mode:m[0]}).then(function(){coreChanged=true;if(uci.get('bettbox','config','close_connections')!=='0'&&typeof Core.del==='function')Core.del('/connections').catch(function(){});}):Promise.resolve()).then(function(){uci.set('bettbox','config','mode',m[0]);return uci.save();}).then(function(){return commit('bettbox');}).then(function(res){if(res&&res.error)throw new Error('模式保存失败');return refreshStatus();}).catch(function(err){if(coreChanged)Core.patch('/configs',{mode:old}).catch(function(){});uci.set('bettbox','config','mode',old);UI.error(err);return uci.save().catch(function(){}).then(function(){return refreshStatus().catch(function(){paintService();});});}).finally(function(){Array.from(modes.children).forEach(function(x){x.disabled=false;});paintService();});});b.dataset.mode=m[0];modes.appendChild(b);});
		var stats = {}, lines = {}, samples = [];
		var metrics = E('section', {'class':'panel metric-grid overview-metrics'}, [
			['down','下行速度','blue'], ['up','上行速度','orange'], ['link','活动连接','purple'], ['chip','内核内存','green']
		].map(function(metric){
			var key = metric[0], label = metric[1];
			stats[key] = E('div', {'class':'stat'}, '—');
			var content = [E('div', {'class':'label'}, [UI.badge(key, 'bb-small-icon', metric[2]), document.createTextNode(label)]), stats[key]];
			if (key === 'down' || key === 'up') {
				var chart = svg('svg', {'class':'speed-trend '+key, viewBox:'0 0 180 24', width:180, height:24, fill:'none', preserveAspectRatio:'none',
					role:'img', 'aria-label':'最近一分钟'+label+'趋势'});
				var title = svg('title'); title.textContent = '最近一分钟'+label;
				lines[key] = svg('polyline'); chart.appendChild(title); chart.appendChild(lines[key]); content.push(chart);
			}
			return E('div', {'class':'metric'}, content);
		}));
		function resetTrend(){
			last = null; samples = [];
			lines.down.setAttribute('points',''); lines.up.setAttribute('points','');
		}
		function updateSpeed(time, up, down){
			var elapsed = last ? time - last.time : 0;
			if (elapsed <= 0 || elapsed > 8000 || up < last.up || down < last.down) {
				resetTrend(); stats.up.textContent = '采样中…'; stats.down.textContent = '采样中…';
			} else {
				var point = {time:time, up:(up-last.up)*1000/elapsed, down:(down-last.down)*1000/elapsed};
				samples.push(point);
				while (samples[0].time < time - 60000) samples.shift();
				['up','down'].forEach(function(key){
					stats[key].textContent = UI.speed(point[key]);
					var peak = Math.max(1, ...samples.map(function(p){ return p[key]; }));
					lines[key].setAttribute('points', samples.map(function(p){
						return (180 - (time-p.time)*180/60000).toFixed(1) + ',' + (22 - 20*p[key]/peak).toFixed(1);
					}).join(' '));
				});
			}
			last = {up:up, down:down, time:time};
		}
		var trafficSlot=E('div',{},traffic(0,0,false));
		var trafficPanel=E('section',{'class':'panel traffic-card'},[E('div',{'class':'panel-head'},E('h2',{},[UI.badge('traffic','bb-section-icon','purple'),document.createTextNode('流量统计')])),trafficSlot]);
		var exitParts={},exitJobs={},proxyGeneration=0,exitBodies=E('div',{'class':'exit-grid'});
		['direct','proxy'].forEach(function(via){var ip=E('span',{'class':'ip-address network-unknown'},'未检测'),country=E('div',{'class':'country'},'—'),org=E('div',{'class':'asn'},'—'),node=E('span',{},via==='direct'?'直连 DIRECT':'当前代理出口'),status=E('span',{'class':'muted'},'未检测');exitParts[via]={ip:ip,country:country,org:org,node:node,status:status};exitBodies.appendChild(E('div',{'class':'exit-block'},[E('div',{'class':'exit-kind'},[E('i',{'class':'dot'}),document.createTextNode(via==='direct'?'直连出口':'代理出口')]),E('div',{'class':'ip-row'},[ip,UI.button('复制',function(){if(ip.dataset.ip)return UI.copy(ip.dataset.ip);},'text small','copy')]),country,org,E('div',{'class':'exit-node'},[node,status])]));});
		function stopProxyExit(){
			proxyGeneration++;
			serviceExitText.textContent='未运行';
			var p=exitParts.proxy;
			p.ip.textContent='未启用';p.ip.classList.add('network-unknown');delete p.ip.dataset.ip;
			p.country.textContent='—';p.org.textContent='—';p.status.textContent='代理未运行';p.status.title='';
			insights.setExitInfo('proxy',null);
		}
		function checkExit(via){
			if(via==='proxy'&&servicePending)return Promise.resolve();
			if(via==='proxy'&&!st.running){stopProxyExit();return Promise.resolve();}
			if(exitJobs[via])return exitJobs[via];
			var p=exitParts[via],generation=proxyGeneration;
			function current(){return via!=='proxy'||(st.running&&!servicePending&&generation===proxyGeneration);}
			p.status.textContent='检测中…';p.status.title='';if(!p.ip.dataset.ip)p.ip.textContent='检测中…';
			var task=Promise.resolve().then(function(){return UI.job('exit',[via]);}).then(function(res){
				if(!current())return;
				var info=JSON.parse(res.text);if(!info.ip)throw new Error('未返回出口 IP');
				var regionText=[info.country||info.country_code,info.region,info.city].filter(Boolean).join(' · ')||'地区未知';
				var orgText=info.organization_name||info.organization||'运营商未知';
				p.ip.textContent=info.ip;p.ip.classList.remove('network-unknown');p.ip.dataset.ip=info.ip;
				p.country.textContent=regionText;
				p.org.textContent=orgText;p.status.textContent='更新于 '+new Date().toLocaleTimeString();
				insights.setExitInfo(via,{ip:info.ip,region:regionText,org:orgText});
			}).catch(function(err){
				if(!current())return;
				p.status.textContent='检测失败';if(!p.ip.dataset.ip)p.ip.textContent='查询失败';p.status.title=err.message;
			}).finally(function(){
				delete exitJobs[via];
				// A stop/start during an in-flight query needs a fresh result.
				if(via==='proxy'&&!servicePending&&st.running&&generation!==proxyGeneration)return checkExit('proxy');
			});exitJobs[via]=task;return task;
		}
		function checkExits(){return Promise.all([checkExit('direct'),checkExit('proxy')]);}
		var networkPanel=E('section',{'class':'panel network-card'},[E('div',{'class':'panel-head'},[E('div',{},[E('h2',{},[UI.badge('globe','bb-section-icon','blue'),document.createTextNode('网络检查')])]),UI.button('检测',checkExits,'small','refresh')]),exitBodies]);
		var lan=net.lan||{},lanAddr=lan.address||'—';function row(k,v){return E('div',{'class':'definition-row'},[E('dt',{},k),E('dd',{'class':'right mono'},String(v||'—'))]);}
		var lanPanel=UI.panel('内网 IP','lan',[E('div',{'class':'lan-primary'},[E('div',{},[E('div',{'class':'ip-address'},lanAddr),E('div',{'class':'tiny muted'},(lan.device||'LAN')+' / '+(lan.prefix||24))]),UI.button('复制',function(){return UI.copy(lanAddr);},'text small','copy')]),E('dl',{'class':'definition-list'},[row('局域网代理',net.mixed_port?lanAddr+':'+net.mixed_port:'未开启'),row('LAN DNS',lanAddr),row('WAN 接口',net.wan&&net.wan.device)])]);lanPanel.classList.add('lan-card');
		var sites=[['baidu','百度','baidu.com'],['google','Google','gstatic.com'],['youtube','YouTube','youtube.com'],['github','GitHub','github.com'],['netflix','Netflix','netflix.com'],['openai','OpenAI','openai.com']],resultNodes={};
		var savedHistory, history = {};
		try { savedHistory = JSON.parse(window.sessionStorage.getItem(siteHistoryKey)); } catch (_) {}
		var siteGrid = E('div', {'class':'test-grid'}, sites.map(function(site){
			var id = site[0], row = siteRow(site, savedHistory && savedHistory[id]);
			resultNodes[id] = row; history[id] = row.samples;
			return row.element;
		}));
		function checkSites(){
			Object.values(resultNodes).forEach(function(row){ row.status('检测中…'); });
			return UI.job('connectivity', []).then(function(res){
				var results = JSON.parse(res.text).results, time = Date.now();
				if (!Array.isArray(results)) throw new Error('未收到站点检测结果');
				Object.keys(resultNodes).forEach(function(id){
					var result = results.find(function(s){ return s && s.id === id; });
					if (result) resultNodes[id].record(siteSample(result, time));
					else resultNodes[id].status('未返回结果');
				});
				try { window.sessionStorage.setItem(siteHistoryKey, JSON.stringify(history)); } catch (_) {}
			}).catch(function(err){
				Object.values(resultNodes).forEach(function(row){ row.status('检测失败'); });
				throw err;
			});
		}
		var connectivity=E('section',{'class':'panel section-gap'},[E('div',{'class':'panel-head'},[E('div',{},[E('h2',{},[UI.badge('link','bb-section-icon','green'),document.createTextNode('连通性测试')])]),UI.button('开始检测',checkSites,'primary small','refresh')]),siteGrid]);
		function paintService(){
			stateTag.textContent=servicePending||(st.running?'运行中':'已停止');stateTag.className='tag '+(st.running?'':'neutral');
			serviceTitle.textContent=st.running?'Bettbox 正在运行':'Bettbox 已停止';
			serviceIcon.className='service-icon bb-icon-badge '+(st.running?'bb-tint-green':'bb-tint-orange');
			serviceProfileText.textContent=currentProfileName();
			if(!st.running)serviceExitText.textContent='未运行';
			else if(st.mode==='direct')serviceExitText.textContent='直连 (Direct)';
			var switchState=switchOn();
			serviceSwitch.classList.toggle('off',!switchState);serviceSwitch.setAttribute('aria-checked',String(switchState));
			Array.from(modes.children).forEach(function(b){b.classList.toggle('active',b.dataset.mode===st.mode);b.setAttribute('aria-pressed',String(b.dataset.mode===st.mode));});
		}
		function resolveProxyGroup(proxies){
			if(!proxies)return null;
			if(st.mode==='global'&&proxies.GLOBAL&&proxies.GLOBAL.now)return proxies.GLOBAL;
			var directHit=proxies['默认代理']||proxies.PROXY||proxies.Proxy;
			if(directHit&&directHit.now)return directHit;
			return Object.values(proxies).find(function(item){
				return item&&item.name!=='GLOBAL'&&!item.hidden&&Array.isArray(item.all)&&item.now;
			})||null;
		}
		function refreshStatus(){
			var generation=serviceGeneration;
			return callStatus().then(function(s){
				if(generation!==serviceGeneration)return st;
				var wasRunning=st.running,oldMode=st.mode;st=s;lastStatus=Date.now();paintService();
				if(!s.running&&wasRunning)stopProxyExit();
				else if(!servicePending&&s.running&&(!wasRunning||oldMode!==s.mode)){lastProxy=0;proxyGeneration++;checkExit('proxy');}
				return s;
			});
		}
		function waitForService(on){
			var until=Date.now()+15000;
			function check(){return refreshStatus().then(function(s){
				if(s.service_known!==false&&(on?s.enabled&&s.running:!s.enabled&&!s.running))return s;
				if(Date.now()>=until)throw new Error('服务状态尚未稳定，请刷新确认');
				return new Promise(function(resolve){window.setTimeout(resolve,200);}).then(check);
			});}return check();
		}
		function stoppedMetrics(){resetTrend();latestProxies=null;Object.keys(stats).forEach(function(k){stats[k].textContent='—';});trafficSlot.replaceChildren(traffic(0,0,false));insights.update({status:st,net:net,proxies:null,connections:[]});setNote('');}
		function refresh(){
			if(servicePending||busy)return Promise.resolve();busy=true;
			var generation=serviceGeneration,sequence=++refreshSequence;
			function current(){return generation===serviceGeneration&&sequence===refreshSequence&&!servicePending;}
			return (Date.now()-lastStatus>10000?refreshStatus():Promise.resolve(st)).then(function(s){
				if(!current())return;
				if(!s.running){stoppedMetrics();return;}
				return Core.get('/connections').then(function(res){
					if(!current())return;
					var c=res.data||{},now=Date.now(),up=+c.uploadTotal||0,down=+c.downloadTotal||0,conns=c.connections||[];
					updateSpeed(now,up,down);
					stats.link.textContent=String(conns.length);stats.chip.textContent=UI.bytes(st.memory_rss);trafficSlot.replaceChildren(traffic(up,down,true));setNote('');
					insights.update({status:st,net:net,proxies:latestProxies,connections:conns});
					if(st.mode==='direct'){serviceExitText.textContent='直连 (Direct)';exitParts.proxy.node.textContent='直连 DIRECT';}
					if(now-lastProxy>30000||!latestProxies){lastProxy=now;Core.get('/proxies').then(function(p){if(!current())return;latestProxies=p.data&&p.data.proxies||null;insights.update({status:st,net:net,proxies:latestProxies,connections:conns});if(st.mode==='direct')return;var g=resolveProxyGroup(latestProxies);if(g&&g.now){exitParts.proxy.node.textContent=g.now;serviceExitText.textContent=g.now;}else if(serviceExitText.textContent==='读取中…'){serviceExitText.textContent='规则分流';}}).catch(function(){if(serviceExitText.textContent==='读取中…')serviceExitText.textContent='—';});}
				});
			}).catch(function(err){
				if(!current())return;
				return refreshStatus().then(function(s){if(!current())return;if(!s.running)stoppedMetrics();else setNote('暂时无法更新统计，保留上次结果：'+err.message);},function(){if(current())setNote('暂时无法更新统计，保留上次结果：'+err.message);});
			}).finally(function(){if(sequence===refreshSequence)busy=false;});
		}
		var insights=Insights.create({
			onNavigateProxy:function(group){
				UI.navigate('proxies',L.url('admin','services','bettbox','proxies')+(group?'?group='+encodeURIComponent(group):''),false);
			}
		});
		var refreshBtn=UI.button('刷新',refresh,'small','refresh');
		var serviceIcon=E('div',{'class':'service-icon bb-icon-badge '+(st.running?'bb-tint-green':'bb-tint-orange')},UI.icon('power'));
		var service=E('section',{'class':'panel service'},[E('div',{'class':'service-main'},[serviceIcon,E('div',{},[E('div',{'class':'service-title'},[serviceTitle,stateTag]),meta])]),E('div',{'class':'service-actions'},[modes,E('div',{'class':'service-toggle'},[document.createTextNode('启动服务'),serviceSwitch]),refreshBtn])]);
		var onboardBanner=profiles.length?document.createTextNode(''):UI.onboarding('快速开始使用 Bettbox','三步完成 OpenWrt 透明代理与分流部署',[
			{num:1,title:'导入订阅或节点',desc:'支持 Clash/Mihomo 订阅链接、本地 YAML 或自建节点库。',state:'active',action:UI.button('前往配置订阅',function(){UI.navigate('profiles',L.url('admin','services','bettbox','profiles'),false);},'primary small','plus')},
			{num:2,title:'确认透明代理模式',desc:'默认 TUN 混合栈开箱即用，可在设置调整网口与 DNS。',state:'pending',action:UI.button('查看代理设置',function(){UI.navigate('settings',L.url('admin','services','bettbox','settings')+'?category=network',false);},'small','settings')},
			{num:3,title:'启动核心服务',desc:'打开上方开关后即可自动接管局域网分流与测速。',state:st.running?'done':'pending'}
		]);
		var recoveryTag=UI.tag('核心未运行','warning');
		var recoveryText=E('span',{},'当前已配置订阅，但代理核心未启动。可一键启动或前往诊断查看日志。');
		var recoveryStartBtn=UI.button('立即启动',function(){
			if(st.watchdog_state&&(st.watchdog_state.state==='degraded_direct'||st.watchdog_state.state==='recovering')){
				if(servicePending)return Promise.resolve();
				serviceGeneration++;refreshSequence++;busy=false;resetTrend();proxyGeneration++;
				serviceTarget=true;servicePending='正在恢复代理…';setNote('');paintService();
				return callService('restart').then(UI.operation).then(function(){return waitForService(true);}).catch(function(err){
					serviceTarget=null;UI.error(err);return refreshStatus().catch(function(){paintService();});
				}).finally(function(){
					serviceTarget=null;servicePending='';paintService();refresh();
					if(st.running){proxyGeneration++;checkExit('proxy');}
				});
			}
			serviceSwitch.click();
		},'primary small','power');
		var recoveryBanner=E('div',{'class':'bb-recovery-banner',role:'status',hidden:true},[
			E('div',{'class':'bb-recovery-copy'},[recoveryTag,recoveryText]),
			E('div',{'class':'button-row'},[
				recoveryStartBtn,
				UI.button('查看日志',function(){UI.navigate('toolbox',L.url('admin','services','bettbox','toolbox')+'?tool=logs',false);},'small','list')
			])
		]);
		function paintRecovery(){
			var wd=st&&st.watchdog_state;
			recoveryBanner.classList.remove('is-danger');
			if(wd&&wd.state==='degraded_direct'){
				recoveryBanner.hidden=false;
				recoveryBanner.classList.add('is-danger');
				recoveryTag.textContent='已回退直连';
				recoveryTag.className='tag warn';
				var when=wd.since?('（'+new Date(wd.since*1000).toLocaleTimeString()+'）'):'';
				var attempts=(wd.attempts!=null&&wd.max_attempts)?('已自动重试 '+wd.attempts+'/'+wd.max_attempts+' 次'):'';
				recoveryText.textContent='核心多次异常，已自动撤除劫持并回退直连，局域网保持畅通。'+[attempts,wd.reason||''].filter(Boolean).join(' · ')+when;
				recoveryStartBtn.querySelector('span').textContent='重置并拉起代理';
				recoveryStartBtn.hidden=false;
				return;
			}
			if(wd&&wd.state==='recovering'){
				recoveryBanner.hidden=false;
				recoveryTag.textContent='自动恢复中';
				recoveryTag.className='tag warn';
				var progress=(wd.attempts!=null&&wd.max_attempts)?('第 '+wd.attempts+'/'+wd.max_attempts+' 次'):'';
				recoveryText.textContent='检测到核心异常，已临时回退直连并正在进行'+progress+'自动恢复…';
				recoveryStartBtn.hidden=true;
				return;
			}
			recoveryBanner.hidden=!(profiles.length&&!st.running);
			recoveryTag.textContent='核心未运行';
			recoveryTag.className='tag warn';
			recoveryText.textContent='当前已配置订阅，但代理核心未启动。可一键启动或前往诊断查看日志。';
			recoveryStartBtn.querySelector('span').textContent='立即启动';
			recoveryStartBtn.hidden=false;
		}
		var origPaintService=paintService;
		paintService=function(){
			origPaintService();
			paintRecovery();
		};
		paintRecovery();
		insights.update({status:st,net:net,proxies:null,connections:[]});
		var root=UI.page('overview','概览',[],[service,onboardBanner,recoveryBanner,metrics,note,insights.element,E('div',{'class':'net-grid overview-network'},[trafficPanel,networkPanel,lanPanel]),connectivity]);UI.poll(root,refresh,2);checkExits();refresh();return root;
	},handleSaveApply:null,handleSave:null,handleReset:null
});
