'use strict';
'require view';
'require rpc';
'require ui';
'require poll';

/* NetPilot 0.8 test: LuCI session/ACL is retained; only the authenticated view is replaced. */
const base = {};
for (const [name,params] of Object.entries({
 status:[],wan:['proto','ipaddr','netmask','gateway','username','password','dns1','dns2'],
 wifi:['radio','ssid','password','enabled','channel','encryption'],
 mode:['mode'],proxy:['kind','server','port','secret','sni','method','flow','tls','reality_key','short_id'],
 wireguard:['private_key','public_key','address','endpoint','port'],
 server:[],add_peer:['endpoint','name'],update_iran:[],confirm_lan:[]
})) base[name] = rpc.declare({object:'netpilot',method:name,params});
const plus = {};
for (const [name,params] of Object.entries({
 monitor:[],routes:[],dhcp_save:['start','limit','leasetime'],
 reserve:['mac','ip','name'],unreserve:['mac'],route_save:['target','route'],
 route_delete:['target'],reboot:[]
})) plus[name] = rpc.declare({object:'netpilot_plus',method:name,params});

const next={};
for (const [name,params] of Object.entries({status:[],profiles:[],public_ips:[],openvpn_import:['name','content'],openvpn_delete:['name']}))
 next[name]=rpc.declare({object:'netpilot_next',method:name,params});
const sections=[
 ['dashboard','داشبورد','▦'],['devices','دستگاه‌ها','▣'],['dhcp','DHCP و IP ثابت','⌘'],
 ['vpn','مرکز VPN','◇'],['vpnserver','VPN Server','⛨'],['wifi','شبکه Wi-Fi','◉'],['remote','پشتیبانی از راه دور','⌁'],['routing','مسیریابی هوشمند','⇆'],
 ['internet','اینترنت و WAN','◎'],['security','امنیت و DNS','⬡'],['settings','تنظیمات','⚙']
];
let current='dashboard',sys={},stats={},routeState={rules:[]},diagnostics={},storedProfiles=[],publicCheck=null,samples=[],previous=null,lastDiag=0;
let theme='light', pendingFile=null, selectedDevice=null, loading=false, currentProtocol='wireguard';
const $=id=>document.getElementById(id);
const node=(tag,cls,children)=>E(tag,{'class':cls},children);
const el=(tag,attrs,children)=>E(tag,attrs,children);
const txt=(v)=>String(v==null?'—':v);
const value=(id)=>$(id)?.value?.trim()||'';
function button(t,fn,cls='') {return el('button',{type:'button','class':'np-button '+cls,click:fn},t);}
function hint(s,tone='') {return node('div','np-hint '+tone,s);}
function field(label,id,placeholder='',type='text',val='') {
 return node('label','np-field',[node('span','',label),el('input',{id,placeholder,type,value:val,autocomplete:'off'})]);
}
function select(label,id,opts,selected) {
 return node('label','np-field',[node('span','',label),el('select',{id},opts.map(o=>el('option',{value:o[0],selected:o[0]===selected},o[1])))]);
}
function card(title,subtitle,children,cls='') {
 return node('section','np-card '+cls,[node('div','np-card-title',[node('h3','',title),subtitle?node('p','',subtitle):null]),node('div','np-card-content',children)]);
}
function heading(name,desc,actions) {return node('div','np-pagehead',[node('div','',[node('div','np-eyebrow','NETWORK CONTROL CENTER'),node('h1','',name),node('p','',desc)]),actions||null]);}
function metric(title,number,meta,tone='',glyph='◈') {
 return node('div','np-metric',[node('div','np-metric-top',[node('span','',title),node('span','np-metric-icon '+tone,glyph)]),node('div','np-metric-value',txt(number)),node('div','np-metric-meta',meta)]);
}
function fmtBytes(n) {
 let x=Number(n);if(!Number.isFinite(x)||x<0)return '—';
 if(x>=1e9)return (x/1e9).toFixed(2)+' GB';
 if(x>=1e6)return (x/1e6).toFixed(1)+' MB';
 if(x>=1e3)return (x/1e3).toFixed(0)+' KB';return Math.floor(x)+' B';
}
function rate(n) {let b=(Number(n)||0)*8/1e6;return b<10?b.toFixed(2)+' Mbps':b.toFixed(1)+' Mbps';}
function info(msg,err=false) {ui.addNotification(null,el('p',{},msg),err?'danger':'info');}
async function execute(fn,args=[],callback) {
 if(loading)return;
 loading=true;
 try {let r=await fn(...args);if(!r?.ok)throw Error(r?.message||'پاسخ نامعتبر');info(r.message||'انجام شد');if(callback)callback(r);await refresh(true);}
 catch(e){info('عملیات ناموفق: '+e.message,true);}finally{loading=false;}
}
async function refresh(render=false) {
 try{
  const results=await Promise.all([base.status(),plus.monitor(),plus.routes()]);
  sys=results[0]||{}; stats=results[1]||{};routeState=results[2]||{rules:[]};
  if (Date.now()-lastDiag>30000) {try{diagnostics=(await next.status())||{};lastDiag=Date.now();}catch(e){diagnostics={};}}
  let now=Date.now();
  if(previous && previous.device===stats.device && now>previous.now){
   let dt=(now-previous.now)/1000;
   let down=Math.max(0,(Number(stats.rx)||0)-previous.rx)/dt;
   let up=Math.max(0,(Number(stats.tx)||0)-previous.tx)/dt;
   samples.push({down,up});if(samples.length>48)samples.shift();
  }
  previous={now,device:stats.device,rx:Number(stats.rx)||0,tx:Number(stats.tx)||0};
  if(render||current==='dashboard')draw();else paintStatus();
 }catch(e){if(render)info('خواندن وضعیت روتر ناموفق بود: '+e.message,true);}
}
function paintStatus(){
 let a=$('np-state-wan');if(a)a.textContent=sys.wan?.up?'اینترنت متصل':'اینترنت قطع';
 let b=$('np-state-vpn');if(b)b.textContent=({off:'VPN خاموش',wireguard:'WireGuard انتخاب شده',proxy:'Proxy انتخاب شده'})[sys.mode]||'VPN نامشخص';
}
function nav(){return node('aside','np-sidebar',[
 node('div','np-logo',[node('div','np-logo-ico','N'),node('div','',[node('strong','','NetPilot'),node('small','','ROUTER OS')])]),
 node('div','np-nav-label','فضای مدیریت'),
 node('div','np-nav',sections.map(s=>button(node('span','np-nav-inner',[node('span','np-nav-symbol',s[2]),node('span','',s[1])]),()=>{current=s[0];draw();},'np-navitem '+(current===s[0]?'selected':'')))),
 node('div','np-sidebar-bottom',[node('div','np-dotline',[node('i','',null),'Router • '+(sys.lan_ip||'192.168.41.1')]),node('small','','نسخه آزمایشی 0.9 · OpenWrt 25.12')])
]);}
function themeSwitch(){return button(theme==='dark'?'☀ حالت روشن':'☾ حالت تاریک',()=>{theme=theme==='dark'?'light':'dark';try{localStorage.setItem('netpilot-theme',theme);}catch(e){}draw();},'np-ghost');}
function headerBar(){return node('div','np-headerbar',[
 node('div','np-breadcrumb','NetPilot  /  '+(sections.find(s=>s[0]===current)?.[1]||'داشبورد')),
 node('div','np-header-actions',[node('span','np-pill '+(sys.wan?.up?'good':'bad'),[node('i','',null),el('span',{id:'np-state-wan'},sys.wan?.up?'اینترنت متصل':'اینترنت قطع')]),node('span','np-pill',[el('span',{id:'np-state-vpn'},sys.mode==='off'?'VPN خاموش':sys.mode==='proxy'?'Proxy انتخاب شده':'WireGuard انتخاب شده')]),themeSwitch()])
]);}
function buildPlot(){
 const boxWidth=850, height=208, pad=14;
 let max=Math.max(250000,...samples.map(s=>Math.max(s.down,s.up)))*1.15;
 let point=(arr,key)=>arr.map((s,i)=>{
  let x=pad+(boxWidth-2*pad)*(arr.length<=1?0:i/(arr.length-1));
  let y=height-pad-((s[key]||0)/max)*(height-2*pad);
  return x.toFixed(1)+','+y.toFixed(1);
 }).join(' ');
 const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');
 svg.setAttribute('viewBox','0 0 850 208');svg.setAttribute('class','np-plot');svg.setAttribute('role','img');svg.setAttribute('aria-label','نمودار نرخ دانلود و آپلود WAN از زمان باز شدن صفحه');
 [0.25,0.5,0.75].forEach(t=>{let l=document.createElementNS('http://www.w3.org/2000/svg','line');l.setAttribute('x1','0');l.setAttribute('x2','850');l.setAttribute('y1',String(height*t));l.setAttribute('y2',String(height*t));l.setAttribute('stroke','currentColor');l.setAttribute('stroke-opacity','.09');l.setAttribute('stroke-dasharray','4 6');svg.appendChild(l);});
 if(samples.length>1){[['down','#43a0ff'],['up','#18b9a4']].forEach(([k,color])=>{
  let l=document.createElementNS('http://www.w3.org/2000/svg','polyline');l.setAttribute('points',point(samples,k));l.setAttribute('fill','none');l.setAttribute('stroke',color);l.setAttribute('stroke-width','3.2');l.setAttribute('stroke-linejoin','round');l.setAttribute('stroke-linecap','round');svg.appendChild(l);
 });}
 return svg;
}
function flagForCountry(s){
 if(!/^[A-Z]{2}$/.test(s||''))return '🌐';
 return String.fromCodePoint(...s.split('').map(x=>127397+x.charCodeAt(0)));
}
async function probePublicIps(){
 try {info('در حال بررسی IP از دو مسیر مستقل؛ نتیجه ممکن است با NAT یا VPN متفاوت باشد.');
   const r=await next.public_ips();if(!r?.ok)throw Error(r?.message||'خطا');publicCheck=r;draw();
 }catch(e){info('تست IP ناموفق: '+e.message,true);}
}
function dashboard(){
 const last=samples[samples.length-1]||{down:0,up:0};
 const w=sys.wan||{};
 return node('div','np-page',[
 heading('نمای کلی شبکه','سلامت اتصال، ترافیک زنده و وضعیت سرویس‌ها در یک نگاه',node('div','np-inline',[button('↻ تازه‌سازی',()=>refresh(true),'np-light'),button('🌐 بررسی IP عمومی',probePublicIps,'np-light'),button('⏻ راه‌اندازی مجدد',askReboot,'np-outline-danger')])),
 sys.lan_pending?hint('IP شبکه تازه تغییر کرده است؛ از صفحه نسخه قبلی NetPilot آن را تأیید کنید.','warn'):null,
 node('div','np-grid-four',[
 metric('اینترنت WAN',w.up?'متصل':'قطع',w.ip||'آدرس دریافت نشده',w.up?'success':'danger','↗'),
 metric('دانلود لحظه‌ای',samples.length>1?rate(last.down):'در حال اندازه‌گیری','از کارت شبکه '+(stats.device||'WAN'),'info','↓'),
 metric('آپلود لحظه‌ای',samples.length>1?rate(last.up):'در حال اندازه‌گیری','مبنای اندازه‌گیری: WAN','violet','↑'),
 metric('دستگاه‌های DHCP',String((stats.leases||[]).length),'Leaseهای قابل شناسایی','neutral','▣')
 ]),
 node('div','np-grid-main',[
  card('نمودار زنده ترافیک','اندازه‌گیری از رابط WAN؛ تا ۴ دقیقه اخیر از زمان بازشدن پنل',[
    node('div','np-charthead',[node('div','np-inline',[node('span','np-legend download','دانلود'),node('span','np-legend upload','آپلود')]),node('small','','نرخ واقعی • Mbps')]),
    buildPlot(),
    node('div','np-chartfoot',['زمان گذشته',samples.length<2?'در انتظار نمونه دوم شبکه…':'به‌روزرسانی هر ۵ ثانیه','اکنون'])
  ],'np-chart-card'),
  card('وضعیت هوشمند','تفسیر دقیق وضعیت؛ بدون اعلام امنیت اثبات‌نشده',[
    node('div','np-health-row',[node('span','np-health-ico',sys.mode==='off'?'○':'◉'),node('div','',[node('strong','','تونل VPN'),node('small','',sys.mode==='off'?'خاموش':sys.mode==='wireguard'?'WireGuard انتخاب‌شده؛ Handshake بررسی نشده':'Proxy انتخاب‌شده؛ سلامت تونل تأیید نشده')])]),
    node('div','np-health-row',[node('span','np-health-ico','⬡'),node('div','',[node('strong','','نشت DNS'),node('small','','تست انجام نشده؛ وضعیت امن تأیید نمی‌شود')])]),
    node('div','np-health-row',[node('span','np-health-ico','⇆'),node('div','',[node('strong','','تفکیک ایران و خارج'),node('small','','فقط در صورت فعال‌بودن موتور صحیح و تست مسیر قابل تأیید است')])]),
    button('مدیریت مسیریابی',()=>{current='routing';draw();},'np-light np-full')
  ])
 ]),
 node('div','np-grid-two',[
  card('اتصال مستقیم WAN','IP عمومی واقعی از مسیر WAN و کشور تشخیص‌داده‌شده',[
    node('div','np-iprow',[node('span','np-flag',publicCheck?.direct?.country?flagForCountry(publicCheck.direct.country):'🌐'),node('div','',[node('strong','',publicCheck?.direct?.checked?publicCheck.direct.ip:'هنوز اندازه‌گیری نشده'),node('small','',publicCheck?.direct?.country?'کشور: '+publicCheck.direct.country:'IP WAN محلی: '+(w.ip||'—'))])]),
    hint('آدرس WAN ممکن است خصوصی باشد. برای نمایش IP عمومی و پرچم کشور، روی «بررسی IP عمومی» کلیک کن؛ درخواست به سرویس خارجی ارسال می‌شود.')
  ]),
  card('🌐 مسیر VPN','IP عمومی خروجی تونل و کشور مربوط',[
    node('div','np-iprow',[node('span','np-flag',publicCheck?.vpn?.country?flagForCountry(publicCheck.vpn.country):'🌐'),node('div','',[node('strong','',publicCheck?.vpn?.checked?publicCheck.vpn.ip:'هنوز اندازه‌گیری نشده'),node('small','',publicCheck?.vpn?.country?'کشور: '+publicCheck.vpn.country:'نوع مسیر: '+(sys.mode||'off'))])]),
    hint('شناسایی IP و پرچم کشور تنها بعد از تست واقعی از مسیر VPN فعال خواهد شد.')
  ])
 ]),
 node('div','np-quick',[button('＋ واردکردن VPN',()=>{current='vpn';draw();},'np-primary'),button('▣ دستگاه‌های شبکه',()=>{current='devices';draw();},'np-light'),button('⌘ رزرو IP ثابت',()=>{current='dhcp';draw();},'np-light'),button('⇆ قانون مسیر جدید',()=>{current='routing';draw();},'np-light')])
]);}
function askReboot(){if(!confirm('روتر راه‌اندازی مجدد شود؟ اینترنت و پنل برای مدتی قطع خواهند شد.'))return;execute(plus.reboot,[],()=>info('پنل پس از بالا آمدن دستگاه دوباره قابل دسترس خواهد بود.'));}
function devices(){
 let list=(stats.leases||[]),reserved=stats.reservations||[],neighbors=stats.neighbors||[];
 return node('div','np-page',[heading('دستگاه‌های شبکه','مشاهده Leaseهای DHCP و شناسایی دستگاه‌های قابل رزرو'),
 node('div','np-grid-three',[metric('Leaseهای ثبت‌شده',list.length,'ملاک حضور قطعی نیست','info','▣'),metric('رزرو IP ثابت',reserved.length,'ثبت‌شده در DHCP','success','⌘'),metric('حجم هر دستگاه','در دست توسعه','نیازمند موتور حسابداری ترافیک','neutral','◷')]),
 card('فهرست دستگاه‌ها','وضعیت شناسایی بر پایه DHCP و جدول همسایه‌ها است؛ مصرف اختصاصی فعلاً اندازه‌گیری نمی‌شود.',[
  list.length?node('div','np-tablewrap',node('table','np-table',[
   node('thead','',node('tr','',['دستگاه','آدرس IP','MAC','وضعیت شناسایی','عملیات'].map(x=>node('th','',x)))),
   node('tbody','',list.map(d=>{
     let found=neighbors.some(x=>x.ip===d.ip&&x.mac.toLowerCase()===d.mac.toLowerCase());
     return node('tr','',[node('td','',node('strong','',d.name)),node('td','np-mono',d.ip),node('td','np-mono',d.mac),node('td','',found?'در جدول ARP دیده شده':'Lease ثبت‌شده'),node('td','',button('رزرو IP',()=>{selectedDevice=d;current='dhcp';draw();},'np-small np-light'))]);
   }))
  ])):hint('در حال حاضر DHCP Lease ثبت نشده است؛ دستگاهی را به شبکه LAN وصل کنید.'),
  hint('محدودیت سرعت، سهمیه حجم و نمودار مصرف هر دستگاه هنوز فعال نیستند؛ دکمه ساختگی برای این امکانات قرار داده نشده است.','warn')
 ])]);}
function dhcp(){
 let d=stats.dhcp||{},res=stats.reservations||[],selected=selectedDevice;
 return node('div','np-page',[heading('DHCP و IP ثابت','مدیریت IPهای شبکه داخلی بدون دست‌زدن به پورت WAN'),
 node('div','np-grid-two',[
 card('تنظیمات DHCP Server','LAN فعلی: '+(stats.lan_ip||'—')+' /24',[
  node('div','np-form-grid',[field('شروع بازه (عدد آخر IP)','dh-start','100','number',String(d.start||100)),field('تعداد IP قابل تخصیص','dh-limit','150','number',String(d.limit||150)),field('مدت اجاره DHCP','dh-lease','12h','text',d.leasetime||'12h')]),
  hint('تغییر بازه روی IP مدیریت روتر اثری ندارد. فقط شبکه‌های /24 پشتیبانی می‌شوند.'),
  button('ذخیره DHCP',()=>execute(plus.dhcp_save,[Number(value('dh-start')),Number(value('dh-limit')),value('dh-lease')]),'np-primary')
 ]),
 card('رزرو IP ثابت','دستگاه پس از تمدید DHCP آدرس رزروشده را دریافت می‌کند',[
  field('نام دستگاه (حروف انگلیسی)','rs-name','Laptop','text',selected?.name?.replace(/[^A-Za-z0-9_-]/g,'_')||''),
  field('MAC Address','rs-mac','AA:BB:CC:DD:EE:FF','text',selected?.mac||''),
  field('IP ثابت دستگاه','rs-ip','192.168.41.120','text',selected?.ip||''),
  button('ثبت رزرو IP',()=>execute(plus.reserve,[value('rs-mac'),value('rs-ip'),value('rs-name')],()=>{selectedDevice=null;}),'np-primary')
 ])]),
 card('رزروهای فعلی','این فهرست از تنظیمات واقعی DHCP خوانده می‌شود',[
  res.length?node('div','np-tablewrap',node('table','np-table',[
   node('thead','',node('tr','',['نام','IP ثابت','MAC',''].map(x=>node('th','',x)))),
   node('tbody','',res.map(r=>node('tr','',[node('td','',r.name),node('td','np-mono',r.ip),node('td','np-mono',r.mac),node('td','',button('حذف',()=>{if(confirm('رزرو IP حذف شود؟'))execute(plus.unreserve,[r.mac]);},'np-small np-outline-danger'))])))
  ])):hint('هنوز رزرو IP ثابتی ثبت نشده است.')
 ])]);}
function parseWireguard(s) {
 let section='',f={};
 for(let ln of s.replace(/\r/g,'').split('\n')){
   let line=ln.split('#')[0].trim();if(!line||line.startsWith(';'))continue;
   if(line.startsWith('[')&&line.endsWith(']')){section=line.slice(1,-1).toLowerCase();continue;}
   let ix=line.indexOf('=');if(ix<0)continue;
   let k=line.slice(0,ix).trim().toLowerCase(),v=line.slice(ix+1).trim();f[section+'.'+k]=v;
 }
 if(['interface.jc','interface.jmin','interface.h1','interface.h2','interface.h3','interface.h4','peer.s1','peer.s2'].some(k=>f[k]))throw Error('این فایل متعلق به AmneziaWG است؛ موتور AmneziaWG در نسخه 0.8 نصب نیست.');
 if(f['peer.presharedkey'])throw Error('فایل PresharedKey دارد، اما نسخه فعلی واردکردن امن آن را پشتیبانی نمی‌کند.');
 const ep=f['peer.endpoint']||'',pos=ep.lastIndexOf(':');
 if(pos<1)throw Error('Endpoint:Port در فایل پیدا نشد.');
 if(!f['interface.privatekey']||!f['interface.address']||!f['peer.publickey'])throw Error('PrivateKey، Address یا PublicKey در فایل نیست.');
 if(ep.startsWith('['))throw Error('Endpoint با IPv6 فعلاً در فرم فعلی پشتیبانی نمی‌شود.');
 return {private_key:f['interface.privatekey'],public_key:f['peer.publickey'],address:f['interface.address'].split(',')[0].trim(),endpoint:ep.slice(0,pos),port:ep.slice(pos+1),dns:f['interface.dns']||''};
}
function importBasicProxyLink(link){
 const text=String(link||'').trim();let result={};
 if(text.startsWith('vless://')||text.startsWith('trojan://')){
  const url=new URL(text);const qs=url.searchParams;
  if(qs.get('type')&&!['tcp',''].includes(qs.get('type')))throw Error('این لینک از Transport پشتیبانی‌نشده استفاده می‌کند.');
  if(qs.get('security')==='reality')throw Error('Reality نیازمند فیلدهای پیشرفته است؛ از کانفیگ دستی متناسب با موتور استفاده کن.');
  result={kind:url.protocol==='vless:'?'vless':'trojan',server:url.hostname,port:url.port,secret:decodeURIComponent(url.username),sni:qs.get('sni')||url.hostname};
 }else if(text.startsWith('vmess://')){
  let raw=text.slice(8).split('#')[0];
  let json=JSON.parse(atob(raw.replace(/-/g,'+').replace(/_/g,'/')));
  if(json.net&&json.net!=='tcp')throw Error('VMess با WebSocket/gRPC در این فرم پشتیبانی نمی‌شود.');
  result={kind:'vmess',server:json.add,port:String(json.port||''),secret:json.id,sni:json.sni||json.host||json.add};
 }else if(text.startsWith('ss://')){
  let raw=text.slice(5).split('#')[0];
  let main=raw.split('?')[0];
  let at=main.lastIndexOf('@');
  if(at<0)throw Error('این قالب Shadowsocks برای فرم فعلی پشتیبانی نمی‌شود.');
  let credential=main.slice(0,at);let destination=main.slice(at+1);
  let decoded=credential.includes(':')?decodeURIComponent(credential):atob(credential.replace(/-/g,'+').replace(/_/g,'/'));
  let sep=decoded.indexOf(':');if(sep<1)throw Error('روش رمزنگاری در لینک یافت نشد');
  let u=new URL('http://'+destination);
  result={kind:'shadowsocks',server:u.hostname,port:u.port,secret:decoded.slice(sep+1),method:decoded.slice(0,sep),sni:''};
 }else throw Error('فعلاً فقط لینک‌های ساده vless://، vmess://، trojan:// و ss:// پذیرفته می‌شوند.');
 if(!/^[A-Za-z0-9.:-]{1,253}$/.test(result.server||''))throw Error('Hostname معتبر نیست');
 if(!/^\d{1,5}$/.test(result.port||'')||Number(result.port)<1||Number(result.port)>65535)throw Error('پورت نامعتبر');
 for(let [k,id] of Object.entries({kind:'px-kind',server:'px-server',port:'px-port',secret:'px-secret',sni:'px-sni',method:'px-method'})){
  let el=$(id);if(el&&result[k]!=null)el.value=result[k];
 }
 return result.kind;
}
function protocol(name,key,desc,action,canConfigure=true,tag=''){
 const state=diagnostics?.packages||{};
 let installed=(key==='wireguard'&&state.wireguard)||(key==='openvpn'&&state.openvpn)||(key==='openconnect'&&state.openconnect)||((key==='singbox'||key==='shadowsocks')&&state.singbox)||(key==='awg'&&state.awg);
 const label=installed?'موتور نصب است':'بسته بررسی نشده / نصب نیست';
 return node('article','np-protocol-card',[
   node('div','np-protocol-head',[node('span','np-protocol-icon',name.slice(0,1)),node('div','',[node('h3','',name),node('small','',desc)]),node('span','np-protocol-tag '+(installed?'good':'pending'),installed?'نصب‌شده':'نیازمند بررسی')]),
   node('div','np-protocol-info',[node('span','','وضعیت موتور'),node('strong','',label)]),
   node('div','np-protocol-actions',[button(action,()=>{currentProtocol=key;draw();const el=$('np-vpn-workspace');if(el)el.scrollIntoView({behavior:'smooth',block:'start'});},'np-primary np-full')]),
   tag?node('p','np-protocol-foot',tag):null
 ]);
}
function vpn(){
 const pack=diagnostics?.packages||{};
 const profiles=storedProfiles||[];
 let selector=node('div','np-protocol-grid',[
  protocol('WireGuard','wireguard','فایل conf و پیکربندی دستی','Import / تنظیمات',true,'کانفیگ استاندارد با کلید و سرور'),
  protocol('OpenVPN','openvpn','فایل ovpn و گواهی inline','Import / پروفایل‌ها',true,'فایل وارد می‌شود، اتصال خودکار فعلاً فعال نیست'),
  protocol('VLESS / VMess','singbox','لینک‌های vless و vmess','تنظیمات Xray',true,'فقط پارامترهای پشتیبانی‌شده موتور فعلی'),
  protocol('Outline / SS','shadowsocks','آدرس ss:// و Shadowsocks','تنظیمات Outline',true,'سازگار با بعضی روش‌های رمزنگاری'),
  protocol('AmneziaWG','awg','کانفیگ AWG 3.1','راهنمای نصب موتور',false,'وابسته به نسخه کرنل و بسته سازگار'),
  protocol('OpenConnect','openconnect','AnyConnect / Cisco VPN','بررسی پشتیبانی',false,'نیازمند راه‌اندازی امن کاربری و گواهی'),
  protocol('L2TP / PPTP','l2tp','اتصالات قدیمی','بررسی محدودیت',false,'PPTP ناامن است و توصیه نمی‌شود')
 ]);
 const intro=node('div','np-vpn-intro',[
  node('div','',[node('span','np-kicker','VPN CONTROL CENTER'),node('h2','','مدیریت VPN، ساده و حرفه‌ای'),node('p','','هر پروتکل در بخش جداگانه. وضعیت واقعی موتور را ببین، کانفیگ وارد کن و اتصال را آگاهانه کنترل کن.')]),
  node('div','np-vpn-introstat',[node('span','','مسیر انتخابی'),node('strong','',({off:'بدون VPN',wireguard:'WireGuard',proxy:'sing-box'})[sys.mode]||'نامشخص'),node('small','','فعال بودن مسیر به معنی تست اتصال نیست')])
 ]);
 let work=[];
 if(currentProtocol==='wireguard')work=[
  hint('در این نسخه فقط فایل WireGuard استاندارد بدون PresharedKey و بدون پارامترهای ویژه AWG وارد می‌شود. DNS فایل به‌صورت خودکار اعمال نمی‌شود.','warn'),
  el('input',{type:'file',id:'wg-file',accept:'.conf,.txt',change:async e=>{try{
   let f=e.target.files?.[0];if(!f)return;if(f.size>100000)throw Error('حداکثر حجم فایل ۱۰۰ کیلوبایت');
   const wg=parseWireguard(await f.text());
   for(const k of ['private_key','public_key','address','endpoint','port']){let i=$('wg-'+k);if(i)i.value=wg[k];}
   info('فایل WireGuard بررسی و وارد فرم شد؛ پس از بررسی مقادیر روی ذخیره بزن.');
  }catch(err){info(err.message,true);}}}),
  node('div','np-form-grid',[
    field('Private Key','wg-private_key','کلید خصوصی','password'),field('Server Public Key','wg-public_key','کلید عمومی'),
    field('Address','wg-address','10.0.0.2/32'),field('Server Host','wg-endpoint','vpn.example.com'),field('Port','wg-port','51820')
  ]),
  node('div','np-inline',[button('ذخیره WireGuard',()=>execute(base.wireguard,[value('wg-private_key'),value('wg-public_key'),value('wg-address'),value('wg-endpoint'),value('wg-port')]),'np-primary'),button('فعالسازی مسیر WireGuard',()=>{if(confirm('مسیر WireGuard روی دستگاه فعال شود؟ اتصال و DNS هنوز به‌طور کامل تأیید نشده‌اند.'))execute(base.mode,['wireguard']);},'np-light')])
 ];
 else if(currentProtocol==='openvpn')work=[
  hint('Import امن: فایل ovpn حداکثر ۳۲KB و شامل دستورات مجاز ذخیره می‌شود؛ اجرای کانفیگ در این نسخه عمداً غیرفعال است تا اسکریپت‌ها و مسیرهای ناشناخته باعث ناامنی نشوند.'),
  field('نام پروفایل','ovpn-name','office-vpn'),
  el('input',{type:'file',id:'ovpn-file',accept:'.ovpn,.conf',change:async e=>{try{let f=e.target.files?.[0];if(!f)return;if(f.size>32768)throw Error('فایل بزرگ‌تر از ۳۲KB است');pendingFile={name:f.name,text:await f.text()};info('فایل انتخاب شد؛ با دکمه Import ذخیره کن.');}catch(err){info(err.message,true)}}}),
  button('Import فایل .ovpn',()=>{if(!pendingFile||!pendingFile.text){info('اول یک فایل ovpn انتخاب کن.',true);return;}execute(next.openvpn_import,[value('ovpn-name'),pendingFile.text],async()=>{const r=await next.profiles();storedProfiles=r.profiles||[];pendingFile=null;});},'np-primary'),
  node('div','np-stored',[node('strong','','فایل‌های ذخیره‌شده'),...(profiles.length?profiles.map(x=>node('div','np-stored-row',[node('span','',x.name+' • غیرفعال'),button('حذف',()=>{if(confirm('پروفایل پاک شود؟'))execute(next.openvpn_delete,[x.name],async()=>{const r=await next.profiles();storedProfiles=r.profiles||[];draw();});},'np-small np-outline-danger')])):[hint('هنوز پروفایلی وارد نشده است.')])])
 ];
 else if(currentProtocol==='singbox'||currentProtocol==='shadowsocks')work=[
  hint('لینک فقط برای قالب‌های ساده و فیلدهای موجود در موتور نسخه 0.4 پشتیبانی می‌شود. WS، gRPC، Reality پیشرفته و V2Ray Subscription هنوز Import کامل ندارند.','warn'),
  field('لینک کانفیگ (VLESS، VMess، Shadowsocks یا Trojan)','px-link','vless://...'),
  button('خواندن لینک و تکمیل فرم',()=>{try{const kind=importBasicProxyLink(value('px-link'));info('مشخصات '+kind+' از لینک استخراج شد؛ فیلدها را بررسی و ذخیره کن.');}catch(e){info(e.message,true);}},'np-light'),
  select('پروتکل','px-kind',[["vless","VLESS"],["vmess","VMess"],["shadowsocks","Outline / Shadowsocks"],["trojan","Trojan"]],currentProtocol==='shadowsocks'?'shadowsocks':'vless'),
  field('سرور','px-server','vpn.example.com'),field('پورت','px-port','443'),field('شناسه / رمز','px-secret','UUID یا رمز','password'),
  field('SNI','px-sni','vpn.example.com'),select('رمزنگاری Shadowsocks','px-method',[["chacha20-ietf-poly1305","ChaCha20-Poly1305"],["aes-256-gcm","AES-256-GCM"],["aes-128-gcm","AES-128-GCM"]],"chacha20-ietf-poly1305"),
  node('div','np-inline',[button('ذخیره کانفیگ sing-box',()=>execute(base.proxy,[value('px-kind'),value('px-server'),value('px-port'),value('px-secret'),value('px-sni'),value('px-method'),'',true,'','']),'np-primary'),button('فعال‌سازی مسیر Proxy',()=>{if(confirm('موتور sing-box و مسیر پیش‌فرض VPN فعال شوند؟ فایروال و DNS باید بعداً بررسی شوند.'))execute(base.mode,['proxy']);},'np-light')]),
  hint('قبل از انتخاب حالت Proxy، مطمئن شو کانفیگ موتور sing-box و قوانین ایران درست هستند. موتور اتصال هنوز روی VMware تأیید عملی نشده است.')
 ];
 else if(currentProtocol==='awg')work=[
  hint('AmneziaWG 3.1 مستلزم بسته اختصاصی سازگار با معماری و کرنل OpenWrt است. نصب تصادفی kmod می‌تواند روتر را از کار بیندازد.','warn'),
  node('div','np-keyvalue',[node('span','','موتور AWG روی دستگاه'),node('strong','',pack.awg?'شناسایی شد':'شناسایی نشد')]),
  button('بازکردن راهنمای رسمی Amnezia',()=>window.open('https://docs.amnezia.org/documentation/instructions/openwrt-os-awg/','_blank','noopener,noreferrer'),'np-light')
 ];
 else if(currentProtocol==='openconnect')work=[
  node('div','np-keyvalue',[node('span','','OpenConnect'),node('strong','',pack.openconnect?'نصب‌شده':'نصب نیست')]),
  hint('برای اتصال امن باید CA، نام سرور و احراز هویت مشخص شود. رمز در این فرم ناقص ذخیره نمی‌شود؛ تا آماده‌شدن موتور از تنظیمات دستی معتبر OpenWrt استفاده کن.','warn')
 ];
 else work=[hint('اتصال PPTP به دلیل ضعف امنیتی از قابلیت‌های پیشنهادی حذف است. L2TP/IPsec نیازمند پیاده‌سازی و تست تخصصی است.','warn')];
 return node('div','np-page',[
  heading('مرکز VPN','تمام پروتکل‌ها در کارت‌های مستقل؛ فقط وضعیت‌های تأییدشده «فعال» نمایش داده می‌شوند'),
  intro,
  node('div','np-vpn-strip',[node('div','',[node('strong','','وضعیت WireGuard'),node('small','',diagnostics.wireguard_interface?(diagnostics.wireguard_handshake_recent?'Handshake تازه ثبت شده':'اینترفیس موجود است؛ Handshake تازه تأیید نشده'):'اینترفیس فعال نیست')]),node('div','',[node('strong','','خدمات پایه'),node('small','','موتورهای نصب‌شده را از کارت‌های زیر بررسی کن')])]),
  selector,
  el('div',{id:'np-vpn-workspace'},[card('تنظیمات '+({wireguard:'WireGuard',openvpn:'OpenVPN',singbox:'Xray / VLESS',shadowsocks:'Outline',awg:'AmneziaWG',openconnect:'OpenConnect',l2tp:'L2TP'})[currentProtocol],'بخش انتخاب‌شده • اقدام‌های قابل پشتیبانی',work)]),
  card('Auto Failover و Smart Subscription','برای اتصال خودکار ایمن به موتور تغییر مسیر و تست سلامت نیاز داریم',[
     hint('در این نسخه Failover بین پروتکل‌ها و انتخاب سرور Subscription هنوز فعال نیستند؛ سوییچ بدون Kill Switch می‌تواند باعث نشتی شود. از نمایش دکمه‌های ساختگی خودداری کرده‌ایم.','warn'),
     button('بررسی پشتیبانی از راه دور',()=>{current='remote';draw();},'np-light')
  ])
 ]);
}

function routing(){
 const r=routeState.rules||[];
 return node('div','np-page',[heading('مسیریابی هوشمند','قوانین دستی مقصد IPv4/CIDR در کنار تفکیک ایران و خارج'),
 hint('در نسخه تست، اعمال قانون دستی فقط وقتی VPN WireGuard فعال است انجام می‌شود. برای sing-box و دامنه هنوز موتور یکپارچه آماده نیست.','warn'),
 node('div','np-grid-two',[
 card('افزودن قانون IP','قانون دستی با مقصد واردشده تطبیق داده می‌شود',[
  field('IP مقصد یا CIDR','route-target','مثلاً 8.8.8.8 یا 8.8.4.0/24'),
  select('مسیر موردنظر','route-way',[['vpn','خروج از VPN (WireGuard)'],['direct','خروج مستقیم از WAN']],'vpn'),
  button('ثبت و اعمال قانون',()=>execute(plus.route_save,[value('route-target'),value('route-way')]),'np-primary'),
  hint('این قانون برای مقصد IP است، نه IP دستگاه. اعمال ممکن است لحظه‌ای رابط تونل را بازنشانی کند.')
 ]),
 card('سیاست فعال','قوانین دستی قبل از فهرست ایران اعمال می‌شوند',[
  node('div','np-route-flow',[node('span','','مبدأ: شبکه LAN'),node('span','','→'),node('span','','قانون دستی'),node('span','','→'),node('span','','WAN / WG')]),
  metric('حالت فعلی',({off:'VPN خاموش',proxy:'sing-box',wireguard:'WireGuard'})[sys.mode]||'نامشخص','قانون جدید در حالت غیر-WG ثبت نمی‌شود','info','⇆'),
  button('به‌روزرسانی فهرست ایران',()=>execute(base.update_iran,[]),'np-light')
 ])]),
 card('قوانین ثبت‌شده','قوانین واقعی ذخیره‌شده در /etc/netpilot/manual4.rules',[
  r.length?node('div','np-tablewrap',node('table','np-table',[
   node('thead','',node('tr','',['مقصد','مسیر','عملیات'].map(x=>node('th','',x)))),
   node('tbody','',r.map(x=>node('tr','',[node('td','np-mono',x.target),node('td','',x.route==='vpn'?'VPN / WireGuard':'WAN مستقیم'),node('td','',button('حذف',()=>{if(confirm('قانون حذف شود؟'))execute(plus.route_delete,[x.target]);},'np-small np-outline-danger'))])))
  ])):hint('هنوز قانون دستی تعریف نشده است.')
 ])]);}
function internet(){const w=sys.wan||{};return node('div','np-page',[
 heading('اتصال اینترنت','WAN از طریق DHCP، IP ثابت یا PPPoE'),
 card('WAN فعلی','تنظیم دستگاه فیزیکی از نسخه قبلی حفظ می‌شود',[
  node('div','np-grid-three',[metric('وضعیت',w.up?'متصل':'قطع','رابط '+(w.device||'—'),'info','◎'),metric('آدرس فعلی',w.ip||'—','WAN','neutral','↗'),metric('پروتکل',w.proto||'dhcp','روش اتصال','neutral','⌘')]),
  select('روش WAN','wan-proto',[['dhcp','DHCP'],['static','Static IP'],['pppoe','PPPoE']],w.proto||'dhcp'),
  node('div','np-form-grid',[field('IP ثابت','wan-ip','192.0.2.2'),field('Mask','wan-mask','255.255.255.0'),field('Gateway','wan-gateway','192.0.2.1'),field('DNS اصلی','wan-dns','1.1.1.1'),field('نام کاربری PPPoE','wan-user','user@isp'),field('رمز PPPoE','wan-password','••••••','password')]),
  hint('فقط فیلدهای موردنیاز پروتکل انتخاب‌شده اعمال می‌شوند. تغییر WAN ممکن است اتصال را قطع کند.','warn'),
  button('ذخیره و اتصال',()=>{if(confirm('تنظیم WAN تغییر کند؟'))execute(base.wan,[value('wan-proto'),value('wan-ip'),value('wan-mask'),value('wan-gateway'),value('wan-user'),value('wan-password'),value('wan-dns'),'']);},'np-primary')
 ])]);}
function wifi(){
 const radios=sys.wifi||[];
 return node('div','np-page',[
  heading('تنظیمات وای‌فای','نام شبکه، رمز، کانال و حالت امنیتی برای هر رادیوی دستگاه'),
  radios.length?node('div','np-grid-two',radios.map((r,i)=>card('رادیوی '+r.name+' — '+(r.band==='2g'?'۲.۴ گیگاهرتز':r.band==='5g'?'۵ گیگاهرتز':r.band),'تنظیمات واقعی OpenWrt؛ به‌روزرسانی ممکن است ارتباط وای‌فای را قطع کند',[
   field('نام شبکه (SSID)','wf-ssid-'+i,'NetPilot-WiFi'),
   field('رمز وای‌فای (۸ تا ۶۳ کاراکتر)','wf-pass-'+i,'یک رمز قوی','password'),
   select('کانال','wf-ch-'+i,(r.band==='2g'?['auto','1','6','11']:['auto','36','40','44','48','100','104','108','112','116','120','124','128','132','136','140','149','153','157','161']).map(c=>[c,c==='auto'?'خودکار':c]),'auto'),
   select('امنیت','wf-enc-'+i,[['sae-mixed','WPA2/WPA3 Mixed'],['sae','WPA3'],['psk2','WPA2']], 'sae-mixed'),
   select('فعال بودن رادیو','wf-on-'+i,[['1','روشن'],['0','خاموش']],r.disabled?'0':'1'),
   button('ذخیره رادیو '+r.name,()=>{
     if(!confirm('تنظیمات وای‌فای رادیو تغییر کند؟ ارتباط کاربرانی که وصل هستند ممکن است قطع شود.'))return;
     execute(base.wifi,[r.name,value('wf-ssid-'+i),value('wf-pass-'+i),value('wf-on-'+i)==='1',value('wf-ch-'+i),value('wf-enc-'+i)]);
   },'np-primary')
  ]))):card('دستگاه فاقد Wi-Fi','در VMware کارت وای‌فای فیزیکی وجود ندارد',[hint('این بخش روی Google Wifi و Linksys دارای رادیو نمایش داده می‌شود.')]),
  hint('WPA3 در برخی دستگاه‌ها و کلاینت‌های قدیمی پشتیبانی نمی‌شود. در صورت ناسازگاری گزینه WPA2/WPA3 را آزمایش کن.')
 ]);
}
let peerResult='';
function vpnserver(){return node('div','np-page',[
 heading('VPN Server','سرور WireGuard برای اتصال امن از بیرون به شبکه داخلی'),
 node('div','np-grid-two',[
  card('راه‌اندازی سرور','برای دسترسی واقعی از اینترنت، UDP Port Forward یا IP عمومی قابل دسترسی لازم است',[
   hint('این عملیات تنظیمات شبکه و فایروال مربوط به WireGuard Server را تغییر می‌دهد؛ از Snapshot یا بکاپ استفاده کن.','warn'),
   button('ساخت و فعال‌سازی WireGuard Server',()=>{if(confirm('سرور WireGuard فعال و تنظیمات فایروال آن اعمال شود؟'))execute(base.server);},'np-primary')
  ]),
  card('ایجاد کاربر سرور','پس از ایجاد سرور و تعیین نام میزبان عمومی',[
   field('نام کاربر','srv-peer-name','phone'),field('IP یا دامنه عمومی روتر','srv-endpoint','vpn.example.com'),
   button('ساخت کانفیگ کاربر',()=>execute(base.add_peer,[value('srv-endpoint'),value('srv-peer-name')],r=>{peerResult=r.client_config||'';draw();}),'np-primary'),
   peerResult?el('textarea',{readonly:true,rows:8,class:'np-peer-secret'},peerResult):hint('کلید خصوصی کاربر فقط هنگام ایجاد نمایش داده می‌شود؛ آن را در جای امن ذخیره کن.'),
   peerResult?button('پاک کردن کانفیگ از صفحه',()=>{peerResult='';draw();},'np-light'):null
  ])
 ]),
 hint('سرور WireGuard برای پشتیبانی از راه دور جایگزین سامانه دسترسی محدود با مجوز مشتری نیست؛ از Tailscale یا VPN مدیریتی با دسترسی محدود استفاده کن.')
]);}
function remote(){
 let connected=Boolean(diagnostics.tailscale_ip);
 return node('div','np-page',[
  heading('پشتیبانی از راه دور','کانال مدیریتی جدا از VPN مشتری، بدون بازکردن پورت روی WAN'),
  node('div','np-grid-three',[
   metric('Tailscale',diagnostics.tailscale_installed?'نصب‌شده':'نصب نشده','نیازمند حساب کاربری مجاز','info','⌁'),
   metric('IP مدیریتی',connected?diagnostics.tailscale_ip:'در دسترس نیست','آدرس داخل شبکه خصوصی Tailscale','neutral','◎'),
   metric('دسترسی از اینترنت','درگاه عمومی بسته','هیچ Port Forward خودکاری ساخته نمی‌شود','success','⬡')
  ]),
  card('فعال‌سازی امن پشتیبانی','نصب موتور به‌تنهایی دسترسی ایجاد نمی‌کند',[
   hint('روی OpenWrt، بسته Tailscale را از مخزن رسمی نصب کن، حساب را احراز هویت کن و در پنل Tailscale برای هر روتر ACL محدود به ادمین مجاز تعریف کن.'),
   node('div','np-code','apk update && apk add tailscale'),
   node('div','np-code','/etc/init.d/tailscale enable && /etc/init.d/tailscale start'),
   node('div','np-code','tailscale up'),
   hint('برای پشتیبانی مشتری، دسترسی باید با رضایت و اطلاع مشتری، دارای امکان لغو و قابل ثبت در گزارش باشد. این نسخه هنوز سیستم زمان‌بندی/تأیید مشتری را پیاده نمی‌کند.','warn'),
   button('راهنمای رسمی Tailscale',()=>window.open('https://tailscale.com/kb/1019/subnets','_blank','noopener,noreferrer'),'np-light')
  ]),
  card('مدیریت امن','حالت پیش‌فرض و محافظت از پنل',[
   hint('پورت 80/443 و SSH را روی WAN باز نکن. فقط از LAN یا کانال مدیریتی تأییدشده وارد شو.'),
   hint('VPN مشتری و VPN مدیریت باید دو مسیر مستقل باشند؛ اگر اینترنت WAN قطع شود، پشتیبانی از راه دور هم ممکن است قطع شود.')
  ])
 ]);
}
function security(){return node('div','np-page',[heading('امنیت و DNS','نتایج واقعی سیستم؛ وضعیت «بدون نشت» فقط بعد از آزمون مستقل'),
 node('div','np-grid-four',[
  metric('فایروال',diagnostics.firewall_checked?'پیکربندی معتبر':'تأیید نشده','fw4 check فقط صحت قواعد را بررسی می‌کند',diagnostics.firewall_checked?'success':'neutral','⬡'),
  metric('ورودی از WAN',diagnostics.wan_input||'نامشخص','Policy فایروال منطقه WAN',diagnostics.wan_input==='REJECT'?'success':'neutral','⇄'),
  metric('WireGuard',diagnostics.wireguard_handshake_recent?'Handshake تازه':'تأیید نشده',diagnostics.wireguard_handshake_age!=null?'آخرین Handshake حدود '+diagnostics.wireguard_handshake_age+' ثانیه قبل':'Handshake پیدا نشد','neutral','◇'),
  metric('DNS Leak','بررسی مستقل لازم','غیرفعال بودن نشت اثبات نشده است','danger','◎')
 ]),
 card('DNS مورد استفاده سیستم','مشاهده DNSهای دریافت‌شده از WAN؛ این به‌تنهایی نشت DNS را ثابت یا رد نمی‌کند',[
  node('div','np-dns-items',(diagnostics.dns_servers||[]).length?diagnostics.dns_servers.map(x=>node('span','np-dns-pill',x)):hint('DNS در فایل resolv.conf.auto پیدا نشد.')),
  hint('تست کامل باید هم‌زمان DNS داخل تونل، مسیر درخواست، IPv6، خاموشی VPN و Failover را بررسی کند. علامت «امن» تا آن زمان نشان داده نمی‌شود.','warn')
 ]),
 card('سخت‌سازی امنیتی توصیه‌شده','قبل از تحویل به مشتری',[
  hint('OpenWrt 25.12.6 شامل وصله‌های امنیتی مهم uhttpd و rpcd است؛ نسخه قدیمی را بدون بررسی روی اینترنت عمومی قرار نده.'),
  hint('رمز قوی، HTTPS محلی یا تونل مدیریتی، جلوگیری از دسترسی WAN به پنل، بکاپ رمزگذاری‌شده و به‌روزرسانی‌های بررسی‌شده ضروری‌اند.'),
  button('پشتیبانی امن',()=>{current='remote';draw();},'np-light')
 ])
]);}
function settings(){return node('div','np-page',[heading('تنظیمات NetPilot','مدیریت نمای ظاهری و دسترسی نگهداری روتر'),
 node('div','np-grid-two',[
 card('ظاهر پنل','بدون وابستگی به اینترنت و فونت آنلاین',[
  node('div','np-inline',[button('☀ روشن',()=>{theme='light';try{localStorage.setItem('netpilot-theme',theme)}catch(e){}draw();},'np-light'),button('☾ تاریک',()=>{theme='dark';try{localStorage.setItem('netpilot-theme',theme)}catch(e){}draw();},'np-light')]),
  hint('فونت با اولویت Vazirmatn / IRANYekan / IRANSans تنظیم شده؛ بسته فونت اختصاصی همراه پروژه توزیع نمی‌شود.')
 ]),
 card('نگهداری سیستم','اطلاعات مدیریت و بازگشت به پنل قبلی',[
  node('div','np-keyvalue',[node('span','','IP روتر'),node('strong','',sys.lan_ip||'—')]),
  node('div','np-keyvalue',[node('span','','مدل سخت‌افزار'),node('strong','',sys.hardware?.profile||sys.board||'—')]),
  button('راه‌اندازی مجدد روتر',askReboot,'np-outline-danger'),
  button('ورود به مدیریت تخصصی LuCI',()=>{window.location.href='/cgi-bin/luci/admin/status/overview';},'np-light')
 ])]),
 hint('در صورت مشکل در پنل، با SSH از اسکریپت rollback-v0.9.sh استفاده کن. تنظیمات LAN/WAN در زمان نصب تغییر نمی‌کنند.')
]);}
function draw(){
 const root=$('np-root');if(!root)return;
 root.className='np-shell '+(theme==='dark'?'dark':'light');
 const pages={dashboard,devices,dhcp,vpn,vpnserver,wifi,remote,routing,internet,security,settings};
 root.replaceChildren(nav(),node('main','np-main',[headerBar(),node('div','np-content',(pages[current]||dashboard)())]));
}
return view.extend({
 load:()=>Promise.all([base.status(),plus.monitor(),plus.routes(),next.status().catch(()=>({})),next.profiles().catch(()=>({profiles:[]}))]),
 render:function(data){
  sys=data[0]||{};stats=data[1]||{};routeState=data[2]||{rules:[]};diagnostics=data[3]||{};storedProfiles=data[4]?.profiles||[];lastDiag=Date.now();
  try{theme=localStorage.getItem('netpilot-theme')||'light';}catch(e){}
  let link=document.createElement('link');link.rel='stylesheet';link.href=L.resource('netpilot/console.css')+'?v=090';document.head.appendChild(link);
  let css=document.createElement('link');css.rel='stylesheet';css.href=L.resource('netpilot/v09-additions.css')+'?v=090';document.head.appendChild(css);
  let root=el('div',{id:'np-root',dir:'rtl','class':'np-shell light'},[]);
  requestAnimationFrame(draw);
  poll.add(()=>refresh(false),5);
  return root;
 },handleSave:null,handleSaveApply:null,handleReset:null
});
