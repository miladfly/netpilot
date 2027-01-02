'use strict';
/* NetPilot 0.3: LuCI authenticated RPC. All privileged operations remain server-side. */
let fs = require('fs');
let uci = require('uci');
let ubus = require('ubus').connect();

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

function result(ok, message, extra) {
    let r = { ok: ok, message: message };
    if (extra) for (let k in extra) r[k] = extra[k];
    return r;
}
function run(argv) {
    let p = fs.popen(join(' ', map(argv, arg => "'" + replace(''+arg, /'/g, "'\\''") + "'")), 'r');
    if (!p) return null;
    let out = p.read('all');
    p.close();
    return out;
}
function valid(s, pattern, max) {
    return type(s) == 'string' && length(s) <= max && match(s, pattern) != null;
}
function safeHost(s) { return valid(s, /^[a-zA-Z0-9][a-zA-Z0-9.:-]*$/, 253); }
function ip4(s) {
    if (!valid(s, /^[0-9]{1,3}(\.[0-9]{1,3}){3}$/, 15)) return false;
    for (let v in split(s, '.')) if (+v > 255) return false;
    return true;
}
function port(s) { return +s >= 1 && +s <= 65535 && match('' + s, /^[0-9]{1,5}$/) != null; }
function openUci() { return uci.cursor(); }
function ensure(c, config, section, sectionType) {
    if (!c.get(config, section)) c.set(config, section, sectionType);
}
function status() {
    let c = openUci();
    let w = ubus.call('network.interface.wan', 'status', {}) || {};
    let ips = w['ipv4-address'] || [];
    let w6 = w['ipv6-address'] || [];
    let radios = [];
    c.foreach('wireless', 'wifi-device', function(s) {
        let r = { name: s['.name'], band: s.band || s.hwmode || '?', disabled: s.disabled == '1', channel: s.channel || 'auto', htmode: s.htmode || '', ssid: '', encryption: '', has_key: false };
        c.foreach('wireless', 'wifi-iface', function(i) {
            if (i.device == s['.name'] && i.mode == 'ap' && r.ssid == '') {
                r.ssid = i.ssid || ''; r.encryption = i.encryption || 'none'; r.has_key = length(i.key || '') > 0;
                if (i.disabled == '1') r.disabled = true;
            }
        });
        push(radios, r);
    });
    let boardId = fs.readfile('/tmp/sysinfo/board_name') || '';
    let isVm = index(fs.readfile('/etc/openwrt_release') || '', 'x86/64') >= 0;
    let isGoogle = index(boardId, 'google,wifi') >= 0 || index(boardId, 'google_wifi') >= 0;
    let profile = isVm ? 'NetPilot VMware / x86-64' :
        isGoogle ? 'Google Wifi AC-1304 / NLS-1304' :
        (index(boardId, 'mx2000') >= 0 ? 'Linksys MX2000' :
        (index(boardId, 'whw03') >= 0 ? 'Linksys WHW03' : 'OpenWrt Router'));
    let configuredWan = c.get('network','wan','device') || c.get('network','wan','ifname') || '';
    let lanInterface = c.get('network','lan','device') || c.get('network','lan','ifname') || '';
    let proxy = c.get('netpilot','main','proxy_mode') || 'off';
    let packages = {};
    for (let x in ['sing-box','wg','openvpn','openconnect','xl2tpd']) packages[x] = !!run(['/bin/sh','-c','command -v ' + x + ' >/dev/null 2>&1 && echo yes']);
    return {
        ok: true, version: '0.10.0',
        hardware: { board_id:boardId, profile:profile, is_google:isGoogle,
                    wan_expected:isVm ? 'eth1' : (isGoogle ? 'eth0' : ''), lan_expected:isVm ? 'eth0' : (isGoogle ? 'eth1' : ''),
                    wan_device:configuredWan, lan_device:lanInterface,
                    wan_mapping_ok:!isGoogle || configuredWan == 'eth0',
                    wifi_bands:isVm ? 'not available in the VM' : (isGoogle ? '2.4GHz / 5GHz' : 'depends on hardware') },
        lan_ip: npAddr(c,'lan')[0],
        lan_pending: !!run(['/bin/sh','-c','test -f /etc/netpilot/lan-migration/pending && echo yes']),
        wan: { up: !!w.up, proto: c.get('network','wan','proto') || 'dhcp', ip: length(ips) ? ips[0].address : '-', ipv6: length(w6) ? w6[0].address : '-', device: w.device || '-', uptime: w.uptime || 0 },
        wifi: radios,
        mode: proxy,
        proxy_running: !!run(['/bin/sh','-c','test -s /var/run/netpilot-singbox.pid && kill -0 "$(cat /var/run/netpilot-singbox.pid)" 2>/dev/null && echo yes']),
        wg_running: !!run(['/bin/sh','-c','ip link show wgclient >/dev/null 2>&1 && echo yes']),
        iran_updated: fs.readfile('/etc/netpilot/iran-updated') || '',
        iran_count: fs.readfile('/etc/netpilot/iran-count') || '0',
        packages: packages,
        board: (ubus.call('system','board',{}) || {}).model || 'OpenWrt'
    };
}
function setWan(a) {
    if (index(['dhcp','static','pppoe'], a.proto) < 0) return result(false,'نوع WAN نامعتبر است');
    if (a.proto == 'static' && (!ip4(a.ipaddr) || !ip4(a.gateway) || !ip4(a.netmask)))
        return result(false,'آدرس، ماسک یا گیت‌وی معتبر نیست');
    let c = openUci();
    // An empty PPPoE password keeps the saved one, so the panel never has to show it.
    let oldPass = c.get('network','wan','password') || '';
    if (a.proto == 'pppoe' && !a.password && c.get('network','wan','proto') == 'pppoe' && oldPass) a.password = oldPass;
    if (a.proto == 'pppoe' && (!valid(a.username,/^[^\r\n]{1,128}$/,128) || !valid(a.password,/^[^\r\n]{1,128}$/,128)))
        return result(false,'نام کاربری یا رمز PPPoE معتبر نیست');
    if ((a.dns1 && !ip4(a.dns1)) || (a.dns2 && !ip4(a.dns2)))
        return result(false,'آدرس DNS معتبر نیست');
    if (a.proto == 'static') {
        let n = function(x) { let v = 0; for (let o in split(x,'.')) v = v*256 + int(o); return v; }, m = n(a.netmask);
        if ((n(a.ipaddr) & m) != (n(a.gateway) & m)) return result(false,'Gateway باید در همان شبکه IP ثابت باشد');
        if (a.ipaddr == a.gateway) return result(false,'IP ثابت و Gateway نباید یکی باشند');
    }
    ensure(c,'network','wan','interface');
    for (let k in ['ipaddr','netmask','gateway','username','password','dns','peerdns']) c.delete('network','wan',k);
    c.set('network','wan','proto',a.proto);
    if (a.proto == 'static')
        for (let k in ['ipaddr','netmask','gateway']) c.set('network','wan',k,a[k]);
    let dns = [];
    if (a.dns1) push(dns,a.dns1);
    if (a.dns2) push(dns,a.dns2);
    if (length(dns)) { c.set('network','wan','dns',dns); c.set('network','wan','peerdns','0'); }
    if (a.proto == 'pppoe') {
        c.set('network','wan','username',a.username);
        c.set('network','wan','password',a.password);
    }
    c.commit('network');
    ubus.call('network','reload',{});
    run(['/sbin/ifup','wan']);
    return result(true,'تنظیمات WAN ذخیره شد؛ اتصال در حال برقراری است');
}
function setWifi(a) {
    if (!valid(a.radio, /^[a-zA-Z0-9_-]{1,30}$/,30) ||
        !valid(a.ssid,/^[^\r\n]{1,32}$/,32) ||
        (a.password != '' && !valid(a.password,/^.{8,63}$/,63)) ||
        index(['psk2','sae-mixed','sae'],a.encryption) < 0 ||
        !valid(a.channel,/^(auto|[0-9]{1,3})$/,4)) return result(false,'نام، کانال یا روش رمزنگاری وای‌فای معتبر نیست');
    let c = openUci();
    if (!c.get('wireless',a.radio)) return result(false,'رادیوی انتخاب‌شده وجود ندارد');
    let radioBand = c.get('wireless',a.radio,'band') || '';
    let channel = a.channel;
    let channels2 = ['auto','1','2','3','4','5','6','7','8','9','10','11','12','13'];
    let channels5 = ['auto','36','40','44','48','52','56','60','64','100','104','108','112','116','120','124','128','132','136','140','144','149','153','157','161','165'];
    if ((radioBand == '2g' && index(channels2,channel) < 0) ||
        (radioBand == '5g' && index(channels5,channel) < 0))
        return result(false,'کانال با فرکانس رادیو سازگار نیست؛ Auto را انتخاب کنید');
    let target = null;
    c.foreach('wireless','wifi-iface',function(s) {
        if (s.device == a.radio && s.mode == 'ap' && !target) target = s['.name'];
    });
    if (a.password == '' && !(target && length(c.get('wireless',target,'key') || '') >= 8))
        return result(false,'رمز وای‌فای باید ۸ تا ۶۳ کاراکتر باشد');
    if (!target) target = c.add('wireless','wifi-iface');
    c.set('wireless', target, 'device', a.radio);
    c.set('wireless', target, 'mode', 'ap');
    c.set('wireless', target, 'network', 'lan');
    c.set('wireless', target, 'ssid', a.ssid);
    c.set('wireless', target, 'encryption', a.encryption);
    c.set('wireless', a.radio, 'channel', a.channel);
    if (a.password != '') c.set('wireless', target, 'key', a.password);
    c.set('wireless', a.radio, 'disabled', a.enabled ? '0' : '1');
    c.set('wireless', target, 'disabled', a.enabled ? '0' : '1');
    c.commit('wireless');
    run(['/sbin/wifi','reload']);
    return result(true,'وای‌فای اعمال شد؛ ممکن است لحظاتی اتصال قطع شود');
}
function setMode(a) {
    if (index(['off','blocked','proxy','wireguard','openvpn','openconnect','awg','l2tp','pptp'], a.mode) < 0) return result(false,'حالت نامعتبر است');
    let c = openUci();
    ensure(c,'netpilot','main','settings');
    let previousMode=c.get('netpilot','main','proxy_mode')||'off';
    if(c.get('netpilot','failover')){c.set('netpilot','failover','enabled','0');c.commit('netpilot');}
    c.set('netpilot','main','proxy_mode',a.mode);
    if(previousMode==a.mode && index(['wireguard','proxy','openvpn','openconnect','awg','l2tp','pptp'],a.mode)>=0)run(['/usr/libexec/netpilot/vpn-control.sh','stop',a.mode]);
    let txt = run(['/usr/libexec/netpilot/apply-mode.sh', a.mode]);
    let ok = !!txt && index(txt,'OK:') == 0;
    if (ok) { if(c.get('netpilot','failover'))c.set('netpilot','failover','enabled','0'); c.commit('netpilot'); }
    else { c.set('netpilot','main','proxy_mode','blocked'); c.commit('netpilot'); run(['/usr/libexec/netpilot/apply-mode.sh', 'blocked']); }
    if(ok && a.mode!='off' && previousMode!=a.mode && index(['wireguard','proxy','openvpn','openconnect','awg','l2tp','pptp'],previousMode)>=0)run(['/usr/libexec/netpilot/vpn-control.sh','stop',previousMode]);
    if(ok && a.mode=='off')for(let mode in ['wireguard','proxy','openvpn','openconnect','awg','l2tp','pptp'])run(['/usr/libexec/netpilot/vpn-control.sh','stop',mode]);
    return result(ok, txt || 'عملیات انجام نشد');
}
function saveProxy(a) {
    if (index(['vless','vmess','shadowsocks','trojan'],a.kind) < 0) return result(false,'پروتکل ناشناخته');
    if (!safeHost(a.server) || !port(a.port)) return result(false,'آدرس سرور یا پورت معتبر نیست');
    if (!valid(a.secret,/^[^\r\n]+$/,256)) return result(false,'شناسه یا رمز معتبر نیست');
    if (a.sni && !safeHost(a.sni)) return result(false,'SNI معتبر نیست');
    if (a.reality_key && !valid(a.reality_key,/^[A-Za-z0-9_-]{40,48}$/,48)) return result(false,'Reality Public Key معتبر نیست');
    let out = { type:a.kind, tag:'proxy', server:a.server, server_port:+a.port };
    if (a.kind == 'vless' || a.kind == 'vmess') {
        if (!valid(a.secret,/^[0-9a-fA-F-]{36}$/,36)) return result(false,'UUID معتبر نیست');
        out.uuid = a.secret;
    } else out.password = a.secret;
    if (!valid(a.path||'/',/^[^\r\n]*$/,512)||!valid(a.service_name||'',/^[^\r\n]{0,128}$/,128)||(a.host&&!safeHost(a.host)))return result(false,'پارامتر Transport نامعتبر');
    if (index(['tcp','ws','grpc','httpupgrade'],a.transport||'tcp')<0)return result(false,'Transport نامعتبر');
    if(a.transport && a.transport!='tcp') {
        out.transport={type:a.transport};
        if(a.transport=='grpc')out.transport.service_name=a.service_name||'';
        else {out.transport.path=a.path||'/';if(a.host)out.transport.headers={Host:a.host};}
    }
    if (a.kind == 'shadowsocks') {
        if (index(['chacha20-ietf-poly1305','aes-128-gcm','aes-256-gcm','2022-blake3-aes-128-gcm','2022-blake3-aes-256-gcm','2022-blake3-chacha20-poly1305'],a.method) < 0) return result(false,'رمزنگاری Outline پشتیبانی نمی‌شود');
        out.method = a.method;
    }
    if (a.kind == 'vmess') { out.security = 'auto'; out.alter_id = 0; }
    if (a.kind == 'vless' && a.flow == 'xtls-rprx-vision') out.flow = a.flow;
    if (a.kind != 'shadowsocks' && a.tls) {
        out.tls = { enabled:true, server_name:a.sni || a.server };
        if (a.reality_key) {
            out.tls.utls = { enabled:true, fingerprint:'chrome' };
            out.tls.reality = { enabled:true, public_key:a.reality_key, short_id:a.short_id || '' };
        }
    }
    let cfg = {
        log:{level:'warn'},
        dns:{servers:[{type:'udp',tag:'bootstrap',server:'1.1.1.1'},{type:'udp',tag:'remote',server:'1.1.1.1',detour:'proxy'}],final:'remote',strategy:'ipv4_only'},
        inbounds:[{type:'tun',tag:'netpilot-in',interface_name:'np-tun',address:['172.19.0.1/30'],auto_route:false,auto_redirect:false,strict_route:true,mtu:1400,stack:'gvisor'}],
        outbounds:[out,{type:'direct',tag:'direct'}],
        route:{default_domain_resolver:'bootstrap',auto_detect_interface:false,rules:[{action:'sniff'},{protocol:'dns',action:'hijack-dns'}],rule_set:[],final:'proxy'}
    };
    let outputIp=openUci().get('network','npout','ipaddr')||'192.168.42.1';
    splice(cfg.route.rules,2,0,{source_ip_cidr:[outputIp+'/24'],action:'route',outbound:'proxy'});
    if (!fs.stat('/etc/netpilot/iran.srs')) { cfg.route.rules = filter(cfg.route.rules, r => !r.rule_set); cfg.route.rule_set = []; }
    if (a.validation_only) return result(true,'validated',{prepared:cfg});
    if (!fs.writefile('/etc/netpilot/sing-box.json.tmp', sprintf('%J', cfg))) return result(false,'خطا در ذخیره پیکربندی');
    fs.chmod('/etc/netpilot/sing-box.json.tmp', 0o600);
    let test = run(['/usr/libexec/netpilot/check-proxy.sh']);
    return result(!!test && index(test,'OK:') == 0, test || 'اعتبارسنجی ناموفق');
}
function setWireguard(a) {
    if (!valid(a.private_key,/^[A-Za-z0-9+/]{43}=$/,44) ||
        !valid(a.public_key,/^[A-Za-z0-9+/]{43}=$/,44) ||
        !valid(a.address,/^[a-zA-Z0-9.:/]{5,49}$/,49) ||
        !safeHost(a.endpoint) || !port(a.port)) return result(false,'اطلاعات WireGuard معتبر نیست');
    if(a.preshared_key && !valid(a.preshared_key,/^[A-Za-z0-9+/]{43}=$/,44))return result(false,'PresharedKey نامعتبر');
    if(a.validation_only)return result(true,'validated',{prepared:{interface:{proto:'wireguard',auto:'0',private_key:a.private_key,addresses:[a.address]},peer:{public_key:a.public_key,preshared_key:a.preshared_key||'',endpoint_host:a.endpoint,endpoint_port:''+a.port,allowed_ips:['0.0.0.0/0'],route_allowed_ips:'0',persistent_keepalive:'25'}}});
    let c = openUci();
    ensure(c,'network','wgclient','interface');
    ensure(c,'network','npwgpeer','wireguard_wgclient');
    c.set('network','wgclient','proto','wireguard');
    c.set('network','wgclient','auto','0');
    c.set('network','wgclient','private_key',a.private_key);
    c.set('network','wgclient','addresses',[a.address]);
    c.set('network','npwgpeer','public_key',a.public_key);
    if(a.preshared_key) {if(!valid(a.preshared_key,/^[A-Za-z0-9+/]{43}=$/,44))return result(false,'PresharedKey نامعتبر');c.set('network','npwgpeer','preshared_key',a.preshared_key);}else c.delete('network','npwgpeer','preshared_key');
    c.set('network','npwgpeer','endpoint_host',a.endpoint);
    c.set('network','npwgpeer','endpoint_port',''+a.port);
    c.set('network','npwgpeer','allowed_ips',['0.0.0.0/0']);
    c.set('network','npwgpeer','route_allowed_ips','0');
    c.set('network','npwgpeer','persistent_keepalive','25');
    c.commit('network');
    ubus.call('network','reload',{});
    run(['/usr/libexec/netpilot/setup-wg-firewall.sh']);
    run(['/sbin/ifup','wgclient']);
    return result(true,'پروفایل WireGuard ذخیره شد. برای فعال‌شدن Split Routing حالت WireGuard را انتخاب کنید');
}
function createServer() {
    let raw = run(['/usr/libexec/netpilot/server-init.sh']);
    if (!raw || index(raw,'OK:') != 0) return result(false,raw || 'ایجاد WireGuard Server موفق نبود');
    return result(true,'سرور WireGuard ساخته شد؛ پورت UDP 51820 باید در سمت اینترنت دسترس‌پذیر باشد');
}
function addPeer(a) {
    if (!safeHost(a.endpoint) || !valid(a.name,/^[A-Za-z0-9_-]{1,30}$/,30))
        return result(false,'نام کاربر یا آدرس عمومی سرور معتبر نیست');
    let raw = run(['/usr/libexec/netpilot/add-peer.sh', a.endpoint, a.name]);
    if (!raw || index(raw,'OK:') != 0) return result(false,raw || 'ساخت پروفایل ناموفق بود');
    return result(true,'پروفایل ساخته شد. متن کلید خصوصی را در جای امنی نگه دارید.',{client_config:raw});
}
function confirmLan() {
    let raw = run(['/usr/libexec/netpilot/set-lan-ip.sh', 'confirm']);
    return result(!!raw && index(raw, 'NetPilot LAN:') == 0, raw || 'تأیید IP موفق نبود');
}
function updateIran() {
    let raw = run(['/usr/libexec/netpilot/update-iran.sh']);
    return result(!!raw && index(raw,'OK:') == 0,raw || 'به‌روزرسانی ناموفق');
}
return {
    netpilot: {
        status: { call:function() { return status(); } },
        wan: { args:{proto:'',ipaddr:'',netmask:'',gateway:'',username:'',password:'',dns1:'',dns2:''}, call:function(req) {return setWan(req.args);} },
        wifi: { args:{radio:'',ssid:'',password:'',enabled:true,channel:'',encryption:''},call:function(req) {return setWifi(req.args);} },
        mode: { args:{mode:''},call:function(req) {return setMode(req.args);} },
        proxy: { args:{validation_only:false,kind:'',server:'',port:'',secret:'',sni:'',method:'',flow:'',tls:true,reality_key:'',short_id:'',transport:'tcp',path:'/',host:'',service_name:''},call:function(req) {return saveProxy(req.args);} },
        wireguard: { args:{validation_only:false,private_key:'',public_key:'',address:'',endpoint:'',port:'',preshared_key:''},call:function(req) {return setWireguard(req.args);} },
        server: {call:function(){return createServer();}},
        add_peer: {args:{endpoint:'',name:''},call:function(req){return addPeer(req.args);}},
        update_iran: {call:function(){return updateIran();}},
        confirm_lan: {call:function(){return confirmLan();}}
    }
};
