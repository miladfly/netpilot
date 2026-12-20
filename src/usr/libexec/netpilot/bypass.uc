'use strict';
let fs=require('fs'),uci=require('uci'),c=uci.cursor();
let DIR='/etc/netpilot/bypass',RUN='/var/run/netpilot-bypass';
let catalog=json(fs.readfile('/usr/share/netpilot/bypass-catalog.json'));
function ipcidr(s){
 if(type(s)!='string'||length(s)>18||!match(s,/^[0-9.]+(\/[0-9]{1,2})?$/))return false;
 let p=split(s,'/'),a=split(p[0],'.');if(length(a)!=4||(+p[1]>32))return false;
 for(let n in a)if(!match(n,/^(0|[1-9][0-9]{0,2})$/)||+n>255)return false;
 return true;
}
function domain(s){if(type(s)!='string'||length(s)>253||index(s,'.')<1||match(s,/^[0-9.]+$/)||!match(s,/^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/)||match(s,/\.\.|(^|\.)-|-(\.|$)/))return false;for(let label in split(s,'.'))if(length(label)>63)return false;return true;}
function unique(a){let out=[];for(let x in a)if(index(out,x)<0)push(out,x);return out;}
function normalize(a){
 if(type(a)!='object'||(a.scope&&a.scope!='lan'))die('در این نسخه Bypass فقط برای LAN است؛ پورت فایروال VPN-only می‌ماند.');
 let services=a.services||[],countries=a.countries||[],custom=a.custom||[];
 if(type(services)!='array'||type(countries)!='array'||type(custom)!='array'||length(custom)>100)die('فهرست Bypass نامعتبر');
 for(let id in services)if(index(map(catalog.services,s=>s.id),id)<0)die('سرویس نامعتبر');
 for(let id in countries)if(index(map(catalog.countries,s=>s.id),id)<0)die('کشور نامعتبر');
 let cleaned=[];
 for(let input in custom){if(type(input)!='string')die('مقصد سفارشی نامعتبر');let s=lc(trim(input));if(substr(s,0,2)=='*.')s=substr(s,2);if(!ipcidr(s)&&!domain(s))die('دامنه یا IPv4/CIDR معتبر وارد کنید.');push(cleaned,s);}
 return {enabled:!!a.enabled,scope:'lan',services:unique(services),countries:unique(countries),custom:unique(cleaned)};
}
function settings(){return normalize({enabled:c.get('netpilot','bypass','enabled')=='1',scope:'lan',services:c.get('netpilot','bypass','services')||[],countries:c.get('netpilot','bypass','countries')||[],custom:c.get('netpilot','bypass','custom')||[]});}
function render(){
 let a=settings(),ips=[],domains=[];
 if(a.enabled){
  for(let item in catalog.services)if(index(a.services,item.id)>=0){for(let d in item.domains)push(domains,d);for(let ip in item.cidrs||[])push(ips,ip);}
  for(let cc in a.countries){let text=fs.readfile(DIR+'/'+cc+'.txt');if(!text)die('ابتدا فهرست کشور انتخاب‌شده را دریافت کنید.');for(let line in split(trim(text),'\n')){if(!ipcidr(line)||index(line,'/')<0)die('فهرست کشور نامعتبر');push(ips,line);}}
  for(let s in a.custom){if(ipcidr(s))push(ips,s);else push(domains,s);}
 }
 ips=unique(ips);domains=unique(domains);
 fs.mkdir('/etc/netpilot',0o700);fs.mkdir(DIR,0o700);fs.mkdir(RUN,0o700);
 fs.writefile(RUN+'/static4.txt',join('\n',ips)+(length(ips)?'\n':''));fs.writefile(RUN+'/domains.txt',join('\n',domains)+(length(domains)?'\n':''));
 // A dedicated dnsmasq ipset section never changes a user's other DNS rules.
 c.delete('dhcp','netpilot_bypass');
 if(length(domains)){
  c.set('dhcp','netpilot_bypass','ipset');c.set('dhcp','netpilot_bypass','name',['domains4']);c.set('dhcp','netpilot_bypass','table','netpilot_bypass');c.set('dhcp','netpilot_bypass','table_family','inet');c.set('dhcp','netpilot_bypass','family','4');c.set('dhcp','netpilot_bypass','domain',domains);
 }
 c.commit('dhcp');
 return {ok:true,enabled:a.enabled,scope:'lan',prefixes:length(ips),domains:length(domains)};
}
function save(a){
 a=normalize(a);
 if(a.enabled){
  for(let cc in a.countries)if(!fs.stat(DIR+'/'+cc+'.txt'))die('ابتدا فهرست کشور انتخاب‌شده را دریافت کنید.');
  let needsdns=length(a.services)>0||length(filter(a.custom,d=>!ipcidr(d)))>0;
  if(needsdns){let p=fs.popen("dnsmasq --version 2>/dev/null | head -2",'r');let caps=p?p.read('all'):'';if(p)p.close();if(!match(caps,/(^| )nftset( |\n)/))die('ابتدا موتور DNS دارای nftset را با دکمه آماده‌سازی DNS نصب کنید.');}
 }
 c.set('netpilot','bypass','bypass');c.set('netpilot','bypass','enabled',a.enabled?'1':'0');
 for(let k in ['services','countries','custom']){c.delete('netpilot','bypass',k);if(length(a[k]))c.set('netpilot','bypass',k,a[k]);}
 c.commit('netpilot');return {ok:true,message:'تنظیمات Bypass ذخیره شد'};
}
function validateCountry(cc,path){
 if(index(map(catalog.countries,s=>s.id),cc)<0)die('Invalid country');
 let text=fs.readfile(path)||'',lines=[];if(length(text)>4000000)die('Country list too large');
 for(let line in split(text,'\n')){line=trim(line);if(!length(line))continue;if(!ipcidr(line)||index(line,'/')<0||+split(line,'/')[1]==0)die('Invalid country prefix');push(lines,line);}
 if(length(lines)<1||length(lines)>50000)die('Invalid country list size');
 fs.mkdir(DIR,0o700);fs.writefile(DIR+'/'+cc+'.txt.tmp',join('\n',unique(lines))+'\n');fs.chmod(DIR+'/'+cc+'.txt.tmp',0o600);if(!fs.rename(DIR+'/'+cc+'.txt.tmp',DIR+'/'+cc+'.txt'))die('Cannot save country list');fs.writefile(DIR+'/'+cc+'.updated',''+time());
 return {ok:true,country:cc,prefixes:length(lines)};
}
let action=ARGV[0];
try{
 let result;
 if(action=='render')result=render();
 else if(action=='save')result=save(json(fs.readfile(ARGV[1])||'null'));
 else if(action=='country')result=validateCountry(ARGV[1],ARGV[2]);
 else die('Invalid operation');
 print(sprintf('%J',result)+'\n');
}catch(e){print(sprintf('%J',{ok:false,message:''+e})+'\n');exit(1);}
