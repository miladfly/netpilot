'use strict';
let fs=require('fs'),uci=require('uci'),c=uci.cursor();
let DIR='/etc/netpilot/subscriptions',RUN='/var/run/netpilot-subtest';
function validid(s){return type(s)=='string'&&match(s,/^s[0-9a-f]{12}$/)!=null;}
function read(p){try{return json(fs.readfile(p)||'null');}catch(e){return null;}}
function write(p,v){if(!fs.writefile(p,sprintf('%J',v)))die('Cannot write private subscription state');fs.chmod(p,0o600);}
function run(args){let p=fs.popen(join(' ',map(args,a=>"'"+replace(''+a,/'/g,"'\\''")+"'")),'r');if(!p)return '';let out=p.read('all')||'';p.close();return trim(out);}
function load(id){if(!validid(id))die('Subscription invalid');let a=read(DIR+'/'+id+'.json');if(!a||a.id!=id)die('Subscription not found');return a;}
function add(a){
 if(type(a.name)!='string'||!length(a.name)||length(a.name)>100||match(a.name,/[[:cntrl:]]/))die('نام اشتراک نامعتبر');
 if(type(a.url)!='string'||length(a.url)>4096||match(a.url,/[[:space:]"\\]/)||!match(a.url,/^https:\/\/[A-Za-z0-9][A-Za-z0-9.:-]*(\/[^[:space:]]*)?$/))die('لینک HTTPS معتبر اشتراک لازم است.');
 fs.mkdir('/etc/netpilot',0o700);fs.mkdir(DIR,0o700);
 let id='s'+substr(replace(trim(fs.readfile('/proc/sys/kernel/random/uuid')||''),/-/g,''),0,12);if(!validid(id))die('Cannot allocate subscription');
 let host=match(a.url,/^https:\/\/([^/]+)/)[1];write(DIR+'/'+id+'.json',{id:id,name:a.name,url:a.url});
 c.set('netpilot',id,'vpn_subscription');c.set('netpilot',id,'name',a.name);c.set('netpilot',id,'host',host);c.set('netpilot',id,'status','queued');c.commit('netpilot');return {ok:true,id:id,message:'اشتراک ثبت شد؛ دریافت کانفیگ‌ها آغاز می‌شود.'};
}
function refresh(id){
 let a=load(id);c.set('netpilot',id,'status','loading');c.commit('netpilot');
 let cfg=DIR+'/'+id+'.curl',body=DIR+'/'+id+'.response';
 if(!fs.writefile(cfg,'url = '+sprintf('%J',a.url)+'\n'))die('Cannot prepare subscription request');fs.chmod(cfg,0o600);
 let status=run(['/usr/bin/curl','--proto','=https','--proto-redir','=https','--location','--max-redirs','3','--connect-timeout','8','--max-time','30','--max-filesize','4194304','--silent','--config',cfg,'--output',body,'--write-out','%{http_code}']);fs.unlink(cfg);
 try{
  if(status!='200')die('دریافت اشتراک ناموفق؛ HTTP '+(match(status,/^[0-9]{3}$/)?status:'نامشخص'));
  let text=fs.readfile(body)||'';fs.unlink(body);
  let parsed=loadfile('/usr/share/netpilot/proxy-link.uc')().document(text),input=DIR+'/'+id+'.entries';write(input,{id:id,entries:parsed.entries});
  let raw=run(['/usr/bin/ucode','/usr/libexec/netpilot/profiles.uc','import-subscription',input]);fs.unlink(input);
  let result;try{result=json(raw);}catch(e){die('Subscription profile import failed');}
  if(!result.ok)die(result.message||'Subscription import failed');
  c=uci.cursor();c.set('netpilot',id,'status','ready');c.set('netpilot',id,'updated',''+time());c.set('netpilot',id,'count',''+result.count);c.delete('netpilot',id,'error');c.commit('netpilot');
  write(DIR+'/'+id+'.report',{errors:[...parsed.errors,...(result.errors||[])]});return {ok:true,count:result.count,message:'کانفیگ‌های اشتراک دریافت و ذخیره شدند.'};
 }catch(e){c=uci.cursor();c.set('netpilot',id,'status','error');c.set('netpilot',id,'error',''+e);c.commit('netpilot');fs.unlink(body);die(e);}
}
function remove(id){
 load(id);let ids=[],order=c.get('netpilot','failover','profile_order')||[],active=c.get('netpilot','main','active_profile');
 c.foreach('netpilot','vpn_profile',p=>{if(p.subscription==id)push(ids,p['.name']);});
 for(let p in ids)if(p==active||index(order,p)>=0)die('ابتدا پروفایل اشتراک را قطع و از Failover خارج کنید.');
 for(let p in ids){c.delete('netpilot',p);fs.unlink('/etc/netpilot/profiles/'+p+'.json');}
 c.delete('netpilot',id);c.commit('netpilot');fs.unlink(DIR+'/'+id+'.json');fs.unlink(DIR+'/'+id+'.report');return {ok:true,message:'اشتراک و کانفیگ‌های غیرفعال آن حذف شدند.'};
}
function testConfig(id){
 if(id!='manual'&&id!='all')load(id);
 let profiles=[];c.foreach('netpilot','vpn_profile',p=>{if((id=='all'||(p.subscription||'manual')==id)&&p.obsolete!='1')push(profiles,p);});
 let cfg={log:{loglevel:'none'},inbounds:[],outbounds:[],routing:{rules:[]}},targets=[];
 for(let p in profiles){let record=read('/etc/netpilot/profiles/'+p['.name']+'.json');if(record?.config?.engine!='xray')continue;
  if(length(targets)>=128)break;
  let port=41000+length(targets),tag='node_'+p['.name'],inbound='in_'+p['.name'],out=record.config.xray.outbounds[0];out.tag=tag;
  push(cfg.inbounds,{tag:inbound,listen:'127.0.0.1',port:port,protocol:'socks',settings:{auth:'noauth',udp:false}});push(cfg.outbounds,out);push(cfg.routing.rules,{type:'field',inboundTag:[inbound],outboundTag:tag});push(targets,{id:p['.name'],port:port,name:p.name});
 }
 if(!length(targets))die('کانفیگ Xray قابل‌آزمون وجود ندارد.');
 fs.mkdir(RUN,0o700);write(RUN+'/engine.json',cfg);fs.writefile(RUN+'/targets',join('\n',map(targets,p=>p.id+' '+p.port))+'\n');
 let old=fs.glob(RUN+'/result-p*.json')||[];for(let file in old)fs.unlink(file);
 write(RUN+'/status.json',{group:id,status:'running',total:length(targets),started:time(),pid:+ARGV[2]||0});return {ok:true,total:length(targets)};
}
// Each config is probed twice; a lost probe costs 1000 ms so a flaky fast server
// does not beat a steady one.
function score(r){return r&&r.passed?(+r.ms||0)+1000*(+r.loss||0):null;}
function results(){let out={};for(let file in fs.glob(RUN+'/result-p*.json')||[]){let r=read(file);if(r&&r.id)out[r.id]=r;}return out;}
function finish(){
 let status=read(RUN+'/status.json')||{},all=results(),best=null;
 for(let id in all){let r=all[id];if(r.passed&&(!best||score(r)<score(best)))best=r;}
 status.status='done';status.finished=time();status.completed=length(keys(all));status.best=best?best.id:'';status.best_ms=best?+best.ms:0;write(RUN+'/status.json',status);
 return {ok:true,best:status.best};
}
function fail(){let status=read(RUN+'/status.json')||{};if(status.status=='running'){status.status='error';status.finished=time();write(RUN+'/status.json',status);}return {ok:true};}
// Auto-best: keep the current server unless another is clearly better.
function decide(margin){
 margin=+margin;if(margin!=int(margin)||margin<0||margin>2000)margin=150;
 let all=results(),best=null;for(let id in all){let r=all[id];if(r.passed&&(!best||score(r)<score(best)))best=r;}
 let mode=c.get('netpilot','main','proxy_mode')||'off',active=c.get('netpilot','main','active_profile')||'',cur=all[active];
 let out={best:best?best.id:'',best_ms:best?+best.ms:0,active:active,active_ms:cur&&cur.passed?+cur.ms:0,active_ok:!!(cur&&cur.passed),passed:length(filter(values(all),r=>r.passed)),tested:length(keys(all))};
 if(!best)out.action='none';
 else if(c.get('netpilot','failover','enabled')=='1')out.action='failover';
 else if(mode=='off')out.action='idle';
 else if(mode!='blocked'&&!cur)out.action='other';
 else if(active==best.id)out.action='kept';
 else if(cur&&cur.passed&&score(cur)<=score(best)+margin)out.action='kept';
 else out.action='switch';
 return out;
}
try{
 let action=ARGV[0],arg=ARGV[1],result;
 if(action=='add')result=add(read(arg));else if(action=='refresh')result=refresh(arg);else if(action=='delete')result=remove(arg);else if(action=='test-config')result=testConfig(arg);else if(action=='finish')result=finish();else if(action=='fail')result=fail();else if(action=='decide')result=decide(arg);else die('Invalid subscription operation');
 print(sprintf('%J',result)+'\n');
}catch(e){print(sprintf('%J',{ok:false,message:''+e})+'\n');exit(1);}
