'use strict';
let fs = require('fs');
let uci = require('uci');
let bus = require('ubus').connect();
// LAN-style address of a network section as [ip, mask]. OpenWrt 25.12 stores
// `list ipaddr 'a.b.c.d/nn'` without netmask; older releases use ipaddr + netmask.
function npAddr(c, sec) {
	let v = c.get('network', sec, 'ipaddr'), m = c.get('network', sec, 'netmask');
	if (type(v) == 'array') v = v[0];
	v = (type(v) == 'string') ? v : '';
	let p = match(v, /^([0-9.]+)\/([0-9]+)$/);
	if (p) {
		v = p[1];
		let n = +p[2];
		if (!m && n >= 1 && n <= 32) {
			let o = [];
			for (let i = 0; i < 4; i++) { let b = n >= 8 ? 8 : (n > 0 ? n : 0); push(o, 256 - (1 << (8 - b))); n -= b; }
			m = join('.', o);
		}
	}
	return [v, m || '255.255.255.0'];
}

function run(args) {
 let p = fs.popen(join(' ', map(args, a => "'" + replace(''+a, /'/g, "'\\''") + "'")), 'r');
 if (!p) return '';
 let out = p.read('all') || ''; p.close(); return trim(out);
}
function reply(ok, message, extra) { let r={ok:ok,message:message}; if(extra) for(let k in extra) r[k]=extra[k]; return r; }
function valid(s,re,max) {return type(s)=='string' && length(s)<=max && match(s,re)!=null;}
function ip(s) {if(!valid(s,/^[0-9.]+$/,15))return false;let a=split(s,'.');if(length(a)!=4)return false;for(let n in a)if(!match(n,/^[0-9]{1,3}$/)||+n>255)return false;return true;}
function ipnum(s) {let n=0;for(let v in split(s,'.'))n=n*256+(+v);return n;}
function exists(name) {return run(['/bin/sh','-c','command -v '+name+' >/dev/null 2>&1 && echo yes'])=='yes';}
function readjson(path) {try{return json(fs.readfile(path)||'{}');}catch(e){return {};}}
function portBusy(c,device) {
 let busy=false;
 for(let upper in fs.glob('/sys/class/net/'+device+'/upper_*')||[])if(replace(upper,/^.*\//,'')!='upper_br-npout')busy=true;
 c.foreach('network','device',s=>{if(s['.name']!='npout_bridge'&&index(s.ports||[],device)>=0)busy=true;});
 for(let name in ['lan','wan']){let d=c.get('network',name,'device')||'';if(d==device||index(d,device+'.')==0)busy=true;}
 return busy;
}
function profileList(c) {
 let out=[];c.foreach('netpilot','vpn_profile',p=>push(out,{id:p['.name'],name:p.name,mode:p.mode,protocol:p.protocol||p.mode,endpoint:p.endpoint||'',device:p.device||'',engine:p.engine||'',subscription:p.subscription||'',obsolete:p.obsolete=='1'}));return out;
}
function tunnelState(c) {
 let mode=c.get('netpilot','main','proxy_mode')||'off',id=c.get('netpilot','main','active_profile')||'';
 let dev=index(['off','blocked'],mode)<0?run(['/usr/libexec/netpilot/vpn-control.sh','device',mode]):'';
 let health=split(trim(fs.readfile('/var/run/netpilot-health.'+(id||mode))||''),' '),stamp=+(health[0]||0);
 let handshakes=mode=='wireguard'&&dev?run(['/usr/bin/wg','show',dev,'latest-handshakes']):'',age=null;
 for(let ln in split(handshakes,'\n')){let f=split(trim(ln),/[ \t]+/);if(+f[1]>0){let v=time()-(+f[1]);if(v>=0&&(age==null||v<age))age=v;}}
 let validDevice=valid(dev,/^[A-Za-z0-9_.:-]{1,24}$/,24),flags=validDevice?+(fs.readfile('/sys/class/net/'+dev+'/flags')||'0'):0;
 return {mode:mode,profile_id:id,name:id?(c.get('netpilot',id,'name')||id):'اتصال قبلی',protocol:id?(c.get('netpilot',id,'protocol')||mode):mode,device:dev,up:!!(flags&1),health_ok:health[1]=='ok'&&time()-stamp<60,checked_at:stamp,handshake_age:age,rx:validDevice?+(fs.readfile('/sys/class/net/'+dev+'/statistics/rx_bytes')||0):0,tx:validDevice?+(fs.readfile('/sys/class/net/'+dev+'/statistics/tx_bytes')||0):0,connected_at:+(fs.readfile('/var/run/netpilot-profile-connected')||0)};
}
function privateRequest(action,payload) {
 fs.mkdir('/etc/netpilot',0o700);
 let token=replace(trim(fs.readfile('/proc/sys/kernel/random/uuid')||''),/-/g,'');
 if(!match(token,/^[a-f0-9]{32}$/))return reply(false,'خطای ساخت شناسه');
 let path='/etc/netpilot/.request-'+token;
 if(!fs.writefile(path,sprintf('%J',payload)))return reply(false,'خطای نوشتن');fs.chmod(path,0o600);
 let command=action=='bypass'?['/usr/bin/ucode','/usr/libexec/netpilot/bypass.uc','save',path]:['/usr/bin/ucode','/usr/libexec/netpilot/profiles.uc','rename',path];
 let raw=run(command);fs.unlink(path);try{return json(raw);}catch(e){return reply(false,'پاسخ نامعتبر از سرویس');}
}
function profileRename(a){if(!valid(a.id,/^p[0-9a-f]{12}$/,13))return reply(false,'پروفایل نامعتبر');return privateRequest('rename',a);}
function bypassState(c){
 let catalog=readjson('/usr/share/netpilot/bypass-catalog.json'),countries=[];
 for(let cc in catalog.countries||[]){let file='/etc/netpilot/bypass/'+cc.id+'.txt',text=fs.readfile(file)||'';push(countries,{...cc,ready:!!length(text),prefixes:length(filter(split(text,'\n'),s=>length(s))),updated:+(fs.readfile('/etc/netpilot/bypass/'+cc.id+'.updated')||0)});}
 let caps=run(['/usr/sbin/dnsmasq','--version']);
 return {enabled:c.get('netpilot','bypass','enabled')=='1',scope:'lan',services:c.get('netpilot','bypass','services')||[],countries:c.get('netpilot','bypass','countries')||[],custom:c.get('netpilot','bypass','custom')||[],catalog:catalog.services||[],country_catalog:countries,dns_ready:!!match(caps,/(^| )nftset( |\n)/),applied:readjson('/var/run/netpilot-bypass/applied.json'),download_log:substr(fs.readfile('/var/run/netpilot-country.log')||'',-2000),install_log:substr(fs.readfile('/var/run/netpilot-dns-install.log')||'',-2000)};
}
function bypassSave(a){
 let payload;try{payload=json(a.payload||'null');}catch(e){return reply(false,'تنظیمات نامعتبر');}
 let r=privateRequest('bypass',payload);if(!r.ok)return r;
 let raw=run(['/usr/libexec/netpilot/bypass.sh','apply']);return reply(index(raw,'OK:')==0,raw||'اعمال Bypass ناموفق بود');
}
function bypassCountry(a){
 if(index(['ru','tr','ae','sa','af','iq','qa'],a.country)<0)return reply(false,'کشور نامعتبر');
 let raw=run(['/bin/sh','-c','/usr/libexec/netpilot/bypass-country.sh '+a.country+' >/var/run/netpilot-country.log 2>&1 </dev/null & echo OK']);
 return reply(raw=='OK','دریافت فهرست کشور شروع شد؛ وضعیت را تازه‌سازی کنید.');
}
function bypassEngine(){let raw=run(['/bin/sh','-c','/usr/libexec/netpilot/install-bypass-dns.sh >/var/run/netpilot-dns-install.log 2>&1 </dev/null & echo OK']);return reply(raw=='OK','آماده‌سازی DNS از بسته‌های رسمی امضاشده شروع شد؛ گزارش نصب را بررسی کنید.');}
function cpuCount(){let n=0;for(let l in split(fs.readfile('/proc/cpuinfo')||'','\n'))if(match(l,/^processor[ \t]*:/))n++;return n||1;}
// Hottest thermal zone in °C, or null when the board has no sensor (VMware).
function temperature(){let t=null;for(let z in fs.glob('/sys/class/thermal/thermal_zone*/temp')||[]){let v=+trim(fs.readfile(z)||'');if(v>1000&&v<150000&&(t==null||v/1000>t))t=v/1000;}return t;}
function systemStatus(){
 let info=bus.call('system','info',{})||{},board=bus.call('system','board',{})||{};
 let disk=split(trim(run(['/bin/sh','-c',"df -kP / | awk 'NR==2 {print $2,$3,$4}'"])),/[ \t]+/);
 return reply(true,'وضعیت سیستم',{uptime:+info.uptime||0,localtime:+info.localtime||0,load:map(info.load||[],v=>v/65536),memory:info.memory||{},board:board.model||board.board_name||'',kernel:board.kernel||'',release:board.release||{},disk:{total:(+disk[0]||0)*1024,used:(+disk[1]||0)*1024,free:(+disk[2]||0)*1024},cpus:cpuCount(),temperature:temperature()});
}
function systemLog(){
 let lines=split(run(['/sbin/logread','-l','100']),'\n'),hidden=false,out=[];
 for(let line in lines){let low=lc(line);if(index(low,'begin ')>=0&&(index(low,'private key')>=0)){hidden=true;push(out,'[اطلاعات حساس حذف شد]');continue;}if(hidden){if(index(low,'end ')>=0)hidden=false;continue;}if(match(low,/(password|passwd|private.?key|preshared.?key|authorization|bearer|token|secret)/))push(out,'[اطلاعات حساس حذف شد]');else push(out,line);}
 return reply(true,'گزارش سیستم',{output:join('\n',out)});
}
function profileSave(a) {
 let required={wireguard:'wg',openvpn:'openvpn',awg:'netpilot-awg',proxy:'sing-box',openconnect:'openconnect',l2tp:'xl2tpd',pptp:'pppd'};
 if(!required[a.mode]||!exists(required[a.mode]))return reply(false,'موتور این پروتکل نصب نشده است؛ ابتدا بستهٔ سازگار و فضای آزاد بررسی شود.');
 if(!valid(a.name,/^[^\r\n]+$/,100)||type(a.payload)!='string'||length(a.payload)>786432)return reply(false,'نام یا پروفایل نامعتبر');
 let payload;try{payload=json(a.payload);}catch(e){return reply(false,'اطلاعات پروفایل نامعتبر');}
 fs.mkdir('/etc/netpilot',0o700);fs.mkdir('/etc/netpilot/profiles',0o700);
 let token=replace(trim(fs.readfile('/proc/sys/kernel/random/uuid')||''),/-/g,'');
 if(!match(token,/^[a-f0-9]{32}$/))return reply(false,'خطای ساخت شناسه');
 let file='/etc/netpilot/profiles/.request-'+token;
 if(!fs.writefile(file,sprintf('%J',{name:a.name,mode:a.mode,payload:payload})))return reply(false,'خطای نوشتن');
 fs.chmod(file,0o600);
 let raw=run(['/usr/bin/ucode','/usr/libexec/netpilot/profiles.uc','save',file]);fs.unlink(file);
 try{return json(raw);}catch(e){return reply(false,'ذخیره پروفایل ناموفق بود؛ گزارش سیستم را بررسی کنید.');}
}
function profileConnect(a) {
 if(a.id&&!valid(a.id,/^p[0-9a-f]{12}$/,13))return reply(false,'پروفایل نامعتبر');
 let c=uci.cursor();if(a.id&&!c.get('netpilot',a.id))return reply(false,'پروفایل پیدا نشد');
 c.set('netpilot','failover','failover');c.set('netpilot','failover','enabled','0');c.commit('netpilot');
 let raw=run(['/usr/libexec/netpilot/profile-control.sh',a.id?'connect':'disconnect',a.id||'']);
 let steps=[];for(let line in split(fs.readfile('/var/run/netpilot-connect.'+(a.id||'off'))||'','\n')){let f=split(line,'\t');if(length(f)==2)push(steps,{time:+f[0],stage:f[1]});}
 return reply(index(raw,'OK:')==0,raw||'اتصال ناموفق؛ خروجی مسدود می‌ماند.',{steps:steps,verified:tunnelState(uci.cursor()).health_ok});
}
function profileDelete(a) {
 if(!valid(a.id,/^p[0-9a-f]{12}$/,13))return reply(false,'پروفایل نامعتبر');
 let raw=run(['/usr/bin/ucode','/usr/libexec/netpilot/profiles.uc','delete',a.id]);try{return json(raw);}catch(e){return reply(false,'حذف پروفایل ناموفق');}
}
function profileFailover(a) {
 let c=uci.cursor(),order=c.get('netpilot','failover','profile_order')||[];
 let primary=a.primary||order[0]||'',backup=a.backup||order[1]||'';
 if(!valid(primary,/^p[0-9a-f]{12}$/,13)||!valid(backup,/^p[0-9a-f]{12}$/,13)||primary==backup||!c.get('netpilot',primary)||!c.get('netpilot',backup))return reply(false,'دو پروفایل ذخیره‌شده متفاوت انتخاب کنید.');
 let values={failures:+a.failures||3,interval:+a.interval||10,timeout:+a.timeout||4,recovery:+a.recovery||300};
 for(let k in values)if(values[k]!=int(values[k]))return reply(false,'زمان و تعداد بررسی باید عدد صحیح باشند.');
 if(values.failures<1||values.failures>20||values.interval<5||values.interval>300||values.timeout<2||values.timeout>15||values.recovery<10||values.recovery>3600)return reply(false,'محدوده سیاست Failover نامعتبر است.');
 let ret=a.return_mode||'auto',method=a.probe_method||'https',target=a.probe_target||'1.1.1.1';
 if(index(['auto','manual'],ret)<0||index(['https','ping'],method)<0||!ip(target))return reply(false,'روش بررسی یا بازگشت نامعتبر است.');
 c.set('netpilot','failover','failover');c.set('netpilot','failover','enabled',a.enabled?'1':'0');if(a.enabled&&c.get('netpilot','autobest')=='autobest')c.set('netpilot','autobest','enabled','0');
 c.set('netpilot','failover','profile_order',[primary,backup]);
 for(let k in values)c.set('netpilot','failover',k,''+values[k]);
 c.set('netpilot','failover','return_mode',ret);c.set('netpilot','failover','probe_method',method);c.set('netpilot','failover','probe_target',target);c.commit('netpilot');
 fs.unlink('/var/run/netpilot-failover/failures');fs.unlink('/var/run/netpilot-failover/primary-since');
 if(a.enabled&&c.get('netpilot','main','active_profile')!=primary){
  let raw=run(['/usr/libexec/netpilot/profile-control.sh','connect',primary]);
  if(index(raw,'OK:')!=0){run(['/usr/libexec/netpilot/apply-mode.sh','blocked']);let fresh=uci.cursor();fresh.set('netpilot','main','proxy_mode','blocked');fresh.commit('netpilot');}
 }
 run(['/etc/init.d/netpilot-failover','restart']);
 return reply(true,a.enabled?'سیاست و ترتیب پروفایل‌ها ذخیره شد؛ پایش فعال است.':'پایش متوقف شد؛ ترتیب و سیاست ذخیره‌شده حفظ شد.');
}
function diagnostic(a) {
 if((a.route!='wan'&&a.route!='active'&&!valid(a.route,/^p[0-9a-f]{12}$/,13))||index(['ping','https'],a.method)<0||!valid(a.host,/^[A-Za-z0-9][A-Za-z0-9.-]*$/,253))return reply(false,'مسیر یا مقصد تست نامعتبر');
 let raw=run(['/usr/libexec/netpilot/diagnostic.sh',a.route,a.method,a.host]);
 return reply(true,'تست اجرا شد',{passed:index(raw,'RESULT: PASS')>=0,output:substr(raw,-8000),request:{route:a.route,method:a.method,host:a.host}});
}
function serverState(c){
 let configured=c.get('network','wgserver','proto')=='wireguard'&&!!fs.stat('/etc/netpilot/wgserver.pub'),rows=[];
 let live=run(['/usr/bin/wg','show','wgserver','latest-handshakes']),seen={};
 for(let ln in split(live,'\n')){let f=split(trim(ln),/[ \t]+/);if(length(f)>1)seen[f[0]]=+f[1];}
 c.foreach('network','wireguard_wgserver',p=>push(rows,{id:p['.name'],name:p.description||p['.name'],addresses:p.allowed_ips||[],last_handshake:seen[p.public_key]||0}));
 return {configured:configured,up:configured&&length(run(['/sbin/ip','link','show','dev','wgserver']))>0,port:c.get('network','wgserver','listen_port')||'51820',address:(c.get('network','wgserver','addresses')||['10.91.0.1/24'])[0],lan_access:c.get('netpilot','main','server_lan_access')=='1',peers:rows};
}
function serverLan(a){
 let c=uci.cursor(),on=!!a.enabled;
 c.set('netpilot','main','server_lan_access',on?'1':'0');c.commit('netpilot');
 // Same section server-init.sh manages, so a later re-init keeps the choice.
 c.delete('firewall','netpilot_server_to_lan');
 if(on){c.set('firewall','netpilot_server_to_lan','forwarding');c.set('firewall','netpilot_server_to_lan','src','netpilot_server');c.set('firewall','netpilot_server_to_lan','dest','lan');}
 c.commit('firewall');
 run(['/etc/init.d/firewall','reload']);
 return reply(true,on?'کاربران VPN حالا به دستگاه‌های شبکه خانه دسترسی دارند.':'دسترسی کاربران VPN به شبکه خانه بسته شد؛ فقط اینترنت دارند.');
}
function serverPeerDelete(a){
 if(!valid(a.id,/^npwgserver_peer_[0-9]{1,3}$/,24))return reply(false,'شناسه کاربر نامعتبر');
 let c=uci.cursor(),key=c.get('network',a.id,'public_key');if(!key)return reply(false,'کاربر پیدا نشد');
 let raw=run(['/usr/bin/wg','set','wgserver','peer',key,'remove']);
 c.delete('network',a.id);c.commit('network');bus.call('network','reload',{});
 let n=replace(a.id,/^npwgserver_peer_/,'');fs.unlink('/etc/netpilot/clients/'+n+'.key');fs.unlink('/etc/netpilot/clients/'+n+'.pub');
 return reply(true,'دسترسی کاربر حذف شد');
}
function subscriptionState(c){
 let groups=[];c.foreach('netpilot','vpn_subscription',s=>{let count=0;c.foreach('netpilot','vpn_profile',p=>{if(p.subscription==s['.name'])count++;});push(groups,{id:s['.name'],name:s.name,host:s.host||'',count:count,status:s.status||'',updated:+s.updated||0,error:s.error||''});});
 let status=readjson('/var/run/netpilot-subtest/status.json'),results={};
 for(let file in fs.glob('/var/run/netpilot-subtest/result-p*.json')||[]){let r=readjson(file);if(r.id)results[r.id]=r;}
 if(status.status=='running'&&status.pid&&!fs.stat('/proc/'+status.pid))status.status='error';
 status.completed=length(keys(results));return {groups:groups,test:status,results:results,xray_installed:exists('xray')};
}
function autobestState(c){
 let h=[];try{h=json(fs.readfile('/var/run/netpilot-autobest/history.json')||'[]');}catch(e){h=[];}
 let round=readjson('/var/run/netpilot-autobest/round.json');
 return {enabled:c.get('netpilot','autobest','enabled')=='1',interval:+c.get('netpilot','autobest','interval')||60,group:c.get('netpilot','autobest','group')||'all',
  margin:c.get('netpilot','autobest','margin')!=null?+c.get('netpilot','autobest','margin'):150,timeout:+c.get('netpilot','autobest','timeout')||5,
  refresh_hours:+c.get('netpilot','autobest','refresh_hours')||0,on_failure:c.get('netpilot','autobest','on_failure')!='0',
  running:round.status=='running',next:+(fs.readfile('/var/run/netpilot-autobest/next-run')||'0'),history:type(h)=='array'?h:[]};
}
function autobestSave(a){
 let c=uci.cursor(),interval=+a.interval,margin=+a.margin,timeout=+a.timeout,refresh=+a.refresh_hours,group=a.group||'all';
 if(index([5,10,15,30,60,180,360,720,1440],interval)<0)return reply(false,'فاصله بررسی نامعتبر است.');
 if(index([50,150,300],margin)<0)return reply(false,'حساسیت نامعتبر است.');
 if(timeout!=int(timeout)||timeout<3||timeout>15)return reply(false,'مهلت آزمون باید ۳ تا ۱۵ ثانیه باشد.');
 if(index([0,6,12,24],refresh)<0)return reply(false,'فاصله به‌روزرسانی اشتراک نامعتبر است.');
 if(group!='all'&&group!='manual'&&(!valid(group,/^s[0-9a-f]{12}$/,13)||c.get('netpilot',group)!='vpn_subscription'))return reply(false,'اشتراک انتخاب‌شده پیدا نشد.');
 if(a.enabled&&(!exists('xray')))return reply(false,'برای انتخاب خودکار، موتور Xray باید نصب باشد.');
 c.set('netpilot','autobest','autobest');c.set('netpilot','autobest','enabled',a.enabled?'1':'0');
 c.set('netpilot','autobest','interval',''+interval);c.set('netpilot','autobest','margin',''+margin);c.set('netpilot','autobest','timeout',''+timeout);
 c.set('netpilot','autobest','refresh_hours',''+refresh);c.set('netpilot','autobest','group',group);c.set('netpilot','autobest','on_failure',a.on_failure===false?'0':'1');
 let off=a.enabled&&c.get('netpilot','failover','enabled')=='1';if(off)c.set('netpilot','failover','enabled','0');
 c.commit('netpilot');
 if(a.enabled){run(['/etc/init.d/netpilot-autobest','enable']);run(['/etc/init.d/netpilot-autobest','start']);}
 return reply(true,a.enabled?(off?'انتخاب خودکار روشن شد و Failover خاموش شد.':'انتخاب خودکار روشن شد.'):'انتخاب خودکار خاموش شد.');
}
function autobestRun(){
 if(!exists('xray'))return reply(false,'موتور Xray نصب نیست.');
 if(readjson('/var/run/netpilot-autobest/round.json').status=='running'||readjson('/var/run/netpilot-subtest/status.json').status=='running'&&fs.stat('/proc/'+readjson('/var/run/netpilot-subtest/status.json').pid))return reply(false,'یک سنجش در حال اجراست؛ کمی صبر کن.');
 let raw=run(['/bin/sh','-c','/usr/libexec/netpilot/autobest.sh run manual >/dev/null 2>&1 </dev/null & echo OK']);
 return reply(raw=='OK','سنجش همه سرورها شروع شد؛ اگر سرور بهتری پیدا شود، اتصال عوض می‌شود.');
}
function subscriptionAction(action,a){
 if(index(['add','refresh','test','link'],action)>=0&&(!exists('xray')||!exists('sing-box')))return reply(false,trim(fs.readfile('/usr/share/netpilot/TARGET')||'')=='whw01'?'مسیر اشتراک و لینک Outline در این نسخه به Xray و sing-box نیاز دارد؛ این دو موتور به علت محدودیت فضای WHW01 نصب نشده‌اند.':'اشتراک و لینک‌ها به Xray و sing-box نیاز دارند. با SSH نصب کن: apk update && apk add xray-core sing-box kmod-tun');
 if(index(['refresh','delete','test'],action)>=0&&a.id!='manual'&&!(action=='test'&&a.id=='all')&&!valid(a.id,/^s[0-9a-f]{12}$/,13))return reply(false,'شناسه اشتراک نامعتبر');
 fs.mkdir('/etc/netpilot',0o700);fs.mkdir('/etc/netpilot/subscriptions',0o700);
 if(action=='refresh'){
  let raw=run(['/bin/sh','-c','/usr/libexec/netpilot/subscription-refresh.sh '+a.id+' >/dev/null 2>&1 </dev/null & echo OK']);return reply(raw=='OK','دریافت و به‌روزرسانی اشتراک آغاز شد.');
 }
 if(action=='test'){
  if(!exists('xray'))return reply(false,'بسته کامل موتور Xray باید نصب باشد.');
  let status=readjson('/var/run/netpilot-subtest/status.json');if(status.status=='running'&&status.pid&&fs.stat('/proc/'+status.pid))return reply(false,'آزمون دیگری در حال اجراست؛ تا پایان آن صبر کنید.');
  let timeout=+a.timeout||5;if(timeout!=int(timeout)||timeout<3||timeout>15)return reply(false,'مهلت آزمون باید ۳ تا ۱۵ ثانیه باشد.');
  let raw=run(['/bin/sh','-c','/usr/libexec/netpilot/subscription-test.sh '+a.id+' '+(a.connect?'1':'0')+' '+timeout+' >/dev/null 2>&1 </dev/null & echo OK']);return reply(raw=='OK','سنجش مستقل کانفیگ‌ها شروع شد؛ اتصال جاری تا انتخاب نهایی تغییر نمی‌کند.');
 }
 if(action=='delete'){let raw=run(['/usr/bin/ucode','/usr/libexec/netpilot/subscriptions.uc','delete',a.id]);try{return json(raw);}catch(e){return reply(false,'حذف اشتراک ناموفق');}}
 let token=replace(trim(fs.readfile('/proc/sys/kernel/random/uuid')||''),/-/g,''),file='/etc/netpilot/subscriptions/.request-'+token;
 if(!match(token,/^[a-f0-9]{32}$/))return reply(false,'خطای شناسه');
 if(!fs.writefile(file,sprintf('%J',a)))return reply(false,'خطای نوشتن');fs.chmod(file,0o600);
 let command=action=='link'?['/usr/bin/ucode','/usr/libexec/netpilot/profiles.uc','import-link',file]:['/usr/bin/ucode','/usr/libexec/netpilot/subscriptions.uc','add',file];
 let raw=run(command);fs.unlink(file);let r;try{r=json(raw);}catch(e){return reply(false,'پاسخ نامعتبر از واردکننده');}
 if(r.ok&&action=='add')run(['/bin/sh','-c','/usr/libexec/netpilot/subscription-refresh.sh '+r.id+' >/dev/null 2>&1 </dev/null & echo OK']);return r;
}
function state() {
 let c=uci.cursor(), devices=[], limits=[], deviceRoutes=[];
 c.foreach('netpilot','device_route',s=>push(deviceRoutes,{ip:s.ip,route:s.route,mac:s.mac}));
 for(let path in fs.glob('/sys/class/net/*')||[]) {let name=replace(path,/^.*\//,'');if(match(name,/^(eth[0-9]+|lan[0-9]*)$/))push(devices,name);}
 c.foreach('netpilot','device_limit',s=>push(limits,{ip:s.ip,mac:s.mac,rate:+s.rate||0,quota:+s.quota||0}));
 let active=c.get('netpilot','main','proxy_mode')||'off';
 let ts=exists('tailscale')?readjson('/var/run/netpilot-tailscale.json'):{};
 let accounting=readjson('/var/run/netpilot-accounting.json');
 let expires=+(fs.readfile('/etc/netpilot/support.expires')||'0');
 let login=fs.readfile('/etc/netpilot/tailscale-login.log')||'';
 let url=match(login,/https:\/\/login\.tailscale\.com\/[a-zA-Z0-9/_-]+/);
 return reply(true,'وضعیت سرویس‌ها',{version:trim(fs.readfile('/usr/share/netpilot/VERSION')||''),device_routes:deviceRoutes,subscriptions:subscriptionState(c),autobest:autobestState(c),server:serverState(c),bypass:bypassState(c),profiles:profileList(c),tunnel:tunnelState(c),routing:{iran_count:+(fs.readfile('/etc/netpilot/iran-count')||0),iran_updated:trim(fs.readfile('/etc/netpilot/iran-updated')||''),policy:'LAN: Iran/private direct; foreign VPN. VPN-OUT: all VPN.'},devices:devices,free_devices:filter(devices,d=>!portBusy(c,d)),active:active,
  output:{device:c.get('network','npout_bridge','ports')||[],ip:c.get('network','npout','ipaddr')||'192.168.42.1',enabled:!!c.get('network','npout')},
  failover:{enabled:c.get('netpilot','failover','enabled')=='1',order:c.get('netpilot','failover','order')||[],profile_order:c.get('netpilot','failover','profile_order')||[],policy:{failures:+c.get('netpilot','failover','failures')||3,interval:+c.get('netpilot','failover','interval')||10,timeout:+c.get('netpilot','failover','timeout')||4,recovery:+c.get('netpilot','failover','recovery')||300,return_mode:c.get('netpilot','failover','return_mode')||'auto',probe_method:c.get('netpilot','failover','probe_method')||'https',probe_target:c.get('netpilot','failover','probe_target')||'1.1.1.1'},failures:+(fs.readfile('/var/run/netpilot-failover/failures')||'0'),last_switch:trim(fs.readfile('/var/run/netpilot-failover/last-switch')||'')},
  support:{expires:expires,admin:trim(fs.readfile('/etc/netpilot/support.admin')||''),login_url:url?url[0]:'',backend:ts.BackendState||''},
  accounting:accounting,limits:limits,install_log:substr(fs.readfile('/tmp/netpilot-install.log')||'',-4000),
  configured:{wireguard:!!c.get('network','wgclient','private_key'),proxy:!!fs.stat('/etc/netpilot/sing-box.json'),openvpn:!!fs.stat('/etc/netpilot/openvpn-active.ovpn'),openconnect:!!c.get('network','np_openconnect'),awg:!!fs.stat('/etc/netpilot/awg/awgclient.conf'),l2tp:!!c.get('network','np_l2tp'),pptp:!!c.get('network','np_pptp')}});
}
function install(a) {
 if(index(['wireguard','openvpn','openconnect','singbox','tailscale','l2tp','pptp','awg'],a.engine)<0)return reply(false,'موتور نامعتبر');
 if(a.engine=='awg')return reply(false,'موتور AWG userspace در بسته کامل ارتقا موجود است؛ نسخه متناسب با معماری دستگاه را نصب کنید.');
 let result=run(['/bin/sh','-c','/usr/libexec/netpilot/install-engine.sh '+a.engine+' >/tmp/netpilot-install.log 2>&1 </dev/null & echo OK']);
 return reply(result=='OK','نصب در پس‌زمینه شروع شد؛ گزارش نصب و وضعیت موتور را تازه‌سازی کنید.');
}
function selectOvpn(a) {
 if(!valid(a.name,/^[A-Za-z0-9_-]{1,36}\.ovpn$/,41))return reply(false,'نام نامعتبر');
 let text=fs.readfile('/etc/netpilot/imports/openvpn/'+a.name);
 if(!text)return reply(false,'پروفایل پیدا نشد');
 if(!match(text,/<ca>/) && !match(text,/(^|\n)peer-fingerprint[ \t]+/))return reply(false,'گواهی CA یا fingerprint سرور برای اعتبارسنجی TLS لازم است.');
 if(match(text,/(^|\n)auth-user-pass[ \t]*(\n|$)/)&&!length(a.username))return reply(false,'این پروفایل به نام کاربری و رمز OpenVPN نیاز دارد.');
 if(!valid(a.username,/^[^\r\n]*$/,128)||!valid(a.password,/^[^\r\n]*$/,256))return reply(false,'اطلاعات ورود نامعتبر');
 if(a.validation_only)return reply(true,'validated',{prepared:{content:text,auth:a.username?a.username+'\n'+a.password+'\n':''}});
 if(!fs.writefile('/etc/netpilot/openvpn-active.ovpn',text))return reply(false,'خطای نوشتن');
 fs.chmod('/etc/netpilot/openvpn-active.ovpn',0o600);
 if(a.username) {fs.writefile('/etc/netpilot/openvpn-auth',a.username+'\n'+a.password+'\n');fs.chmod('/etc/netpilot/openvpn-auth',0o600);}
 else fs.unlink('/etc/netpilot/openvpn-auth');
 run(['/etc/init.d/netpilot-openvpn','stop']);
 return reply(true,'پروفایل OpenVPN انتخاب شد؛ با دکمه اتصال آن را فعال کنید.');
}
function native(a) {
 if(index(['openconnect','l2tp','pptp'],a.kind)<0 || !valid(a.server,/^[A-Za-z0-9][A-Za-z0-9.:-]*$/,253) || !valid(a.username,/^[^\r\n]{1,128}$/,128) || !valid(a.password,/^[^\r\n]+$/,256))return reply(false,'سرور و اطلاعات ورود معتبر لازم است.');
 if(a.certificate && !valid(a.certificate,/^(sha256:|pin-sha256:)[A-Za-z0-9+/=:]+$/,120))return reply(false,'pin گواهی نامعتبر');
 if(a.validation_only)return reply(true,'validated',{prepared:{proto:a.kind,server:a.kind=='openconnect'?'https://'+a.server:a.server,username:a.username,password:a.password,defaultroute:'0',peerdns:'0',auto:'0',vpn_protocol:a.kind=='openconnect'?'anyconnect':'',serverhash:a.certificate||''}});
 let c=uci.cursor(),name='np_'+a.kind;
 c.set('network',name,'interface');
 c.set('network',name,'proto',a.kind);
 c.set('network',name,'server',a.kind=='openconnect'?'https://'+a.server:a.server);
 c.set('network',name,'username',a.username);c.set('network',name,'password',a.password);
 c.set('network',name,'defaultroute','0');c.set('network',name,'peerdns','0');c.set('network',name,'auto','0');
 if(a.kind=='openconnect') {c.set('network',name,'vpn_protocol','anyconnect');if(a.certificate)c.set('network',name,'serverhash',a.certificate);else c.delete('network',name,'serverhash');}
 c.commit('network');fs.chmod('/etc/config/network',0o600);bus.call('network','reload',{});
 run(['/sbin/ifdown',name]);
 return reply(true,'پروفایل ذخیره شد؛ برای برقراری اتصال موتور مربوط باید نصب باشد.');
}
function saveAwg(a) {
 if(type(a.content)!='string'||length(a.content)>65536)return reply(false,'فایل نامعتبر');
 let output=[],section='',privateKey=false,publicKey=false;
 for(let line in split(replace(a.content,/\r/g,''),'\n')) {
  let ln=trim(line);if(!length(ln)||match(ln,/^[#;]/))continue;
  if(ln=='[Interface]'){section='interface';push(output,ln);push(output,'Table = off');continue;}
  if(ln=='[Peer]'){section='peer';push(output,ln);continue;}
  let m=match(ln,/^([A-Za-z][A-Za-z0-9]*)[ \t]*=[ \t]*(.+)$/);
  if(!m)return reply(false,'خط کانفیگ نامعتبر');
  let key=m[1],value=m[2];
  if(index(['PreUp','PostUp','PreDown','PostDown','SaveConfig'],key)>=0)return reply(false,'اجرای hook در کانفیگ وارداتی مجاز نیست.');
  if(key=='Table'||key=='DNS')continue;
  let allowed=section=='interface'?['PrivateKey','Address','ListenPort','MTU','Jc','Jmin','Jmax','S1','S2','S3','S4','H1','H2','H3','H4','I1','I2','I3','I4','I5','HeaderProtectionKey','ContentPaddingAddition','RandomTrailers','DisableCookies']:['PublicKey','PresharedKey','AllowedIPs','Endpoint','PersistentKeepalive'];
  if(index(allowed,key)<0)return reply(false,'پارامتر ناشناخته: '+key);
  if(key=='HeaderProtectionKey'&&!match(value,/^[A-Za-z0-9+/]{43}=$/))return reply(false,'کلید محافظت هدر باید کلید معتبر ۳۲ بایتی باشد.');
  if(key=='ContentPaddingAddition'){
   if(!match(value,/^[0-9]{1,5}(-[0-9]{1,5})?$/))return reply(false,'بازه ContentPaddingAddition نامعتبر');
   let range=split(value,'-');if(+range[0]>65535||(length(range)>1&&(+range[1]>65535||+range[1]<+range[0])))return reply(false,'بازه ContentPaddingAddition نامعتبر');
  }
  if(index(['RandomTrailers','DisableCookies'],key)>=0&&index(['true','false','yes','no','on','off','1','0'],lc(value))<0)return reply(false,'مقدار گزینه روشن/خاموش AWG نامعتبر');
  if(key=='PrivateKey')privateKey=match(value,/^[A-Za-z0-9+/]{43}=$/)!=null;
  if(key=='PublicKey')publicKey=match(value,/^[A-Za-z0-9+/]{43}=$/)!=null;
  push(output,key+' = '+value);
 }
 if(!privateKey||!publicKey)return reply(false,'کلید خصوصی/عمومی معتبر پیدا نشد.');
 if(a.validation_only)return reply(true,'validated',{prepared:join('\n',output)+'\n'});
 fs.mkdir('/etc/netpilot/awg',0o700);fs.writefile('/etc/netpilot/awg/awgclient.conf',join('\n',output)+'\n');fs.chmod('/etc/netpilot/awg/awgclient.conf',0o600);
 return reply(true,'پروفایل AWG ذخیره شد؛ برای اتصال، موتور userspace همراه NetPilot یا awg-quick سازگار لازم است.');
}
function output(a) {
 let c=uci.cursor();
 if(!valid(a.device,/^(eth[0-9]+|lan[0-9]*)$/,16)||!fs.stat('/sys/class/net/'+a.device)||!ip(a.ip))return reply(false,'پورت فیزیکی و IPv4 معتبر انتخاب کنید.');
 let oct=split(a.ip,'.');if(+oct[3]==0||+oct[3]==255)return reply(false,'آدرس network یا broadcast مجاز نیست.');
 let busy=portBusy(c,a.device);
 if(busy)return reply(false,'این پورت در LAN/WAN استفاده می‌شود؛ کارت شبکه یا پورت آزاد انتخاب کنید.');
 let la=npAddr(c,'lan'),lan=la[0],mask=la[1];
 if(ip(lan)&&((ipnum(lan)&ipnum(mask))==(ipnum(a.ip)&ipnum(mask))))return reply(false,'شبکه خروجی با LAN هم‌پوشانی دارد.');
 let w=bus.call('network.interface.wan','status',{})||{};
 for(let address in w['ipv4-address']||[]) {let bits=min(+address.mask,24);if((ipnum(address.address)>>(32-bits))==(ipnum(a.ip)>>(32-bits)))return reply(false,'شبکه خروجی با WAN هم‌پوشانی دارد.');}
 c.set('network','npout_bridge','device');c.set('network','npout_bridge','name','br-npout');c.set('network','npout_bridge','type','bridge');c.set('network','npout_bridge','ports',[a.device]);
 c.set('network','npout','interface');c.set('network','npout','device','br-npout');c.set('network','npout','proto','static');c.set('network','npout','ipaddr',a.ip);c.set('network','npout','netmask','255.255.255.0');
 c.set('dhcp','npout','dhcp');c.set('dhcp','npout','interface','npout');c.set('dhcp','npout','start','100');c.set('dhcp','npout','limit','150');c.set('dhcp','npout','leasetime','12h');c.set('dhcp','npout','dhcp_option',['6,1.1.1.1,9.9.9.9']);
 c.set('firewall','npout_zone','zone');c.set('firewall','npout_zone','name','npout');c.set('firewall','npout_zone','network',['npout']);c.set('firewall','npout_zone','input','REJECT');c.set('firewall','npout_zone','output','ACCEPT');c.set('firewall','npout_zone','forward','REJECT');
 c.set('firewall','npout_dhcp','rule');c.set('firewall','npout_dhcp','src','npout');c.set('firewall','npout_dhcp','proto','udp');c.set('firewall','npout_dhcp','dest_port','67');c.set('firewall','npout_dhcp','target','ACCEPT');
 c.set('firewall','npout_icmp','rule');c.set('firewall','npout_icmp','name','NetPilot firewall gateway monitor');c.set('firewall','npout_icmp','src','npout');c.set('firewall','npout_icmp','proto','icmp');c.set('firewall','npout_icmp','family','ipv4');c.set('firewall','npout_icmp','icmp_type',['echo-request']);c.set('firewall','npout_icmp','dest_ip',a.ip);c.set('firewall','npout_icmp','limit','20/second');c.set('firewall','npout_icmp','target','ACCEPT');
 for(let config in ['network','dhcp','firewall'])c.commit(config);
 // All destinations from this handoff must use proxy, before the Iran exception.
 let proxy=readjson('/etc/netpilot/sing-box.json');
 if(proxy.route) {proxy.route.rules=filter(proxy.route.rules||[],r=>!r.source_ip_cidr);let tail=proxy.route.rules;proxy.route.rules=[{source_ip_cidr:[a.ip+'/24'],action:'route',outbound:'proxy'},...tail];fs.writefile('/etc/netpilot/sing-box.json',sprintf('%J',proxy));fs.chmod('/etc/netpilot/sing-box.json',0o600);}
 let mode=c.get('netpilot','main','proxy_mode')||'off';
 if(mode=='proxy')run(['/etc/init.d/netpilot-proxy','restart']);
 let result=run(['/usr/libexec/netpilot/apply-mode.sh',mode]);
 if(index(result,'OK:')!=0)return reply(false,'خروجی پیکربندی شد اما محافظ مسیر فعال نشد؛ اتصال پورت را تا بررسی انجام ندهید.');
 run(['/bin/ubus','call','network','reload','{}']);run(['/etc/init.d/dnsmasq','restart']);
 return reply(true,'پورت خروجی اختصاصی فعال شد؛ WAN فایروال را به همین شبکه متصل کنید.');
}
function failover(a) {
 let modes=['wireguard','proxy','openvpn','openconnect','awg','l2tp','pptp'];
 if(index(modes,a.primary)<0||index(modes,a.backup)<0||a.primary==a.backup)return reply(false,'دو مسیر متفاوت انتخاب کنید.');
 let c=uci.cursor();c.set('netpilot','failover','failover');c.delete('netpilot','failover','profile_order');c.set('netpilot','failover','order',[a.primary,a.backup]);c.set('netpilot','failover','enabled',a.enabled?'1':'0');c.commit('netpilot');
 fs.unlink('/var/run/netpilot-failover/failures');fs.unlink('/var/run/netpilot-failover/primary-since');
 if(a.enabled) {let result=run(['/usr/libexec/netpilot/apply-mode.sh',a.primary]);if(index(result,'OK:')==0){c.set('netpilot','main','proxy_mode',a.primary);c.commit('netpilot');}else {run(['/usr/libexec/netpilot/apply-mode.sh','blocked']);c.set('netpilot','main','proxy_mode','blocked');c.commit('netpilot');}}
 return reply(true,a.enabled?'پایش فعال شد: سه شکست تا جابه‌جایی، پنج دقیقه سلامت برای بازگشت.':'Failover غیرفعال شد؛ مسیر فعلی حفظ شد.');
}
function support(a) {
 if(index(['login','enable','disable'],a.action)<0)return reply(false,'عملیات نامعتبر');
 if(a.action=='enable'&&(!ip(a.admin)||!match(a.admin,/^100\./)||+a.duration<300||+a.duration>86400))return reply(false,'IP شبکه Tailscale ادمین و مدت ۵ دقیقه تا ۲۴ ساعت لازم است.');
 let text=run(['/usr/libexec/netpilot/support.sh',a.action,a.admin||'', ''+(+a.duration||3600)]);
 return reply(index(text,'OK:')==0,text||'عملیات ناموفق؛ وضعیت Tailscale را بررسی کنید.');
}
function supportHub(a) {
 let act=a.action||'info';
 if(index(['info','status','start','stop','configure'],act)<0)return reply(false,'عملیات نامعتبر');
 let args=['/usr/bin/ucode','/usr/libexec/netpilot/support-hub.uc',act];
 if(act=='start'){if(+a.duration<300||+a.duration>86400)return reply(false,'مدت جلسه باید بین ۵ دقیقه تا ۲۴ ساعت باشد.');push(args,''+(+a.duration),a.autologin?'1':'0');}
 if(act=='configure'){if(!valid(a.url||'',/^(https:\/\/[A-Za-z0-9.-]{1,253}(:[0-9]{1,5})?\/?)?$/,300)||!valid(a.token||'',/^[A-Za-z0-9_-]{0,128}$/,128))return reply(false,'آدرس یا کد ثبت نامعتبر است.');push(args,a.url||'',a.token||'');}
 let r;try{r=json(run(args));}catch(e){return reply(false,'پاسخ نامعتبر از ماژول پشتیبانی');}
 if(type(r)!='object')return reply(false,'پاسخ نامعتبر از ماژول پشتیبانی');
 if(r.ok&&!r.message)r.message=act=='start'?'جلسه پشتیبانی شروع شد.':act=='stop'?'جلسه پشتیبانی بسته شد.':act=='configure'?'سرور پشتیبانی ذخیره شد.':'';
 return r;
}
function deviceRoute(a) {
 if(!ip(a.ip)||index(['auto','direct','vpn'],a.route)<0||!valid(a.mac,/^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/,17))return reply(false,'IP، MAC یا مسیر نامعتبر');
 let c=uci.cursor(),inside=false;
 for(let name in ['lan','npout']){let na=npAddr(c,name),addr=na[0],mask=na[1];if(ip(addr)&&ip(mask)&&a.ip!=addr&&(ipnum(a.ip)&ipnum(mask))==(ipnum(addr)&ipnum(mask)))inside=true;}
 if(!inside)return reply(false,'IP باید متعلق به LAN یا پورت خروجی باشد.');
 let id='route_'+replace(a.ip,/\./g,'_');
 if(a.route=='auto')c.delete('netpilot',id);else{c.set('netpilot',id,'device_route');c.set('netpilot',id,'ip',a.ip);c.set('netpilot',id,'route',a.route);c.set('netpilot',id,'mac',lc(a.mac));}
 c.commit('netpilot');
 let raw=run(['/usr/libexec/netpilot/apply-mode.sh',c.get('netpilot','main','proxy_mode')||'off']);
 return reply(index(raw,'OK:')==0,index(raw,'OK:')==0?'مسیر دستگاه ذخیره و اعمال شد.':'تنظیم ذخیره شد؛ اعمال مسیر ناموفق بود.');
}
function limits(a) {
 if(!match(''+a.rate,/^[0-9]{1,7}$/)||!match(''+a.quota,/^[0-9]{1,7}$/)||!ip(a.ip)||!valid(a.mac,/^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/,17)||+a.rate<0||+a.rate>10000||+a.quota<0||+a.quota>1000000)return reply(false,'محدودیت نامعتبر');
 let c=uci.cursor(),reserved=false;
 c.foreach('dhcp','host',s=>{if(lc(s.mac||'')==lc(a.mac)&&s.ip==a.ip)reserved=true;});
 if(!reserved)return reply(false,'برای اعمال محدودیت ابتدا IP همین دستگاه را در DHCP رزرو کنید.');
 let name='limit_'+replace(a.mac,/:/g,'');c.set('netpilot',name,'device_limit');
 c.set('netpilot',name,'mac',lc(a.mac));c.set('netpilot',name,'ip',a.ip);c.set('netpilot',name,'rate',''+(+a.rate));c.set('netpilot',name,'quota',''+(+a.quota));c.commit('netpilot');
 let result=run(['/usr/libexec/netpilot/accounting.sh','reset',a.ip]);
 if(index(result,'OK:')!=0)return reply(false,'محدودیت ذخیره شد اما اعمال nft ناموفق بود؛ گزارش سیستم را بررسی کنید.');
 return reply(true,'محدودیت اعمال شد؛ سهمیه از این لحظه تا راه‌اندازی مجدد یا ویرایش بعدی محاسبه می‌شود.');
}
return {netpilot_control:{
 state:{call:()=>state()},
 device_route:{args:{ip:'',route:'auto',mac:''},call:req=>deviceRoute(req.args)},
 subscription_add:{args:{name:'',url:''},call:req=>subscriptionAction('add',req.args)},
 subscription_refresh:{args:{id:''},call:req=>subscriptionAction('refresh',req.args)},
 subscription_delete:{args:{id:''},call:req=>subscriptionAction('delete',req.args)},
 subscription_test:{args:{id:'manual',connect:false,timeout:5},call:req=>subscriptionAction('test',req.args)},
 autobest_save:{args:{enabled:false,interval:60,group:'all',margin:150,timeout:5,refresh_hours:0,on_failure:true},call:req=>autobestSave(req.args)},
 autobest_run:{args:{},call:req=>autobestRun()},
 link_import:{args:{name:'',link:''},call:req=>subscriptionAction('link',req.args)},
 server_lan:{args:{enabled:false},call:req=>serverLan(req.args)},
 server_peer_delete:{args:{id:''},call:req=>serverPeerDelete(req.args)},
 profile_rename:{args:{id:'',name:''},call:req=>profileRename(req.args)},
 bypass_save:{args:{payload:''},call:req=>bypassSave(req.args)},
 bypass_country:{args:{country:''},call:req=>bypassCountry(req.args)},
 bypass_engine:{call:()=>bypassEngine()},
 system_status:{call:()=>systemStatus()},
 system_log:{call:()=>systemLog()},
 profile_save:{args:{name:'',mode:'',payload:''},call:req=>profileSave(req.args)},
 profile_connect:{args:{id:''},call:req=>profileConnect(req.args)},
 profile_delete:{args:{id:''},call:req=>profileDelete(req.args)},
 profile_failover:{args:{enabled:false,primary:'',backup:'',failures:3,interval:10,timeout:4,recovery:300,return_mode:'auto',probe_method:'https',probe_target:'1.1.1.1'},call:req=>profileFailover(req.args)},
 diagnostic:{args:{route:'active',method:'ping',host:'1.1.1.1'},call:req=>diagnostic(req.args)},
 // WHW01 has a few MB of flash: engines are installed there from SSH after checking space.
 install:{args:{engine:''},call:req=>trim(fs.readfile('/usr/share/netpilot/TARGET')||'')=='whw01'?reply(false,'نصب خودکار موتور روی WHW01 غیرفعال است؛ به‌علت فضای کم، موتور را با SSH و پس از بررسی فضا نصب کن.'):install(req.args)},
 openvpn:{args:{name:'',username:'',password:''},call:req=>selectOvpn(req.args)},
 native:{args:{kind:'',server:'',username:'',password:'',certificate:''},call:req=>native(req.args)},
 awg:{args:{content:''},call:req=>saveAwg(req.args)},
 output:{args:{device:'',ip:''},call:req=>output(req.args)},
 failover:{args:{enabled:false,primary:'wireguard',backup:'proxy'},call:req=>failover(req.args)},
 support:{args:{action:'',admin:'',duration:3600},call:req=>support(req.args)},
 support_hub:{args:{action:'',duration:3600,autologin:false,url:'',token:''},call:req=>supportHub(req.args)},
 limits:{args:{ip:'',mac:'',rate:0,quota:0},call:req=>limits(req.args)}
}};
