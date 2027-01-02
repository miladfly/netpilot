'use strict';
/* NetPilot v0.8: administrative extensions. Called via LuCI authenticated ubus ACL. */
let fs = require('fs');
let uci = require('uci');
let ubus = require('ubus').connect();
let P = '/etc/netpilot/manual4.rules';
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

function res(ok,message,extra) {
  let r = {ok:ok,message:message};
  if (extra) for (let k in extra) r[k] = extra[k];
  return r;
}
function run(argv) {
  let p = fs.popen(join(' ', map(argv, arg => "'" + replace(''+arg, /'/g, "'\\''") + "'")), 'r');
  if (!p) return null;
  let s = p.read('all'); p.close(); return s;
}
function valid(s,re,max) {return type(s)=='string' && length(s)<=max && match(s,re)!=null;}
function ipv4(s) {
  if (!valid(s,/^[0-9]{1,3}(\.[0-9]{1,3}){3}$/,15)) return false;
  for (let x in split(s,'.')) if (+x>255 || (length(x)>1 && substr(x,0,1)=='0')) return false;
  return true;
}
function prefix(s) {
  if (ipv4(s)) return true;
  let p=split(s,'/');
  return length(p)==2 && ipv4(p[0]) && valid(p[1],/^[0-9]{1,2}$/,2) && +p[1]>=8 && +p[1]<=32;
}
function mac(s) {return valid(s,/^[a-fA-F0-9]{2}(:[a-fA-F0-9]{2}){5}$/,17);}
function hostname(s) {return valid(s,/^[a-zA-Z0-9_-]{1,40}$/,40);}
function sameSubnet24(ip,lan) {
  let a=split(ip,'.'), b=split(lan,'.');
  return length(a)==4 && length(b)==4 && a[0]==b[0] && a[1]==b[1] && a[2]==b[2] && +a[3]>=2 && +a[3]<=254;
}
function rows(s) {
  let out=[];
  for (let ln in split(s || '', '\n')) if (ln!='') push(out,ln);
  return out;
}
function tokens(s) {
  let r=[];
  for(let t in split(trim(s),/[ \t]+/)) if(t!='') push(r,t);
  return r;
}
function netDevice() {
  let w = ubus.call('network.interface.wan','status',{}) || {};
  let d = w.l3_device || w.device || '';
  return valid(d,/^[a-zA-Z0-9_.:-]{1,30}$/,30) ? d : '';
}
function monitor() {
  let c=uci.cursor();
  let dev=netDevice(), rx=0, tx=0;
  if(dev) {
    rx=+(fs.readfile('/sys/class/net/'+dev+'/statistics/rx_bytes')||'0');
    tx=+(fs.readfile('/sys/class/net/'+dev+'/statistics/tx_bytes')||'0');
  }
  let leases=[];
  for(let ln in rows(fs.readfile('/tmp/dhcp.leases'))) {
    let f=tokens(ln);
    if (length(f)>=5 && mac(f[1]) && ipv4(f[2]))
      push(leases,{mac:f[1],ip:f[2],name:f[3]=='*'?'بدون نام':f[3],source:'DHCP lease'});
  }
  let lanDev=c.get('network','lan','device')||c.get('network','lan','ifname')||'br-lan';
  let arp=fs.readfile('/proc/net/arp')||'';
  let neighbor=[];
  for(let ln in rows(arp)) {
    let f=tokens(ln);
    if(length(f)>=6 && f[2]=='0x2' && (f[5]==lanDev||f[5]=='br-npout') && ipv4(f[0]) && mac(f[3])) push(neighbor,{ip:f[0],mac:f[3]});
  }
  let reserv=[];
  c.foreach('dhcp','host',function(s){
    if (mac(s.mac || '') && ipv4(s.ip || '')) push(reserv,{name:s.name||'دستگاه',mac:s.mac,ip:s.ip});
  });
  let range={start:+(c.get('dhcp','lan','start')||100),limit:+(c.get('dhcp','lan','limit')||150),leasetime:c.get('dhcp','lan','leasetime')||'12h',ignore:c.get('dhcp','lan','ignore')=='1'};
  return {ok:true,device:dev,rx:rx,tx:tx,lan_ip:npAddr(c,'lan')[0],lan_mask:npAddr(c,'lan')[1],leases:leases,neighbors:neighbor,reservations:reserv,dhcp:range,route_mode:c.get('netpilot','main','proxy_mode')||'off'};
}
function saveDhcp(a) {
  let c=uci.cursor();
  let start=+a.start,limit=+a.limit;
  if (!valid(''+a.start,/^[0-9]{1,3}$/,3) || !valid(''+a.limit,/^[0-9]{1,3}$/,3) || start<2 || start>250 || limit<1 || start+limit>255) return res(false,'بازه DHCP معتبر نیست');
  if (npAddr(c,'lan')[1]!='255.255.255.0') return res(false,'این فرم برای شبکه LAN با ماسک /24 طراحی شده است');
  if (!valid(a.leasetime,/^[1-9][0-9]{0,4}[hmd]$/,6)) return res(false,'Lease Time مثل 12h یا 1d وارد شود');
  let routerIp=npAddr(c,'lan')[0];
  let oct=+(split(routerIp,'.')[3]||0);
  if (oct>=start && oct<start+limit) return res(false,'بازه DHCP نباید شامل IP خود روتر باشد');
  c.set('dhcp','lan','start',''+start);
  c.set('dhcp','lan','limit',''+limit);
  c.set('dhcp','lan','leasetime',a.leasetime);
  c.commit('dhcp');
  run(['/etc/init.d/dnsmasq','restart']);
  return res(true,'تنظیمات DHCP ذخیره شد؛ دستگاه‌ها هنگام تمدید Lease تنظیمات جدید می‌گیرند');
}
function reserve(a) {
  if(!mac(a.mac) || !ipv4(a.ip) || !hostname(a.name)) return res(false,'MAC، IP یا نام دستگاه نامعتبر است');
  a.mac=lc(a.mac);
  let c=uci.cursor(), lan=npAddr(c,'lan')[0], mask=npAddr(c,'lan')[1];
  let out=c.get('network','npout') ? npAddr(c,'npout')[0] : '';
  if((mask!='255.255.255.0' || !sameSubnet24(a.ip,lan) || a.ip==lan) && (!out || !sameSubnet24(a.ip,out) || a.ip==out)) return res(false,'IP باید در شبکه LAN /24 و متفاوت از IP روتر باشد');
  let conflict=false, target=null;
  c.foreach('dhcp','host',function(s){
    if(!mac(s.mac||'')) return;
    if(lc(s.mac)==a.mac) target=s['.name'];
    if(s.ip==a.ip && lc(s.mac)!=a.mac) conflict=true;
  });
  if(conflict) return res(false,'این IP برای دستگاه دیگری رزرو شده است');
  for(let line in rows(fs.readfile('/tmp/dhcp.leases'))) {
    let f=tokens(line);
    if(length(f)>=3 && f[2]==a.ip && lc(f[1])!=a.mac)
      return res(false,'این IP اکنون در اجاره DHCP دستگاه دیگری است؛ IP آزاد انتخاب کنید');
  }
  if(!target) target=c.add('dhcp','host');
  c.set('dhcp',target,'mac',a.mac);
  c.set('dhcp',target,'ip',a.ip);
  c.set('dhcp',target,'name',a.name);
  c.commit('dhcp');
  run(['/etc/init.d/dnsmasq','restart']);
  return res(true,'رزرو IP ذخیره شد؛ برای اعمال فوری، DHCP دستگاه را تمدید کنید');
}
function unreserve(a) {
  if(!mac(a.mac)) return res(false,'MAC نامعتبر');
  let c=uci.cursor(), names=[];
  c.foreach('dhcp','host',function(s){if(lc(s.mac||'')==lc(a.mac)) push(names,s['.name']);});
  if(!length(names)) return res(false,'رزرو پیدا نشد');
  for(let x in names) c.delete('dhcp',x);
  c.commit('dhcp');
  run(['/etc/init.d/dnsmasq','restart']);
  return res(true,'رزرو حذف شد');
}
function rules() {
  let result=[];
  for(let ln in rows(fs.readfile(P))) {
    let f=split(ln,' ');
    if(length(f)>=2 && prefix(f[0]) && (f[1]=='direct' || f[1]=='vpn')) push(result,{target:f[0],route:f[1]});
  }
  return result;
}
function saveRules(r) {
  let s='';
  for(let item in r) s+=item.target+' '+item.route+'\n';
  if(fs.writefile(P+'.tmp',s)==null) return false;
  fs.chmod(P+'.tmp',0o600);
  return !!run(['/bin/mv',P+'.tmp',P]) || fs.readfile(P)==s;
}
function editRule(a) {
  if(!prefix(a.target) || (a.route!='direct' && a.route!='vpn')) return res(false,'آدرس IPv4/CIDR یا نوع مسیر نامعتبر است');
  let c=uci.cursor();
  let mode=c.get('netpilot','main','proxy_mode')||'off';
  if(index(['wireguard','proxy','openvpn','openconnect','awg','l2tp','pptp'],mode)<0)return res(false,'ابتدا یک VPN انتخاب کنید.');
  let previous=rules(), out=[];
  for(let r in previous) if(r.target!=a.target) push(out,r);
  if(length(out)>=64) return res(false,'حداکثر ۶۴ قانون مجاز است');
  push(out,{target:a.target,route:a.route});
  if(!saveRules(out)) return res(false,'ثبت قانون ناموفق بود');
  let result=run(['/usr/libexec/netpilot/apply-mode.sh',mode])||'';
  if(index(result,'OK:')<0) {saveRules(previous);run(['/usr/libexec/netpilot/apply-mode.sh',mode]);return res(false,'اعمال قانون ناموفق بود: '+result);}
  return res(true,'قانون IP روی VPN فعال اعمال شد');
}
function deleteRule(a) {
  let mode=uci.cursor().get('netpilot','main','proxy_mode')||'off';
  if(!prefix(a.target)) return res(false,'آدرس نامعتبر');
  let previous=rules(),out=[];
  for(let r in previous) if(r.target!=a.target) push(out,r);
  if(length(out)==length(previous)) return res(false,'قانون پیدا نشد');
  if(!saveRules(out)) return res(false,'حذف ناموفق');
  let result=run(['/usr/libexec/netpilot/apply-mode.sh',mode])||'';
  if(index(result,'OK:')<0) {saveRules(previous);run(['/usr/libexec/netpilot/apply-mode.sh',mode]);return res(false,'اعمال حذف ناموفق: '+result);}
  return res(true,'قانون حذف شد');
}
function reboot() {
  run(['/bin/sh','-c','( sleep 3; /sbin/reboot ) </dev/null >/dev/null 2>&1 & echo scheduled']);
  return res(true,'راه‌اندازی مجدد زمان‌بندی شد');
}
return {
  netpilot_plus: {
    monitor: {call:function(){return monitor();}},
    routes: {call:function(){return {ok:true,rules:rules()};}},
    dhcp_save: {args:{start:100,limit:150,leasetime:'12h'},call:function(req){return saveDhcp(req.args);}},
    reserve: {args:{mac:'',ip:'',name:''},call:function(req){return reserve(req.args);}},
    unreserve: {args:{mac:''},call:function(req){return unreserve(req.args);}},
    route_save: {args:{target:'',route:''},call:function(req){return editRule(req.args);}},
    route_delete: {args:{target:''},call:function(req){return deleteRule(req.args);}},
    reboot: {call:function(){return reboot();}}
  }
};
