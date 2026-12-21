'use strict';
/* NetPilot 0.9: read-only diagnostics and safe, non-executable profile staging.
   Authenticated rpcd ACL required. Never evaluate imported files as scripts. */
let fs = require('fs');
let uci = require('uci');
let ubus = require('ubus').connect();
const ROOT = '/etc/netpilot/imports';
function reply(ok,message,extra) {
    let r={ok:ok,message:message};
    if(extra) for(let key in extra) r[key]=extra[key];
    return r;
}
function cmd(args) {
    let p=fs.popen(join(' ', map(args, arg => "'" + replace(''+arg, /'/g, "'\\''") + "'")), 'r');
    if(!p) return '';
    let s=p.read('all')||'';
    p.close(); return trim(s);
}
function good(s,r,max) { return type(s)=='string' && length(s)>0 && length(s)<=max && match(s,r)!=null; }
function ipv4(ip) {
    if(!good(ip,/^[0-9]{1,3}(\.[0-9]{1,3}){3}$/,15)) return false;
    for(let n in split(ip,'.')) if(+n<0 || +n>255 || (length(n)>1 && substr(n,0,1)=='0')) return false;
    return true;
}
function safeDevice(d) {return good(d,/^[a-zA-Z0-9._:-]{1,24}$/,24);}
function which(name) {return cmd(['/bin/sh','-c','command -v '+name+' >/dev/null 2>&1 && echo yes'])=='yes';}
function status() {
    let c=uci.cursor();
    let w=ubus.call('network.interface.wan','status',{})||{};
    let dev=w.l3_device||w.device||'';
    let wgDev=cmd(['/usr/libexec/netpilot/vpn-control.sh','device','wireguard'])||'wgclient';
    let wgUp=safeDevice(wgDev)&&cmd(['ip','link','show','dev',wgDev])!='';
    let handshakes=wgUp ? cmd(['wg','show',wgDev,'latest-handshakes']) : '';
    let now=+cmd(['date','+%s']);
    let recent=false, ages=[];
    for (let ln in split(handshakes,'\n')) {
        let f=split(trim(ln),/[ \t]+/);
        if(length(f)>1 && +f[1]>0 && now>=+f[1]) {let age=now-(+f[1]); push(ages,age); if(age<=180) recent=true;}
    }
    let firewall=cmd(['/bin/sh','-c','fw4 check >/dev/null 2>&1 && echo ok']);
    let dns=[];
    for(let ln in split(fs.readfile('/tmp/resolv.conf.d/resolv.conf.auto')||'','\n')) {
        let f=split(trim(ln),/[ \t]+/);
        if(length(f)==2 && f[0]=='nameserver') push(dns,f[1]);
    }
    let waninput='unknown';
    c.foreach('firewall','zone',function(z){
        if (z.name=='wan') waninput=z.input||'unknown';
    });
    let tailscale=which('tailscale');
    let remoteIp=tailscale?cmd(['tailscale','ip','-4']):'';
    let mode=c.get('netpilot','main','proxy_mode')||'off';
    return {
       ok:true,mode:mode,wan_device:safeDevice(dev)?dev:'',wan_up:!!w.up,
       firewall_checked:firewall=='ok',wan_input:waninput,
       wireguard_interface:wgUp,wireguard_handshake_recent:recent,
       wireguard_handshake_age:length(ages)?ages[0]:null,
       tailscale_installed:tailscale,tailscale_ip:ipv4(remoteIp)?remoteIp:'',
       dns_servers:dns,ipv6_available:length(w['ipv6-address']||[])>0,
       packages:{wireguard:which('wg'),openvpn:which('openvpn'),openconnect:which('openconnect'),singbox:which('sing-box'),tailscale:tailscale,awg:which('netpilot-awg')||which('awg-quick'),l2tp:which('xl2tpd'),pptp:which('pppd')&&length(fs.glob('/usr/lib/pppd/*/pptp.so')||[])>0},
       vpn_probe:trim(fs.readfile('/var/run/netpilot-health.'+(c.get('netpilot','main','active_profile')||mode))||''),dns_leak_verified:false,ip_route_verified:false
    };
}
/* Independent IP probes are manual, not run in the background.
   A successful HTTP response does not prove comprehensive DNS or route safety. */
function geoProbe(device) {
    if(!safeDevice(device) || !which('curl')) return {ip:'',country:'',checked:false};
    let ip=cmd(['curl','-4','-fsS','--max-time','6','--interface','if!'+device,'https://api.ipify.org']);
    if(!ipv4(ip)) return {ip:'',country:'',checked:false};
    let body=cmd(['curl','-4','-fsS','--max-time','6','--interface','if!'+device,'https://api.country.is/'+ip]);
    let m=match(body, /"country"[[:space:]]*:[[:space:]]*"([A-Z]{2})"/);
    return {ip:ip,country:m?m[1]:'',checked:true};
}
function publicIps(){
    let c=uci.cursor();
    let wan=ubus.call('network.interface.wan','status',{})||{};
    let dev=wan.l3_device||wan.device||'';
    let direct=geoProbe(dev);
    let mode=c.get('netpilot','main','proxy_mode')||'off';
    let vpn={ip:'',country:'',checked:false};
    let wg=cmd(['/bin/sh','-c','ip link show dev wgclient >/dev/null 2>&1 && echo yes'])=='yes';
    if(index(['wireguard','proxy','openvpn','openconnect','awg','l2tp','pptp'],mode)>=0) {cmd(['/usr/libexec/netpilot/vpn-control.sh','prepare',mode]);vpn=geoProbe(cmd(['/usr/libexec/netpilot/vpn-control.sh','device',mode]));}
    return reply(true,'آزمون IP خروجی انجام شد؛ این آزمون جایگزین DNS Leak Test نیست',{direct:direct,vpn:vpn,mode:mode});
}
function listProfiles() {
    let all=[];
    for (let entry in (fs.glob(ROOT+'/openvpn/*.ovpn')||[])) {
        let name=replace(entry,/^.*\//,'');
        if(good(name,/^[a-zA-Z0-9_-]{1,36}\.ovpn$/,41))
            push(all,{name:name,kind:'openvpn',state:'ready-to-select'});
    }
    return reply(true,'پروفایل‌های ذخیره‌شده؛ اتصال با انتخاب و فعال‌سازی انجام می‌شود',{profiles:all});
}
function importOvpn(a) {
    if(!good(a.name,/^[A-Za-z0-9_-]{1,36}$/,36)) return reply(false,'نام پروفایل باید انگلیسی و بدون فاصله باشد');
    if(type(a.content)!='string' || length(a.content)==0 || length(a.content)>32768) return reply(false,'حجم فایل باید حداکثر ۳۲ کیلوبایت باشد');
    let content=replace(a.content,/\r/g,'');
    let hasClient=false,hasRemote=false;
    /* Only safe, non-command directives are accepted. Embedded certificate blocks allowed. */
    let inside='';
    let allowed=/^(client|dev|proto|remote|remote-random|resolv-retry|nobind|persist-key|persist-tun|auth|cipher|data-ciphers|remote-cert-tls|verify-x509-name|auth-nocache|verb|mute|explicit-exit-notify|key-direction|tls-version-min|tls-cipher|float|connect-retry|connect-timeout|inactive|reneg-sec|peer-fingerprint|pull|auth-user-pass|route-nopull|ping|ping-restart|ping-exit|keepalive|sndbuf|rcvbuf|mssfix|tun-mtu|fragment|ca|cert|key|tls-auth|tls-crypt|tls-crypt-v2|pkcs12|auth-retry)([[:space:]]|$)/;
    for(let line in split(content,'\n')) {
        let ln=trim(line);
        if(ln=='' || substr(ln,0,1)=='#' || substr(ln,0,1)==';') continue;
        if(inside!='') {
            if (ln=='</'+inside+'>') inside='';
            else if(length(ln)>4096) return reply(false,'خط گواهی بیش از حد طولانی است');
            continue;
        }
        let tag=match(ln,/^<(ca|cert|key|tls-auth|tls-crypt|tls-crypt-v2)>$/);
        if(tag) { inside=tag[1]; continue; }
        if(ln=='client') hasClient=true;
        if(match(ln,/^remote[[:space:]]+[A-Za-z0-9._:-]+[[:space:]]+[0-9]{1,5}([[:space:]]|$)/)) hasRemote=true;
        if(!match(ln,allowed)) return reply(false,'دستور ناشناخته/اجرایی در فایل وجود دارد؛ فایل وارد نشد: '+substr(ln,0,70));
        if(match(ln,/^(auth-user-pass|ca|cert|key|tls-auth|tls-crypt|tls-crypt-v2|pkcs12)[[:space:]]+[^[:space:]]/))
            return reply(false,'ارجاع به مسیر فایل خارجی مجاز نیست؛ از گواهی inline استفاده کنید');

    }
    if(inside!='') return reply(false,'بلوک گواهی بسته نشده است');
    if(!hasClient || !hasRemote) return reply(false,'دستور client یا remote معتبر یافت نشد');
    let p=ROOT+'/openvpn/'+a.name+'.ovpn';
    if(fs.stat(p)) return reply(false,'پروفایل با این نام وجود دارد؛ نام دیگری انتخاب کن');
    /* stored as plain configuration, never directly passed to OpenVPN */
    if(!fs.writefile(p,content)) return reply(false,'نوشتن فایل ناموفق بود');
    fs.chmod(p,0o600);
    return reply(true,'فایل OpenVPN ذخیره شد؛ آن را انتخاب و سپس اتصال را فعال کنید',{name:a.name});
}
function cleanupOvpn(a) {
    if(!good(a.name,/^[A-Za-z0-9_-]{1,36}\.ovpn$/,41)) return reply(false,'نام نامعتبر');
    let p=ROOT+'/openvpn/'+a.name;
    if(!fs.stat(p)) return reply(false,'پروفایل پیدا نشد');
    fs.unlink(p);
    return reply(true,'فایل وارداتی حذف شد');
}
return {
    netpilot_next:{
        status:{call:function(){return status();}},
        public_ips:{call:function(){return publicIps();}},
        profiles:{call:function(){return listProfiles();}},
        openvpn_import:{args:{name:'',content:''},call:function(req){return importOvpn(req.args);}},
        openvpn_delete:{args:{name:''},call:function(req){return cleanupOvpn(req.args);}}
    }
};
