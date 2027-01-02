'use strict';
function decode(s){
 if(type(s)!='string')return '';
 return replace(s,/%([0-9A-Fa-f]{2})/g,(full,hex)=>chr(int(hex,16)));
}
function unbase(s){s=replace(replace(replace(s,/\s/g,''),/-/g,'+'),/_/g,'/');while(length(s)%4)s+='=';let out=b64dec(s);if(out==null)die('Bad base64');return out;}
function query(s){let out={};for(let p in split(s||'','&')){let i=index(p,'=');out[decode(i<0?p:substr(p,0,i))]=decode(i<0?'':substr(p,i+1));}return out;}
function hostport(s){let m=match(s,/^\[([A-Fa-f0-9:]+)\]:([0-9]{1,5})$/)||match(s,/^([A-Za-z0-9._-]+):([0-9]{1,5})$/);if(!m||+m[2]<1||+m[2]>65535)die('Server or port invalid');return {host:m[1],port:+m[2]};}
function label(s,i){let name=trim(decode(s||''));return length(name)&&length(name)<=100&&!match(name,/[[:cntrl:]]/)?name:'سرور '+i;}
function parse(line,i){
 line=trim(line);if(length(line)>16384)die('Entry too large');
 let protocol,server,port,id='',password='',q={},name='',method='',warnings=[];
 if(substr(line,0,8)=='vmess://'){
  let raw=split(substr(line,8),'#')[0],v=json(unbase(raw));protocol='vmess';server=v.add;port=+v.port;id=v.id;
  if(+v.aid>0)die('Legacy VMess alterId unsupported');
  q={type:v.net||'tcp',security:v.tls=='tls'?'tls':'none',sni:v.sni||v.host||v.add,host:v.host||'',path:v.path||'/',serviceName:v.path||'',fp:v.fp||'',alpn:v.alpn||''};
  if(v.type&&v.type!='none')q.headerType=v.type;
  name=label(v.ps,i);
 }else{
  let m=match(line,/^(vless|trojan|ss):\/\/([^?#]+)(\?([^#]*))?(#(.*))?$/);if(!m)die('Unsupported entry type');
  protocol=m[1]=='ss'?'shadowsocks':m[1];q=query(m[4]);name=label(m[6],i);
  let parts=split(m[2],'@');if(length(parts)!=2)die('Invalid URI authority');let dest=hostport(protocol=='shadowsocks'?replace(parts[1],/\/$/,''):parts[1]),cred=decode(parts[0]);server=dest.host;port=dest.port;
  if(protocol=='vless')id=cred;
  else if(protocol=='trojan')password=cred;
  else {if(index(cred,':')<0)cred=unbase(cred);let sep=index(cred,':');if(sep<1)die('Invalid Shadowsocks credentials');method=substr(cred,0,sep);password=substr(cred,sep+1);}
 }
 if(type(server)!='string'||!match(server,/^[A-Za-z0-9][A-Za-z0-9._:-]*$/)||length(server)>253||port<1||port>65535)die('Server invalid');
 if(index(['vless','vmess'],protocol)>=0&&!match(id,/^[0-9a-fA-F-]{36}$/))die('UUID invalid');
 let out={tag:'proxy',protocol:protocol,settings:{},streamSettings:{network:q.type||'tcp',security:q.security||(protocol=='trojan'?'tls':'none')}};
 let security=out.streamSettings.security,network=out.streamSettings.network;
 if(index(['none','tls','reality'],security)<0)die('Unsupported transport security');
 if(network=='splithttp')network='xhttp';if(network=='http')network='h2';out.streamSettings.network=network;
 if(index(['tcp','raw','ws','grpc','httpupgrade','xhttp'],network)<0)die('Unsupported transport');
 if(protocol=='vless'||protocol=='vmess'){
  let user={id:id};if(protocol=='vless'){user.encryption=q.encryption||'none';if(q.flow)user.flow=q.flow;}else {user.security='auto';user.alterId=0;}
  out.settings.vnext=[{address:server,port:port,users:[user]}];
 }else if(protocol=='trojan')out.settings.servers=[{address:server,port:port,password:password}];
 else {out.settings.servers=[{address:server,port:port,password:password,method:method}];if(q.plugin)die('Shadowsocks plugin unsupported');}
 let host=q.host||'',path=q.path||'/';
 if(length(host)>253||match(host,/[\r\n]/)||length(path)>2048||match(path,/[\r\n]/))die('Transport parameters invalid');
 if(network=='ws'){out.streamSettings.wsSettings={path:path,headers:host?{Host:host}:{}};}
 if(network=='httpupgrade')out.streamSettings.httpupgradeSettings={path:path,host:host};
 if(network=='grpc')out.streamSettings.grpcSettings={serviceName:q.serviceName||q.service_name||'',multiMode:q.mode=='multi'};
 if(network=='xhttp')out.streamSettings.xhttpSettings={path:path,host:host,mode:q.mode||'auto'};
 if((network=='tcp'||network=='raw')&&q.headerType=='http')out.streamSettings.tcpSettings={header:{type:'http',request:{path:[path],headers:host?{Host:split(host,',')}:{}}}};
 if(security=='tls'){
  // Certificate verification is always on. A link asking for allowInsecure/insecure
  // would let anyone on the path impersonate the server, so the request is dropped
  // and reported instead of honoured.
  if(q.allowInsecure=='1'||q.insecure=='1'||q.allowInsecure=='true'||q.insecure=='true')push(warnings,'tls-verification-enforced');
  out.streamSettings.tlsSettings={serverName:q.sni||q.serverName||server,allowInsecure:false};
  if(q.fp)out.streamSettings.tlsSettings.fingerprint=q.fp;
  if(q.alpn)out.streamSettings.tlsSettings.alpn=split(q.alpn,',');
 }
 if(security=='reality'){
  if(!q.pbk||!match(q.pbk,/^[A-Za-z0-9_-]{40,48}$/))die('Reality key invalid');
  out.streamSettings.realitySettings={serverName:q.sni||q.serverName||server,fingerprint:q.fp||'chrome',publicKey:q.pbk,shortId:q.sid||'',spiderX:q.spx||'/'};
 }
 return {name:name,protocol:protocol,endpoint:server+':'+port,outbound:out,warnings:warnings};
}
function document(text){
 text=trim(replace(text,/^\xEF\xBB\xBF/,''));if(length(text)>4194304)die('Subscription too large');
 if(!match(text,/(vless|vmess|trojan|ss):\/\//)){try{text=unbase(text);}catch(e){die('Subscription is not a supported URI list');}}
 let rows=[],errors=[],index=0;
 for(let line in split(text,'\n')){line=trim(line);if(!length(line)||substr(line,0,1)=='#')continue;index++;if(index>64)break;
  try{push(rows,parse(line,index));}catch(e){push(errors,{index:index,reason:''+e});}
 }
 if(!length(rows))die('No supported proxy entries found');return {entries:rows,errors:errors};
}
return {parse:parse,document:document};
