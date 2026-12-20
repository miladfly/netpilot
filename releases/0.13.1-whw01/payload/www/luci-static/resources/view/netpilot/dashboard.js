'use strict';
'require view';
'require rpc';
'require ui';
'require poll';

/* NetPilot UI 0.3 — responsive Persian LuCI view, no separate login/session. */
const api = {};
for (const [name, args] of Object.entries({
    status: [],
    wan: ['proto','ipaddr','netmask','gateway','username','password','dns1','dns2'],
    wifi: ['radio','ssid','password','enabled','channel','encryption'],
    mode: ['mode'],
    proxy: ['kind','server','port','secret','sni','method','flow','tls','reality_key','short_id'],
    wireguard: ['private_key','public_key','address','endpoint','port'],
    server: [], confirm_lan: [], add_peer: ['endpoint','name'], update_iran: []
})) api[name] = rpc.declare({ object:'netpilot', method:name, params:args });

let state = {}, section = 'dashboard';
const tabs = [
    ['dashboard','نمای کلی','◈'], ['internet','اینترنت و WAN','◎'],
    ['vpn','VPN Client','◇'], ['routing','مسیر ایران/خارج','⇆'],
    ['server','VPN Server','▣'], ['wifi','وای‌فای','◉'], ['hardware','دستگاه و پورت‌ها','▤'], ['advanced','راهنما و امنیت','⚙']
];
const $ = id => document.getElementById(id);
function box(title,body,subtitle) {
    return E('section',{'class':'np-card'},[
        E('header',{'class':'np-card-head'},[
            E('h3',{},title), subtitle ? E('p',{},subtitle) : null
        ]), E('div',{'class':'np-card-body'},body)
    ]);
}
function text(s,cls) { return E('div',{'class':cls||'np-body'},s); }
function field(title,id,hint,type,value) {
    return E('label',{'class':'np-field'},[
        E('span',{},title),E('input', {id:id, type:type||'text',placeholder:hint||'',value:value||'',autocomplete:type=='password'?'new-password':'off'})
    ]);
}
function pick(title,id,options,value) {
    return E('label',{'class':'np-field'},[
        E('span',{},title),E('select',{id:id},options.map(o=>E('option',{value:o[0],selected:o[0]==value},o[1])))
    ]);
}
function btn(label,fn,cls) { return E('button',{'type':'button','class':'np-btn '+(cls||''),'click':fn},label); }
function note(t,warn) { return E('div',{'class':'np-note'+(warn?' np-note-warn':'')},t); }
function v(id) {return $(id)?.value || '';}
function checked(id) {return !!$(id)?.checked;}
async function request(method,args,success) {
    try {
        let r = await api[method](...(args||[]));
        if (!r || !r.ok) {ui.addNotification(null,E('p',{},r?.message||'درخواست ناموفق بود'), 'danger'); return;}
        ui.addNotification(null,E('p',{},r.message||'انجام شد'), 'info');
        if (success) await success(r);
        await refresh();
    } catch (e) { ui.addNotification(null,E('p',{},'ارتباط با روتر: '+e.message),'danger'); }
}
async function refresh() {
    try {state=await api.status();} catch(e) {state={ok:false};}
    paintHeader();
    if (section==='dashboard') draw();
}
function paintHeader() {
    const wan = $('np-wan-pill'), vpn = $('np-vpn-pill'), wifi = $('np-wifi-pill');
    if (wan) {wan.textContent=(state?.wan?.up?'● اینترنت متصل':'● اینترنت قطع');wan.className='np-pill '+(state?.wan?.up?'np-good':'np-bad');}
    if (vpn) {
        let mode = state.mode || 'off';
        let healthy = mode==='proxy' ? state.proxy_running : mode==='wireguard' ? state.wg_running : true;
        vpn.textContent = mode==='off' ? 'VPN: خاموش' : mode==='proxy' ? (healthy?'VPN: سرویس در حال اجرا':'VPN: سرویس متوقف') : (healthy?'WG: رابط فعال':'WG: رابط قطع');
        vpn.className='np-pill '+(mode!=='off'&&!healthy?'np-bad':'');
    }
    if (wifi) {const n=(state.wifi||[]).filter(r=>!r.disabled).length;wifi.textContent='Wi-Fi: '+n+' رادیو فعال';wifi.className='np-pill '+(n?'np-good':'np-bad');}
}
function nav() {
    return E('nav',{'class':'np-nav'}, tabs.map(([id,label,sym])=>
        E('button',{'type':'button','class':'np-nav-item'+(id===section?' active':''),'click':()=>{section=id;draw();}},
            [E('span',{'class':'np-nav-icon'},sym),E('span',{},label)])));
}
function metric(title,value,hint,style) {
    return E('div',{'class':'np-metric '+(style||'')},[
        E('span',{'class':'np-metric-label'},title),E('strong',{},value),E('small',{},hint)
    ]);
}
function dashboard() {
    const w=state.wan||{};
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'وضعیت روتر در یک نگاه'),E('p',{},'آدرس مدیریت: '+(state.lan_ip||'نامشخص')+' · مدل: '+(state.board||'OpenWrt'))]),
        state.lan_pending ? box('تأیید IP جدید روتر',[
            note('آدرس LAN به 192.168.41.1 تغییر کرده است. اگر از همین آدرس به پنل دسترسی دارید، آن را تأیید کنید. در غیر این صورت روتر پس از حدود ۵ دقیقه تلاش می‌کند آدرس قبلی را بازیابی کند.', true),
            btn('تأیید آدرس 192.168.41.1',()=>request('confirm_lan',[]),'np-primary')
        ],'برای حفظ دسترسی به پنل، این مرحله ضروری است.') : null,
        E('div',{'class':'np-metrics'},[
            metric('وضعیت اینترنت',w.up?'متصل':'قطع',w.ip||'—',w.up?'np-metric-ok':'np-metric-warn'),
            metric('مسیر اینترنت خارجی',{off:'مستقیم',proxy:'پروکسی',wireguard:'WireGuard'}[state.mode]||'—','حالت فعال'),
            metric('آی‌پی‌های ایران',(state.iran_count||'0').trim(),'محدوده‌های ثبت‌شده'),
            metric('دستگاه',state.hardware?.profile||state.board||'OpenWrt','LAN: '+(state.lan_ip||'—'))
        ]),
        state.hardware?.is_google ? box('Google Wifi — راهنمای سریع پورت‌ها', [
            E('div',{'class':'np-explainer'}, [
                E('div',{},[E('strong',{},'WAN / eth0'),E('p',{},'ورودی اینترنت از مودم یا ISP')]),
                E('div',{},[E('strong',{},'LAN / eth1'),E('p',{},'اتصال لپ‌تاپ و شبکه داخلی')]),
                E('div',{},[E('strong',{},'Wi-Fi 2.4 + 5GHz'),E('p',{},'دو رادیو؛ بدون Wi-Fi 6')])
            ]),
            state.hardware.wan_mapping_ok ? note('پورت WAN طبق نقشه رسمی eth0 شناسایی شده است.') :
                note('توجه: تنظیم WAN فعلی با eth0 پیش‌فرض Google Wifi مطابق نیست؛ قبل از اتصال اینترنت نقشه پورت را بررسی کنید.',true),
            btn('جزئیات دستگاه',()=>{section='hardware';draw();},'np-primary')
        ], 'AC-1304 / NLS-1304 — روی OpenWrt') : null,
        E('div',{'class':'np-two'},[
            box('مسیر هوشمند اینترنت',[
                E('div',{'class':'np-route-viz'},[
                    E('div',{'class':'np-route-point'},'گوشی و لپ‌تاپ'), E('span',{'class':'np-arr'},'←'),
                    E('div',{'class':'np-route-center'},'NetPilot'), E('span',{'class':'np-arr'},'←'),
                    E('div',{'class':'np-route-dests'},[
                        E('span',{},'🇮🇷 ایران: اینترنت مستقیم'), E('span',{},'🌐 خارج: '+(state.mode==='off'?'مستقیم':'VPN'))
                    ])
                ]), note(state.mode==='off'?'اکنون VPN خاموش است؛ همه مقصدها مستقیم هستند.':'محدوده‌های ایران مستقیم و مقصدهای خارجی از VPN انتخاب‌شده عبور می‌کنند.'),
                btn('تنظیم مسیرها',()=>{section='routing';draw();},'np-primary')
            ],'با یک کلیک، حالت ترافیک را تغییر بدهید.'),
            box('دسترسی سریع',[
                btn('افزودن VPN جدید',()=>{section='vpn';draw();},'np-wide'),
                btn('تنظیم اتصال اینترنت',()=>{section='internet';draw();},'np-wide'),
                btn('تنظیمات Wi-Fi',()=>{section='wifi';draw();},'np-wide'),
                btn('تازه‌سازی وضعیت',()=>refresh(),'np-wide')
            ],'برای تنظیمات بیشتر روی گزینه دلخواه بزنید.')
        ])
    ]);
}
function wanPage() {
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'تنظیمات اینترنت'),E('p',{},'پورت WAN از نوع DHCP، Static IP یا PPPoE استفاده می‌کند.')]),
        state.hardware?.is_google ? note('Google Wifi: طبق نقشه پیش‌فرض OpenWrt، ورودی اینترنت eth0 و پورت LAN برابر eth1 است. این صفحه فقط نوع اتصال WAN را تغییر می‌دهد و پورت فیزیکی را جابه‌جا نمی‌کند.', !state.hardware.wan_mapping_ok) : null,
        box('راه‌اندازی پورت WAN',[
            pick('روش دریافت اینترنت','wan-proto',[['dhcp','دریافت خودکار IP (DHCP)'],['static','IP ثابت (Static)'],['pppoe','اتصال PPPoE']],state.wan?.proto||'dhcp'),
            E('div',{'class':'np-form-grid'},[
                field('آدرس IP (حالت Static)','wan-ip','192.0.2.10'),field('Subnet Mask','wan-mask','255.255.255.0'),
                field('Gateway','wan-gw','192.0.2.1'),field('DNS اصلی (Static)','wan-dns1','1.1.1.1'),field('DNS دوم (Static)','wan-dns2','8.8.8.8'),field('نام کاربری PPPoE','wan-user','user@isp'),
                field('رمز PPPoE','wan-pass','رمز از سرویس‌دهنده','password')
            ]),note('فقط فیلدهای مربوط به حالت انتخاب‌شده اعمال می‌شوند. ممکن است اینترنت لحظه‌ای قطع شود.',true),
            btn('ذخیره و اتصال',()=>{
                if (!confirm('تغییر WAN ممکن است ارتباط با روتر را قطع کند. ادامه می‌دهید؟')) return;
                request('wan',[v('wan-proto'),v('wan-ip'),v('wan-mask'),v('wan-gw'),v('wan-user'),v('wan-pass'),v('wan-dns1'),v('wan-dns2')]);
            },'np-primary')
        ],'WAN دستگاه طبق تنظیمات فعلی OpenWrt انتخاب می‌شود؛ جابه‌جایی فیزیکی پورت به مدل سخت‌افزاری بستگی دارد.')
    ]);
}
function vpnPage() {
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'VPN Client'),E('p',{},'مشخصات سرویس خود را وارد کنید و پس از اعتبارسنجی، حالت اتصال را فعال کنید.')]),
        E('div',{'class':'np-protocols'},[
            ...[['VLESS','فعال با sing-box'],['VMess / V2Ray','فعال با sing-box'],['Outline','Shadowsocks'],['WireGuard','پشتیبانی بومی'],['OpenVPN','در برنامه توسعه'],['L2TP','در برنامه توسعه'],['AnyConnect','در برنامه توسعه']].map(([n,d])=>E('div',{'class':'np-protocol'},[E('strong',{},n),E('small',{},d)]))
        ]),
        E('div',{'class':'np-two'},[
            box('VLESS / V2Ray / Outline',[
                pick('نوع VPN','pr-kind',[['vless','VLESS'],['vmess','VMess / V2Ray'],['shadowsocks','Outline / Shadowsocks'],['trojan','Trojan']],'vless'),
                E('div',{'class':'np-form-grid'},[
                    field('آدرس سرور','pr-host','vpn.example.com'),field('پورت','pr-port','443'),
                    field('UUID یا Password','pr-secret','اطلاعات اشتراک','password'),field('TLS Server Name (SNI)','pr-sni','server.example.com'),
                    field('Reality Public Key','pr-reality','فقط Reality'),field('Reality Short ID','pr-short','اختیاری')
                ]),
                pick('Encryption برای Outline','pr-method',[['chacha20-ietf-poly1305','ChaCha20-Poly1305'],['aes-128-gcm','AES-128-GCM'],['aes-256-gcm','AES-256-GCM']],'chacha20-ietf-poly1305'),
                pick('VLESS Flow','pr-flow',[['','بدون Flow'],['xtls-rprx-vision','XTLS Vision']]),
                E('label',{'class':'np-toggle'},[E('input',{type:'checkbox',id:'pr-tls',checked:true}),' TLS فعال']),
                btn('بررسی و ذخیره پروفایل',()=>request('proxy',[v('pr-kind'),v('pr-host'),v('pr-port'),v('pr-secret'),v('pr-sni'),v('pr-method'),v('pr-flow'),checked('pr-tls'),v('pr-reality'),v('pr-short')]),'np-primary'),
                note('ابتدا از بخش مسیر هوشمند، فهرست ایران را به‌روزرسانی کنید. این فرم برای VLESS TCP/TLS/Reality و Shadowsocks استاندارد است؛ transportهای WS/gRPC هنوز در این نسخه نیستند.')
            ],'بدون ذخیره کلیدها در مرورگر.'),
            box('WireGuard Client',[
                field('Private Key','wg-private','کلید خصوصی','password'),field('Public Key سرور','wg-public','کلید سرور'),
                field('آدرس داخل تونل','wg-address','10.0.0.2/32'),field('Endpoint','wg-endpoint','vpn.example.com'),
                field('Port','wg-port','51820'),
                btn('ذخیره WireGuard',()=>request('wireguard',[v('wg-private'),v('wg-public'),v('wg-address'),v('wg-endpoint'),v('wg-port')]),'np-primary'),
                note('بعد از ذخیره، از بخش مسیریابی حالت WireGuard را انتخاب کنید. فقط IPv4 در مسیریابی تفکیکی نسخه اول پشتیبانی می‌شود.',true)
            ],'وارد کردن اطلاعات فایل کانفیگ WireGuard')
        ])
    ]);
}
function routingPage() {
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'مسیر هوشمند ایران و خارج'),E('p',{},'آی‌پی‌های ایران مستقیم و بقیه مقصدها از VPN عبور می‌کنند.')]),
        E('div',{'class':'np-two'},[
            box('حالت اینترنت',[pick('نحوه مسیریابی','route-mode',[
                ['off','VPN خاموش — همه مستقیم'],['proxy','sing-box — خارجی از VLESS/Outline'],['wireguard','WireGuard — خارجی از تونل']
            ],state.mode||'off'),
            note('برای جلوگیری از نشت IPv6 در حالت VPN، عبور IPv6 از LAN مسدود می‌شود. در حالت خاموش این محدودیت برداشته می‌شود.',true),
            btn('اعمال حالت جدید',()=>{
                if (!confirm('تغییر مسیر اینترنت ممکن است اتصال‌ها را برای چند لحظه قطع کند. ادامه می‌دهید؟')) return;
                request('mode',[v('route-mode')]);
            },'np-primary')], 'قوانین اعمال‌شده در روتر، نه فقط یک تنظیم ظاهری'),
            box('فهرست IPهای ایران',[
                metric('محدوده‌های ایران',(state.iran_count||'0').trim(),'IPv4 CIDR'),
                text('آخرین به‌روزرسانی: '+((state.iran_updated||'هنوز به‌روزرسانی نشده').trim()),'np-muted'),
                note('به‌روزرسانی خودکار روزانه ساعت 04:15 به وقت روتر انجام می‌شود. داده‌ها از فهرست IPهای عمومی ایران دریافت و قبل از استفاده اعتبارسنجی می‌شوند.'),
                btn('به‌روزرسانی فهرست ایران',()=>request('update_iran',[]),'np-primary')
            ])
        ]),
        box('رفتار مسیریابی',[E('div',{'class':'np-explainer'},[
            E('div',{},[E('strong',{},'🇮🇷 مقصد ایران'),E('p',{},'بدون عبور از VPN، مستقیماً از WAN')]),
            E('div',{},[E('strong',{},'🌍 مقصد خارجی'),E('p',{},'از تونل انتخاب‌شده (در حالت VPN)')]),
            E('div',{},[E('strong',{},'🏠 شبکه محلی'),E('p',{},'LAN و IPهای خصوصی از مسیر داخلی')])
        ]),note('دقت تشخیص صرفاً با IPv4 مقصد است و برای CDN، DNS و آدرس‌های خارج از فهرست تضمین کامل نمی‌دهد. قبل از استفاده عملی با ترافیک واقعی آزمایش شود.',true)])
    ]);
}
function serverPage() {
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'VPN Server'),E('p',{},'به روتر خانه یا محل کار از بیرون متصل شوید.')]),
        E('div',{'class':'np-two'},[
            box('WireGuard Server',[
                E('div',{'class':'np-server-icon'},'🔐'),
                text('با یک کلیک یک سرور WireGuard با آدرس 10.91.0.1/24 و UDP 51820 بسازید.'),
                note('برای دسترسی از اینترنت، Public IP یا Port Forward و در صورت لزوم DDNS لازم است.',true),
                btn('ساخت / فعال‌سازی سرور',()=>{
                    if (!confirm('سرور WireGuard و قانون UDP 51820 ایجاد شود؟')) return;
                    request('server',[]);
                },'np-primary')
            ]),
            box('ساخت کاربر VPN',[
                field('نام کاربر (انگلیسی)','peer-name','mobile_1'),
                field('Public IP یا دامنه سرور','peer-endpoint','your-domain.example.com'),
                btn('ایجاد و نمایش کانفیگ کاربر',()=>request('add_peer',[v('peer-endpoint'),v('peer-name')],r=>{
                    const a=$('np-peer-config');
                    if(a) {a.value=r.client_config || ''; a.style.display='block';}
                }),'np-primary'),
                E('textarea',{id:'np-peer-config',readonly:true,placeholder:'فایل WireGuard کاربر پس از ایجاد اینجا نمایش داده می‌شود.',style:'direction:ltr;min-height:205px;width:100%;display:none;resize:vertical;border:1px solid #dbe3f0;border-radius:10px;padding:12px'}),
                btn('کپی کانفیگ',()=>{ const x=$('np-peer-config');if(x&&x.value) navigator.clipboard.writeText(x.value).then(()=>ui.addNotification(null,E('p',{},'کانفیگ کپی شد'),'info'));}),
                note('کلید خصوصی فقط به مدیر پنل نمایش داده می‌شود. هر کاربر باید یک کلید جداگانه داشته باشد؛ کانفیگ را امن منتقل کنید.',true)
            ])
        ])
    ]);
}
function channelsForRadio(radioName) {
    const radio=(state.wifi||[]).find(x=>x.name===radioName)||{};
    let band=(radio.band||'').toLowerCase();
    let common=[['auto','خودکار (پیشنهادی)']];
    if (band==='2g' || band==='2.4g' || band==='2.4ghz')
        return common.concat([1,6,11].map(x=>[''+x, 'کانال '+x]));
    if (band==='5g' || band==='5ghz')
        return common.concat([36,40,44,48,149,153,157,161].map(x=>[''+x,'کانال '+x]));
    return common;
}
function wifiPage() {
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'Wi-Fi و شبکه بی‌سیم'),E('p',{},'تنظیم آسان SSID و رمز برای رادیوهای موجود.')]),
        box('تنظیم شبکه Wi-Fi',[pick('رادیو','wf-radio',(state.wifi||[]).map(x=>[x.name, x.name+' — '+x.band]),state.wifi?.[0]?.name),
            field('نام شبکه (SSID)','wf-ssid','نام Wi-Fi'),field('رمز Wi-Fi','wf-password','حداقل ۸ کاراکتر','password'),
            pick('امنیت شبکه','wf-security', [['psk2','WPA2 Personal'],['sae-mixed','WPA2/WPA3 Mixed'],['sae','WPA3 Personal']],'sae-mixed'),
            pick('کانال وای‌فای','wf-channel',channelsForRadio(state.wifi?.[0]?.name),'auto'),
            E('label',{'class':'np-toggle'},[E('input',{type:'checkbox',id:'wf-enabled',checked:true}),' فعال‌بودن رادیو']),
            note('فرکانس 2.4 یا 5 گیگاهرتز از سخت‌افزار روتر تعیین می‌شود. کانال نامعتبر برای رادیوی انتخابی ممکن است شبکه را قطع کند؛ گزینه خودکار امن‌تر است. WPA3 به درایور و دستگاه مشتری سازگار نیاز دارد.',true),
            btn('ذخیره تنظیمات Wi-Fi',()=>{
                if (!confirm('تغییر Wi-Fi ممکن است دستگاه را قطع کند. ادامه می‌دهید؟')) return;
                request('wifi',[v('wf-radio'),v('wf-ssid'),v('wf-password'),checked('wf-enabled'),v('wf-channel'),v('wf-security')]);
            },'np-primary')
        ])
    ]);
}
function hardwarePage() {
    const h=state.hardware||{};
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'دستگاه و پورت‌های شبکه'),E('p',{},'نقشه پورت‌های فیزیکی فقط خواندنی است؛ NetPilot آن‌ها را بدون تأیید شما تغییر نمی‌دهد.')]),
        box('اطلاعات سخت‌افزار',[
            metric('مدل دستگاه',h.profile||state.board||'نامشخص','OpenWrt board: '+(h.board_id||'—')),
            metric('WAN تعریف‌شده',h.wan_device||'نامشخص','WAN مورد انتظار روی Google Wifi: eth0 / VMware: eth1'),
            metric('LAN منطقی',h.lan_device||'نامشخص','LAN مورد انتظار روی Google Wifi: eth1 / VMware: eth0'),
            metric('آدرس پنل',state.lan_ip||'—','پیش‌فرض NetPilot: 192.168.41.1'),
            h.is_google ? (h.wan_mapping_ok ? note('پورت WAN با نقشه رسمی Google Wifi مطابق است.') :
              note('اختلاف پیکربندی WAN: انتظار eth0 داریم. پورت را از طریق LuCI / SSH بررسی کنید؛ این پنل خودکار آن را تغییر نمی‌دهد.',true)) :
              note('نقشه پورت‌های Linksys را از اطلاعات برد خود OpenWrt بررسی کنید؛ جابه‌جایی WAN انجام نشده است.'),
            text('در SSH: /usr/libexec/netpilot/hardware-check.sh','np-muted')
        ],'ویژه تشخیص AC-1304 / NLS-1304 و مدل‌های Linksys'),
        box('شروع امن Google Wifi',[
            text('۱. ابتدا OpenWrt مخصوص google_wifi را طبق مستندات رسمی روی eMMC نصب کنید.'),
            text('۲. با کابل LAN وارد پنل شوید و پس از تغییر IP آدرس 192.168.41.1 را تأیید کنید.'),
            text('۳. کابل اینترنت را به WAN / eth0 متصل و نوع اتصال DHCP، Static یا PPPoE را انتخاب کنید.'),
            text('۴. برای دو رادیوی 2.4GHz و 5GHz در بخش Wi-Fi شبکه ایجاد کنید؛ Auto برای کانال پیشنهاد می‌شود.'),
            note('نصب NetPilot جایگزین نصب OpenWrt یا فلش فریم‌ور نیست؛ این نسخه روی Google Wifi واقعی تست نشده است.',true)
        ])
    ]);
}
function advancedPage() {
    return E('div',{'class':'np-pane'},[
        E('div',{'class':'np-heading'},[E('h2',{},'راهنما و امنیت'),E('p',{},'راهنمای قدم‌به‌قدم برای کاربرانی که دانش شبکه ندارند.')]),
        box('شروع سریع',[
            text('۱. پس از نصب، پنل را روی 192.168.41.1 باز کنید و آدرس جدید را تأیید کنید.'),
            text('۲. ابتدا WAN را روی DHCP، Static یا PPPoE تنظیم کنید.'),
            text('۳. یک پروفایل VLESS/Outline یا WireGuard وارد کنید.'),
            text('۴. فهرست IP ایران را به‌روزرسانی کنید.'),
            text('۵. در «مسیر ایران/خارج» حالت VPN مورد نظر را فعال کنید.'),
            text('۶. با یک مقصد ایرانی و یک مقصد خارجی، IP و DNS را آزمایش کنید.'),
            note('NetPilot از احراز هویت LuCI استفاده می‌کند. رمز روتر را قوی قرار دهید و پنل مدیریتی را روی WAN منتشر نکنید.',true)
        ]),
        box('پروتکل‌ها و محدودیت‌ها',[
            text('عملیاتی در نسخه اول: WAN، Wi-Fi پایه، WireGuard Client، WireGuard Server پایه، VLESS / VMess / Outline، مسیریابی تفکیکی IPv4 و دانلود خودکار IPهای ایران.'),
            text('در توسعه: واردکردن URI/QR، OpenVPN، L2TP، OpenConnect (AnyConnect)، WPA3، DNS سیاست‌محور، مدیریت کاربران VPN Server، بکاپ و بازگردانی.'),
            text('بسته‌های مربوط به پروتکل‌های دیگر باید جداگانه نصب شوند. پشتیبانی از 5GHz و تفکیک فیزیکی پورت‌ها به سخت‌افزار بستگی دارد.')
        ])
    ]);
}
function content() {
    return ({dashboard:dashboard,internet:wanPage,vpn:vpnPage,routing:routingPage,server:serverPage,wifi:wifiPage,hardware:hardwarePage,advanced:advancedPage}[section]||dashboard)();
}
function draw() {
    const root=$('np-root');if(!root)return;
    root.replaceChildren(
        E('aside',{'class':'np-sidebar'},[
            E('div',{'class':'np-logo'},[E('span',{'class':'np-logo-mark'},'N'),E('div',{},[E('strong',{},'NetPilot'),E('small',{},'Router Manager')])]),nav(),
            E('div',{'class':'np-sidebar-foot'},'Built on OpenWrt · v0.3')
        ]),
        E('main',{'class':'np-main'},[
            E('div',{'class':'np-topbar'},[
                E('div',{'class':'np-brand-mobile'},'NetPilot'),
                E('div',{'class':'np-top-pills'},[
                    E('span',{id:'np-wan-pill','class':'np-pill'},'بررسی اینترنت…'),
                    E('span',{id:'np-vpn-pill','class':'np-pill'},'بررسی VPN…'),
                    E('span',{id:'np-wifi-pill','class':'np-pill'},'بررسی Wi-Fi…'),
                    E('span',{'class':'np-pill np-lan-ip'},'پنل: '+(state.lan_ip||'—'))
                ]), E('span',{'class':'np-user'},'مدیریت روتر')
            ]),E('div',{id:'np-content','class':'np-content'},content())
        ])
    );
    paintHeader();
    const radio=$('wf-radio');
    if(radio) radio.addEventListener('change',()=>{
        const channel=$('wf-channel');
        if(!channel)return;
        channel.replaceChildren(...channelsForRadio(radio.value).map(([value,name])=>E('option',{value:value},name)));
    });
}
return view.extend({
    load: function() {return api.status();},
    render: function(s) {
        state=s||{};
        const link=document.createElement('link');link.rel='stylesheet';link.href=L.resource('netpilot/ui.css');document.head.appendChild(link);
        const root=E('div',{id:'np-root','class':'np-root',dir:'rtl'});
        window.requestAnimationFrame(draw);
        poll.add(refresh, 15);
        return root;
    },
    handleSave:null, handleSaveApply:null, handleReset:null
});
