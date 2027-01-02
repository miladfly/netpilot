'use strict';
// Private profile store. Only metadata is returned to status/list callers.
let fs=require('fs'),uci=require('uci'),c=uci.cursor();
let DIR='/etc/netpilot/profiles';
function write(path,text){if(!fs.writefile(path,text))die('Profile write failed');fs.chmod(path,0o600);}
function validid(id){return type(id)=='string' && match(id,/^p[0-9a-f]{12}$/)!=null;}
function read(path){try{return json(fs.readfile(path)||'null');}catch(e){return null;}}
function idnew(){return 'p'+substr(replace(trim(fs.readfile('/proc/sys/kernel/random/uuid')||''),/-/g,''),0,12);}
function list(){let out=[];c.foreach('netpilot','vpn_profile',s=>push(out,{id:s['.name'],name:s.name,mode:s.mode,protocol:s.protocol||s.mode,device:s.device||'',endpoint:s.endpoint||'',created:+s.created||0}));return out;}
function load(id){if(!validid(id))die('Invalid profile ID');let p=read(DIR+'/'+id+'.json');if(!p||p.id!=id||!c.get('netpilot',id))die('Profile not found');return p;}
function put(name,mode,config,protocol,endpoint){
 if(type(name)!='string'||length(name)<1||length(name)>100||match(name,/[[:cntrl:]]/))die('Invalid profile name');
 if(length(list())>=64)die('Maximum 64 profiles');
 fs.mkdir('/etc/netpilot',0o700);fs.mkdir(DIR,0o700);fs.chmod(DIR,0o700);
 let id=idnew();if(!validid(id)||fs.stat(DIR+'/'+id+'.json'))die('Cannot allocate profile ID');
 let p={id:id,name:name,mode:mode,protocol:protocol||mode,config:config};
 let path=DIR+'/'+id+'.json';if(!fs.writefile(path+'.tmp',sprintf('%J',p)))die('Cannot save profile');fs.chmod(path+'.tmp',0o600);if(!fs.rename(path+'.tmp',path))die('Cannot commit profile');
 c.set('netpilot',id,'vpn_profile');if(type(config)=='object'&&config.engine=='xray')c.set('netpilot',id,'engine','xray');c.set('netpilot',id,'name',name);c.set('netpilot',id,'mode',mode);c.set('netpilot',id,'protocol',protocol||mode);c.set('netpilot',id,'endpoint',endpoint||'');c.set('netpilot',id,'created',''+time());
 if(index(['wireguard','openconnect','l2tp','pptp'],mode)>=0)c.set('netpilot',id,'device',(mode=='wireguard'?'nw':'nv')+substr(id,1));
 let used=[];c.foreach('netpilot','vpn_profile',x=>push(used,+(x.table||0)));let table=23000;while(index(used,table)>=0)table++;c.set('netpilot',id,'table',''+table);
 c.commit('netpilot');fs.chmod('/etc/config/netpilot',0o600);return id;
}
function save(a){
 if(!a||type(a.payload)!='object')die('Invalid profile');
 let x=a.payload;x.validation_only=true;let res,mode=a.mode;
 if(mode=='wireguard'||mode=='proxy'){
  let api=loadfile('/usr/share/rpcd/ucode/netpilot.uc')().netpilot;
  res=api[mode=='proxy'?'proxy':'wireguard'].call({args:x});
 }else{
  let api=loadfile('/usr/share/rpcd/ucode/netpilot_control.uc')().netpilot_control;
  if(mode=='openvpn'&&type(x.content)=='string')res={ok:true,prepared:loadfile('/usr/share/netpilot/openvpn-parser.uc')().parse(x)};
  else if(mode=='openvpn')res=api.openvpn.call({args:x});
  else if(mode=='awg')res=api.awg.call({args:x});
  else if(index(['openconnect','l2tp','pptp'],mode)>=0){x.kind=mode;res=api.native.call({args:x});}
  else die('Invalid protocol');
 }
 if(!res||!res.ok||res.prepared==null)die(res?res.message:'Validation failed');
 if(mode=='proxy'){
  let tmp=DIR+'/.check-'+idnew()+'.json';if(!fs.writefile(tmp,sprintf('%J',res.prepared)))die('Cannot validate proxy');fs.chmod(tmp,0o600);
  let pipe=fs.popen("/usr/bin/sing-box check -c '"+tmp+"' >/dev/null 2>&1 && echo OK",'r');let checked=pipe?trim(pipe.read('all')||''):'';if(pipe)pipe.close();fs.unlink(tmp);if(checked!='OK')die('موتور sing-box کانفیگ را نپذیرفت؛ موتور و تنظیمات را بررسی کنید.');
 }
 let endpoint=x.endpoint||x.server||'';
 let id=put(a.name,mode,res.prepared,mode=='proxy'?x.kind:mode,endpoint);
 return {ok:true,message:'پروفایل ذخیره شد؛ از فهرست انتخاب و متصل شوید.',id:id,warnings:type(res.prepared)=='object'?(res.prepared.warnings||[]):[]};
}
function xrayCheck(config){
 let tmp=DIR+'/.xray-check-'+idnew()+'.json';fs.mkdir(DIR,0o700);fs.writefile(tmp,sprintf('%J',config));fs.chmod(tmp,0o600);
 let p=fs.popen("/usr/bin/xray run -test -config '"+tmp+"' >/dev/null 2>&1 && echo OK",'r');let ok=p?trim(p.read('all')||''):'';if(p)p.close();fs.unlink(tmp);return ok=='OK';
}
function importLink(a){
 let parsed=loadfile('/usr/share/netpilot/proxy-link.uc')().parse(a.link,1),cfg=loadfile('/usr/share/netpilot/xray-config.uc')().prepared(parsed.outbound);
 if(!xrayCheck(cfg.xray))die('موتور Xray کانفیگ را نپذیرفت.');
 let id=put(a.name||parsed.name,'proxy',cfg,parsed.protocol,parsed.endpoint);
 return {ok:true,id:id,message:'کانفیگ Xray ذخیره شد'+(length(parsed.warnings||[])?'؛ درخواست غیرفعال‌کردن بررسی گواهی TLS در لینک نادیده گرفته شد':''),tls_enforced:length(parsed.warnings||[])>0};
}
function importSubscription(a){
 if(!a||!match(a.id||'',/^s[0-9a-f]{12}$/))die('Subscription invalid');
 let old={},kept=[],seen=[],added=0,errors=[];
 c.foreach('netpilot','vpn_profile',p=>{if(p.subscription==a.id&&p.fingerprint)old[p.fingerprint]=p['.name'];});
 fs.mkdir('/etc/netpilot/subscriptions',0o700);
 let factory=loadfile('/usr/share/netpilot/xray-config.uc')();
 for(let i=0;i<length(a.entries);i++){
  let e=a.entries[i],cfg=factory.prepared(e.outbound),tmp='/etc/netpilot/subscriptions/.fingerprint-'+a.id;
  write(tmp,sprintf('%J',e.outbound));let pipe=fs.popen("sha256sum '"+tmp+"'",'r');let digest=pipe?split(trim(pipe.read('all')||''),' ')[0]:'';if(pipe)pipe.close();fs.unlink(tmp);
  if(!match(digest,/^[a-f0-9]{64}$/))die('Cannot fingerprint entry');
  if(index(seen,digest)>=0)continue;push(seen,digest);
  let id=old[digest];
  if(id){let p=load(id);p.config=cfg;if(c.get('netpilot',id,'custom_name')!='1'){p.name=e.name;c.set('netpilot',id,'name',e.name);}write(DIR+'/'+id+'.json',sprintf('%J',p));}
  else {
   if(length(list())>=64){push(errors,{index:i+1,reason:'Profile limit reached'});continue;}
   if(!xrayCheck(cfg.xray)){push(errors,{index:i+1,reason:'Xray validation failed'});continue;}
   id=put(e.name,'proxy',cfg,e.protocol,e.endpoint);added++;
  }
  c.set('netpilot',id,'subscription',a.id);c.set('netpilot',id,'fingerprint',digest);c.delete('netpilot',id,'obsolete');push(kept,id);
 }
 for(let fp in old){let id=old[fp];if(index(kept,id)>=0)continue;
  let order=c.get('netpilot','failover','profile_order')||[];
  if(c.get('netpilot','main','active_profile')==id||index(order,id)>=0)c.set('netpilot',id,'obsolete','1');
  else{c.delete('netpilot',id);fs.unlink(DIR+'/'+id+'.json');}
 }
 c.commit('netpilot');return {ok:true,count:length(kept),added:added,errors:errors};
}
function materialize(id){
 let p=load(id),d=c.get('netpilot',id,'device'),cfg=p.config;
 if(p.mode=='wireguard'){
  c.set('network',d,'interface');for(let k in cfg.interface)c.set('network',d,k,cfg.interface[k]);
  let peer='peer_'+id;c.set('network',peer,'wireguard_'+d);
  for(let k in cfg.peer){if(cfg.peer[k]!==''&&cfg.peer[k]!=null)c.set('network',peer,k,cfg.peer[k]);else c.delete('network',peer,k);}
  c.commit('network');fs.chmod('/etc/config/network',0o600);
 }else if(index(['openconnect','l2tp','pptp'],p.mode)>=0){
  c.set('network',d,'interface');for(let k in cfg)if(cfg[k]!=='')c.set('network',d,k,cfg[k]);
  c.commit('network');fs.chmod('/etc/config/network',0o600);
 }else if(p.mode=='proxy'){
  if(cfg.engine=='xray'){write('/etc/netpilot/sing-box.json',sprintf('%J',cfg.singbox));write('/etc/netpilot/xray.json',sprintf('%J',cfg.xray));write('/etc/netpilot/proxy-engine','xray');}
  else {write('/etc/netpilot/sing-box.json',sprintf('%J',cfg));write('/etc/netpilot/proxy-engine','singbox');}
 }
 else if(p.mode=='openvpn'){write('/etc/netpilot/openvpn-active.ovpn',cfg.content);if(cfg.auth)write('/etc/netpilot/openvpn-auth',cfg.auth);else fs.unlink('/etc/netpilot/openvpn-auth');if(cfg.key_password)write('/etc/netpilot/openvpn-keypass',cfg.key_password+'\n');else fs.unlink('/etc/netpilot/openvpn-keypass');}
 else if(p.mode=='awg'){fs.mkdir('/etc/netpilot/awg',0o700);write('/etc/netpilot/awg/awgclient.conf',cfg);}
 return {ok:true,message:'OK: profile prepared',mode:p.mode,device:d||''};
}
function migrate(){
 if(c.get('netpilot','main','profiles_migrated')=='1')return {ok:true,message:'Already migrated'};
 if(c.get('network','wgclient','private_key')){
  let iface={},peer={};for(let k in c.get_all('network','wgclient'))if(substr(k,0,1)!='.')iface[k]=c.get('network','wgclient',k);
  c.foreach('network','wireguard_wgclient',s=>{if(!length(keys(peer)))for(let k in s)if(substr(k,0,1)!='.')peer[k]=s[k];});
  iface.auto='0';peer.route_allowed_ips='0';if(peer.public_key)put('WireGuard قبلی','wireguard',{interface:iface,peer:peer},'wireguard',peer.endpoint_host||'');
 }
 let proxy=read('/etc/netpilot/sing-box.json');if(proxy){let o=filter(proxy.outbounds||[],x=>x.tag=='proxy')[0]||{};put('Proxy قبلی','proxy',proxy,o.type||'proxy',o.server||'');}
 for(let mode in ['openconnect','l2tp','pptp']){let cfg=c.get_all('network','np_'+mode);if(cfg){let out={};for(let k in cfg)if(substr(k,0,1)!='.')out[k]=cfg[k];out.auto='0';put(mode+' قبلی',mode,out,mode,cfg.server||'');}}
 let awg=fs.readfile('/etc/netpilot/awg/awgclient.conf');if(awg)put('AWG قبلی','awg',awg,'awg','');
 for(let path in fs.glob('/etc/netpilot/imports/openvpn/*.ovpn')||[]){let content=fs.readfile(path)||'';if(!match(content,/<ca>/)&&!match(content,/(^|\n)peer-fingerprint[ \t]+/))continue;let name=replace(path,/^.*\//,'');let auth='';if(content==fs.readfile('/etc/netpilot/openvpn-active.ovpn'))auth=fs.readfile('/etc/netpilot/openvpn-auth')||'';if(match(content,/(^|\n)auth-user-pass[ \t]*(\n|$)/)&&!auth)continue;put(name,'openvpn',{content:content,auth:auth},'openvpn','');}
 c.set('netpilot','main','profiles_migrated','1');c.commit('netpilot');return {ok:true,message:'Legacy profiles imported'};
}
let action=ARGV[0],arg=ARGV[1],result;
try{
 if(action=='import-link')result=importLink(read(arg));
 else if(action=='import-subscription')result=importSubscription(read(arg));
 else if(action=='list')result={ok:true,profiles:list()};
 else if(action=='save')result=save(read(arg));
 else if(action=='materialize')result=materialize(arg);
 else if(action=='migrate')result=migrate();
 else if(action=='rename'){let a=read(arg),p=load(a.id);if(type(a.name)!='string'||length(a.name)<1||length(a.name)>100||match(a.name,/[[:cntrl:]]/))die('نام نامعتبر');p.name=a.name;write(DIR+'/'+p.id+'.json.tmp',sprintf('%J',p));if(!fs.rename(DIR+'/'+p.id+'.json.tmp',DIR+'/'+p.id+'.json'))die('نوشتن نام ناموفق');c.set('netpilot',p.id,'name',a.name);c.set('netpilot',p.id,'custom_name','1');c.commit('netpilot');result={ok:true,message:'نام پروفایل تغییر کرد'};}
 else if(action=='delete'){
  let p=load(arg),order=c.get('netpilot','failover','profile_order')||[];
  if(c.get('netpilot','main','active_profile')==arg||index(order,arg)>=0)die('Disconnect and remove this profile from failover before deleting');
  let d=c.get('netpilot',arg,'device');if(d){if(!match(d,/^n[wv][0-9a-f]{12}$/))die('Invalid stored device');let pipe=fs.popen("/sbin/ifdown '"+d+"' >/dev/null 2>&1",'r');if(pipe){pipe.read('all');pipe.close();}c.delete('network',d);c.delete('network','peer_'+arg);c.commit('network');}
  c.delete('netpilot',arg);c.commit('netpilot');fs.unlink(DIR+'/'+arg+'.json');result={ok:true,message:'پروفایل حذف شد'};
 }else die('Invalid operation');
 print(sprintf('%J',result)+'\n');
}catch(e){print(sprintf('%J',{ok:false,message:''+e})+'\n');exit(1);}
