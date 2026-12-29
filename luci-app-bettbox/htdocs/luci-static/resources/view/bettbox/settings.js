'use strict';
'require view';
'require rpc';
'require uci';
'require bettbox.ui as UI';
'require bettbox.device-control as DeviceControl';
'require bettbox.homebound as Homebound';
'require bettbox.resources-panel as ResourcesPanel';
var callApply=rpc.declare({object:'bettbox',method:'apply'}),commit=rpc.declare({object:'uci',method:'commit',params:['config']});
var callProxyGroups=rpc.declare({object:'bettbox',method:'api_proxy',params:['method','path','body']});
var callGetNodes=rpc.declare({object:'bettbox',method:'get_nodes'});
var SCHEMA = [
	{ category: 'general', section: 'config', icon: 'settings', title: _('基础与守护'), opts: [
		{ opt: 'log_level', kind: 'list', label: _('日志级别'), list: [ ['silent'], ['error'], ['warning'], ['info'], ['debug'] ] },
		{ opt: 'watchdog_interval', kind: 'value', label: _('看门狗间隔 (秒)') },
		{ opt: 'watchdog_max_restarts', kind: 'value', label: _('5 分钟最大自愈次数'), ph: '3（1–10）' },
		{ opt: 'health_interval', kind: 'value', label: _('网络检测间隔 (秒)'), ph: '300；0 关闭定期检测' },
		{ opt: 'traffic_retention', kind: 'list', label: _('流量记录保留'), list: [ ['7', _('7 天')], ['14', _('14 天')], ['30', _('30 天')], ['90', _('90 天')], ['180', _('180 天')], ['365', _('365 天')] ], ph: '7' },
		{ opt: 'ipv6', kind: 'flag', label: _('IPv6') },
		{ opt: 'watchdog', kind: 'flag', label: _('看门狗'), sub: _('健康检查失败自动重启内核') },
		{ opt: 'watchdog_fail_open', kind: 'flag', def: '1', label: _('崩溃自动回退直连'), sub: _('核心持续异常时立即撤除透明代理与 DNS 劫持，防止局域网断网') },
		{ opt: 'traffic_history', kind: 'flag', label: _('记录历史流量') },
		{ opt: 'delay_history', kind: 'flag', def: '1', label: _('记录延迟历史'), sub: _('本地保留节点测速样本以计算可用率、中位延迟与健康度评分') },
		{ opt: 'smart_pick', kind: 'flag', def: '0', label: _('智能接管自动选择'), sub: _('基于健康度评分接管内核 url-test 自动切换（需开启延迟历史）') },
		{ opt: 'smart_sensitivity', kind: 'list', label: _('智能切换灵敏度'), list: [ ['lazy', _('稳健（较少切换）')], ['balanced', _('均衡（推荐）')], ['active', _('积极（快速响应）')] ], ph: 'balanced' },
		{ opt: 'close_connections', kind: 'flag', def: '1', label: _('切换模式关闭连接'), sub: _('切换规则 / 全局 / 直连模式时自动断开现有连接') }
	] },
	{ category: 'network', section: 'config', icon: 'shield', title: _('透明代理与端口'), opts: [
		{ opt: 'transparent_mode', kind: 'list', label: _('透明代理'), sub: _('TUN 内核自管路由；TPROXY/REDIR 走 nftables'), list: [ ['tun', 'TUN (推荐)'], ['tproxy', 'TPROXY (TCP+UDP)'], ['redir', 'REDIR (仅 TCP)'], ['off', '关闭'] ] },
		{ opt: 'mixed_port', kind: 'value', label: _('Mixed 端口'), sub: _('HTTP + SOCKS 混合端口') },
		{ opt: 'tproxy_port', kind: 'value', label: _('TPROXY 端口') },
		{ opt: 'redir_port', kind: 'value', label: _('REDIR 端口 (0=关)') },
		{ opt: 'allow_lan', kind: 'flag', label: _('允许局域网') },
		{ opt: 'hijack_dnsmasq', kind: 'flag', label: _('dnsmasq 转发内核 DNS'), sub: _('LAN 客户端 DNS 经 dnsmasq 进入分流') }
	] },
	{ category: 'network', section: 'dns', icon: 'globe', title: _('DNS 与分流增强'), opts: [
		{ opt: 'listen', section: 'dns', kind: 'value', label: _('DNS 监听地址'), ph: '0.0.0.0:1053' },
		{ opt: 'block', section: 'quic', kind: 'flag', label: _('禁用 QUIC'), sub: _('内核级精准识别并拦截 QUIC 握手流量（全订阅生效）') },
		{ opt: 'bypass_direct', section: 'quic', kind: 'flag', def: '1', label: _('QUIC 放行直连'), sub: _('禁用 QUIC 时自动放行 DIRECT 直连流量') },
		{ opt: 'enabled', section: 'sniffer', kind: 'flag', label: _('启用流量嗅探') },
		{ opt: 'override_destination', section: 'sniffer', kind: 'flag', label: 'override-destination', sub: _('用嗅探结果覆盖目标地址') },
		{ opt: 'real_ip_domains', section: 'dns', kind: 'list-multi', label: _('真实 IP 域名（每行一个）'), ph: 'nas.example.com\n+.example.com', wide: true }
	] },
	{ category: 'network', section: 'tun', icon: 'route', tunOnly: true, title: _('TUN 虚拟网卡'), opts: [
		{ opt: 'stack', kind: 'list', label: 'TUN 栈', sub: _('上游默认 mips'), list: [ ['mips'], ['mixed'], ['gvisor'], ['system'] ] },
		{ opt: 'device', kind: 'value', label: _('设备名'), ph: 'bettbox' },
		{ opt: 'mtu', kind: 'value', label: 'MTU', ph: '9000' },
		{ opt: 'dns_hijack', kind: 'value', label: 'dns-hijack', ph: 'any:53' },
		{ opt: 'auto_route', kind: 'flag', label: 'auto-route' },
		{ opt: 'auto_redirect', kind: 'flag', label: 'auto-redirect' },
		{ opt: 'strict_route', kind: 'flag', label: 'strict-route' },
		{ opt: 'endpoint_independent_nat', kind: 'flag', label: 'endpoint-independent-nat', sub: _('改善 UDP / 游戏联机 NAT 类型') }
	] },
	{ category: 'network', section: 'config', icon: 'grid', fold: true, title: _('高级与接口参数'), opts: [
		{ opt: 'external_controller', kind: 'value', label: _('控制 API 监听'), ph: '127.0.0.1:9097' },
		{ opt: 'secret', kind: 'value', label: _('控制 API 密钥'), pass: true },
		{ opt: 'test_url', kind: 'value', label: _('测延迟 URL'), ph: 'https://www.gstatic.com/generate_204' },
		{ opt: 'override_test_url', kind: 'flag', def: '0', label: _('测速链接覆盖配置'), sub: _('关闭时优先使用订阅/策略组自带测速地址；开启后统一强制使用上方测延迟 URL') },
		{ opt: 'test_interval', kind: 'value', label: _('自动测速间隔 (秒)'), ph: _('留空沿用订阅默认（如 600）') },
		{ opt: 'test_tolerance', kind: 'value', label: _('延迟容差 (ms)'), ph: _('留空沿用订阅默认（如 50）') },
		{ opt: 'geo_update_interval', kind: 'value', label: _('Geo 更新间隔 (小时)') },
		{ opt: 'tcp_concurrent', kind: 'flag', def: '0', label: _('TCP 并发拨号'), sub: _('多 IP 域名同时发起并发 TCP 建连，路由器高并发下建议关闭以避免 SYN 风暴') },
		{ opt: 'external_ui', kind: 'flag', label: _('内置面板 (zashboard)'), sub: _('在「设置 → 资源与维护」中安装') },
		{ opt: 'geo_auto_update', kind: 'flag', label: _('自动更新 Geo'), sub: _('直连 GitHub 较慢或小内存路由建议关闭，改在「设置 → 资源与维护」手动更新') },
		{ opt: 'quic_gso', section: 'experimental', kind: 'flag', label: 'quic-go-disable-gso' },
		{ opt: 'quic_ecn', section: 'experimental', kind: 'flag', label: 'quic-go-disable-ecn' },
		{ opt: 'geox_mmdb', kind: 'value', label: 'geox-url · mmdb', ph: 'https://…/geoip.metadb', wide: true },
		{ opt: 'geox_geosite', kind: 'value', label: 'geox-url · geosite', ph: 'https://…/geosite.dat', wide: true },
		{ opt: 'geox_asn', kind: 'value', label: 'geox-url · asn', ph: 'https://…/GeoLite2-ASN.mmdb', wide: true }
	] }
];

function fieldFor(cfg,o){
	var value=cfg[o.opt],control;
	if(o.kind==='flag'){var on=value==null?o.def==='1':value==='1';control=E('button',{type:'button','class':'switch'+(on?'':' off'),role:'switch','aria-checked':String(on),'aria-label':o.label});control.checked=on;control.addEventListener('click',function(){control.checked=!control.checked;control.classList.toggle('off',!control.checked);control.setAttribute('aria-checked',String(control.checked));control.dispatchEvent(new Event('change',{bubbles:true}));});return control;}
	if(o.kind==='list'){control=E('select',{'class':'field','aria-label':o.label},(o.list||[]).map(function(item){return E('option',{value:item[0]},item[1]||item[0]);}));control.value=value||o.list[0][0];return control;}
	if(o.kind==='list-multi'){control=E('textarea',{'class':'field',rows:2,'aria-label':o.label,autocomplete:'off'});control.value=Array.isArray(value)?value.join('\n'):value||'';if(o.ph)control.placeholder=o.ph;return control;}
	var numeric=/(?:port$|interval$|mtu$|tolerance$)/.test(o.opt),canMask=!!(o.pass&&window.CSS&&CSS.supports&&CSS.supports('-webkit-text-security','disc'));control=E('input',{'class':'field'+(canMask?' bb-secret-masked':''),type:(o.pass&&!canMask)?'password':numeric?'number':'text','aria-label':o.label,autocomplete:o.pass&&!canMask?'new-password':'off',autocorrect:o.pass?'off':null,autocapitalize:o.pass?'off':null,spellcheck:o.pass?'false':null,'data-bwignore':o.pass?'true':null,'data-1p-ignore':o.pass?'true':null,'data-lpignore':o.pass?'true':null,'data-form-type':o.pass?'other':null});control.value=value==null?'':value;if(o.ph)control.placeholder=o.ph;if(numeric)control.min='0';return control;
}
function readField(control,o){if(o.kind==='flag')return control.checked?'1':'0';if(o.kind==='list-multi')return control.value.split('\n').map(function(s){return s.trim();}).filter(Boolean);return control.value;}
function watchField(control,o,changed){
	if(!control.matches('input, textarea')){
		control.addEventListener('change',changed);
		control.addEventListener('input',changed);
		return function(){return readField(control,o);};
	}

	// Keep a separate draft because browser autofill can write to the DOM
	// even when autocomplete is disabled or the field is on another tab.
	var draft=control.value;
	function autofilled(){return control.matches(':is(:autofill, :-webkit-autofill)');}
	function restore(){
		if(control.value===draft&&autofilled())control.value='';
		if(control.value!==draft)control.value=draft;
	}
	control.addEventListener('focus',restore);
	control.addEventListener('beforeinput',restore);
	control.addEventListener('input',function(event){
		if(!event.isTrusted||document.activeElement!==control||autofilled()){
			restore();
			return;
		}
		draft=control.value;
		changed();
	});
	return function(){restore();return readField(control,o);};
}
return view.extend({
	load:function(){return Promise.all([uci.load('bettbox'),callProxyGroups('GET','/proxies','').catch(function(){return null;}),callGetNodes().catch(function(){return null;})]);},
	render:function(data){var inputs=[],selected='general',content=E('div',{'class':'settings-content','role':'region','aria-label':'基础与外观设置'}),sections=[],categories=[['general','基础与外观','settings'],['network','代理与 DNS','lan'],['devices','设备分流','lan'],['home','内网回家','home'],['resources','内核与维护','layers']],tunPanel=null;
		if(!document.getElementById('bettbox-settings-css'))document.head.appendChild(E('link',{id:'bettbox-settings-css',rel:'stylesheet',href:L.resource('bettbox/settings.css')+'?v=20261226-1'}));
		var rawCat=new URLSearchParams(window.location.search).get('category'),openFold=rawCat==='other';
		var requested=(rawCat==='tun'||rawCat==='dns'||rawCat==='other')?'network':rawCat;
		if(categories.some(function(c){return c[0]===requested;}))selected=requested;
		content.setAttribute('aria-label',categories.find(function(c){return c[0]===selected;})[1]+'设置');
		var state=E('strong',{},'当前配置');
		var tunRoutingHelp=E('p',{'class':'device-setting-help settings-form-help',id:'bettbox-tun-routing-help'},
			_('设备控制已接管路由（TCP 走内核重定向加速，UDP 走 TUN），auto-route、auto-redirect 和 strict-route 已锁定。要编辑这些开关，请在「设备控制」中关闭设备分流控制。'));
		var devicePanel;
		function syncDeviceControls(){
			var transport=inputs.find(function(it){return it.option.opt==='transparent_mode';});
			if(!transport)return;
			var tmode=transport.control.value;
			if(tunPanel)tunPanel.hidden=selected!=='network'||tmode!=='tun';
			inputs.forEach(function(it){
				if(it.rowEl&&(it.option.opt==='tproxy_port'||it.option.opt==='redir_port'))
					it.rowEl.hidden=it.option.opt==='tproxy_port'?tmode!=='tproxy':tmode!=='redir';
			});
			var devicesEnabled=!!(devicePanel&&devicePanel.isTakeoverActive())&&tmode!=='off';
			var tunManaged=devicesEnabled&&tmode==='tun';
			tunRoutingHelp.hidden=!tunManaged;
			inputs.forEach(function(it){
				var dnsManagedOption=it.option.opt==='hijack_dnsmasq';
				var tunManagedOption=it.section==='tun'&&['auto_route','auto_redirect','strict_route'].indexOf(it.option.opt)>=0;
				if(!dnsManagedOption&&!tunManagedOption)return;
				var locked=dnsManagedOption?devicesEnabled:tunManaged;
				it.control.disabled=locked;
				it.control.classList.toggle('is-managed',locked);
				if(dnsManagedOption)it.control.title=locked?_('设备控制启用时，由插件按设备策略接管 DNS 和路由'):'';
				else if(locked)it.control.setAttribute('aria-describedby',tunRoutingHelp.id);
				else it.control.removeAttribute('aria-describedby');
			});
		}
		function changed(){var count=inputs.filter(function(it){return JSON.stringify(it.read())!==it.original;}).length;
			if(devicePanel&&devicePanel.isDirty())count++;
			state.textContent=count?'有 '+count+' 项修改':'当前配置';syncDeviceControls();}
		SCHEMA.forEach(function(sec,index){
			var cat=sec.category,headingId='bettbox-settings-section-'+index;
			var form=E('div',{'class':'settings-form'});
			if(sec.tunOnly)form.appendChild(tunRoutingHelp);
			sec.opts.forEach(function(o){
				var secName=o.section||sec.section,cfg=uci.get('bettbox',secName)||{};
				var control=fieldFor(cfg,o),read=watchField(control,o,changed),id='bettbox-setting-'+secName+'-'+o.opt;
				control.id=id;
				var label=E('label',{'class':'setting-label',for:id},o.label);
				var field=E('div',{'class':'setting-control'},control);
				var rowEl=E('div',{'class':'setting-row'+(o.kind==='flag'?' flag':'')+(o.wide?' wide':'')+(o.kind==='list-multi'?' multiline':'')},[label,field]);
				inputs.push({section:secName,option:o,control:control,read:read,original:JSON.stringify(read()),rowEl:rowEl});
				form.appendChild(rowEl);
			});
			var heading=E('h2',{id:headingId},[UI.badge(sec.icon||'settings','bb-section-icon'),document.createTextNode(sec.title)]);
			var panel=sec.fold
				? E('details',{'class':'panel settings-panel settings-fold',open:openFold,'aria-labelledby':headingId},[
					E('summary',{'class':'panel-head'},[heading,E('span',{'class':'settings-fold-hint'},[E('span',{},_('展开 / 收起')),UI.icon('chevron')])]),
					form
				])
				: E('section',{'class':'panel settings-panel','aria-labelledby':headingId},[
					E('div',{'class':'panel-head'},heading),form
				]);
			if(sec.tunOnly)tunPanel=panel;
			panel.hidden=cat!==selected;sections.push({panel:panel,category:cat});content.appendChild(panel);
		});
		var groupData=data[1]&&data[1].data&&data[1].data.proxies||{};
		var targetsLoaded=Object.keys(groupData).length>0;
		var builtinTargetTypes=['direct','reject','rejectdrop','compatible','pass'];
		var builtinTargetNames=['DIRECT','REJECT','REJECT-DROP','COMPATIBLE','PASS','PASS-RULE','GLOBAL'];
		var groupNames=[],nodeNames=[],seenGroups=Object.create(null),seenNodes=Object.create(null);
		var globalOrder=groupData.GLOBAL&&Array.isArray(groupData.GLOBAL.all)?groupData.GLOBAL.all:[];
		function isSingleProxy(name,p){
			return p&&!Array.isArray(p.all)&&builtinTargetTypes.indexOf(String(p.type||'').toLowerCase())<0&&builtinTargetNames.indexOf(name)<0;
		}
		globalOrder.forEach(function(name){
			var p=groupData[name];
			if(!p||name==='GLOBAL')return;
			if(Array.isArray(p.all)&&!p.hidden&&!seenGroups[name]){seenGroups[name]=true;groupNames.push(name);}
			else if(isSingleProxy(name,p)&&!seenNodes[name]){seenNodes[name]=true;nodeNames.push(name);}
		});
		Object.keys(groupData).forEach(function(name){
			var p=groupData[name];
			if(!p||name==='GLOBAL')return;
			if(Array.isArray(p.all)&&!seenGroups[name]){seenGroups[name]=true;groupNames.push(name);}
			else if(isSingleProxy(name,p)&&!seenNodes[name]){seenNodes[name]=true;nodeNames.push(name);}
		});
		if(!targetsLoaded&&data[2]&&Array.isArray(data[2].nodes)){
			var activeSid=(uci.get('bettbox','config','profile')||'').trim();
			data[2].nodes.forEach(function(n){
				if(!n||n.enabled===false||n.scope==='none')return;
				if(n.scope==='profiles'&&(!activeSid||!Array.isArray(n.profiles)||n.profiles.indexOf(activeSid)<0))return;
				var name=typeof n.name==='string'?n.name.trim():'';
				if(name&&!seenGroups[name]&&!seenNodes[name]){seenNodes[name]=true;nodeNames.push(name);}
			});
		}
		devicePanel=DeviceControl.create({config:uci.get('bettbox','config')||{},groupNames:groupNames,nodeNames:nodeNames,targetsLoaded:targetsLoaded,onChange:changed});
		devicePanel.element.hidden=selected!=='devices';
		sections.push({panel:devicePanel.element,category:'devices'});
		content.appendChild(devicePanel.element);
		var appearancePanel=UI.panel('外观风格','palette',[UI.appearanceControls(false)]);
		appearancePanel.classList.add('settings-panel','bb-appearance-panel');appearancePanel.hidden=selected!=='general';
		var generalIndex=sections.findIndex(function(s){return s.category==='general';});
		if(generalIndex>=0){
			sections.splice(generalIndex+1,0,{panel:appearancePanel,category:'general'});
			sections[generalIndex].panel.after(appearancePanel);
		}else{
			sections.push({panel:appearancePanel,category:'general'});content.appendChild(appearancePanel);
		}
		var homePanel=Homebound.create();
		homePanel.element.hidden=selected!=='home';
		sections.push({panel:homePanel.element,category:'home'});content.appendChild(homePanel.element);
		var resourcesPanel=ResourcesPanel.create();
		resourcesPanel.element.hidden=selected!=='resources';
		sections.push({panel:resourcesPanel.element,category:'resources'});content.appendChild(resourcesPanel.element);
		if(selected==='devices')devicePanel.loadDevices();
		if(selected==='home')homePanel.activate();
		if(selected==='resources')resourcesPanel.activate();
		syncDeviceControls();
		var nav=E('nav',{'class':'settings-categories','aria-label':'设置类别'},categories.map(function(c){
			var b=E('button',{type:'button','class':'category-button'+(selected===c[0]?' active':''),'aria-pressed':String(selected===c[0])},[UI.badge(c[2],'bb-nav-icon'),E('span',{},c[1])]);
			b.addEventListener('click',function(){
				selected=c[0];Array.from(nav.children).forEach(function(x){x.classList.toggle('active',x===b);x.setAttribute('aria-pressed',String(x===b));});
				sections.forEach(function(s){s.panel.hidden=s.category!==selected;});content.setAttribute('aria-label',c[1]+'设置');
				bar.hidden=selected==='resources'||selected==='home';
				if(selected==='devices')devicePanel.loadDevices();
				if(selected==='home')homePanel.activate();
				if(selected==='resources')resourcesPanel.activate();
				syncDeviceControls();
				inputs.forEach(function(it){it.read();});
				var url=new URL(window.location.href);url.searchParams.set('category',selected);window.history.replaceState({},'',url.href);
			});return b;
		}));
		function save(){
			var saved=false;
			devicePanel.validate();
			var deviceDirty=devicePanel.isDirty();
			var devicePayload=devicePanel.getPayload();
			var values=inputs.map(function(it){
				var value=it.read();
				if(it.control.type==='number'&&!it.control.validity.valid)throw new Error('请检查 '+it.option.label);
				if(/port$/.test(it.option.opt)&&value!==''&&(+value<0||+value>65535))throw new Error('端口需要在 0–65535 之间');
				return value;
			});
			inputs.forEach(function(it,index){
				var value=values[index];
				if(JSON.stringify(value)===it.original)return;
				if(it.option.kind==='list-multi'&&value.length===0)uci.unset('bettbox',it.section,it.option.opt);
				else uci.set('bettbox',it.section,it.option.opt,value);
			});
			if(deviceDirty){
				uci.set('bettbox','config','device_control_enabled',devicePayload.device_control_enabled);
				uci.set('bettbox','config','device_mode',devicePayload.device_mode);
				if(devicePayload.device_macs.length)uci.set('bettbox','config','device_macs',devicePayload.device_macs);
				else uci.unset('bettbox','config','device_macs');
				if(devicePayload.device_ips.length)uci.set('bettbox','config','device_ips',devicePayload.device_ips);
				else uci.unset('bettbox','config','device_ips');
				if(devicePayload.device_fallbacks.length)uci.set('bettbox','config','device_fallbacks',JSON.stringify(devicePayload.device_fallbacks));
				else uci.unset('bettbox','config','device_fallbacks');
			}
			devicePanel.setDisabled(true);
			inputs.forEach(function(it){it.control.disabled=true;});state.textContent='正在保存并应用…';
			return uci.save().then(function(){return commit('bettbox');}).then(function(){saved=true;return callApply();}).then(UI.operation).then(function(){
				devicePanel.markSaved();
				inputs.forEach(function(it){it.original=JSON.stringify(it.read());});state.textContent='设置已保存并应用';
			}).catch(function(err){
				state.textContent=saved?'应用失败':'保存失败';
				throw new Error((saved?'配置已保存，但应用失败：':'配置保存未完成：')+err.message);
			}).finally(function(){devicePanel.setDisabled(false);inputs.forEach(function(it){it.control.disabled=false;});syncDeviceControls();});
		}
		var bar=E('div',{'class':'save-bar settings-save-bar'},[E('div',{'role':'status','aria-live':'polite'},[state]),E('div',{'class':'button-row'},[UI.button('撤销',function(){window.location.reload();}),UI.button('保存并应用',save,'primary','save')])]);
		bar.hidden=selected==='resources'||selected==='home';
		var root=UI.page('settings','设置',[],[E('div',{'class':'settings-layout'},[nav,content]),bar]);root.classList.add('bb-settings');return root;
	},handleSaveApply:null,handleSave:null,handleReset:null
});
