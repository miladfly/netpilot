'use strict';
'require view';
'require rpc';
'require ui';
'require poll';

/* NetPilot console. LuCI keeps the session and ACL; only the authenticated view is replaced. */
const base = {};
for (const [name,params] of Object.entries({
 status:[],wan:['proto','ipaddr','netmask','gateway','username','password','dns1','dns2'],
 wifi:['radio','ssid','password','enabled','channel','encryption'],
 mode:['mode'],proxy:['kind','server','port','secret','sni','method','flow','tls','reality_key','short_id','transport','path','host','service_name'],
 wireguard:['private_key','public_key','address','endpoint','port','preshared_key'],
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
const manager={};
for(const [name,params] of Object.entries({state:[],subscription_add:['name','url'],subscription_refresh:['id'],subscription_delete:['id'],subscription_test:['id','connect','timeout'],autobest_save:['enabled','interval','group','margin','timeout','refresh_hours','on_failure'],autobest_run:[],link_import:['name','link'],server_peer_delete:['id'],server_lan:['enabled'],device_route:['ip','route','mac'],profile_rename:['id','name'],bypass_save:['payload'],bypass_country:['country'],bypass_engine:[],system_status:[],system_log:[],profile_save:['name','mode','payload'],profile_connect:['id'],profile_delete:['id'],profile_failover:['enabled','primary','backup','failures','interval','timeout','recovery','return_mode','probe_method','probe_target'],diagnostic:['route','method','host'],install:['engine'],openvpn:['name','username','password'],native:['kind','server','username','password','certificate'],awg:['content'],output:['device','ip'],failover:['enabled','primary','backup'],support:['action','admin','duration'],support_hub:['action','duration','autologin','url','token'],limits:['ip','mac','rate','quota']}))manager[name]=rpc.declare({object:'netpilot_control',method:name,params});
const setup={};
for(const [name,params] of Object.entries({state:[],apply:['lan_ip','lan_mask','wan_proto','wan_ip','wan_mask','wan_gateway','wan_dns','pppoe_username','pppoe_password','hostname','timezone','password'],confirm:[],dns:['protect','servers'],backup:[],restore:['data'],health:[]}))setup[name]=rpc.declare({object:'netpilot_setup',method:name,params});
let setupState={},healthResult=null,healthBusy=false,wizardStep=0;
let subscriptionExpanded={},modalElement=null;
let ovpnFile=null,ovpnFiles={},selectedProfiles={},bypassDraft=null,bypassTab='services',systemState={},systemLog='',connectBusy=false;
let controlState={},diagnosticResult=null,diagnosticBusy=false,diagnosticRoute='active',diagnosticMethod='ping',diagnosticHost='1.1.1.1';
const modeNames={off:'VPN خاموش',blocked:'VPN قطع؛ خروجی مسدود',wireguard:'WireGuard',proxy:'sing-box',openvpn:'OpenVPN',openconnect:'OpenConnect',awg:'AmneziaWG',l2tp:'L2TP',pptp:'PPTP'};
const sections=[
 ['dashboard','داشبورد','▦','نمای کلی'],['health','بررسی سلامت','✚','نمای کلی'],
 ['vpn','مرکز VPN','◇','VPN و مسیر'],['routing','مسیریابی هوشمند','⇆','VPN و مسیر'],['bypass','Bypass و استثناها','↪','VPN و مسیر'],['vpnserver','VPN Server','⛨','VPN و مسیر'],
 ['devices','دستگاه‌ها','▣','شبکه'],['dhcp','DHCP و IP ثابت','⌘','شبکه'],['internet','اینترنت و WAN','◎','شبکه'],['wifi','شبکه Wi-Fi','◉','شبکه'],
 ['setup','راه‌اندازی و پشتیبان','✦','سیستم'],['security','امنیت و DNS','⬡','سیستم'],['remote','پشتیبانی از راه دور','⌁','سیستم'],['system','وضعیت سیستم','◷','سیستم'],['settings','تنظیمات','⚙','سیستم']
];
let current='dashboard',sys={},stats={},routeState={rules:[]},diagnostics={},storedProfiles=[],publicCheck=null,samples=[],previous=null,lastDiag=0;
let formDrafts={},fontPreference='iransans',fontSizePreference='normal';
let theme='light', pendingFile=null, selectedDevice=null, loading=false, currentProtocol='wireguard';
const $=id=>document.getElementById(id);
/* Security: LuCI's E()/dom.append() assigns a lone string child through innerHTML.
   Router data (profile names from subscriptions, system log, install log, error
   messages) must never be parsed as HTML, so every child is normalised to a flat
   array, where strings become text nodes. Do not call E() directly in this file. */
function childrenOf(children){
 if(children==null||children===false)return [];
 if(Array.isArray(children))return children.flat(Infinity).filter(x=>x!=null&&x!==false).map(x=>typeof x==='object'?x:String(x));
 if(typeof children==='object'||typeof children==='function')return children;
 return [String(children)];
}
const node=(tag,cls,children)=>E(tag,{'class':cls},childrenOf(children));
const el=(tag,attrs,children)=>E(tag,Object.fromEntries(Object.entries(attrs||{}).filter(([k,v])=>v!==false&&v!=null)),childrenOf(children));
const txt=(v)=>String(v==null?'—':v);
const value=(id)=>$(id)?.value?.trim()||'';
function button(t,fn,cls='') {return el('button',{type:'button','class':'np-button '+cls,click:fn},t);}
function hint(s,tone='') {return node('div','np-hint '+tone,s);}
function formKey(id){return id.startsWith('diag-')?id:current+':'+(current==='vpn'?currentProtocol+':':'')+id;}
function setField(id,val){formDrafts[formKey(id)]=val;const input=$(id);if(input)input.value=val;}
function field(label,id,placeholder='',type='text',val='') {
 const key=formKey(id),input=el('input',{id,placeholder,type,value:Object.prototype.hasOwnProperty.call(formDrafts,key)?formDrafts[key]:val,autocomplete:'off'});
 input.addEventListener('input',e=>{formDrafts[key]=e.target.value;});
 return node('label','np-field',[node('span','',label),input]);
}
function select(label,id,opts,selected) {
 const key=formKey(id),input=el('select',{id},opts.map(o=>el('option',{value:o[0]},o[1])));
 const draft=formDrafts[key],chosen=opts.some(o=>o[0]===draft)?draft:opts.some(o=>o[0]===selected)?selected:opts[0]?.[0]||'';
 input.value=chosen;input.addEventListener('change',e=>{formDrafts[key]=e.target.value;});
 return node('label','np-field',[node('span','',label),input]);
}
function importedFileName(file){
 const name=file.name.slice(0,40);setField('profile-name',name);info('نام پروفایل از نام فایل تنظیم شد؛ در صورت نیاز آن را ویرایش کنید.');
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
function info(msg,err=false) {
 if(!document.body){ui.addNotification(null,el('p',{},msg),err?'danger':'info');return;}
 let region=$('np-toasts');if(!region){region=el('div',{id:'np-toasts','aria-live':'polite'},[]);document.body.appendChild(region);}
 const item=node('div','np-toast '+(err?'error':'success'),[node('span','',msg),button('×',()=>item.remove?.(),'np-toast-close')]);region.appendChild(item);setTimeout(()=>item.remove?.(),err?14000:7000);
}
function branding(){
 document.title='NetPilot | '+(sections.find(s=>s[0]===current)?.[1]||'پنل مدیریت');
 for(const old of document.querySelectorAll?.('link[rel="icon"],link[rel="shortcut icon"]')||[])old.remove();
 const icon=document.createElement('link');icon.rel='icon';icon.type='image/svg+xml';icon.href=L.resource('netpilot/favicon.svg')+'?v=0130';document.head.appendChild(icon);
}
function hidePanelModal(){modalElement?.remove?.();modalElement=null;}
function showPanelModal(title,contents,busy=false){
 if(!document.body){if(ui.showModal)ui.showModal(title,contents);return;}
 hidePanelModal();
 const close=()=>{if(!busy)hidePanelModal();};
 const panel=el('section',{class:'np-dialog',role:'dialog','aria-modal':'true','aria-label':title,tabindex:-1},[
 node('header','np-dialog-head',[node('h2','',title),busy?null:el('button',{type:'button',class:'np-dialog-x','aria-label':'بستن پنجره',click:close},'×')]),
 node('div','np-dialog-body',contents),node('footer','np-dialog-footer',[busy?node('span','spinning','در حال اجرا…'):el('button',{type:'button',class:'np-dialog-close',click:close},'بستن')])]);
 modalElement=el('div',{class:'np-dialog-overlay '+theme,click:e=>{if(e.target===modalElement)close();},keydown:e=>{if(e.key==='Escape')close();}},panel);document.body.appendChild(modalElement);panel.focus?.();
}
async function connectProfile(id){
 if(loading||connectBusy){info('درخواست دیگری در حال اجراست؛ کمی صبر کنید.');return;}
 connectBusy=true;loading=true;
 const name=(controlState.profiles||[]).find(p=>p.id===id)?.name||'VPN';
 const steps={selected:'پروفایل انتخاب شد',guard:'محافظ خروجی فعال شد',prepared:'کانفیگ و موتور آماده شدند',routed:'مسیر و فایروال اعمال شدند',probe_ok:'آزمون واقعی HTTPS از تونل موفق بود',probe_failed:'آزمون HTTPS هنوز موفق نیست؛ وضعیت تونل را بررسی کنید',disconnected:'VPN قطع و پایش خودکار متوقف شد'};
 showPanelModal(id?'در حال اتصال '+name:'در حال قطع VPN',[node('p','spinning','درخواست به روتر ارسال شد؛ نتیجهٔ مراحل واقعی پس از پایان نمایش داده می‌شود.')],true);
 try{
  const r=await manager.profile_connect(id);if(!r?.ok)throw Error(r?.message||'پاسخ نامعتبر');
  await refresh(true);
  showPanelModal(id?'نتیجهٔ اتصال '+name:'VPN قطع شد',[
   ...(r.steps||[]).map(x=>node('div','np-connect-step',[node('span','',steps[x.stage]||x.stage),node('small','',x.time?new Date(x.time*1000).toLocaleTimeString('fa-IR'):'')])),
   hint(id?(r.verified?'اتصال و آزمون اینترنت موفق بود.':'پروفایل انتخاب شد؛ اینترنت تونل هنوز تأیید نشده است.'):'VPN قطع شد.',r.verified===false&&id?'warn':'')]);
 }catch(e){hidePanelModal();if(ui.hideModal)ui.hideModal();info('اتصال ناموفق: '+e.message,true);}finally{loading=false;connectBusy=false;}
}
async function execute(fn,args=[],callback) {
 if(loading){info('درخواست دیگری در حال اجراست؛ کمی صبر کنید.');return;}
 loading=true;
 try {let r=await fn(...args);if(!r?.ok)throw Error(r?.message||'پاسخ نامعتبر');info(r.message||'انجام شد');if(r.warnings?.length)info('موارد مخصوص سیستم‌عامل یا مسیر کنار گذاشته شدند: '+r.warnings.join('، '));if(callback)await callback(r);lastDiag=0;await refresh(true);}
 catch(e){info('عملیات ناموفق: '+e.message,true);}finally{loading=false;}
}
async function refresh(render=false) {
 try{
  const backgroundWasBusy=controlState.subscriptions?.test?.status==='running'||(controlState.subscriptions?.groups||[]).some(g=>['queued','loading'].includes(g.status));
  const results=await Promise.all([base.status(),plus.monitor(),plus.routes(),manager.state()]);
  sys=results[0]||{}; stats=results[1]||{};routeState=results[2]||{rules:[]};controlState=results[3]||{};
  if (Date.now()-lastDiag>30000) {try{diagnostics=(await next.status())||{};lastDiag=Date.now();}catch(e){diagnostics={};}}
  let now=Date.now();
  if(previous && previous.device===stats.device && now>previous.now){
   let dt=(now-previous.now)/1000;
   let down=Math.max(0,(Number(stats.rx)||0)-previous.rx)/dt;
   let up=Math.max(0,(Number(stats.tx)||0)-previous.tx)/dt;
   samples.push({down,up});if(samples.length>48)samples.shift();
  }
  previous={now,device:stats.device,rx:Number(stats.rx)||0,tx:Number(stats.tx)||0};
  if(current==='vpn'&&(backgroundWasBusy||controlState.subscriptions?.test?.status==='running'||(controlState.subscriptions?.groups||[]).some(g=>['queued','loading'].includes(g.status))))render=true;
  if(current==='system'){try{systemState=await manager.system_status();}catch(e){}}
  if(current==='remote'&&hubState?.active&&Date.now()-hubPolled>10000)loadHub('status');
  if(render||((current==='dashboard'||current==='devices'||current==='system')&&!['INPUT','SELECT','TEXTAREA'].includes(document.activeElement?.tagName)))draw();else paintStatus();
 }catch(e){if(render)info('خواندن وضعیت روتر ناموفق بود: '+e.message,true);}
}
function paintStatus(){
 let a=$('np-state-wan');if(a)a.textContent=sys.wan?.up?'اینترنت متصل':'اینترنت قطع';
 let b=$('np-state-vpn');if(b)b.textContent=vpnLabel();
}
function nav(){return node('aside','np-sidebar',[
 node('div','np-logo',[node('div','np-logo-ico',el('img',{src:L.resource('netpilot/favicon.svg'),alt:'NetPilot',width:39,height:39})),node('div','',[node('strong','','NetPilot'),node('small','','ROUTER OS')])]),
 node('nav','np-nav',sections.flatMap((s,i)=>[i===0||sections[i-1][3]!==s[3]?node('div','np-nav-label',s[3]):null,button(node('span','np-nav-inner',[node('span','np-nav-symbol',s[2]),node('span','',s[1])]),()=>go(s[0]),'np-navitem '+(current===s[0]?'selected':''))])),
 node('div','np-sidebar-bottom',[node('div','np-dotline',[node('i','',null),'Router • '+(sys.lan_ip||setupState.lan?.ip||'—')]),node('small','','NetPilot '+(setupState.version||'')+' · '+(setupState.target==='x86-64'?'VMware / x86':setupState.target==='whw01'?'Linksys WHW01':'OpenWrt'))])
]);}
function go(page){
 current=page;draw();$('np-root')?.scrollTo?.({top:0});window.scrollTo?.(0,0);
 if(page==='system')loadSystem();
 if(page==='setup'||page==='security')loadSetup();
 if(page==='health'&&!healthResult)runHealth();
 if(page==='remote')loadHub(hubState?.active?'status':'info');
}
async function loadSetup(){try{const r=await setup.state();if(r?.ok){setupState=r;draw();}}catch(e){}}
async function runHealth(){
 if(healthBusy)return;healthBusy=true;draw();
 try{const r=await setup.health();if(!r?.ok)throw Error(r?.message||'خطا');healthResult=r;}
 catch(e){info('بررسی سلامت ناموفق بود: '+e.message,true);}finally{healthBusy=false;draw();}
}
function themeSwitch(){return button(theme==='dark'?'☀ حالت روشن':'☾ حالت تاریک',()=>setPref('theme',theme==='dark'?'light':'dark'),'np-ghost');}
function headerBar(){return node('div','np-headerbar',[
 node('div','np-breadcrumb','NetPilot  /  '+(sections.find(s=>s[0]===current)?.[1]||'داشبورد')),
 node('div','np-header-actions',[node('span','np-pill '+(sys.wan?.up?'good':'bad'),[node('i','',null),el('span',{id:'np-state-wan'},sys.wan?.up?'اینترنت متصل':'اینترنت قطع')]),node('span','np-pill',[el('span',{id:'np-state-vpn'},vpnLabel())]),themeSwitch()])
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
 if(samples.length>1){[['down','#6366f1'],['up','#c084fc']].forEach(([k,color])=>{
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
function vpnLabel(){
 const t=controlState.tunnel||{};return ['off','blocked'].includes(t.mode||sys.mode)?(modeNames[t.mode||sys.mode]):((t.name||modeNames[sys.mode]||'VPN')+(t.health_ok?' · متصل':' · در انتظار تست'));
}
function diagnosticCard(){
 const options=[['active','VPN فعال'],['wan','اینترنت مستقیم WAN'],...(controlState.profiles||[]).filter(p=>p.mode==='wireguard'||p.id===controlState.tunnel?.profile_id).map(p=>[p.id,p.name+' ('+(modeNames[p.mode]||p.mode)+')'])];
 const route=select('مسیر تست','diag-route',options,options.some(x=>x[0]===diagnosticRoute)?diagnosticRoute:'active');
 const method=select('نوع تست','diag-method',[['ping','Ping / ICMP'],['https','HTTPS / بررسی IP خروجی']],diagnosticMethod);
 const host=field('مقصد IPv4 یا دامنه','diag-host','1.1.1.1','text',diagnosticHost);
 route.querySelector('select').addEventListener('change',e=>{diagnosticRoute=e.target.value;});
 method.querySelector('select').addEventListener('change',e=>{diagnosticMethod=e.target.value;});
 host.querySelector('input').addEventListener('input',e=>{diagnosticHost=e.target.value;});
 return card('تست مسیر و Ping','تست با رابط مشخص انجام می‌شود؛ VPN قطع به WAN برنمی‌گردد',[
 node('div','np-form-grid',[route,method,host]),button(diagnosticBusy?'در حال تست…':'اجرای تست',async()=>{
 if(diagnosticBusy)return;diagnosticRoute=value('diag-route');diagnosticMethod=value('diag-method');diagnosticHost=value('diag-host');diagnosticBusy=true;draw();
 try{let r=await manager.diagnostic(diagnosticRoute,diagnosticMethod,diagnosticHost);if(!r?.ok)throw Error(r?.message||'خطا');diagnosticResult={...r,request:{route:diagnosticRoute,method:diagnosticMethod,host:diagnosticHost}};}catch(e){diagnosticResult={passed:false,output:e.message};}finally{diagnosticBusy=false;draw();}
 },'np-primary'),
 diagnosticResult?node('div','',[diagnosticResult.request?hint('نتیجه آخرین تست: '+diagnosticResult.request.method+' · '+((controlState.profiles||[]).find(p=>p.id===diagnosticResult.request.route)?.name||({wan:'اینترنت مستقیم',active:'اتصال فعال'}[diagnosticResult.request.route])||diagnosticResult.request.route)+' · '+diagnosticResult.request.host):null,hint(diagnosticResult.passed?'پاسخ از مسیر انتخاب‌شده دریافت شد':'تست موفق نبود؛ خروجی را بررسی کنید',diagnosticResult.passed?'':'warn'),node('pre','np-code',diagnosticResult.output||'بدون خروجی')]):null,
 hint('برخی VPNهای مبتنی بر Proxy به ICMP پاسخ نمی‌دهند؛ برای آن‌ها HTTPS را انتخاب کنید. دریافت پاسخ Ping به‌تنهایی سلامت DNS یا وب را اثبات نمی‌کند. در تست دامنه، DNS توسط روتر حل می‌شود.')]);
}
function saveProfile(mode,payload){
 const name=value('profile-name');if(!name)return info('برای این کانفیگ یک نام مشخص وارد کنید، مثلاً WireGuard A.',true);
 execute(manager.profile_save,[name,mode,JSON.stringify(payload)]);
}
function dnsGuardText(){
 const d=setupState.dns;if(!d)return 'در حال دریافت…';
 if(!d.protect)return 'خاموش؛ پرس‌وجوهای DNS روتر از اینترنت مستقیم ارسال می‌شوند';
 if(['off','blocked'].includes(sys.mode))return 'آماده؛ با روشن شدن VPN، DNS روتر از داخل تونل ارسال می‌شود';
 return 'فعال؛ DNS روتر از داخل تونل به '+(d.servers||[]).join('، ')+' ارسال می‌شود';
}
/* 0.15 home: one large connect card, live numbers and a server list. */
const countryWords={DE:/germany|german|frankfurt|berlin|آلمان/i,NL:/netherlands|holland|amsterdam|هلند/i,FI:/finland|helsinki|فنلاند/i,FR:/france|paris|فرانسه/i,GB:/united kingdom|\buk\b|london|england|انگلیس/i,US:/united states|\busa?\b|america|new york|آمریکا/i,TR:/turkey|t[uü]rkiye|istanbul|ترکیه/i,AE:/emirates|\buae\b|dubai|امارات|دبی/i,CA:/canada|toronto|کانادا/i,SE:/sweden|stockholm|سوئد/i,JP:/japan|tokyo|ژاپن/i,SG:/singapore|سنگاپور/i,RU:/russia|moscow|روسیه/i,AM:/armenia|yerevan|ارمنستان/i,PL:/poland|warsaw|لهستان/i,AT:/austria|vienna|اتریش/i,CH:/switzerland|zurich|سوئیس/i,IT:/italy|milan|ایتالیا/i,ES:/spain|madrid|اسپانیا/i};
function profileFlag(name){
 const emoji=String(name||'').match(/[\u{1F1E6}-\u{1F1FF}]{2}/u);if(emoji)return emoji[0];
 for(const [code,re] of Object.entries(countryWords))if(re.test(name||''))return flagForCountry(code);
 return '';
}
function plainName(name){return String(name||'').replace(/[\u{1F1E6}-\u{1F1FF}]{2}/gu,'').trim()||String(name||'');}
function svgIcon(paths,size=24,stroke=2.2){
 const ns='http://www.w3.org/2000/svg',s=document.createElementNS(ns,'svg');
 for(const [k,v] of Object.entries({viewBox:'0 0 24 24',width:size,height:size,fill:'none',stroke:'currentColor','stroke-width':stroke,'stroke-linecap':'round','stroke-linejoin':'round','aria-hidden':'true'}))s.setAttribute(k,String(v));
 for(const d of paths){const p=document.createElementNS(ns,'path');p.setAttribute('d',d);s.appendChild(p);}
 return s;
}
function ago(sec){sec=Math.max(0,Math.floor(Number(sec)||0));if(sec<60)return sec+' ثانیه پیش';if(sec<3600)return Math.floor(sec/60)+' دقیقه پیش';return Math.floor(sec/3600)+' ساعت پیش';}
function duration(sec){sec=Math.floor(Number(sec)||0);const d=Math.floor(sec/86400),h=Math.floor(sec%86400/3600),m=Math.floor(sec%3600/60);return d?d+' روز و '+h+' ساعت':h?h+' ساعت و '+m+' دقیقه':m+' دقیقه';}
function greeting(){const h=new Date().getHours();return h<5?'شب بخیر':h<12?'صبح بخیر':h<17?'روز بخیر':h<20?'عصر بخیر':'شب بخیر';}
function homeProfiles(){
 const active=controlState.tunnel?.profile_id;
 return (controlState.profiles||[]).filter(p=>!p.obsolete).sort((a,b)=>(b.id===active)-(a.id===active));
}
function heroCard(){
 const t=controlState.tunnel||{},mode=t.mode||sys.mode||'off',active=!['off','blocked'].includes(mode),healthy=active&&t.health_ok;
 const list=homeProfiles(),fallback=list.find(p=>p.id===t.profile_id)||list[0];
 const state=healthy?'good':active?'wait':mode==='blocked'?'blocked':'off';
 const title={good:'متصل و محافظت‌شده',wait:'در حال برقراری اتصال',blocked:'VPN قطع؛ اینترنت خارجی بسته است',off:'VPN خاموش است'}[state];
 const sub=healthy?[modeNames[mode]||t.protocol,t.handshake_age!=null?'Handshake '+ago(t.handshake_age):t.checked_at?'آزمون موفق '+ago(Date.now()/1000-t.checked_at):null].filter(Boolean).join(' · ')
  :active?'پروفایل انتخاب شده؛ عبور HTTPS از تونل هنوز تأیید نشده'
  :mode==='blocked'?'ترافیک خارجی تا اتصال دوباره مسدود می‌ماند'
  :fallback?'برای اتصال به '+fallback.name+' دکمه را بزن':'هنوز سروری اضافه نشده است';
 const power=()=>{
  if(active)return connectProfile('');
  if(fallback)return connectProfile(fallback.id);
  goVpn('add');
 };
 const label=active?'قطع VPN':fallback?'اتصال به '+fallback.name:'افزودن سرور';
 const v=publicCheck?.vpn,flag=v?.country?flagForCountry(v.country):profileFlag(t.name||fallback?.name)||'🌐';
 return node('section','np-hero '+state,[
  node('div','np-hero-ring',el('button',{type:'button',class:'np-power','aria-label':label,title:label,click:power},svgIcon(['M12 3v8','M6.3 7.3a8 8 0 1 0 11.4 0'],52,2.4))),
  node('h2','',title),node('p','',sub),
  active||fallback?el('button',{type:'button',class:'np-hero-loc',click:probePublicIps,title:'بررسی IP خروجی'},[
   node('span','np-hero-flag',flag),
   node('span','np-hero-locname',[node('strong','',plainName(active?(t.name||'VPN'):fallback.name)),v?.checked?node('small','np-num',v.ip+(v.country?' · '+v.country:'')):node('small','','برای دیدن IP خروجی بزن')]),
   node('span','np-hero-chev','‹')]):button('＋ افزودن سرور',()=>goVpn('add'),'np-hero-add')
 ]);
}
function speedCard(){
 const last=samples[samples.length-1]||{down:0,up:0},bars=samples.slice(-12),max=Math.max(125000,...bars.map(s=>s.down));
 const [num,unit]=samples.length>1?rate(last.down).split(' '):['—','Mbps'];
 return node('section','np-tile',[
  node('div','np-tile-k','سرعت دانلود'),node('div','np-tile-v',[node('b','',num),node('small','',unit)]),
  node('div','np-bars',Array.from({length:12},(_,i)=>{const s=bars[i-(12-bars.length)];return el('i',{class:i===11?'now':'',style:'height:'+(s?Math.max(8,Math.round(s.down/max*100)):8)+'%'},[]);})),
  node('div','np-tile-foot',[node('span','','آپلود'),node('b','np-num',samples.length>1?rate(last.up):'در حال اندازه‌گیری…')])
 ]);
}
function usageCard(){
 const t=controlState.tunnel||{},rx=Number(stats.rx)||0,tx=Number(stats.tx)||0,tun=(Number(t.rx)||0)+(Number(t.tx)||0);
 const [num,unit]=fmtBytes(rx+tx).split(' ');
 return node('section','np-tile',[
  node('div','np-tile-k','مصرف اینترنت'),node('div','np-tile-v',[node('b','',num),node('small','',unit||'')]),
  node('div','np-usage',[
   node('div','',[node('span','','دریافت'),node('b','np-num c1',fmtBytes(rx))]),
   node('div','',[node('span','','ارسال'),node('b','np-num c2',fmtBytes(tx))]),
   node('div','',[node('span','','از داخل تونل'),node('b','np-num c3',tun?fmtBytes(tun):'—')])]),
  node('div','np-tile-foot',[node('span','',(sys.wan?.uptime?'WAN روشن از '+duration(sys.wan.uptime)+' پیش':'شمارنده کارت شبکه WAN'))])
 ]);
}
function serversCard(){
 const t=controlState.tunnel||{},list=homeProfiles(),results=controlState.subscriptions?.results||{},fo=controlState.failover||{},shown=list.slice(0,6);
 return node('section','np-servers',[
  node('div','np-servers-head',[node('div','',[node('h3','','سرورهای من'),node('small','',list.length?(fo.enabled?'Failover خودکار روشن است':'Failover خودکار خاموش است')+' · '+list.length+' سرور':'هنوز سروری ذخیره نشده')]),
   node('div','np-inline',[button('همه سرورها',()=>goVpn('servers'),'np-small np-light'),button('＋ افزودن',()=>goVpn('add'),'np-small np-primary')])]),
  shown.length?node('div','np-server-list',shown.map(p=>{
   const on=p.id===t.profile_id&&!['off','blocked'].includes(t.mode||'off'),r=results[p.id],flag=profileFlag(p.name);
   return node('div','np-server'+(on?' on':''),[
    flag?node('span','np-server-flag',flag):node('span','np-server-flag np-server-badge',(p.protocol||p.mode||'?').slice(0,2).toUpperCase()),
    node('div','np-server-name',[node('strong','',plainName(p.name)),node('small','',(modeNames[p.mode]||p.protocol)+(on?(t.health_ok?' · فعال':' · در انتظار تأیید'):(fo.enabled&&(fo.profile_order||[]).includes(p.id)?' · پشتیبان خودکار':'')))]),
    r?node('span','np-lat'+(r.passed?'':' bad'),r.passed?r.ms+' ms':'ناموفق'):null,
    on?button('قطع',()=>connectProfile(''),'np-small np-server-btn on'):button('اتصال',()=>connectProfile(p.id),'np-small np-server-btn')
   ]);
  })):node('div','np-empty',[node('p','','یک کانفیگ WireGuard، لینک VLESS یا اشتراک اضافه کن تا اینجا نمایش داده شود.'),button('＋ افزودن اولین سرور',()=>goVpn('add'),'np-primary')])
 ]);
}
function statusCard(){
 const w=sys.wan||{},tunnelOk=sys.mode!=='off'&&(/ ok$/.test(diagnostics.vpn_probe||'')||controlState.tunnel?.health_ok);
 const row=(ok,title,detail)=>node('div','np-srow',[node('span','np-sdot '+(ok===true?'ok':ok===false?'bad':'idle'),''),node('div','',[node('strong','',title),node('small','',detail)])]);
 return node('section','np-tile np-status',[
  node('div','np-tile-k','وضعیت شبکه'),
  row(!!w.up,'اینترنت WAN',w.up?'متصل · '+(w.ip||'—'):'قطع؛ کابل یا تنظیمات WAN را بررسی کن'),
  row(['off','blocked'].includes(sys.mode)?null:!!tunnelOk,'تونل VPN',['off','blocked'].includes(sys.mode)?modeNames[sys.mode]:tunnelOk?'آزمون HTTPS از داخل تونل موفق':'آزمون تونل هنوز موفق نشده'),
  row(setupState.dns?.protect?true:null,'محافظت DNS',dnsGuardText()),
  row(true,'ایران مستقیم',(controlState.routing?.iran_count||0)+' رنج IP؛ بقیه از VPN'),
  row(null,'دستگاه‌ها',(stats.leases||[]).length+' دستگاه در شبکه'),
  button('✚ بررسی کامل سلامت',()=>{healthResult=null;go('health');},'np-small np-light')
 ]);
}
function dashboard(){
 const t=controlState.tunnel||{},healthy=!['off','blocked'].includes(t.mode||'off')&&t.health_ok,n=(stats.leases||[]).length;
 const summary=!sys.wan?.up?'اینترنت WAN قطع است؛ بخش «اینترنت و WAN» را بررسی کن.':healthy?'همه چیز مرتب است. '+n+' دستگاه از اینترنت امن استفاده می‌کنند.':['off','blocked'].includes(t.mode||'off')?'اینترنت وصل است ولی VPN خاموش است.':'VPN انتخاب شده و در حال تأیید اتصال است.';
 return node('div','np-page np-home-page',[
 node('div','np-hello',[node('div','',[node('h1','',greeting()+' 👋'),node('p','',summary)]),node('div','np-inline',[button('↻ تازه‌سازی',()=>refresh(true),'np-small np-ghost'),button('⏻ راه‌اندازی مجدد',askReboot,'np-small np-ghost')])]),
 setupState.ok&&!setupState.setup_done?node('div','np-onboard',[node('div','',[node('strong','','به NetPilot خوش آمدی'),node('p','','در سه قدم روتر آماده می‌شود: آدرس شبکه داخلی، اتصال اینترنت و رمز مدیر.')]),button('شروع راه‌اندازی',()=>{wizardStep=0;go('setup');},'np-primary')]):null,
 setupState.ok&&!setupState.password_set?hint('رمز مدیر روتر تنظیم نشده است؛ هر کسی در شبکه می‌تواند وارد پنل شود. از «راه‌اندازی و پشتیبان» رمز بگذار.','warn'):null,
 sys.lan_pending?hint('IP شبکه تازه تغییر کرده است؛ از صفحه نسخه قبلی NetPilot آن را تأیید کنید.','warn'):null,
 node('div','np-home',[heroCard(),speedCard(),usageCard(),serversCard()]),
 node('div','np-home-row',[
  card('ترافیک زنده','اندازه‌گیری از رابط WAN؛ از زمان باز شدن پنل',[
   node('div','np-charthead',[node('div','np-inline',[node('span','np-legend download','دانلود'),node('span','np-legend upload','آپلود')]),node('small','',samples.length<2?'در انتظار نمونه دوم…':'به‌روزرسانی هر ۵ ثانیه')]),
   buildPlot()],'np-chart-card'),
  statusCard()]),
 diagnosticCard()
]);}
function askReboot(){if(!confirm('روتر راه‌اندازی مجدد شود؟ اینترنت و پنل برای مدتی قطع خواهند شد.'))return;execute(plus.reboot,[],()=>info('پنل پس از بالا آمدن دستگاه دوباره قابل دسترس خواهد بود.'));}
let deviceOpen='',deviceFilter='all',deviceQuery='';
function deviceIcon(name){
 const n=String(name||'').toLowerCase();
 return /iphone|android|phone|galaxy|pixel|xiaomi|redmi|huawei|oppo|vivo|mobile|گوشی/.test(n)?'📱':/ipad|tab/.test(n)?'📲':/tv|roku|chromecast|firestick|bravia|tizen|webos|تلویزیون/.test(n)?'📺':/ps[345]|playstation|xbox|switch|console/.test(n)?'🎮':/print|epson|canon|hp-/.test(n)?'🖨':/watch/.test(n)?'⌚':/mac|laptop|book|lenovo|dell|asus|thinkpad|surface|لپ/.test(n)?'💻':/cam|ipcam|dvr|nvr/.test(n)?'📷':'🖥';
}
async function saveLimit(d,rate,quota){
 execute(async()=>{
  if(!(stats.reservations||[]).some(x=>x.ip===d.ip&&String(x.mac).toLowerCase()===String(d.mac).toLowerCase())){
   const r=await plus.reserve(d.mac,d.ip,('Device_'+(d.name||'Device').replace(/[^A-Za-z0-9_-]/g,'_')).slice(0,30));if(!r.ok)return r;
  }
  return manager.limits(d.ip,d.mac,Number(rate),Number(quota));
 });
}
function deviceRow(d,maxUse){
 const usage=controlState.accounting?.devices?.[d.ip]||{},up=usage.upload||0,down=usage.download||0;
 const route=(controlState.device_routes||[]).find(x=>x.ip===d.ip)?.route||'auto',limit=(controlState.limits||[]).find(x=>x.ip===d.ip);
 const reserved=(stats.reservations||[]).some(x=>x.ip===d.ip),open=deviceOpen===d.ip,name=d.name&&d.name!=='بدون نام'?d.name:'دستگاه بدون نام';
 const tags=[reserved?node('span','np-tag','IP ثابت'):null,limit?.rate?node('span','np-tag warn',['سرعت ',node('span','np-num',limit.rate+' Mbps')]):null,limit?.quota?node('span','np-tag warn',['سهمیه ',node('span','np-num',limit.quota>=1024?+(limit.quota/1024).toFixed(1)+' GB':limit.quota+' MB')]):null,route!=='auto'?node('span','np-tag '+(route==='vpn'?'vpn':'direct'),route==='vpn'?'فقط VPN':'مستقیم'):null];
 const seg=node('div','np-mini-seg',[['auto','عمومی'],['vpn','VPN'],['direct','مستقیم']].map(([k,l])=>el('button',{type:'button',class:k===route?'on':'',title:{auto:'سیاست عمومی: ایران مستقیم، بقیه VPN',vpn:'همیشه از VPN؛ با قطع تونل مسدود',direct:'همیشه مستقیم از WAN'}[k],click:()=>{if(k!==route)execute(manager.device_route,[d.ip,k,d.mac||'']);}},l)));
 return node('article','np-device'+(open?' open':''),[
  node('div','np-device-main',[
   node('span','np-device-ico',deviceIcon(d.name)),
   node('div','np-device-name',[node('strong','',name),node('small','',[node('span','np-num',d.ip),d.mac?' · ':null,d.mac?node('span','np-num np-muted',d.mac):null]),node('div','np-tags',tags)]),
   node('div','np-device-use',[node('div','np-use-nums',[node('span','',['↓ ',node('b','np-num',fmtBytes(down))]),node('span','',['↑ ',node('b','np-num',fmtBytes(up))])]),el('div',{class:'np-use-bar'},el('i',{style:'width:'+(maxUse&&up+down?Math.max(2,Math.round(100*(up+down)/maxUse)):0)+'%'},[]))]),
   seg,
   el('button',{type:'button',class:'np-icon-btn','aria-expanded':String(open),title:'تنظیمات دستگاه','aria-label':'تنظیمات '+name,click:()=>{deviceOpen=open?'':d.ip;draw();}},'⚙')]),
  open?node('div','np-device-more',[
   node('div','np-form-grid',[field('حداکثر سرعت هر جهت؛ Mbps (صفر = بدون محدودیت)','lim-rate-'+d.ip,'0','number',String(limit?.rate||0)),field('سهمیه کل؛ MiB (صفر = بدون سهمیه)','lim-quota-'+d.ip,'0','number',String(limit?.quota||0))]),
   node('div','np-inline',[button('ذخیره محدودیت',()=>{const r=value('lim-rate-'+d.ip)||'0',q=value('lim-quota-'+d.ip)||'0';if(!/^\d+$/.test(r)||!/^\d+$/.test(q))return info('مقادیر باید عدد صحیح باشند.',true);saveLimit(d,r,q);},'np-small np-primary'),
    reserved?null:button('رزرو همین IP',()=>{selectedDevice=d;go('dhcp');},'np-small np-light'),
    limit?button('حذف محدودیت',()=>saveLimit(d,0,0),'np-small np-outline-danger'):null]),
   node('small','np-note','برای محدودیت، IP دستگاه خودکار رزرو می‌شود. سهمیه با reboot یا ویرایش صفر می‌شود. IPv6 دستگاه محدودشده مسدود می‌شود تا محدودیت دور زده نشود.')]):null
 ]);
}
function devices(){
 const map=new Map();
 for(const d of [...(stats.neighbors||[]),...(stats.reservations||[]),...(stats.leases||[])])map.set(d.ip,{...map.get(d.ip),...d});
 const usage=controlState.accounting?.devices||{},use=d=>(usage[d.ip]?.upload||0)+(usage[d.ip]?.download||0);
 const routes=controlState.device_routes||[],limits=controlState.limits||[],reserved=stats.reservations||[];
 const all=[...map.values()].sort((a,b)=>use(b)-use(a)||String(a.ip).localeCompare(String(b.ip),undefined,{numeric:true}));
 const total=all.reduce((n,d)=>n+use(d),0),maxUse=Math.max(0,...all.map(use));
 const chips=[['all','همه',all.length],['reserved','IP ثابت',all.filter(d=>reserved.some(x=>x.ip===d.ip)).length],['limited','محدودشده',all.filter(d=>limits.some(x=>x.ip===d.ip&&(x.rate||x.quota))).length],['routed','مسیر اختصاصی',all.filter(d=>routes.some(x=>x.ip===d.ip&&x.route!=='auto')).length]];
 const q=deviceQuery.trim().toLowerCase();
 const list=all.filter(d=>deviceFilter==='all'||(deviceFilter==='reserved'&&reserved.some(x=>x.ip===d.ip))||(deviceFilter==='limited'&&limits.some(x=>x.ip===d.ip&&(x.rate||x.quota)))||(deviceFilter==='routed'&&routes.some(x=>x.ip===d.ip&&x.route!=='auto'))).filter(d=>!q||[d.name,d.ip,d.mac].some(x=>String(x||'').toLowerCase().includes(q)));
 const search=el('input',{type:'search',class:'np-search',placeholder:'جستجوی نام، IP یا MAC',value:deviceQuery,input:e=>{deviceQuery=e.target.value;const pos=e.target.selectionStart;draw();const s=document.querySelector('#np-root .np-search');if(s){s.focus();s.setSelectionRange?.(pos,pos);}}},[]);
 return node('div','np-page',[
  node('div','np-hello',[node('div','',[node('h1','','دستگاه‌ها'),node('p','','مسیر اینترنت، محدودیت سرعت و مصرف هر دستگاه')]),button('↻ تازه‌سازی',()=>refresh(true),'np-small np-ghost')]),
  node('div','np-stat-row',[
   node('div','np-tile',[node('div','np-tile-k','دستگاه‌ها'),node('div','np-tile-v',[node('b','',String(all.length))])]),
   node('div','np-tile',[node('div','np-tile-k','IP ثابت'),node('div','np-tile-v',[node('b','',String(reserved.length))])]),
   node('div','np-tile',[node('div','np-tile-k','مصرف ثبت‌شده'),node('div','np-tile-v',(([n,u])=>[node('b','',n),node('small','',u||'')])(fmtBytes(total).split(' ')))])]),
  node('section','np-panel',[
   node('div','np-device-tools',[search,node('div','np-chips',chips.map(([k,l,n])=>el('button',{type:'button',class:'np-chip'+(deviceFilter===k?' on':''),click:()=>{deviceFilter=k;draw();}},[l,node('span','',String(n))])))]),
   list.length?node('div','np-device-list',list.map(d=>deviceRow(d,maxUse))):node('div','np-empty',[node('p','',all.length?'دستگاهی با این فیلتر پیدا نشد.':'هنوز دستگاهی شناسایی نشده؛ کلاینت را به LAN یا پورت خروجی وصل کن.')]),
   node('small','np-note','«عمومی»: سایت‌های ایرانی مستقیم و بقیه از VPN. «VPN»: همه ترافیک از VPN و با قطع تونل مسدود. «مستقیم»: همیشه از WAN، حتی وقتی VPN قطع است. مصرف از زمان روشن شدن روتر شمرده می‌شود.')])
 ]);
}
/* DHCP and fixed IPs (0.15): a map of the LAN range, the pool settings, and reservations next to live devices. */
let dhcpDraft=null,resForm=null,dhcpBusy=false;
const leasePresets=[['1h','۱ ساعت'],['12h','۱۲ ساعت'],['1d','۱ روز'],['7d','۷ روز']];
function lanPrefix(){const p=String(stats.lan_ip||'').split('.');return p.length===4?p.slice(0,3).join('.')+'.':'';}
function macEq(a,b){return String(a||'').toLowerCase()===String(b||'').toLowerCase();}
function freeIp(){
 const pre=lanPrefix(),d=stats.dhcp||{},used=new Set([...(stats.reservations||[]),...(stats.leases||[]),...(stats.neighbors||[])].map(x=>x.ip));used.add(stats.lan_ip);
 const start=Number(d.start)||100,end=start+(Number(d.limit)||150)-1;
 for(let i=2;i<255;i++){if(i>=start&&i<=end)continue;if(!used.has(pre+i))return pre+i;}
 return '';
}
function openReserve(dev){
 const name=String(dev?.name&&dev.name!=='بدون نام'?dev.name:'').replace(/[^A-Za-z0-9_-]/g,'-').replace(/^-+|-+$/g,'').slice(0,40);
 resForm={name,mac:dev?.mac||'',ip:dev?.ip||freeIp()};draw();
 setTimeout(()=>{const f=document.querySelector('.np-res-form input');if(f)f.focus();},50);
}
function resSave(){
 const f=resForm,pre=lanPrefix();
 if(!/^[A-Za-z0-9_-]{1,40}$/.test(f.name))return info('نام دستگاه فقط حروف انگلیسی، عدد، - و _ (بدون فاصله).',true);
 if(!/^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$/.test(f.mac.trim()))return info('MAC باید شبیه AA:BB:CC:DD:EE:FF باشد.',true);
 const last=Number(f.ip.slice(pre.length));
 if(!pre||!f.ip.startsWith(pre)||!(last>=2&&last<=254)||f.ip===stats.lan_ip)return info('IP باید در شبکه '+pre+'x باشد (۲ تا ۲۵۴) و با IP روتر یکی نباشد.',true);
 const clash=(stats.reservations||[]).find(r=>r.ip===f.ip&&!macEq(r.mac,f.mac));
 if(clash)return info('این IP قبلاً برای «'+clash.name+'» رزرو شده است.',true);
 execute(plus.reserve,[f.mac.trim(),f.ip,f.name],()=>{resForm=null;selectedDevice=null;});
}
function dhcpMap(start,end,res,leases){
 const pre=lanPrefix(),router=Number(String(stats.lan_ip||'').split('.')[3])||1,pct=n=>((n-1)/253*100).toFixed(2)+'%';
 const tick=(n,cls,title)=>el('i',{'class':cls,style:'left:'+pct(n),title},'');
 return node('div','np-dhcp-map',[
  el('div',{'class':'np-dhcp-bar',dir:'ltr'},[
   el('span',{'class':'np-dhcp-pool',style:'left:'+pct(start)+';width:calc('+pct(end)+' - '+pct(start)+' + 3px)'},''),
   ...leases.map(l=>tick(Number(l.ip.split('.')[3]),'np-dhcp-tick lease',l.name+' · '+l.ip)),
   ...res.map(r=>tick(Number(r.ip.split('.')[3]),'np-dhcp-tick res',r.name+' · '+r.ip)),
   tick(router,'np-dhcp-tick router','روتر · '+stats.lan_ip)]),
  el('div',{'class':'np-dhcp-scale',dir:'ltr'},[el('span',{style:'left:0'},pre+'1'),el('span',{style:'right:0'},pre+'254')]),
  node('div','np-dhcp-legend',[node('span','router','روتر'),node('span','pool','بازه خودکار: '+faNum(start)+' تا '+faNum(end)),node('span','lease','دستگاه متصل'),node('span','res','IP ثابت')])
 ]);
}
function dhcp(){
 const d=stats.dhcp||{},res=stats.reservations||[],leases=stats.leases||[],online=new Set([...leases,...(stats.neighbors||[])].map(x=>String(x.mac).toLowerCase()));
 const is24=(stats.lan_mask||'255.255.255.0')==='255.255.255.0',pre=lanPrefix();
 if(selectedDevice&&!resForm){openReserve(selectedDevice);selectedDevice=null;}
 if(!dhcpDraft)dhcpDraft={start:Number(d.start)||100,end:(Number(d.start)||100)+(Number(d.limit)||150)-1,lease:d.leasetime||'12h'};
 const g=dhcpDraft,poolSize=Math.max(0,g.end-g.start+1),inPool=leases.filter(l=>{const n=Number(l.ip.split('.')[3]);return n>=g.start&&n<=g.end;}).length;
 const unreserved=leases.filter(l=>!res.some(r=>macEq(r.mac,l.mac)));
 const curEnd=(Number(d.start)||100)+(Number(d.limit)||150)-1,dirty=g.start!==(Number(d.start)||100)||g.end!==curEnd||g.lease!==(d.leasetime||'12h');
 const numIn=(key,min,max)=>el('input',{'class':'np-input',type:'number',dir:'ltr',min,max,value:g[key],input:e=>{g[key]=Number(e.target.value)||0;}});
 return node('div','np-page',[
  heading('DHCP و IP ثابت','IP دادن خودکار به دستگاه‌ها و ثابت کردن IP دستگاه‌های مهم',button('↻ تازه‌سازی',()=>refresh(true),'np-light')),
  d.ignore?hint('سرور DHCP روی LAN خاموش است؛ دستگاه‌های جدید IP خودکار نمی‌گیرند.','warn'):null,
  node('section','np-set-card np-dhcp-top',[
   node('div','np-dhcp-stats',[
    node('div','',[node('small','','شبکه داخلی'),el('b',{dir:'ltr'},(pre||'—')+'0/24')]),
    node('div','',[node('small','','IP روتر'),el('b',{dir:'ltr'},stats.lan_ip||'—')]),
    node('div','',[node('small','','دستگاه‌های متصل'),node('b','',faNum(leases.length))]),
    node('div','',[node('small','','IP ثابت'),node('b','',faNum(res.length))]),
    node('div','',[node('small','','جای خالی در بازه'),node('b','',faNum(Math.max(0,poolSize-inPool)))])]),
   is24?dhcpMap(g.start,g.end,res,leases):null
  ]),
  node('div','np-set-two',[
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','🔄'),node('div','',[node('h3','','IP خودکار (DHCP)'),node('p','','بازه‌ای که روتر از آن به دستگاه‌های جدید IP می‌دهد.')])]),
    is24?node('div','',[
     node('div','np-dhcp-range',[
      node('label','np-set-field',[node('span','','از'),node('div','np-dhcp-ip',[el('em',{dir:'ltr'},pre),numIn('start',2,254)])]),
      node('label','np-set-field',[node('span','','تا'),node('div','np-dhcp-ip',[el('em',{dir:'ltr'},pre),numIn('end',2,254)])])]),
     node('div','np-set-label','مدت اعتبار IP'),
     node('div','np-chips',[...leasePresets.map(([v,l])=>el('button',{type:'button','class':'np-chip'+(g.lease===v?' on':''),click:()=>{g.lease=v;draw();}},l)),
      leasePresets.some(x=>x[0]===g.lease)?null:el('span',{'class':'np-chip on',dir:'ltr'},g.lease)]),
     node('small','np-dhcp-help','کوتاه‌تر برای مهمان‌های زیاد؛ بلندتر برای شبکه خانگی ثابت.'),
     node('div','np-set-actions',[
      el('button',{type:'button','class':'np-button np-primary',disabled:dhcpBusy,click:()=>{
       const r=Number(String(stats.lan_ip).split('.')[3]);
       if(!(g.start>=2&&g.end<=254&&g.end>=g.start))return info('بازه باید بین ۲ و ۲۵۴ باشد و «تا» از «از» کمتر نباشد.',true);
       if(r>=g.start&&r<=g.end)return info('IP روتر ('+stats.lan_ip+') نباید داخل بازه باشد.',true);
       execute(plus.dhcp_save,[g.start,g.end-g.start+1,g.lease],()=>{dhcpDraft=null;});}},'ذخیره'),
      dirty?button('انصراف',()=>{dhcpDraft=null;draw();},'np-light'):null])
    ]):hint('شبکه داخلی /24 نیست؛ بازه DHCP را از LuCI پیشرفته تنظیم کن.','warn')
   ]),
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','📌'),node('div','',[node('h3','','ثابت کردن IP'),node('p','','دستگاهی که IP ثابت دارد همیشه همان آدرس را می‌گیرد؛ برای پرینتر، NAS، دوربین و پورت‌فوروارد.')])]),
    resForm?node('div','np-res-form',[
     unreserved.length?node('label','np-set-field',[node('span','','انتخاب از دستگاه‌های متصل'),el('select',{'class':'np-input',change:e=>{const x=leases.find(l=>l.mac===e.target.value);if(x)openReserve(x);}},[el('option',{value:''},'— دستگاه را انتخاب کن —'),...unreserved.map(l=>el('option',{value:l.mac,selected:macEq(l.mac,resForm.mac)},(l.name||'بدون نام')+' · '+l.ip))])]):null,
     node('div','np-wan-form',[
      node('label','np-set-field',[node('span','','نام (انگلیسی)'),el('input',{'class':'np-input',dir:'ltr',placeholder:'Printer',value:resForm.name,input:e=>{resForm.name=e.target.value;}})]),
      node('label','np-set-field',[node('span','','MAC'),el('input',{'class':'np-input',dir:'ltr',placeholder:'AA:BB:CC:DD:EE:FF',value:resForm.mac,input:e=>{resForm.mac=e.target.value;}})]),
      node('label','np-set-field',[node('span','','IP ثابت'),el('input',{'class':'np-input',dir:'ltr',placeholder:pre+'20',value:resForm.ip,input:e=>{resForm.ip=e.target.value;}})])]),
     node('small','np-dhcp-help','دستگاه بعد از قطع و وصل Wi-Fi یا کابل، IP جدید را می‌گیرد.'),
     node('div','np-set-actions',[button('ثبت IP ثابت',resSave,'np-primary'),button('انصراف',()=>{resForm=null;draw();},'np-light')])
    ]):button('＋ IP ثابت جدید',()=>openReserve(null),'np-primary'),
    unreserved.length&&!resForm?node('div','np-res-suggest',[node('div','np-set-label','دستگاه‌های متصل بدون IP ثابت'),
     ...unreserved.slice(0,6).map(l=>node('div','np-res-row',[node('span','np-res-dot on',''),node('div','',[node('strong','',l.name||'بدون نام'),el('small',{dir:'ltr'},l.ip+' · '+l.mac)]),button('ثابت کن',()=>openReserve(l),'np-small np-light')]))]):null
   ])
  ]),
  node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','📋'),node('div','',[node('h3','','IPهای ثابت'),node('p','',res.length?faNum(res.length)+' دستگاه':'هنوز IP ثابتی ثبت نشده است.')])]),
   res.length?node('div','np-res-list',res.slice().sort((a,b)=>Number(a.ip.split('.')[3])-Number(b.ip.split('.')[3])).map(r=>{const on=online.has(String(r.mac).toLowerCase());
    return node('div','np-res-row',[node('span','np-res-dot'+(on?' on':''),''),
     node('div','',[node('strong','',r.name),node('small','',on?'متصل':'خاموش یا دور از شبکه')]),
     el('b',{'class':'np-res-ip',dir:'ltr'},r.ip),el('small',{'class':'np-res-mac',dir:'ltr'},r.mac),
     node('div','np-res-actions',[el('button',{type:'button','class':'np-icon-btn',title:'ویرایش',click:()=>{resForm={name:r.name,mac:r.mac,ip:r.ip};draw();window.scrollTo&&window.scrollTo(0,0);}},'✎'),
      el('button',{type:'button','class':'np-icon-btn danger',title:'حذف',click:()=>{if(confirm('IP ثابت «'+r.name+'» حذف شود؟ دستگاه از این به بعد IP خودکار می‌گیرد.'))execute(plus.unreserve,[r.mac]);}},'🗑')])]);})):
    node('div','np-wan-note','از فهرست «دستگاه‌های متصل» بالا روی «ثابت کن» بزن، یا یک IP ثابت جدید بساز.')
  ])
 ]);
}
function parseWireguard(s) {
 let section='',f={};
 for(let ln of s.replace(/\r/g,'').split('\n')){
   let line=ln.split('#')[0].trim();if(!line||line.startsWith(';'))continue;
   if(line.startsWith('[')&&line.endsWith(']')){section=line.slice(1,-1).toLowerCase();continue;}
   let ix=line.indexOf('=');if(ix<0)continue;
   let k=line.slice(0,ix).trim().toLowerCase(),v=line.slice(ix+1).trim();f[section+'.'+k]=v;
 }
 if(['interface.jc','interface.jmin','interface.h1','interface.h2','interface.h3','interface.h4','peer.s1','peer.s2'].some(k=>f[k]))throw Error('این فایل AmneziaWG است؛ آن را از کارت AmneziaWG وارد کن.');

 const ep=f['peer.endpoint']||'',pos=ep.lastIndexOf(':');
 if(pos<1)throw Error('Endpoint:Port در فایل پیدا نشد.');
 if(!f['interface.privatekey']||!f['interface.address']||!f['peer.publickey'])throw Error('PrivateKey، Address یا PublicKey در فایل نیست.');
 if(ep.startsWith('['))throw Error('Endpoint با IPv6 فعلاً در فرم فعلی پشتیبانی نمی‌شود.');
 return {preshared_key:f['peer.presharedkey']||'',private_key:f['interface.privatekey'],public_key:f['peer.publickey'],address:f['interface.address'].split(',')[0].trim(),endpoint:ep.slice(0,pos),port:ep.slice(pos+1),dns:f['interface.dns']||''};
}
function importBasicProxyLink(link){
 const text=String(link||'').trim();let result={};
 if(text.startsWith('vless://')||text.startsWith('trojan://')){
  const url=new URL(text);const qs=url.searchParams;
  if(qs.get('type')&&!['tcp','ws','grpc','httpupgrade',''].includes(qs.get('type')))throw Error('Transport پشتیبانی نمی‌شود.');

  result={kind:url.protocol==='vless:'?'vless':'trojan',server:url.hostname,port:url.port,secret:decodeURIComponent(url.username),sni:qs.get('sni')||url.hostname,transport:qs.get('type')||'tcp',security:qs.get('security')||'none',path:qs.get('path')||'/',host:qs.get('host')||'',service_name:qs.get('serviceName')||'',reality_key:qs.get('pbk')||'',short_id:qs.get('sid')||'',flow:qs.get('flow')||''};
 }else if(text.startsWith('vmess://')){
  let raw=text.slice(8).split('#')[0];
  let json=JSON.parse(atob(raw.replace(/-/g,'+').replace(/_/g,'/')));
  if(json.net&&!['tcp','ws','grpc','httpupgrade'].includes(json.net))throw Error('Transport پشتیبانی نمی‌شود.');
  result={kind:'vmess',server:json.add,port:String(json.port||''),secret:json.id,sni:json.sni||json.host||json.add,transport:json.net||'tcp',security:json.tls==='tls'?'tls':'none',path:json.path||'/',host:json.host||'',service_name:json.path||''};
 }else if(text.startsWith('ss://')){
  let raw=text.slice(5).split('#')[0];
  let main=raw.split('?')[0];
  let at=main.lastIndexOf('@');
  if(at<0)throw Error('این قالب Shadowsocks برای فرم فعلی پشتیبانی نمی‌شود.');
  let credential=main.slice(0,at);let destination=main.slice(at+1);
  let decoded=credential.includes(':')?decodeURIComponent(credential):atob(credential.replace(/-/g,'+').replace(/_/g,'/'));
  let sep=decoded.indexOf(':');if(sep<1)throw Error('روش رمزنگاری در لینک یافت نشد');
  let u=new URL('http://'+destination);
  result={kind:'shadowsocks',server:u.hostname,port:u.port,secret:decoded.slice(sep+1),method:decoded.slice(0,sep),sni:'',security:'none',transport:'tcp'};
 }else throw Error('فعلاً فقط لینک‌های ساده vless://، vmess://، trojan:// و ss:// پذیرفته می‌شوند.');
 if(!/^[A-Za-z0-9.:-]{1,253}$/.test(result.server||''))throw Error('Hostname معتبر نیست');
 if(!/^\d{1,5}$/.test(result.port||'')||Number(result.port)<1||Number(result.port)>65535)throw Error('پورت نامعتبر');
 for(let [k,id] of Object.entries({kind:'px-kind',server:'px-server',port:'px-port',secret:'px-secret',sni:'px-sni',method:'px-method',transport:'px-transport',security:'px-security',path:'px-path',host:'px-host',service_name:'px-service_name',reality_key:'px-reality_key',short_id:'px-short_id',flow:'px-flow'})){
  let el=$(id);if(el&&result[k]!=null)setField(id,result[k]);
 }
 return result.kind;
}
/* 0.15 auto-best: pick the best subscription server on a schedule. */
let abDraft=null,abEdit=false;
const abIntervals=[[10,'۱۰ دقیقه'],[15,'۱۵ دقیقه'],[30,'۳۰ دقیقه'],[60,'۱ ساعت'],[180,'۳ ساعت'],[360,'۶ ساعت'],[720,'۱۲ ساعت'],[1440,'۲۴ ساعت']];
const abMargins=[[300,'محتاط','فقط اگر خیلی سریع‌تر بود'],[150,'متعادل','پیشنهادی'],[50,'حساس','حتی با کمی بهتر بودن']];
const abRefresh=[[0,'خاموش'],[6,'هر ۶ ساعت'],[12,'هر ۱۲ ساعت'],[24,'روزانه']];
function abSaved(){const a=controlState.autobest||{};return {enabled:!!a.enabled,interval:a.interval||60,group:a.group||'all',margin:a.margin??150,timeout:a.timeout||5,refresh_hours:a.refresh_hours||0,on_failure:a.on_failure!==false};}
function abKey(d){return JSON.stringify([d.enabled,d.interval,d.group,d.margin,d.timeout,d.refresh_hours,d.on_failure]);}
function abSave(d){execute(manager.autobest_save,[d.enabled,d.interval,d.group,d.margin,d.timeout,d.refresh_hours,d.on_failure],()=>{abDraft=null;abEdit=false;});}
function abName(id){const p=(controlState.profiles||[]).find(x=>x.id===id);return p?((profileFlag(p.name)?profileFlag(p.name)+' ':'')+plainName(p.name)):'سرور حذف‌شده';}
function abLabel(m){return (abIntervals.find(x=>x[0]===m)||[0,faNum(m)+' دقیقه'])[1];}
function abEntry(h){
 const ms=v=>v?el('span',{dir:'ltr',class:'np-num'},faNum(v)+' ms'):'';
 const tone={switch:'good',kept:'',idle:'',none:'bad',failover:'warn',other:'',error:'bad',switch_failed:'bad'}[h.action]||'';
 const chip={switch:'عوض شد',kept:'ماند',idle:'فقط سنجش',none:'سالمی نبود',failover:'Failover روشن',other:'VPN دیگر',error:'ناموفق',switch_failed:'اتصال نشد'}[h.action]||h.action;
 const text=h.action==='switch'?[h.active?['از ',el('bdi',{},abName(h.active)),h.active_ok?[' (',ms(h.active_ms),')']:' (قطع شده)',' به ']:'به ',node('b','',el('bdi',{},abName(h.best))),' ',ms(h.best_ms)]
  :h.action==='kept'?[node('b','',el('bdi',{},abName(h.active))),h.active===h.best?' همچنان سریع‌ترین است':' به‌اندازه کافی خوب است',h.active_ms?[' · ',ms(h.active_ms)]:'']
  :h.action==='idle'?['VPN خاموش است؛ سریع‌ترین: ',node('b','',el('bdi',{},abName(h.best))),' ',ms(h.best_ms)]
  :h.action==='none'?['هیچ سروری در سنجش جواب نداد؛ اتصال فعلی دست نخورد.']
  :h.action==='failover'?['Failover روشن است؛ فقط سنجیده شد.']
  :h.action==='other'?['VPN فعلی از نوع دیگری است؛ عوض نشد.']
  :h.action==='switch_failed'?['اتصال به ',node('b','',el('bdi',{},abName(h.best))),' انجام نشد.']:['سنجش کامل نشد.'];
 const why=h.reason==='down'?'سرور قطع شد':h.reason==='manual'?'دستی':'';
 return node('li','np-ab-item '+tone,[node('span','np-ab-dot',''),node('div','np-ab-text',[node('span','',text),node('small','',[ago(Date.now()/1000-h.time),h.tested?' · '+faNum(h.passed||0)+' سالم از '+faNum(h.tested):null,why?' · '+why:null])]),node('span','np-ab-chip '+tone,chip)]);
}
function autobestCard(){
 const a=controlState.autobest||{},saved=abSaved(),d=abDraft||saved,dirty=abDraft&&abKey(abDraft)!==abKey(saved),hist=a.history||[];
 const groups=controlState.subscriptions?.groups||[],set=(k,v)=>{abDraft={...d,[k]:v};draw();};
 const seg=(items,cur,k)=>node('div','np-seg np-ab-seg',items.map(([v,l])=>el('button',{type:'button','class':'np-seg-item'+(cur===v?' on':''),click:()=>set(k,v)},l)));
 const xray=controlState.subscriptions?.xray_installed!==false;
 const last=hist[0],next=a.next?Math.max(0,a.next-Date.now()/1000):null;
 const sub=!saved.enabled?'در فاصله‌ای که تعیین می‌کنی همه سرورها را می‌سنجد و به سریع‌ترین وصل می‌شود'
  :a.running?'در حال سنجش سرورها…':'هر '+abLabel(saved.interval)+(next!=null?' · بررسی بعدی '+(next<60?'تا یک دقیقه دیگر':ago(next).replace('پیش','دیگر')):'');
 return node('section','np-panel np-ab'+(saved.enabled?' on':''),[
  node('div','np-ab-head',[
   node('span','np-ab-ico','⚡'),
   node('div','np-ab-title',[node('h3','','انتخاب خودکار بهترین سرور'),node('small','',sub)]),
   el('label',{class:'np-toggle-row np-ab-switch'},[el('input',{type:'checkbox',checked:d.enabled,disabled:!xray,'aria-label':'انتخاب خودکار',change:e=>set('enabled',e.target.checked)}),node('span','np-toggle-track',[])])]),
  !xray?hint('برای این قابلیت موتور Xray باید نصب باشد.','warn'):null,
  saved.enabled&&last?node('div','np-ab-now',[
   node('div','',[node('small','','سرور انتخاب‌شده'),node('strong','',abName(last.action==='switch'?last.best:(last.active||last.best)))]),
   node('div','',[node('small','','آخرین بررسی'),node('strong','',ago(Date.now()/1000-last.time))]),
   node('div','',[node('small','','سرورهای سالم'),node('strong','',faNum(last.passed||0)+' از '+faNum(last.tested||0))])]):null,
  saved.enabled&&d.enabled&&!abEdit&&!dirty?node('div','np-ab-summary',[
   node('div','np-ab-tags',[['⏱','هر '+abLabel(saved.interval)],['🎯',saved.group==='all'?'همه سرورها':saved.group==='manual'?'لینک‌های تکی':((groups.find(g=>g.id===saved.group)||{}).name||'یک اشتراک')],['⚖',(abMargins.find(m=>m[0]===saved.margin)||abMargins[1])[1]],saved.on_failure?['⚡','قطعی ← تعویض فوری']:null,saved.refresh_hours?['⟳','اشتراک '+(abRefresh.find(r=>r[0]===saved.refresh_hours)||[0,''])[1]]:null].filter(Boolean).map(([i,t])=>node('span','np-ab-tag',[node('i','',i),t]))),
   button('✎ تغییر تنظیمات',()=>{abEdit=true;draw();},'np-small np-ghost')]):null,
  d.enabled&&(abEdit||dirty||!saved.enabled)?node('div','np-ab-form',[
   node('div','np-ab-field',[node('label','','هر چند وقت بررسی شود؟'),node('div','np-chips',abIntervals.map(([v,l])=>el('button',{type:'button',class:'np-chip'+(d.interval===v?' on':''),click:()=>set('interval',v)},l)))]),
   groups.length?node('div','np-ab-field',[node('label','','از بین کدام سرورها؟'),seg([['all','همه'],...groups.map(g=>[g.id,g.name])],d.group,'group')]):null,
   node('div','np-ab-field',[node('label','','چه وقت عوض شود؟'),node('div','np-ab-margin',abMargins.map(([v,l,s])=>el('button',{type:'button',class:'np-pref'+(d.margin===v?' on':''),click:()=>set('margin',v)},[node('b','',l),node('small','',s)])))]),
   toggle('اگر سرور فعلی قطع شد، فوراً عوض شود','ab-failure',d.on_failure,v=>set('on_failure',v)),
   groups.length?node('div','np-ab-field',[node('label','','دریافت دوباره کانفیگ‌های اشتراک'),seg(abRefresh,d.refresh_hours,'refresh_hours')]):null,
   el('details',{'class':'np-set-more'},[el('summary',{},'تنظیمات پیشرفته'),
    node('div','np-ab-field',[node('label','','مهلت هر سرور در سنجش'),seg([[3,'۳ ثانیه'],[5,'۵ ثانیه'],[8,'۸ ثانیه'],[12,'۱۲ ثانیه']],d.timeout,'timeout')]),
    node('small','np-note','هر سرور دو بار با اتصال HTTPS واقعی و یک موتور جدا سنجیده می‌شود؛ اتصال فعلی در این مدت دست نمی‌خورد. اگر VPN را خاموش کرده باشی، فقط سنجش انجام می‌شود و چیزی وصل نمی‌شود. اگر دستی به سرور کندتری وصل شوی، در بررسی بعدی ممکن است عوض شود. فقط سرورهای Xray (لینک و اشتراک) سنجیده می‌شوند؛ WireGuard، OpenVPN و بقیه دست نمی‌خورند.')])]):null,
  d.enabled&&!saved.enabled&&controlState.failover?.enabled?hint('با روشن کردن این قابلیت، Failover خاموش می‌شود؛ این دو با هم کار نمی‌کنند.','warn'):null,
  node('div','np-ab-actions',[
   dirty?button(d.enabled&&!saved.enabled?'روشن کردن':'ذخیره تغییرات',()=>abSave(d),'np-primary'):null,
   dirty||abEdit?button('انصراف',()=>{abDraft=null;abEdit=false;draw();},'np-ghost'):null,
   saved.enabled&&!dirty?button(a.running?'در حال سنجش…':'⟳ سنجش و انتخاب الان',()=>execute(manager.autobest_run,[]),'np-light'+(a.running?' disabled':'')):null]),
  hist.length?el('details',{'class':'np-ab-history',open:saved.enabled},[el('summary',{},'تاریخچه ('+faNum(hist.length)+')'),node('ul','np-ab-list',hist.slice(0,8).map(abEntry))]):null
 ]);
}
function subscriptionPanel(){
 const sub=controlState.subscriptions||{},groups=sub.groups||[],job=sub.test||{},results=sub.results||{};
 const all=(controlState.profiles||[]).filter(p=>!p.obsolete),timeout=()=>Number(value('sub-timeout')||5);
 const rank=p=>{const r=results[p.id];return r?(r.passed?Number(r.ms)||0:1e9):5e8;};
 const renderGroup=g=>{
  const list=all.filter(p=>(p.subscription||'manual')===g.id).sort((a,b)=>rank(a)-rank(b)),showAll=subscriptionExpanded[g.id]===true;
  const running=job.group===g.id&&job.status==='running',loading=['loading','queued'].includes(g.status);
  const ok=list.filter(p=>results[p.id]?.passed).length,tested=list.filter(p=>results[p.id]).length;
  const icon=(glyph,label,fn,cls='')=>el('button',{type:'button',class:'np-icon-btn '+cls,title:label,'aria-label':label+' '+g.name,click:fn},glyph);
  const meta=[list.length+' کانفیگ',tested?ok+' سالم از '+tested+' سنجیده‌شده':'هنوز سنجیده نشده',g.updated?'به‌روزرسانی '+ago(Date.now()/1000-g.updated):null].filter(Boolean).join(' · ');
  let status=null;
  if(job.group===g.id&&!running&&job.status)status=job.status==='done'?(job.best?hint('سنجش تمام شد؛ سریع‌ترین: '+plainName(all.find(p=>p.id===job.best)?.name||job.best)):hint('هیچ کانفیگ سالمی پیدا نشد؛ اتصال فعلی دست نخورد.','warn')):hint('سنجش کامل نشد؛ دوباره امتحان کن.','warn');
  return node('section','np-panel np-subgroup',[
   node('div','np-panel-head',[
    node('div','np-subgroup-title',[node('span','np-type-ico','🔗'),node('div','',[node('h3','',g.name),node('small','',meta)])]),
    node('div','np-inline',[
     g.id!=='manual'?icon('⟳','دریافت دوباره کانفیگ‌ها',()=>execute(manager.subscription_refresh,[g.id])):null,
     g.id!=='manual'?icon('🗑','حذف اشتراک',()=>{if(confirm('اشتراک «'+g.name+'» و کانفیگ‌های غیرفعال آن حذف شوند؟'))execute(manager.subscription_delete,[g.id]);},'danger'):null,
     button('سنجش همه',()=>execute(manager.subscription_test,[g.id,false,timeout()]),'np-small np-light'),
     button('اتصال به سریع‌ترین',()=>execute(manager.subscription_test,[g.id,true,timeout()]),'np-small np-primary')])]),
   g.error?hint(g.error,'warn'):null,
   loading?node('div','np-progress indeterminate',[node('i','',''),node('small','','در حال دریافت و بررسی کانفیگ‌ها…')]):null,
   running?node('div','np-progress',[el('i',{style:'width:'+Math.round(100*(job.completed||0)/Math.max(1,job.total||1))+'%'},[]),node('small','','در حال سنجش: '+(job.completed||0)+' از '+(job.total||0))]):null,
   status,
   list.length?node('div','np-server-list',(showAll?list:list.slice(0,8)).map(serverRow)):(!loading?node('p','np-note','هنوز کانفیگی دریافت نشده است.'):null),
   list.length>8?button(showAll?'نمایش کمتر':'نمایش همه ('+list.length+')',()=>{subscriptionExpanded[g.id]=!showAll;draw();},'np-small np-ghost np-more-btn'):null
  ]);
 };
 const manual=all.some(p=>!p.subscription&&p.engine==='xray');
 return node('div','np-subscriptions',[
  autobestCard(),
  node('section','np-panel',[
   node('div','np-panel-head',[node('div','',[node('h3','','افزودن اشتراک'),node('small','','لینک HTTPS اشتراک را بچسبان؛ کانفیگ‌ها خودکار دریافت می‌شوند')])]),
   node('div','np-sub-add',[field('نام','sub-name','اشتراک من'),field('لینک اشتراک','sub-url','https://…','password'),button('افزودن',()=>execute(manager.subscription_add,[value('sub-name'),value('sub-url')],()=>{setField('sub-url','');}),'np-primary')]),
   el('details',{'class':'np-more'},[el('summary',{},'تنظیمات سنجش'),
    field('مهلت هر کانفیگ در سنجش؛ ثانیه','sub-timeout','5','number',formDrafts[formKey('sub-timeout')]||'5'),
    node('small','np-note','سنجش با یک موتور جدا، اتصال HTTPS واقعی هر کانفیگ را امتحان می‌کند و اتصال فعلی را تا پایان دست نمی‌زند. عدد نمایش‌داده‌شده زمان برقراری اتصال و دریافت HTTPS است. «اتصال به سریع‌ترین» Failover دستی قبلی را متوقف می‌کند.')]),
   node('small','np-note','لینک و کلیدها در فایل خصوصی روتر ذخیره می‌شوند و در فهرست نمایش داده نمی‌شوند.')]),
  groups.length||manual?null:node('section','np-panel',node('div','np-empty',[node('p','','هنوز اشتراکی اضافه نشده. بعد از افزودن، کانفیگ‌ها اینجا گروه‌بندی و بر اساس سرعت مرتب می‌شوند.')])),
  ...groups.map(renderGroup),
  manual?renderGroup({id:'manual',name:'لینک‌های تکی'}):null
 ]);
}
function saveFailover(enabled){execute(manager.profile_failover,[enabled,value('fo-primary'),value('fo-backup'),Number(value('fo-failures')),Number(value('fo-interval')),Number(value('fo-timeout')),Number(value('fo-recovery')),value('fo-return'),value('fo-method'),value('fo-target')]);}
/* 0.15 VPN center: tabs instead of one long page. Element ids are unchanged. */
const vpnTabs=[['servers','سرورها'],['add','افزودن سرور'],['subs','اشتراک‌ها'],['failover','Failover'],['tools','ابزارها']];
const addTypes=[
 ['singbox','لینک یا Xray','VLESS · VMess · Trojan · Shadowsocks','🔗'],
 ['wireguard','WireGuard','فایل ‎.conf یا ورود دستی','W'],
 ['openvpn','OpenVPN','فایل ‎.ovpn','O'],
 ['awg','AmneziaWG','فایل ‎.conf','A'],
 ['openconnect','OpenConnect','AnyConnect / ocserv','C'],
 ['l2tp','L2TP','سرور، نام کاربری و رمز','L'],
 ['pptp','PPTP','قدیمی و ناامن؛ فقط در صورت نیاز','P']];
let vpnTab='servers',serverFilter='mine',profileTests={},profileTesting='';
function goVpn(tab){vpnTab=tab;go('vpn');}
function openProfiles(key){if(key)currentProtocol=key;goVpn('servers');}
function vpnStrip(){
 const t=controlState.tunnel||{},mode=t.mode||sys.mode||'off',active=!['off','blocked'].includes(mode),healthy=active&&t.health_ok;
 const state=healthy?'good':active?'wait':mode==='blocked'?'blocked':'off';
 return node('section','np-vstrip '+state,[
  node('span','np-vstrip-dot',''),
  node('div','np-vstrip-main',[node('strong','',active?plainName(t.name||'VPN'):modeNames[mode]),
   node('small','',healthy?[modeNames[mode]||t.protocol,t.handshake_age!=null?'Handshake '+ago(t.handshake_age):'آزمون HTTPS موفق'].join(' · '):active?'اتصال هنوز تأیید نشده':mode==='blocked'?'ترافیک خارجی تا اتصال دوباره مسدود است':'هیچ سروری وصل نیست')]),
  active?node('div','np-vstrip-stats',[node('span','',['↓ ',node('b','np-num',fmtBytes(t.rx||0))]),node('span','',['↑ ',node('b','np-num',fmtBytes(t.tx||0))])]):null,
  controlState.autobest?.enabled?el('button',{type:'button',class:'np-ab-badge',title:'انتخاب خودکار بهترین سرور روشن است',click:()=>{vpnTab='subs';draw();}},'⚡ انتخاب خودکار'):null,
  active?button('قطع',()=>connectProfile(''),'np-small np-outline-danger'):null
 ]);
}
async function testProfile(p,active){
 if(p.mode!=='wireguard'&&!active)return info('برای تست این نوع پروفایل، اول آن را متصل کن.');
 profileTesting=p.id;draw();
 try{const r=await manager.diagnostic(p.id,'https','1.1.1.1');profileTests[p.id]={passed:!!r?.passed,output:r?.output||r?.message||''};}
 catch(e){profileTests[p.id]={passed:false,output:e.message};}
 finally{profileTesting='';draw();}
}
function serverRow(p){
 const t=controlState.tunnel||{},on=p.id===t.profile_id&&!['off','blocked'].includes(t.mode||'off'),flag=profileFlag(p.name);
 const r=profileTests[p.id]||(controlState.subscriptions?.results||{})[p.id];
 const lat=profileTesting===p.id?node('span','np-lat wait','در حال تست…'):r?el('span',{class:'np-lat'+(r.passed?'':' bad'),title:r.output||''},r.passed?(r.ms?r.ms+' ms':'موفق'):'ناموفق'):null;
 const icon=(glyph,label,fn,cls='')=>el('button',{type:'button',class:'np-icon-btn '+cls,title:label,'aria-label':label+' '+p.name,click:fn},glyph);
 return node('div','np-server'+(on?' on':''),[
  flag?node('span','np-server-flag',flag):node('span','np-server-flag np-server-badge',(p.protocol||p.mode||'?').slice(0,2).toUpperCase()),
  node('div','np-server-name',[node('strong','',plainName(p.name)),node('small','',[(modeNames[p.mode]||p.protocol),p.endpoint?' · ':null,p.endpoint?node('span','np-num',p.endpoint):null,on?(t.health_ok?' · متصل':' · در انتظار تأیید'):null])]),
  lat,
  node('div','np-server-tools',[
   icon('⟳','تست اتصال',()=>testProfile(p,on)),
   icon('✎','تغییر نام',()=>{const name=prompt('نام جدید پروفایل',p.name);if(name?.trim())execute(manager.profile_rename,[p.id,name.trim()]);}),
   icon('🗑','حذف',()=>{if(confirm('پروفایل '+p.name+' حذف شود؟'))execute(manager.profile_delete,[p.id]);},'danger')]),
  on?button('قطع',()=>connectProfile(''),'np-small np-server-btn on'):button('اتصال',()=>connectProfile(p.id),'np-small np-server-btn')
 ]);
}
function serversTab(){
 const all=(controlState.profiles||[]).filter(p=>!p.obsolete),active=controlState.tunnel?.profile_id;
 const mine=all.filter(p=>!p.subscription),fromSubs=all.filter(p=>p.subscription);
 const kinds=[...new Set(all.map(p=>p.mode))];
 const chips=[['mine','سرورهای من',mine.length],...(fromSubs.length?[['subs','از اشتراک‌ها',fromSubs.length]]:[]),...(kinds.length>1?kinds.map(k=>['mode:'+k,modeNames[k]||k,all.filter(p=>p.mode===k).length]):[])];
 if(!chips.some(c=>c[0]===serverFilter))serverFilter='mine';
 let list=serverFilter==='mine'?mine:serverFilter==='subs'?fromSubs:all.filter(p=>'mode:'+p.mode===serverFilter);
 if(serverFilter==='mine'&&active&&!list.some(p=>p.id===active)){const a=all.find(p=>p.id===active);if(a)list=[a,...list];}
 list=[...list].sort((a,b)=>(b.id===active)-(a.id===active));
 const section=node('section','np-panel',[
  node('div','np-panel-head',[node('div','',[node('h3','','سرورها'),node('small','',all.length?all.length+' پروفایل ذخیره‌شده؛ برای اتصال روی «اتصال» بزن':'هنوز سروری ذخیره نشده')]),button('＋ افزودن سرور',()=>{vpnTab='add';draw();},'np-small np-primary')]),
  all.length?node('div','np-chips',chips.map(([k,l,n])=>el('button',{type:'button',class:'np-chip'+(serverFilter===k?' on':''),click:()=>{serverFilter=k;draw();}},[l,node('span','',String(n))]))):null,
  list.length?node('div','np-server-list',list.slice(0,60).map(serverRow)):node('div','np-empty',[node('p','',all.length?'در این دسته سروری نیست.':'یک لینک، فایل WireGuard یا اشتراک اضافه کن.'),all.length?null:button('＋ افزودن اولین سرور',()=>{vpnTab='add';draw();},'np-primary')]),
  list.length>60?hint('فقط ۶۰ مورد اول نمایش داده شده؛ فهرست کامل اشتراک‌ها در تب «اشتراک‌ها» است.'):null
 ]);
 section.id='np-saved-profiles';return section;
}
function addTab(){
 if(currentProtocol==='shadowsocks')currentProtocol='singbox';
 let work=[];
 if(currentProtocol==='wireguard')work=[
  node('label','np-drop',[node('strong','','فایل ‎.conf را انتخاب کن'),node('small','','فیلدهای زیر خودکار پر می‌شوند'),el('input',{type:'file',accept:'.conf,.txt',change:async e=>{try{const f=e.target.files?.[0];if(!f)return;if(f.size>65536)throw Error('فایل حداکثر ۶۴KB');const wg=parseWireguard(await f.text());importedFileName(f);for(const key of ['private_key','public_key','address','endpoint','port','preshared_key'])if($('wg-'+key))setField('wg-'+key,wg[key]||'');}catch(err){info(err.message,true);}}})]),
  node('div','np-form-grid',[field('Private Key','wg-private_key','','password'),field('Server Public Key','wg-public_key'),field('Address','wg-address','10.0.0.2/32'),field('Server Host','wg-endpoint','vpn.example.com'),field('Port','wg-port','51820'),field('Preshared Key (اختیاری)','wg-preshared_key','','password')]),
  button('ذخیره WireGuard',()=>saveProfile('wireguard',Object.fromEntries(['private_key','public_key','address','endpoint','port','preshared_key'].map(k=>[k,value('wg-'+k)]))),'np-primary')];
 else if(currentProtocol==='openvpn')work=[
  node('label','np-drop',[node('strong','',ovpnFile?ovpnFile.name+' · '+fmtBytes(ovpnFile.size):'فایل ‎.ovpn را انتخاب کن'),el('small',{id:'ovpn-file-info'},ovpnFile?'برای عوض کردن دوباره انتخاب کن':'نام پروفایل از نام فایل پیشنهاد می‌شود'),
   el('input',{id:'ovpn-file',type:'file',accept:'.ovpn,.conf',change:async e=>{try{const f=e.target.files?.[0];if(!f)return;if(f.size>262144)throw Error('حداکثر حجم فایل ۲۵۶KB است.');ovpnFile={name:f.name,text:await f.text(),size:f.size};importedFileName(f);draw();}catch(err){ovpnFile=null;info(err.message,true);}}})]),
  node('div','np-form-grid',[field('نام کاربری (اگر لازم است)','ovpn-user'),field('رمز حساب (اگر لازم است)','ovpn-pass','','password')]),
  el('details',{'class':'np-more'},[el('summary',{},'گزینه‌های بیشتر: رمز کلید و فایل‌های همراه'),
   field('رمز کلید خصوصی؛ فقط برای کلید رمزگذاری‌شده','ovpn-keypass','','password'),
   hint('اگر کانفیگ به ca.crt، client.crt یا client.key ارجاع می‌دهد و داخل فایل نیستند، آن‌ها را هم انتخاب کن.'),
   el('input',{type:'file',multiple:true,accept:'.crt,.pem,.key,.txt,.auth',change:async e=>{try{let files={};for(const f of [...(e.target.files||[])]){if(f.size>262144)throw Error('هر فایل همراه حداکثر ۲۵۶KB');files[f.name]=await f.text();}ovpnFiles=files;info(Object.keys(files).length+' فایل همراه آماده شد.');}catch(err){info(err.message,true);}}})]),
  button('ذخیره OpenVPN',()=>{if(!ovpnFile)return info('ابتدا فایل OpenVPN را انتخاب کنید.',true);saveProfile('openvpn',{content:ovpnFile.text,files:ovpnFiles,username:value('ovpn-user'),password:value('ovpn-pass'),key_password:value('ovpn-keypass')});},'np-primary'),
  node('small','np-note','کانفیگ TAP و اسکریپت‌های اجرایی پذیرفته نمی‌شوند.')];
 else if(currentProtocol==='singbox')work=[
  el('div',{class:'np-field'},[node('span','','لینک را اینجا بچسبان'),el('textarea',{id:'px-link',rows:3,dir:'ltr',placeholder:'vless://…  vmess://…  trojan://…  ss://…',input:e=>{formDrafts[formKey('px-link')]=e.target.value;}},formDrafts[formKey('px-link')]||'')]),
  button('ذخیره لینک',()=>execute(manager.link_import,[value('profile-name'),value('px-link')]),'np-primary'),
  node('small','np-note','برای چند لینک یا لینک اشتراک (https://…) از تب «اشتراک‌ها» استفاده کن.'),
  el('details',{'class':'np-more'},[el('summary',{},'ورود دستی فیلدها'),
   button('پر کردن فرم از روی لینک',()=>{try{importBasicProxyLink(value('px-link'));info('لینک وارد فرم شد.');}catch(e){info(e.message,true);}},'np-small np-light'),
   node('div','np-form-grid',[
    select('پروتکل','px-kind',[['vless','VLESS'],['vmess','VMess'],['trojan','Trojan'],['shadowsocks','Shadowsocks / Outline']],'vless'),
    field('سرور','px-server'),field('پورت','px-port','443'),field('UUID / رمز','px-secret','','password'),field('SNI','px-sni'),
    select('TLS','px-security',[['tls','TLS'],['reality','Reality'],['none','بدون TLS']],'tls'),
    select('Transport','px-transport',[['tcp','TCP'],['ws','WebSocket'],['grpc','gRPC'],['httpupgrade','HTTP Upgrade']],'tcp'),field('Path','px-path','/'),field('Host','px-host'),field('gRPC service','px-service_name'),field('Reality Public Key','px-reality_key'),field('Reality Short ID','px-short_id'),field('Flow','px-flow','xtls-rprx-vision'),
    select('رمزنگاری SS','px-method',[['chacha20-ietf-poly1305','ChaCha20'],['aes-128-gcm','AES128'],['aes-256-gcm','AES256'],['2022-blake3-aes-128-gcm','2022 AES128'],['2022-blake3-aes-256-gcm','2022 AES256']],'chacha20-ietf-poly1305')]),
   button('ذخیره فیلدهای دستی',()=>saveProfile('proxy',{...Object.fromEntries(['kind','server','port','secret','sni','method','flow','reality_key','short_id','transport','path','host','service_name'].map(k=>[k,value('px-'+k)])),tls:value('px-security')!=='none'}),'np-light')])];
 else if(currentProtocol==='awg')work=[
  node('label','np-drop',[node('strong','',pendingFile?.name||'فایل ‎.conf را انتخاب کن'),node('small','','Hookهای اجرایی پذیرفته نمی‌شوند'),el('input',{type:'file',accept:'.conf',change:async e=>{let f=e.target.files?.[0];if(f&&f.size<=65536){pendingFile={text:await f.text(),name:f.name};importedFileName(f);draw();}}})]),
  button('ذخیره AmneziaWG',()=>pendingFile?saveProfile('awg',{content:pendingFile.text}):info('فایل انتخاب کنید.',true),'np-primary')];
 else work=[
  node('div','np-form-grid',[field('سرور','native-server','vpn.example.com:443'),field('نام کاربری','native-user'),field('رمز','native-pass','','password'),currentProtocol==='openconnect'?field('Pin گواهی (اختیاری)','native-cert','sha256:...'):null]),
  button('ذخیره پروفایل',()=>saveProfile(currentProtocol,{server:value('native-server'),username:value('native-user'),password:value('native-pass'),certificate:value('native-cert')}),'np-primary'),
  currentProtocol==='l2tp'?hint('این اتصال L2TP ساده است؛ برای L2TP/IPsec باید IPsec جداگانه تنظیم شود.'):null,
  currentProtocol==='pptp'?hint('PPTP رمزنگاری ضعیفی دارد؛ فقط اگر راه دیگری نیست استفاده کن.','warn'):null];
 const engine=currentProtocol==='shadowsocks'?'singbox':currentProtocol,missing=!(diagnostics.packages||{})[engine]&&['singbox','openvpn','openconnect','awg','l2tp','pptp'].includes(engine);
 return node('div','np-add',[
  node('div','np-type-grid',addTypes.map(([k,name,desc,glyph])=>el('button',{type:'button',class:'np-type'+(currentProtocol===k?' on':''),click:()=>{currentProtocol=k;draw();}},[node('span','np-type-ico',glyph),node('strong','',name),node('small','',desc)]))),
  el('section',{id:'np-vpn-workspace',class:'np-panel'},[
   node('div','np-panel-head',[node('div','',[node('h3','','افزودن '+(addTypes.find(x=>x[0]===currentProtocol)?.[1]||currentProtocol)),node('small','','بعد از ذخیره، سرور در تب «سرورها» اضافه می‌شود')])]),
   missing&&diagnostics.packages?node('div','np-hint warn',['موتور این نوع اتصال نصب نیست. ',button('نصب موتور',()=>execute(manager.install,[engine]),'np-small np-light')]):null,
   field('نام سرور','profile-name','مثلاً آلمان ۱'),...work])
 ]);
}
function failoverTab(){
 const fail=controlState.failover||{},opts=(controlState.profiles||[]).map(p=>[p.id,plainName(p.name)+' · '+(modeNames[p.mode]||p.mode)]);
 return node('section','np-panel',[
  node('div','np-panel-head',[node('div','',[node('h3','','Failover خودکار'),node('small','','اگر سرور اصلی قطع شود، پشتیبان خودکار وصل می‌شود')]),node('span','np-pill '+(fail.enabled?'good':''),fail.enabled?'روشن':'خاموش')]),
  opts.length<2?hint('برای Failover دست‌کم دو سرور لازم است.','warn'):null,
  controlState.autobest?.enabled&&!fail.enabled?hint('«انتخاب خودکار بهترین سرور» روشن است. روشن کردن Failover آن را خاموش می‌کند.','warn'):null,
  node('div','np-fo-pair',[select('سرور اصلی','fo-primary',opts,fail.profile_order?.[0]),node('span','np-fo-arrow','←'),select('سرور پشتیبان','fo-backup',opts,fail.profile_order?.[1]||(controlState.profiles||[])[1]?.id)]),
  node('div','np-fo-stats',[node('div','',[node('small','','شکست‌های پی‌درپی'),node('b','',String(fail.failures||0))]),node('div','',[node('small','','آخرین جابه‌جایی'),node('b','',fail.last_switch||'ثبت نشده')])]),
  el('details',{'class':'np-more'},[el('summary',{},'تنظیمات پیشرفته'),
   node('div','np-form-grid',[
    field('تعداد شکست تا جابه‌جایی (۱ تا ۲۰)','fo-failures','3','number',String(fail.policy?.failures||3)),
    field('فاصله بررسی؛ ثانیه (۵ تا ۳۰۰)','fo-interval','10','number',String(fail.policy?.interval||10)),
    field('مهلت هر آزمون؛ ثانیه (۲ تا ۱۵)','fo-timeout','4','number',String(fail.policy?.timeout||4)),
    select('روش بررسی','fo-method',[['https','HTTPS واقعی از داخل تونل'],['ping','Ping از داخل تونل']],fail.policy?.probe_method||'https'),
    field('مقصد Ping','fo-target','1.1.1.1','text',fail.policy?.probe_target||'1.1.1.1'),
    select('بازگشت به اصلی','fo-return',[['auto','خودکار پس از سلامت پیوسته'],['manual','فقط دستی']],fail.policy?.return_mode||'auto'),
    field('مدت سلامت اصلی پیش از بازگشت؛ ثانیه','fo-recovery','300','number',String(fail.policy?.recovery||300))]),
   node('small','np-note','بازگشت خودکار برای WireGuard و رابط‌های مستقل کار می‌کند. دو پروفایل هم‌نوع Xray، OpenVPN یا AWG موتور مشترک دارند و بازگشتشان دستی است. اتصال دستی، پایش خودکار را متوقف می‌کند.')]),
  node('div','np-inline',[button(fail.enabled?'ذخیره تغییرات':'روشن کردن Failover',()=>saveFailover(true),'np-primary'),fail.enabled?button('خاموش کردن',()=>saveFailover(false),'np-light'):null])
 ]);
}
function toolsTab(){
 const out=controlState.output||{};
 return node('div','np-page',[
  diagnosticCard(),
  card('پورت خروجی برای فایروال','یک پورت آزاد که همه ترافیکش از VPN فعال عبور می‌کند',[
   node('div','np-form-grid',[select('پورت یا کارت شبکه آزاد','out-device',(controlState.devices||[]).map(x=>[x,x]),(Array.isArray(out.device)?out.device[0]:out.device)||(controlState.free_devices||[])[0]),field('IP این پورت روی NetPilot','out-ip','192.168.42.1','text',out.ip||'192.168.42.1')]),
   node('small','np-note','WAN فایروال را به این پورت وصل کن و روی DHCP بگذار (یا 192.168.42.2/24 با gateway 192.168.42.1). شبکه داخلی فایروال باید متفاوت باشد. در VMware کارت سوم و VMnet جدا لازم است.'),
   button('فعال‌سازی پورت خروجی',()=>execute(manager.output,[value('out-device'),value('out-ip')]),'np-primary')]),
  controlState.install_log?card('گزارش نصب موتور','نتیجه آخرین نصب بسته‌ها',[node('pre','np-code',controlState.install_log)]):null
 ]);
}
function vpn(){
 const body={servers:serversTab,add:addTab,subs:subscriptionPanel,failover:failoverTab,tools:toolsTab}[vpnTab]||serversTab;
 return node('div','np-page np-vpn-page',[
  node('div','np-hello',[node('div','',[node('h1','','مرکز VPN'),node('p','','سرورها را اضافه کن، وصل شو و Failover را تنظیم کن')]),button('↻ تازه‌سازی',()=>{lastDiag=0;refresh(true);},'np-small np-ghost')]),
  vpnStrip(),
  el('nav',{class:'np-seg',role:'tablist'},vpnTabs.map(([k,l])=>el('button',{type:'button',role:'tab','aria-selected':String(vpnTab===k),class:'np-seg-item'+(vpnTab===k?' on':''),click:()=>{vpnTab=k;draw();}},[l,k==='servers'?node('span','np-seg-count',String((controlState.profiles||[]).filter(p=>!p.obsolete).length)):null]))),
  body()
 ]);
}
/* Smart routing (0.15): the decision order as a picture, then manual rules, the Iran list and per-device choices. */
let routeDraft={target:'',route:'vpn'},routeFilter='';
function cidrOk(t){
 const m=String(t).trim().match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:\/(\d{1,2}))?$/);
 return !!m&&m.slice(1,5).every(x=>Number(x)<=255)&&(m[5]===undefined||(Number(m[5])>=8&&Number(m[5])<=32));
}
function routeAdd(){
 const list=routeDraft.target.split(/[\s,]+/).filter(Boolean);
 if(!list.length)return info('یک IP یا رنج وارد کن، مثل 8.8.8.8 یا 91.108.4.0/22.',true);
 const bad=list.find(x=>!cidrOk(x));if(bad)return info('نامعتبر: '+bad+' (IPv4 یا CIDR با پیشوند ۸ تا ۳۲).',true);
 if(list.length>16)return info('هر بار حداکثر ۱۶ مقصد.',true);
 execute(async()=>{let last;for(const t of list){last=await plus.route_save(t,routeDraft.route);if(!last?.ok)return last;}
  routeDraft.target='';return {ok:true,message:list.length>1?faNum(list.length)+' قانون اعمال شد.':last.message};},[]);
}
function routing(){
 const rules=routeState.rules||[],r=controlState.routing||{},t=controlState.tunnel||{},b=controlState.bypass||{};
 const mode=controlState.active||sys.mode||'off',vpnOn=!['off','blocked'].includes(mode);
 const devRoutes=controlState.device_routes||[],bypassN=(b.enabled?(b.services||[]).length+(b.countries||[]).length+(b.custom||[]).length:0);
 const names=new Map([...(stats.leases||[])].map(l=>[l.ip,l.name]));
 const shown=rules.filter(x=>!routeFilter||x.target.includes(routeFilter.trim()));
 const step=(n,ico,title,sub,count,target,cls='')=>el('button',{type:'button','class':'np-route-step '+cls,click:target?()=>go(target):null,disabled:!target},[
  node('span','np-route-n',faNum(n)),node('span','np-route-ico',ico),node('div','',[node('strong','',title),node('small','',sub)]),count!=null?node('b','np-route-count',count):null]);
 return node('div','np-page',[
  heading('مسیریابی هوشمند','تعیین می‌کند هر مقصد از VPN برود یا مستقیم از اینترنت خودت',button('↻ تازه‌سازی',()=>refresh(true),'np-light')),
  node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','🧭'),node('div','',[node('h3','','ترتیب تصمیم‌گیری'),
    node('p','',vpnOn?'هر اتصال از بالا به پایین بررسی می‌شود؛ اولین موردی که بخورد، مسیر را تعیین می‌کند. VPN فعال: '+(t.name||modeNames[mode]||mode):'VPN خاموش است؛ الان همه ترافیک مستقیم از اینترنت می‌رود و این قوانین بعد از روشن کردن VPN اعمال می‌شوند.')])]),
   node('div','np-route-steps'+(vpnOn?'':' off'),[
    step(1,'💻','دستگاه‌های انتخابی','دستگاهی که «همیشه VPN» یا «همیشه مستقیم» شده',faNum(devRoutes.length),'devices'),
    step(2,'✍','قوانین دستی','IP و رنج‌هایی که پایین همین صفحه تعریف می‌کنی',faNum(rules.length),null),
    step(3,'↪','Bypass','سرویس‌ها، کشورها و دامنه‌هایی که مستقیم می‌روند',b.enabled?faNum(bypassN):'خاموش','bypass'),
    step(4,'🇮🇷','ایران و شبکه داخلی','سایت‌های ایرانی و آدرس‌های داخلی مستقیم',faNum(r.iran_count||0)+' رنج',null),
    step(5,'🛡','بقیه اینترنت','همه مقصدهای دیگر از VPN',null,null,'last')])
  ]),
  node('div','np-set-two',[
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','✍'),node('div','',[node('h3','','قانون جدید'),node('p','','برای یک سرور یا سرویس که باید حتماً از VPN یا حتماً مستقیم برود. برای سایت‌ها با نام دامنه از Bypass استفاده کن.')])]),
    node('label','np-set-field',[node('span','','IP یا رنج مقصد'),el('textarea',{'class':'np-input np-route-input',dir:'ltr',rows:2,placeholder:'8.8.8.8\n91.108.4.0/22',input:e=>{routeDraft.target=e.target.value;}},routeDraft.target),
     node('small','','چند مقصد را با فاصله یا خط جدید جدا کن. این مقصد است، نه IP دستگاه.')]),
    node('div','np-set-label','از کجا برود؟'),
    node('div','np-seg',[['vpn','🛡 از VPN'],['direct','🌐 مستقیم']].map(([v,l])=>el('button',{type:'button','class':'np-seg-item'+(routeDraft.route===v?' on':''),click:()=>{const ta=document.querySelector('.np-route-input');if(ta)routeDraft.target=ta.value;routeDraft.route=v;draw();}},l))),
    node('div','np-set-actions',[el('button',{type:'button','class':'np-button np-primary',disabled:!vpnOn,title:vpnOn?'':'اول یک VPN وصل کن',click:routeAdd},'افزودن و اعمال')]),
    !vpnOn?node('small','np-dhcp-help','برای افزودن قانون، اول یک VPN را در مرکز VPN وصل کن.'):null
   ]),
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','🇮🇷'),node('div','',[node('h3','','فهرست IP ایران'),node('p','','سایت‌ها و سرویس‌های داخل ایران بدون VPN باز می‌شوند تا سریع‌تر باشند و مسدود نشوند.')])]),
    node('div','np-set-facts np-route-iran',[
     node('div','',[node('small','','رنج‌ها'),node('b','',faNum(r.iran_count||0))]),
     node('div','',[node('small','','آخرین به‌روزرسانی'),el('b',{dir:'ltr'},r.iran_updated?String(r.iran_updated).slice(0,16):'—')])]),
    !(r.iran_count>0)?node('div','np-set-alert','فهرست ایران خالی است؛ همه ترافیک (حتی سایت‌های ایرانی) از VPN می‌رود.'):null,
    node('div','np-set-actions',[button('↻ به‌روزرسانی فهرست',()=>execute(base.update_iran,[]),'np-light')]),
    node('small','np-dhcp-help','به‌روزرسانی رنج‌های خیلی بزرگ یا نامعتبر را رد می‌کند و فهرست قبلی را نگه می‌دارد.')
   ])
  ]),
  node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','📋'),node('div','',[node('h3','','قوانین دستی'),node('p','',rules.length?faNum(rules.length)+' قانون از حداکثر ۶۴':'هنوز قانونی تعریف نشده است.')])]),
   rules.length>6?el('input',{'class':'np-search',type:'search',placeholder:'جستجوی IP…',value:routeFilter,input:e=>{routeFilter=e.target.value;const pos=e.target.selectionStart;draw();const i=document.querySelector('#np-root .np-search');if(i){i.focus();i.setSelectionRange(pos,pos);}}}):null,
   rules.length?node('div','np-res-list',shown.map(x=>node('div','np-res-row np-route-row',[
    node('span','np-route-badge '+x.route,x.route==='vpn'?'🛡 VPN':'🌐 مستقیم'),
    el('b',{'class':'np-res-ip',dir:'ltr'},x.target),
    node('div','np-res-actions',[
     el('button',{type:'button','class':'np-icon-btn',title:x.route==='vpn'?'تغییر به مستقیم':'تغییر به VPN',disabled:!vpnOn,click:()=>execute(plus.route_save,[x.target,x.route==='vpn'?'direct':'vpn'])},'⇄'),
     el('button',{type:'button','class':'np-icon-btn danger',title:'حذف',click:()=>{if(confirm('قانون '+x.target+' حذف شود؟'))execute(plus.route_delete,[x.target]);}},'🗑')])]))):
    node('div','np-wan-note','مثال: IP سرور بازی را «از VPN» کن تا پینگ ثابت باشد، یا IP دوربین شرکت را «مستقیم» کن.')
  ]),
  devRoutes.length?node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','💻'),node('div','',[node('h3','','دستگاه‌های با مسیر ثابت'),node('p','','این دستگاه‌ها قانون‌های بالا را نادیده می‌گیرند. تغییرش در صفحه دستگاه‌ها است.')])]),
   node('div','np-res-list',devRoutes.map(d=>node('div','np-res-row np-route-row',[
    node('span','np-route-badge '+d.route,d.route==='vpn'?'🛡 همیشه VPN':'🌐 همیشه مستقیم'),
    node('div','',[node('strong','',names.get(d.ip)||'دستگاه'),el('small',{dir:'ltr'},d.ip)]),
    button('تغییر',()=>go('devices'),'np-small np-light')])))
  ]):null
 ]);
}
/* Internet / WAN (0.15): live status first, then one form for the chosen connection type. */
let wanDraft=null,wanBusy=false;
function wanTypes(){return [
 ['dhcp','🔌','خودکار (DHCP)','مودم یا شبکه IP می‌دهد؛ رایج‌ترین حالت'],
 ['static','📍','IP ثابت','سرویس‌دهنده یک IP مشخص داده است'],
 ['pppoe','🔐','PPPoE','نام کاربری و رمز از سرویس‌دهنده (مثل ADSL/VDSL بدون مودم روتر)']];}
function wanInput(label,key,ph,help,type='text'){
 return node('label','np-set-field',[node('span','',label),el('input',{'class':'np-input',dir:'ltr',type,placeholder:ph,value:wanDraft[key]||'',autocomplete:type==='password'?'new-password':'off',input:e=>{wanDraft[key]=e.target.value;}}),help?node('small','',help):null]);
}
function wanSave(){
 const d=wanDraft,ip=/^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$/;
 if(wanBusy)return;
 if(d.proto==='static'&&(!ip.test(d.ip)||!ip.test(d.mask)||!ip.test(d.gateway)))return info('IP، ماسک یا Gateway نامعتبر است.',true);
 if(d.proto==='pppoe'&&!d.username.trim())return info('نام کاربری PPPoE را وارد کن.',true);
 if(d.proto==='pppoe'&&!d.password&&!(setupState.wan?.proto==='pppoe'))return info('رمز PPPoE را وارد کن.',true);
 for(const x of [d.dns1,d.dns2])if(x&&!ip.test(x))return info('آدرس DNS نامعتبر است: '+x,true);
 if(!confirm('تنظیم اینترنت عوض شود؟ اینترنت چند ثانیه قطع می‌شود و اگر تنظیم اشتباه باشد وصل نمی‌شود.'))return;
 wanBusy=true;draw();
 base.wan(d.proto,d.ip,d.mask,d.gateway,d.username.trim(),d.password,d.dns1,d.dns2).then(r=>{
  if(r&&r.ok===false)throw Error(r.message||'خطا');
  info(r?.message||'ذخیره شد؛ اتصال در حال برقراری است.');wanDraft=null;
  setTimeout(()=>{loadSetup();refresh(true);},5000);
 }).catch(e=>info('ذخیره ناموفق: '+e.message,true)).finally(()=>{wanBusy=false;draw();});
}
function internet(){
 const cfg=setupState.wan||{},live=cfg.status||{},w=sys.wan||{};
 if(!wanDraft){const dns=Array.isArray(cfg.dns)?cfg.dns:(cfg.dns?String(cfg.dns).split(/\s+/):[]);
  wanDraft={proto:cfg.proto||w.proto||'dhcp',ip:cfg.ip||'',mask:cfg.mask||'255.255.255.0',gateway:cfg.gateway||'',username:cfg.username||'',password:'',dns1:dns[0]||'',dns2:dns[1]||''};}
 const d=wanDraft,up=live.up??w.up,addr=cfg.status?(live.up?live.ip:''):(w.up&&w.ip&&w.ip!=='-'?w.ip:''),type=wanTypes().find(t=>t[0]===(cfg.proto||w.proto||'dhcp'))||wanTypes()[0];
 const dev=live.device||w.device||cfg.device||'',ports=setupState.ports||[],dnsLive=(live.dns||[]).join('، ');
 const changed=d.proto!==(cfg.proto||'dhcp');
 return node('div','np-page',[
  heading('اینترنت و WAN','اتصال روتر به مودم یا سرویس‌دهنده اینترنت',button('↻ تازه‌سازی',()=>{loadSetup();refresh(true);},'np-light')),
  node('section','np-wan-hero '+(up?'up':'down'),[
   node('div','np-wan-state',[node('span','np-wan-dot',''),node('div','',[node('small','','وضعیت اینترنت'),node('strong','',up?'متصل':'قطع'),node('p','',up?'از '+(live.uptime?uptimeText(live.uptime):'چند لحظه')+' پیش · '+type[2]:'کابل اینترنت و مودم را بررسی کن، بعد نوع اتصال پایین را.')])]),
   node('div','np-wan-facts',[
    node('div','',[node('small','','IP روی WAN'),el('b',{dir:'ltr'},addr?(addr+(live.mask?'/'+live.mask:'')):'—')]),
    node('div','',[node('small','','Gateway'),el('b',{dir:'ltr'},live.gateway||'—')]),
    node('div','',[node('small','','DNS سرویس‌دهنده'),el('b',{dir:'ltr'},dnsLive||'—')]),
    node('div','',[node('small','','پورت'),el('b',{dir:'ltr'},dev||'—')])])
  ]),
  ports.length?node('div','np-wan-ports',ports.map(p=>node('div','np-wan-port'+(p.link?' on':'')+(p.name===dev||p.name===cfg.device?' wan':''),[
   node('span','np-wan-plug',p.link?'●':'○'),node('div','',[el('strong',{dir:'ltr'},p.name),node('small','',(p.name===dev||p.name===cfg.device?'اینترنت · ':'')+(p.link?'کابل وصل':'بدون کابل'))])]))):null,
  node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','🌐'),node('div','',[node('h3','','نوع اتصال'),node('p','','اگر مطمئن نیستی، «خودکار» را انتخاب کن.')])]),
   node('div','np-wan-types',wanTypes().map(([v,ic,l,s])=>el('button',{type:'button','class':'np-pref np-wan-type'+(d.proto===v?' on':''),'aria-pressed':d.proto===v?'true':'false',click:()=>{d.proto=v;draw();}},[
    node('span','np-wan-type-ico',ic),node('strong','',l),node('small','',s),v===(cfg.proto||'dhcp')?node('em','','فعلی'):null]))),
   d.proto==='static'?node('div','np-wan-form',[
    wanInput('IP ثابت','ip','203.0.113.10'),wanInput('ماسک شبکه','mask','255.255.255.0','معمولاً 255.255.255.0'),wanInput('Gateway','gateway','203.0.113.1','آدرس مودم یا روتر سرویس‌دهنده')]):null,
   d.proto==='pppoe'?node('div','np-wan-form two',[
    wanInput('نام کاربری','username','user@isp'),
    wanInput('رمز','password',cfg.proto==='pppoe'?'بدون تغییر':'','',  'password')]):null,
   d.proto==='dhcp'?node('div','np-wan-note','روتر IP، Gateway و DNS را خودکار از مودم می‌گیرد. چیزی برای وارد کردن نیست.'):null,
   el('details',{'class':'np-set-more'},[el('summary',{},'DNS دلخواه برای اتصال اینترنت'),
    node('p','','خالی بگذار تا DNS سرویس‌دهنده استفاده شود. DNS امن پنل (صفحه امنیت و DNS) جداست و روی آن اولویت دارد.'),
    node('div','np-wan-form two',[wanInput('DNS اول','dns1','1.1.1.1'),wanInput('DNS دوم','dns2','9.9.9.9')])]),
   node('div','np-set-actions',[
    el('button',{type:'button','class':'np-button np-primary',disabled:wanBusy,click:wanSave},wanBusy?'در حال اتصال…':'ذخیره و اتصال'),
    changed?button('انصراف',()=>{wanDraft=null;draw();},'np-light'):null,
    node('small','np-wan-warn','⚠ اینترنت چند ثانیه قطع می‌شود.')])
  ])
 ]);
}
function wifiRadio(r,i){
 const band=r.band==='2g'?'2.4':r.band==='5g'?'5':r.band==='6g'?'6':r.band,on=!r.disabled;
 const encs=[['sae-mixed','WPA2/WPA3','سازگار با همه دستگاه‌ها؛ پیشنهادی'],['sae','WPA3','امن‌ترین؛ دستگاه‌های قدیمی وصل نمی‌شوند'],['psk2','WPA2','برای دستگاه‌های خیلی قدیمی']];
 const enc=encs.some(e=>e[0]===r.encryption)?r.encryption:'sae-mixed';
 const chans=(r.band==='2g'?['auto','1','6','11']:['auto','36','40','44','48','100','104','108','112','116','120','124','128','132','136','140','149','153','157','161']);
 if(r.channel&&!chans.includes(String(r.channel)))chans.push(String(r.channel));
 const pass=field('رمز','wf-pass-'+i,r.has_key?'بدون تغییر':'۸ تا ۶۳ کاراکتر','password');
 const input=pass.querySelector('input');
 const eye=el('button',{type:'button',class:'np-eye',title:'نمایش رمز','aria-label':'نمایش رمز',click:()=>{input.type=input.type==='password'?'text':'password';}},'👁');
 pass.appendChild(eye);
 return node('section','np-panel np-radio'+(on?'':' off'),[
  node('div','np-radio-head',[
   node('span','np-radio-band',[node('b','',band),node('small','','GHz')]),
   node('div','np-radio-title',[node('strong','',r.ssid||'بدون نام'),node('small','',[on?'روشن':'خاموش',' · کانال ',r.channel==='auto'||!r.channel?'خودکار':String(r.channel),' · ',node('span','np-num',r.name)])]),
   toggle(on?'روشن':'خاموش','wf-on-'+i,on,c=>{const t=$('wf-on-'+i)?.previousSibling;if(t)t.textContent=c?'روشن':'خاموش';})]),
  node('div','np-form-grid',[field('نام شبکه (SSID)','wf-ssid-'+i,'NetPilot','text',r.ssid||''),pass]),
  node('div','np-field',[node('span','','امنیت'),node('div','np-enc',encs.map(([k,l,d])=>el('label',{class:'np-enc-opt'},[el('input',{type:'radio',name:'wf-enc-'+i,value:k,checked:k===enc},[]),node('span','',[node('strong','',l),node('small','',d)])])))]),
  el('details',{'class':'np-more'},[el('summary',{},'تنظیمات کانال'),select('کانال رادیو','wf-ch-'+i,chans.map(c=>[c,c==='auto'?'خودکار (پیشنهادی)':c]),String(r.channel||'auto')),node('small','np-note','«خودکار» کم‌ترافیک‌ترین کانال را انتخاب می‌کند. فقط اگر تداخل داری کانال را دستی عوض کن.')]),
  node('div','np-inline',[button('ذخیره',()=>{
   const ssid=value('wf-ssid-'+i),pw=value('wf-pass-'+i),encSel=document.querySelector('#np-root input[name="wf-enc-'+i+'"]:checked')?.value||enc,enabled=!!$('wf-on-'+i)?.checked;
   if(!ssid)return info('نام شبکه را وارد کن.',true);
   if(pw&&(pw.length<8||pw.length>63))return info('رمز باید ۸ تا ۶۳ کاراکتر باشد.',true);
   if(!pw&&!r.has_key)return info('برای این شبکه یک رمز بگذار.',true);
   if(!confirm('تنظیمات Wi-Fi ذخیره شود؟ دستگاه‌هایی که با Wi-Fi وصل‌اند چند ثانیه قطع می‌شوند'+(pw||ssid!==r.ssid?' و باید با نام یا رمز جدید دوباره وصل شوند.':'.')))return;
   execute(base.wifi,[r.name,ssid,pw,enabled,value('wf-ch-'+i)||'auto',encSel],()=>{setField('wf-pass-'+i,'');});
  },'np-primary')])
 ]);
}
function wifi(){
 const radios=sys.wifi||[];
 return node('div','np-page',[
  node('div','np-hello',[node('div','',[node('h1','','شبکه Wi-Fi'),node('p','','نام، رمز و امنیت شبکه بی‌سیم هر رادیو')])]),
  radios.length?node('div','np-radio-grid',radios.map(wifiRadio)):node('section','np-panel',node('div','np-empty',[node('span','np-empty-ico','📶'),node('strong','','این دستگاه Wi-Fi ندارد'),node('p','','ماشین مجازی (VMware) کارت بی‌سیم ندارد. برای Wi-Fi یک اکسس‌پوینت به پورت LAN وصل کن یا NetPilot را روی روتری با رادیو نصب کن.')])),
  radios.length?node('small','np-note','ذخیره تنظیمات، اتصال Wi-Fi همه دستگاه‌ها را چند ثانیه قطع می‌کند. اگر از طریق Wi-Fi به پنل وصلی، بعد از تغییر نام یا رمز با اطلاعات جدید دوباره وصل شو.'):null
 ]);
}
/* VPN server (0.15): status, one form to add a user, the new config with a QR code, and the user list. */
let peerResult='',peerName='',srvForm=null,srvBusy=false;
function srvEndpoint(){
 try{const v=localStorage.getItem('netpilot-srv-endpoint');if(v)return v;}catch(e){}
 const w=setupState.wan?.status?.ip||((sys.wan?.ip&&sys.wan.ip!=='-')?sys.wan.ip:'');
 return /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.)/.test(w)?'':w;
}
function srvQr(box,text){
 if(!window.L||typeof L.require!=='function'){box.replaceChildren(node('small','np-srv-qr-none','کد QR در این نسخه LuCI در دسترس نیست؛ فایل را دانلود کن.'));return;}
 L.require('uqr').then(u=>{
  const svg=new DOMParser().parseFromString(u.renderSVG(text,{pixelSize:4,whiteColor:'white',blackColor:'#111'}),'image/svg+xml').documentElement;
  if(svg.nodeName.toLowerCase()!=='svg')throw Error('bad svg');
  svg.setAttribute('viewBox','0 0 '+svg.getAttribute('width')+' '+svg.getAttribute('height'));svg.removeAttribute('width');svg.removeAttribute('height');
  box.replaceChildren(svg);
 }).catch(()=>box.replaceChildren(node('small','np-srv-qr-none','برای کد QR بسته luci-lib-uqr را نصب کن؛ تا آن موقع فایل را دانلود کن.')));
}
function srvCreate(server){
 const f=srvForm;if(srvBusy)return;
 if(!/^[A-Za-z0-9_-]{1,30}$/.test(f.name))return info('نام کاربر فقط حروف انگلیسی، عدد، - و _ (حداکثر ۳۰).',true);
 if(!/^[A-Za-z0-9][A-Za-z0-9.:-]{0,252}$/.test(f.endpoint))return info('آدرس عمومی روتر (IP یا دامنه، بدون پورت) را وارد کن.',true);
 srvBusy=true;draw();
 (async()=>{
  if(!server.configured){const init=await base.server();if(!init?.ok)throw Error(init?.message||'راه‌اندازی سرور ناموفق بود');}
  const r=await base.add_peer(f.endpoint,f.name);if(!r?.ok)throw Error(r?.message||'ساخت کاربر ناموفق بود');
  try{localStorage.setItem('netpilot-srv-endpoint',f.endpoint);}catch(e){}
  peerResult=String(r.client_config||'').replace(/^OK:[^\n]*\n/,'');peerName=f.name;srvForm=null;
  info('کاربر «'+f.name+'» ساخته شد.');await refresh(true);
 })().catch(e=>info(e.message,true)).finally(()=>{srvBusy=false;draw();});
}
function vpnserver(){
 const server=controlState.server||{},peers=server.peers||[],now=Date.now()/1000;
 const online=p=>p.last_handshake&&now-p.last_handshake<180;
 const onCount=peers.filter(online).length,port=server.port||51820;
 return node('div','np-page',[
  heading('VPN Server','از بیرون خانه، امن به اینترنت و شبکه خودت وصل شو',button('↻ تازه‌سازی',()=>refresh(true),'np-light')),
  node('section','np-wan-hero np-srv-hero '+(server.up?'up':server.configured?'down':'off'),[
   node('div','np-wan-state',[node('span','np-wan-dot',''),node('div','',[node('small','','سرور WireGuard'),
    node('strong','',server.up?'فعال':server.configured?'متوقف':'راه‌اندازی نشده'),
    node('p','',server.up?faNum(onCount)+' کاربر آنلاین از '+faNum(peers.length):server.configured?'سرور ساخته شده ولی رابط آن بالا نیست.':'با ساختن اولین کاربر، سرور خودکار راه‌اندازی می‌شود.')])]),
   node('div','np-wan-facts',[
    node('div','',[node('small','','پورت'),el('b',{dir:'ltr'},'UDP '+port)]),
    node('div','',[node('small','','شبکه VPN'),el('b',{dir:'ltr'},server.address||'10.91.0.1/24')]),
    node('div','',[node('small','','کاربران'),node('b','',faNum(peers.length))]),
    node('div','',[node('small','','دسترسی کاربران'),node('b','',server.lan_access?'اینترنت + شبکه خانه':'فقط اینترنت')])]),
   server.configured&&!server.up?node('div','np-srv-hero-act',[button('راه‌اندازی دوباره سرور',()=>execute(base.server),'np-light')]):null
  ]),
  peerResult?node('section','np-set-card np-srv-new',[
   node('div','np-set-head',[node('span','np-set-ico','✅'),node('div','',[node('h3','','کانفیگ «'+peerName+'» آماده است'),node('p','','این کانفیگ فقط همین یک بار نمایش داده می‌شود؛ کلید خصوصی روی روتر نگه داشته نمی‌شود.')])]),
   node('div','np-srv-new-body',[
    (()=>{const box=node('div','np-srv-qr',[node('small','np-srv-qr-none','در حال ساخت QR…')]);setTimeout(()=>srvQr(box,peerResult),0);return box;})(),
    node('div','np-srv-steps',[
     node('ol','',[node('li','','برنامه WireGuard را روی گوشی یا کامپیوتر نصب کن.'),node('li','','در گوشی «Scan from QR code» را بزن و این کد را اسکن کن؛ در کامپیوتر فایل را دانلود و Import کن.'),node('li','','اتصال را روشن کن؛ وقتی وصل شد، در فهرست پایین «آنلاین» می‌شود.')]),
     node('div','np-set-actions',[button('⬇ دانلود فایل',()=>downloadText('WireGuard-'+peerName+'.conf',peerResult),'np-primary'),
      button('بستن',()=>{if(confirm('کانفیگ از صفحه پاک شود؟ دیگر قابل نمایش نیست.')){peerResult='';draw();}},'np-light')]),
     el('details',{'class':'np-set-more'},[el('summary',{},'نمایش متن کانفیگ'),el('pre',{'class':'np-srv-conf',dir:'ltr'},peerResult)])])])
  ]):null,
  node('div','np-set-two',[
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','👤'),node('div','',[node('h3','','کاربر جدید'),node('p','','برای هر گوشی یا لپ‌تاپ یک کاربر جدا بساز تا بتوانی جدا قطعش کنی.')])]),
    srvForm?node('div','',[
     node('label','np-set-field',[node('span','','نام کاربر (انگلیسی)'),el('input',{'class':'np-input',dir:'ltr',placeholder:'ali-phone',maxlength:30,value:srvForm.name,input:e=>{srvForm.name=e.target.value;}})]),
     node('label','np-set-field',[node('span','','آدرس عمومی روتر'),el('input',{'class':'np-input',dir:'ltr',placeholder:'vpn.example.com یا 5.120.44.17',value:srvForm.endpoint,input:e=>{srvForm.endpoint=e.target.value;}}),
      node('small','','IP عمومی یا دامنه‌ای که از اینترنت به این روتر می‌رسد؛ بدون پورت. اگر IP عوض می‌شود از DDNS استفاده کن.')]),
     node('div','np-set-actions',[el('button',{type:'button','class':'np-button np-primary',disabled:srvBusy,click:()=>srvCreate(server)},srvBusy?'در حال ساخت…':(server.configured?'ساخت کاربر':'راه‌اندازی سرور و ساخت کاربر')),button('انصراف',()=>{srvForm=null;draw();},'np-light')])
    ]):button('＋ کاربر جدید',()=>{srvForm={name:'',endpoint:srvEndpoint()};draw();},'np-primary')
   ]),
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','🏠'),node('div','',[node('h3','','دسترسی کاربران'),node('p','','کاربران همیشه از اینترنت روتر استفاده می‌کنند. دسترسی به دستگاه‌های خانه (NAS، پرینتر، دوربین) اختیاری است.')])]),
    toggle('دسترسی به شبکه خانه','srv-lan',!!server.lan_access,on=>{if(on&&!confirm('کاربران VPN به همه دستگاه‌های شبکه خانه دسترسی پیدا می‌کنند. ادامه؟')){draw();return;}execute(manager.server_lan,[on]);},!server.configured),
    !server.configured?node('small','np-dhcp-help','بعد از راه‌اندازی سرور فعال می‌شود.'):null,
    el('details',{'class':'np-set-more'},[el('summary',{},'از بیرون وصل نمی‌شود؟'),
     node('ul','np-srv-tips',[
      node('li','','روتر باید IP عمومی داشته باشد. اگر IP روی WAN با 10. یا 192.168. یا 100.64 شروع می‌شود، پشت مودم یا CGNAT هستی.'),
      el('li',{},['پشت مودم: در مودم پورت ',el('b',{dir:'ltr'},'UDP '+port),' را به IP روی WAN همین روتر Forward کن.']),
      node('li','','در VMware، پورت را در NAT ماشین مجازی هم باز کن.'),
      node('li','','اگر سرویس‌دهنده IP عمومی نمی‌دهد (CGNAT)، VPN Server از بیرون کار نمی‌کند؛ برای پشتیبانی از «پشتیبانی از راه دور» استفاده کن.')])])
   ])
  ]),
  node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','📋'),node('div','',[node('h3','','کاربران'),node('p','',peers.length?faNum(peers.length)+' کاربر · '+faNum(onCount)+' آنلاین':'هنوز کاربری ساخته نشده است.')])]),
   peers.length?node('div','np-res-list',peers.map(p=>{const on=online(p);
    return node('div','np-res-row np-srv-row',[node('span','np-res-dot'+(on?' on':''),''),
     node('div','',[el('strong',{style:'unicode-bidi:isolate'},p.name),node('small','',on?'آنلاین':p.last_handshake?'آخرین اتصال '+ago(now-p.last_handshake):'هنوز وصل نشده')]),
     el('b',{'class':'np-res-ip',dir:'ltr'},(p.addresses||[]).join(', ')||'—'),
     node('div','np-res-actions',[el('button',{type:'button','class':'np-icon-btn danger',title:'حذف دسترسی',click:()=>{if(confirm('دسترسی «'+p.name+'» حذف شود؟ این دستگاه دیگر نمی‌تواند وصل شود.'))execute(manager.server_peer_delete,[p.id]);}},'🗑')])]);})):
    node('div','np-wan-note','روی «کاربر جدید» بزن؛ در پایان یک کد QR می‌گیری که با برنامه WireGuard گوشی اسکن می‌شود.')
  ])
 ]);
}
function downloadText(name,text){const url=URL.createObjectURL(new Blob([text],{type:'text/plain;charset=utf-8'}));const a=document.createElement('a');a.href=url;a.download=name;a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);}
let hubState=null,hubBusy=false,hubPolled=0,hubDuration=3600,hubAuto=true;
async function loadHub(kind='info'){
 if(hubBusy)return;hubBusy=true;hubPolled=Date.now();
 try{const r=await manager.support_hub(kind,0,false,'','');if(r?.ok)hubState=r;if(r?.message&&kind==='status')info(r.message);}
 catch(e){}finally{hubBusy=false;if(current==='remote'&&!['INPUT','SELECT','TEXTAREA'].includes(document.activeElement?.tagName))draw();}
}
function hubAction(action,args=[0,false,'',''],done){return execute(manager.support_hub,[action,...args],r=>{if(r.device_id)hubState=r;hubPolled=0;if(done)done(r);});}
function copyCode(text){
 try{navigator.clipboard.writeText(text).then(()=>info('کد دستگاه کپی شد.'),()=>info(text));}catch(e){info(text);}
}
function splitPin(pin){return String(pin||'').replace(/^(\d{3})(\d{3})$/,'$1 $2');}
function supportSession(h){
 const left=Math.max(0,h.expires-Date.now()/1000),hub=h.hub||{},viewers=hub.viewers||[];
 const state=hub.locked?['bad','PIN چند بار اشتباه وارد شد و جلسه قفل شد؛ برای ادامه PIN جدید بساز.']:
  viewers.length?['good','پشتیبان «'+viewers.map(v=>v.user).join('، ')+'» الان در پنل این روتر است.']:
  hub.tunnel?['good','به سرور پشتیبانی وصل است؛ منتظر ورود پشتیبان.']:
  h.hub_error?['bad',h.hub_error]:['wait','در حال اتصال به سرور پشتیبانی…'];
 return [
  node('div','np-sup-pin',[node('small','','PIN یک‌بارمصرف'),el('strong',{dir:'ltr'},splitPin(h.pin))]),
  node('div','np-sup-status '+state[0],[node('i','',null),node('span','',state[1])]),
  node('div','np-sup-meta',[node('span','','⏱ '+(left>=3600?Math.floor(left/3600).toLocaleString('fa-IR')+' ساعت و ':'')+Math.max(1,Math.ceil((left%3600)/60)).toLocaleString('fa-IR')+' دقیقه مانده'),
   node('span','',h.autologin?'🔓 ورود بدون رمز روتر':'🔒 پشتیبان رمز روتر را لازم دارد')]),
  node('div','np-sup-actions',[button('پایان جلسه',()=>hubAction('stop'),'np-sup-stop'),
   button('PIN جدید',()=>hubAction('start',[Math.max(300,Math.round(h.expires-h.started)),h.autologin,'','']),'np-sup-light')])
 ];
}
function supportStart(h){
 const durations=[[1800,'۳۰ دقیقه'],[3600,'۱ ساعت'],[10800,'۳ ساعت'],[28800,'۸ ساعت']];
 return [
  node('ol','np-sup-steps',[node('li','','«شروع جلسه» را بزن.'),node('li','','کد دستگاه و PIN را برای پشتیبان بخوان.'),node('li','','کار که تمام شد جلسه را ببند؛ با پایان زمان یا راه‌اندازی دوباره روتر هم خودش بسته می‌شود.')]),
  node('div','np-sup-dur',[node('small','','مدت جلسه'),node('div','np-chips',durations.map(([s,l])=>button(l,()=>{hubDuration=s;draw();},'np-chip'+(hubDuration===s?' on':''))))]),
  el('label',{'class':'np-sup-check'},[el('input',{type:'checkbox',checked:hubAuto,change:e=>{hubAuto=e.target.checked;}}),node('span','',[node('b','','پشتیبان بدون رمز روتر وارد شود'),node('small','','فقط برای همین جلسه و فقط تا وقتی جلسه باز است')])]),
  button(h.configured?'شروع جلسه پشتیبانی':'اول سرور پشتیبانی را تنظیم کن',()=>h.configured?hubAction('start',[hubDuration,hubAuto,'','']):document.getElementById('np-sup-server')?.setAttribute('open',''),'np-sup-go')
 ];
}
function supportServer(h){
 return el('details',{'class':'np-panel np-more',id:'np-sup-server',open:!h.configured},[el('summary',{},'سرور پشتیبانی'+(h.configured?' · '+h.hub_url.replace(/^https?:\/\//,''):' · تنظیم نشده')),
  h.hub_preset?hint('این نسخه از پیش به سرور پشتیبانی '+h.hub_url+' وصل است. فقط اگر سرور دیگری داری اینجا عوضش کن.'):hint('سرور پشتیبانی را خودت یک بار راه می‌اندازی (راهنما: docs/remote-support.md). نصب‌کننده سرور آدرس و «کد ثبت» را نشان می‌دهد.'),
  node('div','np-form-grid',[field('آدرس سرور','sup-url','https://support.example.com','url',h.hub_preset?'':h.hub_url||''),field('کد ثبت (enrol token)','sup-token','از خروجی نصب سرور','password','')]),
  node('div','np-actions',[button('ذخیره سرور',()=>{const u=value('sup-url'),t=value('sup-token');if(!u||!t){info('آدرس و کد ثبت هر دو لازم است.',true);return;}hubAction('configure',[0,false,u,t]);},'np-primary'),
   h.configured&&!h.hub_preset?button('حذف تنظیم',()=>hubAction('configure',[0,false,'','']),'np-outline-danger'):null])]);
}
function legacySupport(){
 const support=controlState.support||{},ip=diagnostics.tailscale_ip||'',active=support.expires>Date.now()/1000;
 return el('details',{'class':'np-panel np-more'},[el('summary',{},'روش قدیمی: Tailscale'+(active?' · دسترسی باز است':'')),
  hint('فقط اگر پشتیبان شما هنوز از Tailscale استفاده می‌کند. روش اصلی همین کد دستگاه و PIN است.'),
  node('div','np-actions',[!diagnostics.tailscale_installed?button('نصب Tailscale',()=>execute(manager.install,['tailscale']),'np-light'):null,
   button('دریافت لینک ورود Tailscale',()=>execute(manager.support,['login','',3600],()=>setTimeout(()=>{lastDiag=0;refresh(true);},3000)),'np-light'),
   support.login_url?el('a',{href:support.login_url,target:'_blank',rel:'noopener noreferrer','class':'np-button np-light'},'باز کردن لینک تأیید'):null]),
  node('div','np-form-grid',[field('IP رایانه پشتیبان در Tailscale','support-admin','100.x.y.z','text',support.admin||''),select('مدت دسترسی','support-duration',[['900','۱۵ دقیقه'],['3600','یک ساعت'],['14400','چهار ساعت']],'3600')]),
  node('div','np-actions',[button('اجازه پشتیبانی',()=>execute(manager.support,['enable',value('support-admin'),Number(value('support-duration'))]),'np-light'),active?button('لغو فوری دسترسی',()=>execute(manager.support,['disable','',3600]),'np-outline-danger'):null]),
  ip?node('div','np-code','پنل: http://'+ip+'/cgi-bin/luci/admin/netpilot'):null]);
}
function remote(){
 const h=hubState;
 if(!h){if(!hubBusy)loadHub();return node('div','np-page',[heading('پشتیبانی از راه دور','در حال خواندن…'),hint('در حال خواندن وضعیت پشتیبانی…')]);}
 const active=h.active&&h.expires>Date.now()/1000;
 return node('div','np-page',[heading('پشتیبانی از راه دور','پشتیبان با کد دستگاه و یک PIN وارد پنل می‌شود؛ هیچ پورتی روی اینترنت باز نمی‌شود'),
  node('div','np-sup-grid',[
   node('div','np-sup-hero'+(active?' live':''),[
    node('div','np-sup-code',[node('small','','کد این دستگاه'),el('strong',{dir:'ltr'},h.device_id),button('کپی',()=>copyCode(h.device_id),'np-sup-copy'),node('small','np-sup-fixed',h.device_id_hardware?'ثابت؛ از روی سخت‌افزار ساخته شده و با reset کارخانه یا نصب دوباره هم عوض نمی‌شود.':'ثابت؛ با reboot و ارتقا عوض نمی‌شود.')]),
    ...(active?supportSession(h):supportStart(h))]),
   node('div','np-panel np-sup-safe',[node('h3','','چرا امن است'),node('ul','',[
    node('li','',[node('b','','بدون پورت باز: '),'روتر خودش به سرور پشتیبانی وصل می‌شود؛ از اینترنت چیزی به روتر باز نمی‌شود.']),
    node('li','',[node('b','','PIN یک‌بارمصرف: '),'هر جلسه PIN تازه دارد و بعد از ۵ بار PIN اشتباه قفل می‌شود.']),
    node('li','',[node('b','','اختیار دست شماست: '),'هر لحظه «پایان جلسه» را بزنید پشتیبان همان لحظه بیرون می‌افتد.']),
    node('li','',[node('b','','همه‌چیز ثبت می‌شود: '),'می‌بینید چه کسی وصل است و سرور هر ورود را با نام پشتیبان ثبت می‌کند.'])])])]),
  supportServer(h),legacySupport()]);
}
const dnsPresets=[['cloudflare','Cloudflare','1.1.1.1 1.0.0.1','سریع، بدون ثبت گزارش'],['quad9','Quad9','9.9.9.9 149.112.112.112','مسدودسازی دامنه‌های مخرب'],['google','Google','8.8.8.8 8.8.4.4','پایدار و همه‌جا در دسترس'],['adguard','AdGuard','94.140.14.14 94.140.15.15','حذف تبلیغات و ردیاب‌ها']];
let dnsDraft=null;
function securityChecks(){
 const d=setupState.dns||{},wan=String(diagnostics.wan_input||'').toUpperCase(),sup=hubState?.active&&hubState.expires>Date.now()/1000;
 return [
  {ok:!!setupState.password_set,label:'رمز مدیر روتر',detail:setupState.password_set?'برای ورود به پنل و SSH رمز گذاشته شده.':'روتر رمز ندارد؛ هر کسی در شبکه می‌تواند وارد پنل شود.',fix:['گذاشتن رمز',()=>go('setup')]},
  {ok:wan==='REJECT'||wan==='DROP',label:'ورودی از اینترنت بسته',detail:wan==='REJECT'||wan==='DROP'?'هیچ اتصالی از اینترنت به روتر پذیرفته نمی‌شود.':wan?'ورودی WAN روی '+wan+' است؛ در فایروال، Input منطقه wan را روی REJECT بگذار.':'وضعیت فایروال WAN خوانده نشد.'},
  {ok:!!diagnostics.firewall_checked,label:'قوانین فایروال معتبر',detail:diagnostics.firewall_checked?'fw4 قوانین را بدون خطا بارگذاری می‌کند.':'بررسی fw4 انجام نشد یا خطا داشت.'},
  {ok:d.protect!==false,label:'محافظت از نشت DNS',detail:d.protect!==false?(d.active?'الان DNS روتر از داخل تونل می‌رود.':'روشن است؛ با وصل شدن VPN فعال می‌شود.'):'خاموش است؛ DNS روتر در حالت VPN هم از اینترنت مستقیم می‌رود.'},
  {ok:true,label:'قطع خودکار (Kill switch)',detail:'اگر تونل VPN قطع شود، اینترنت خارجی دستگاه‌ها بسته می‌ماند و نشت نمی‌کند.'},
  {ok:!sup,label:'پشتیبانی از راه دور',detail:sup?'یک جلسه پشتیبانی الان باز است.':'هیچ جلسه پشتیبانی بازی نیست.',fix:['مشاهده جلسه',()=>go('remote')]}
 ];
}
function dnsPanel(){
 const d=setupState.dns||{},saved=(d.servers||[]).join(' ')||'1.1.1.1 9.9.9.9';
 if(!dnsDraft)dnsDraft={protect:d.protect!==false,servers:saved};
 const preset=dnsPresets.find(p=>p[2]===dnsDraft.servers.trim()),custom=!preset;
 const isp=diagnostics.dns_servers||[];
 return node('div','np-panel np-dns-panel',[
  node('div','np-dns-head',[node('div','',[node('h3','','DNS امن'),node('p','','سرویس DNS که روتر در حالت VPN از داخل تونل استفاده می‌کند.')]),
   toggle(dnsDraft.protect?'روشن':'خاموش','dns-protect2',dnsDraft.protect,on=>{dnsDraft.protect=on;draw();})]),
  node('div','np-dns-grid'+(dnsDraft.protect?'':' off'),dnsPresets.map(([k,name,ips,desc])=>el('button',{type:'button','class':'np-dns-opt'+(preset?.[0]===k?' on':''),disabled:!dnsDraft.protect,click:()=>{dnsDraft.servers=ips;draw();}},[node('b','',name),node('small','',desc),el('span',{'class':'np-num',dir:'ltr'},ips)])).concat([
   el('div',{role:'button',tabindex:dnsDraft.protect?0:-1,'aria-disabled':dnsDraft.protect?null:'true','class':'np-dns-opt'+(custom?' on':''),click:()=>{if(!dnsDraft.protect||custom)return;dnsDraft.servers='';draw();setTimeout(()=>$('dns-custom')?.focus(),0);}},[node('b','','دلخواه'),node('small','','تا ۴ آدرس، با فاصله'),custom?el('input',{id:'dns-custom','class':'np-num',dir:'ltr',value:dnsDraft.servers,placeholder:'1.1.1.1 9.9.9.9',input:e=>{dnsDraft.servers=e.target.value;},click:e=>e.stopPropagation()},[]):el('span',{'class':'np-num'},'…')])])),
  node('div','np-actions',[button('ذخیره و اعمال',()=>execute(setup.dns,[dnsDraft.protect,dnsDraft.servers],()=>{dnsDraft=null;return loadSetup();}),'np-primary'),
   dnsDraft.protect!==(d.protect!==false)||dnsDraft.servers.trim()!==saved?button('انصراف',()=>{dnsDraft=null;draw();},'np-light'):null,
   node('span','np-pill '+(d.active?'good':''),d.active?'● الان از داخل تونل':'○ با روشن شدن VPN فعال می‌شود')]),
  el('details',{'class':'np-more'},[el('summary',{},'DNS اپراتور اینترنت و آزمون نشت'),
   node('p','np-note','DNSهایی که اپراتور از طریق WAN داده؛ وقتی VPN خاموش است روتر از این‌ها استفاده می‌کند:'),
   node('div','np-dns-items',isp.length?isp.map(x=>el('span',{'class':'np-dns-pill',dir:'ltr'},x)):hint('چیزی پیدا نشد.')),
   node('p','np-note','برای اطمینان، از یک گوشی یا لپ‌تاپ داخل شبکه، با VPN روشن، آزمون نشت DNS را باز کن. نام اپراتور اینترنت تو نباید در نتیجه باشد.'),
   el('a',{href:'https://www.dnsleaktest.com/',target:'_blank',rel:'noopener noreferrer','class':'np-button np-light'},'باز کردن آزمون نشت DNS ↗')])]);
}
function security(){
 if(!hubState&&!hubBusy)loadHub();
 const checks=securityChecks(),good=checks.filter(c=>c.ok).length,all=good===checks.length;
 return node('div','np-page',[heading('امنیت و DNS','وضعیت امنیتی روتر در یک نگاه، و سرویس DNS امن'),
  node('div','np-sec-top',[
   node('div','np-sec-hero '+(all?'good':'warn'),[
    node('div','np-sec-ring',[node('strong','',good.toLocaleString('fa-IR')),node('small','','از '+checks.length.toLocaleString('fa-IR'))]),
    node('h2','',all?'روتر امن است':'چند مورد نیاز به توجه دارد'),
    node('p','',all?'همه موارد اصلی امنیتی درست تنظیم شده‌اند.':'موارد زرد را در فهرست کنار ببین؛ برای بیشترشان یک دکمه رفع هست.')]),
   node('div','np-sec-list',checks.map(c=>node('div','np-sec-item '+(c.ok?'ok':'bad'),[node('span','np-sec-ico',c.ok?'✓':'!'),node('div','',[node('strong','',c.label),node('small','',c.detail)]),!c.ok&&c.fix?button(c.fix[0],c.fix[1],'np-light'):null])))]),
  dnsPanel(),
  el('details',{'class':'np-panel np-more'},[el('summary',{},'توصیه‌های بیشتر پیش از تحویل به مشتری'),
   node('ul','np-sec-tips',[node('li','','OpenWrt را به‌روز نگه دار (25.12.x)؛ نسخه‌های قدیمی وصله‌های امنیتی uhttpd و rpcd را ندارند.'),
    node('li','','پنل و SSH را هرگز روی WAN باز نکن؛ برای دسترسی از بیرون از «پشتیبانی از راه دور» یا سرور WireGuard استفاده کن.'),
    node('li','','فایل پشتیبان تنظیمات کلیدهای خصوصی دارد؛ جای امن نگهش دار.'),
    node('li','','رمز Wi-Fi و رمز مدیر را جدا و قوی انتخاب کن.')])])]);
}
/* Settings (0.15): appearance applies at once; router name, time zone and password go through setup.apply. */
let themePref='light',settingsDraft=null,settingsBusy=false;
function resolveTheme(){
 if(themePref!=='auto')return themePref;
 try{return window.matchMedia&&window.matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light';}catch(e){return 'light';}
}
function setPref(kind,v){
 if(kind==='theme'){themePref=v;theme=resolveTheme();}
 if(kind==='font')fontPreference=v;
 if(kind==='size')fontSizePreference=v;
 try{localStorage.setItem('netpilot-theme',themePref);localStorage.setItem('netpilot-font',fontPreference);localStorage.setItem('netpilot-font-size',fontSizePreference);}catch(e){}
 draw();
}
function prefOption(kind,on,v,cls,children){
 return el('button',{type:'button','class':'np-pref '+cls+(on?' on':''),'aria-pressed':on?'true':'false',click:()=>setPref(kind,v)},children);
}
function themeOption(v,label,sub){
 return prefOption('theme',themePref===v,v,'np-pref-theme',[
  node('span','np-pref-swatch '+v,[node('i','',''),node('i','',''),node('i','','')]),
  node('strong','',label),node('small','',sub)]);
}
function fontOption(v,label,family){
 return prefOption('font',fontPreference===v,v,'np-pref-font',[
  el('span',{'class':'np-pref-sample',style:'font-family:'+family},'نت‌پایلت ۱۲۳'),node('small','',label)]);
}
function settingsField(label,input,help){return node('label','np-set-field',[node('span','',label),input,help?node('small','',help):null]);}
function settingsSave(kind){
 const d=settingsDraft,st=setupState;if(settingsBusy)return;
 let host='',tz='',pw='';
 if(kind==='router'){
  host=d.hostname.trim();tz=d.timezone;
  if(host===st.hostname)host='';if(tz===st.timezone)tz='';
  if(host&&!/^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/.test(host))return info('نام روتر فقط حروف انگلیسی، عدد و خط تیره.',true);
  if(!host&&!tz)return info('تغییری برای ذخیره نیست.');
 }else{
  pw=d.password;
  if(pw.length<8)return info('رمز باید دست‌کم ۸ کاراکتر باشد.',true);
  if(pw!==d.password2)return info('تکرار رمز با رمز یکسان نیست.',true);
 }
 settingsBusy=true;draw();
 setup.apply('','','','','','','','','',host,tz,pw).then(r=>{
  if(!r?.ok)throw Error(r?.message||'پاسخ نامعتبر');
  info(kind==='password'?'رمز مدیر عوض شد. از این به بعد با رمز جدید وارد شو.':r.message);
  if(kind==='password'){d.password='';d.password2='';}else settingsDraft=null;
  return loadSetup();
 }).catch(e=>info('ذخیره ناموفق: '+e.message,true)).finally(()=>{settingsBusy=false;draw();});
}
function strength(pw){
 if(!pw)return null;
 let s=0;if(pw.length>=8)s++;if(pw.length>=12)s++;if(/[a-z]/.test(pw)&&/[A-Z]/.test(pw))s++;if(/\d/.test(pw)&&/[^A-Za-z0-9]/.test(pw))s++;
 return [['ضعیف','bad'],['ضعیف','bad'],['متوسط','warn'],['خوب','good'],['قوی','good']][s];
}
function settings(){
 const st=setupState||{};
 if(!settingsDraft)settingsDraft={hostname:st.hostname||'',timezone:st.timezone||'UTC',password:'',password2:''};
 const d=settingsDraft,pw=strength(d.password),ver=st.version||'—';
 const target=st.target==='x86-64'?'VMware / x86':st.target==='whw01'?'Linksys WHW01':st.target==='mx2000'?'Linksys MX2000':'OpenWrt';
 const zones=(st.timezones&&st.timezones.length?st.timezones:[d.timezone]);
 const rollback='sh /etc/netpilot-backup/latest/rollback.sh';
 const eye=el('button',{type:'button','class':'np-set-eye',title:'نمایش رمز',click:e=>{const i=$('set-pw');if(i){i.type=i.type==='password'?'text':'password';e.currentTarget.classList.toggle('on');}}},'👁');
 return node('div','np-page',[
  heading('تنظیمات','ظاهر پنل، نام و رمز روتر، و نگهداری'),
  node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','🎨'),node('div','',[node('h3','','ظاهر پنل'),node('p','','روی همین مرورگر ذخیره می‌شود و فوری اعمال می‌شود.')])]),
   node('div','np-set-label','حالت نمایش'),
   node('div','np-pref-grid three',[themeOption('light','روشن','پیش‌فرض'),themeOption('dark','تیره','برای شب'),themeOption('auto','خودکار','مطابق سیستم')]),
   node('div','np-set-label','فونت'),
   node('div','np-pref-grid three',[fontOption('iransans','ایران‌سنس',"'IRANSans','Vazirmatn',Tahoma,sans-serif"),fontOption('vazirmatn','وزیرمتن',"'Vazirmatn',Tahoma,sans-serif"),fontOption('system','فونت سیستم','Tahoma,Arial,sans-serif')]),
   node('div','np-set-label','اندازه نوشته'),
   node('div','np-seg np-set-size',[['normal','معمولی'],['large','درشت']].map(([v,l])=>el('button',{type:'button','class':'np-seg-item'+(fontSizePreference===v?' on':''),click:()=>setPref('size',v)},l)))
  ]),
  node('div','np-set-two',[
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','📡'),node('div','',[node('h3','','روتر'),node('p','','نام روتر در شبکه و منطقه زمانی برای ساعت و گزارش‌ها.')])]),
    settingsField('نام روتر',el('input',{'class':'np-input',dir:'ltr',value:d.hostname,maxlength:63,placeholder:'NetPilot',input:e=>{d.hostname=e.target.value;}}),'فقط حروف انگلیسی، عدد و خط تیره'),
    settingsField('منطقه زمانی',el('select',{'class':'np-input',dir:'ltr',change:e=>{d.timezone=e.target.value;}},zones.map(z=>el('option',{value:z,selected:z===d.timezone},z)))),
    node('div','np-set-actions',[el('button',{id:'set-router-save',type:'button','class':'np-button np-primary',disabled:settingsBusy,click:()=>settingsSave('router')},settingsBusy?'در حال ذخیره…':'ذخیره')])
   ]),
   node('section','np-set-card',[
    node('div','np-set-head',[node('span','np-set-ico','🔑'),node('div','',[node('h3','','رمز مدیر'),node('p','',st.password_set?'برای ورود به پنل و SSH. دست‌کم ۸ کاراکتر.':'روتر هنوز رمز ندارد؛ هر کسی در شبکه می‌تواند وارد پنل شود.')])]),
    !st.password_set?node('div','np-set-alert','⚠ پیش از هر کاری یک رمز بگذار.'):null,
    settingsField('رمز جدید',node('div','np-set-pw',[el('input',{id:'set-pw','class':'np-input',type:'password',dir:'ltr',autocomplete:'new-password',value:d.password,input:e=>{d.password=e.target.value;const s=strength(d.password),m=$('set-pw-meter');if(m){m.className='np-set-meter '+(s?s[1]:'');m.dataset.label=s?s[0]:'';}}}),eye])),
    el('div',{id:'set-pw-meter','class':'np-set-meter '+(pw?pw[1]:''),'data-label':pw?pw[0]:''},[el('i',{},'')]),
    settingsField('تکرار رمز',el('input',{'class':'np-input',type:'password',dir:'ltr',autocomplete:'new-password',value:d.password2,input:e=>{d.password2=e.target.value;}})),
    node('div','np-set-actions',[el('button',{type:'button','class':'np-button np-primary',disabled:settingsBusy,click:()=>settingsSave('password')},st.password_set?'تغییر رمز':'گذاشتن رمز')])
   ])
  ]),
  node('section','np-set-card',[
   node('div','np-set-head',[node('span','np-set-ico','🛠'),node('div','',[node('h3','','نگهداری'),node('p','','اطلاعات نسخه و ابزارهای پیشرفته.')])]),
   node('div','np-set-facts',[
    node('div','',[node('small','','نسخه NetPilot'),el('b',{dir:'ltr'},ver)]),
    node('div','',[node('small','','دستگاه'),el('b',{dir:'ltr'},target)]),
    node('div','',[node('small','','آدرس پنل'),el('b',{dir:'ltr'},sys.lan_ip||location.hostname||'—')])]),
   node('div','np-set-links',[
    el('button',{type:'button','class':'np-set-link',click:()=>go('system')},[node('span','','📊'),node('strong','','وضعیت سیستم و گزارش'),node('small','','حافظه، دما، راه‌اندازی دوباره')]),
    el('button',{type:'button','class':'np-set-link',click:()=>go('setup')},[node('span','','💾'),node('strong','','پشتیبان و بازگردانی'),node('small','','ذخیره تنظیمات در یک فایل')]),
    el('button',{type:'button','class':'np-set-link',click:()=>{window.location.href='/cgi-bin/luci/admin/status/overview';}},[node('span','','⚙'),node('strong','','LuCI پیشرفته'),node('small','','پنل اصلی OpenWrt برای تنظیمات تخصصی')])]),
   el('details',{'class':'np-set-more'},[
    el('summary',{},'بازگشت به نسخه قبلی NetPilot'),
    node('p','','اگر بعد از ارتقا مشکلی پیش آمد، این دستور را با SSH روی روتر اجرا کن. فایل‌ها و تنظیمات LAN، WAN، فایروال و Wi-Fi به وضعیت پیش از آخرین نصب برمی‌گردند.'),
    node('div','np-set-cmd',[el('code',{dir:'ltr'},rollback),button('کپی',()=>{try{navigator.clipboard.writeText(rollback).then(()=>info('دستور کپی شد.'),()=>info(rollback));}catch(e){info(rollback);}},'np-light np-small')])])
  ])
 ]);
}
function toggle(label,id,checked,onchange,disabled=false){
 return el('label',{class:'np-toggle-row'+(disabled?' disabled':'')},[
 node('span','',label),el('input',{id,type:'checkbox',checked:!!checked,disabled,change:e=>onchange(e.target.checked)}),node('span','np-toggle-track',[]) ]);
}
/* Bypass (0.15): one switch and a save bar on top; services, countries and custom targets as tabs. */
let bypassFilter='',bypassInput='';
function bypassKey(d){return JSON.stringify([!!d.enabled,[...d.services].sort(),[...d.countries].sort(),[...d.custom].sort()]);}
function bypassTarget(s){
 s=String(s||'').trim().toLowerCase().replace(/^\*\./,'');
 return cidrOk(s)||/^(?=.{1,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/.test(s)?s:'';
}
function bypassAddInput(){
 const parts=bypassInput.split(/[\s,]+/).filter(Boolean),bad=parts.filter(x=>!bypassTarget(x));
 if(bad.length)return info('نامعتبر: '+bad.slice(0,3).join('، ')+' (دامنه مثل example.com یا IPv4/CIDR).',true);
 const d=bypassDraft;for(const p of parts.map(bypassTarget))if(!d.custom.includes(p))d.custom.push(p);
 if(d.custom.length>100){d.custom=d.custom.slice(0,100);info('حداکثر ۱۰۰ مقصد دلخواه.',true);}
 bypassInput='';draw();
}
function bypass(){
 const b=controlState.bypass||{};
 const saved={enabled:!!b.enabled,scope:'lan',services:[...(b.services||[])],countries:[...(b.countries||[])],custom:[...(b.custom||[])]};
 if(!bypassDraft)bypassDraft=JSON.parse(JSON.stringify(saved));
 const d=bypassDraft,dirty=bypassKey(d)!==bypassKey(saved);
 const toggleIn=(group,id)=>{const i=d[group].indexOf(id);if(i<0)d[group].push(id);else d[group].splice(i,1);draw();};
 const services=(b.catalog||[]).filter(x=>!bypassFilter||(x.name+' '+x.id).toLowerCase().includes(bypassFilter.toLowerCase()));
 const countries=b.country_catalog||[];
 const needsDns=!b.dns_ready&&(d.services.length>0||d.custom.some(x=>!cidrOk(x)));
 const summary=[d.services.length?faNum(d.services.length)+' سرویس':'',d.countries.length?faNum(d.countries.length)+' کشور':'',d.custom.length?faNum(d.custom.length)+' مقصد دلخواه':''].filter(Boolean).join('، ')||'هنوز چیزی انتخاب نشده';
 const tab=(id,label,n)=>el('button',{type:'button','class':'np-seg-item'+(bypassTab===id?' on':''),click:()=>{bypassTab=id;draw();}},[label,n?node('span','np-byp-n',faNum(n)):null]);
 return node('div','np-page',[
  heading('Bypass و استثناها','سرویس‌ها و سایت‌هایی که بدون VPN و مستقیم باز می‌شوند',button('↻ تازه‌سازی',()=>refresh(true),'np-light')),
  node('section','np-byp-hero'+(d.enabled?' on':''),[
   node('div','np-byp-hero-main',[node('span','np-byp-hero-ico','↪'),node('div','',[node('strong','',d.enabled?'Bypass روشن است':'Bypass خاموش است'),node('p','',d.enabled?summary+' بدون VPN باز می‌شوند.':'همه ترافیک طبق مسیریابی هوشمند می‌رود؛ انتخاب‌ها ذخیره می‌مانند.')])]),
   el('label',{'class':'np-byp-switch'},[el('input',{type:'checkbox',checked:d.enabled,change:e=>{d.enabled=e.target.checked;draw();}}),node('span','','')]),
   node('div','np-byp-meta',[node('span','',(b.enabled?'ذخیره‌شده: روشن':'ذخیره‌شده: خاموش')),node('span','','رنج اعمال‌شده: '+faNum(b.applied?.prefixes||0)),node('span','',b.dns_ready?'موتور DNS: آماده':'موتور DNS: نصب نشده')])
  ]),
  dirty?node('div','np-byp-savebar',[node('span','','تغییرات ذخیره نشده‌اند.'),
   button('انصراف',()=>{bypassDraft=null;draw();},'np-light'),
   button('ذخیره و اعمال',()=>execute(manager.bypass_save,[JSON.stringify(d)],()=>{bypassDraft=null;}),'np-primary')]):null,
  needsDns||(!b.dns_ready&&d.enabled)?node('section','np-set-card np-byp-dns',[
   node('div','np-set-head',[node('span','np-set-ico','⚙'),node('div','',[node('h3','','موتور DNS لازم است'),node('p','','Bypass سرویس‌ها و دامنه‌ها به dnsmasq-full نیاز دارد. کشورها و IPها بدون آن هم کار می‌کنند. نصب از بسته‌های همراه نسخه انجام می‌شود و تنظیم DHCP حفظ می‌شود.')])]),
   button('آماده‌سازی DNS',()=>execute(manager.bypass_engine,[],()=>setTimeout(()=>refresh(true),4000)),'np-primary')]):null,
  node('div','np-seg np-byp-tabs',[tab('services','سرویس‌ها',d.services.length),tab('countries','کشورها',d.countries.length),tab('custom','مقصد دلخواه',d.custom.length)]),
  bypassTab==='services'?node('section','np-set-card',[
   node('div','np-byp-toolbar',[node('p','','روی هر سرویس بزن تا مستقیم باز شود. دامنه‌ها و زیردامنه‌هایش شامل می‌شوند.'),
    el('input',{'class':'np-search',type:'search',placeholder:'جستجوی سرویس…',value:bypassFilter,input:e=>{bypassFilter=e.target.value;const pos=e.target.selectionStart;draw();const i=document.querySelector('.np-byp-toolbar .np-search');if(i){i.focus();i.setSelectionRange(pos,pos);}}})]),
   node('div','np-byp-grid',services.map(x=>{const on=d.services.includes(x.id);
    return el('button',{type:'button','class':'np-byp-tile'+(on?' on':''),'aria-pressed':on?'true':'false',click:()=>toggleIn('services',x.id)},[node('span','np-byp-ico',x.icon||'↪'),node('strong','',x.name),node('span','np-byp-check',on?'✓':'')]);})),
   !services.length?node('div','np-wan-note','سرویسی با این نام نیست؛ در تب «مقصد دلخواه» دامنه‌اش را اضافه کن.'):null,
   el('details',{'class':'np-set-more'},[el('summary',{},'نکته‌ها'),node('ul','np-srv-tips',[
    node('li','','تشخیص دامنه با DNS همین روتر انجام می‌شود؛ اگر مرورگر یا گوشی DNS خصوصی (DoH) دارد، Bypass دامنه کار نمی‌کند.'),
    node('li','','بعد از تغییر، برنامه یا سایت را یک بار ببند و دوباره باز کن.'),
    node('li','','Bypass فیلترینگ اینترنت اصلی را دور نمی‌زند؛ فقط VPN را برای این مقصدها کنار می‌گذارد.')])])
  ]):null,
  bypassTab==='countries'?node('section','np-set-card',[
   node('div','np-byp-toolbar',[node('p','','همه IPهای ثبت‌شده در آن کشور مستقیم می‌روند. اول فهرست هر کشور را دریافت کن.')]),
   node('div','np-byp-grid',countries.map(x=>{const on=d.countries.includes(x.id);
    return node('div','np-byp-tile np-byp-country'+(on?' on':'')+(x.ready?'':' pending'),[
     el('button',{type:'button','class':'np-byp-hit',disabled:!x.ready,'aria-pressed':on?'true':'false',click:()=>toggleIn('countries',x.id)},[node('span','np-byp-ico',x.flag||'🏳'),node('strong','',x.name),node('small','',x.ready?faNum(x.prefixes)+' رنج':'دریافت نشده'),node('span','np-byp-check',on?'✓':'')]),
     el('button',{type:'button','class':'np-byp-dl',click:()=>execute(manager.bypass_country,[x.id],()=>setTimeout(()=>refresh(true),4000))},x.ready?'↻ به‌روزرسانی':'⬇ دریافت فهرست')]);})),
   node('small','np-dhcp-help','کشور ثبت IP همیشه با مکان واقعی سرور یا CDN یکی نیست.')
  ]):null,
  bypassTab==='custom'?node('section','np-set-card',[
   node('div','np-byp-toolbar',[node('p','','دامنه (همه زیردامنه‌ها هم شامل می‌شوند) یا IP و رنج. حداکثر ۱۰۰ مورد.')]),
   node('div','np-byp-add',[el('input',{'class':'np-input',dir:'ltr',placeholder:'example.com, 1.2.3.4, 203.0.113.0/24',value:bypassInput,input:e=>{bypassInput=e.target.value;},keydown:e=>{if(e.key==='Enter'){e.preventDefault();bypassInput=e.target.value;bypassAddInput();}}}),
    button('افزودن',()=>{const i=document.querySelector('.np-byp-add input');if(i)bypassInput=i.value;bypassAddInput();},'np-primary')]),
   d.custom.length?node('div','np-byp-chips',d.custom.map(x=>node('span','np-byp-chip',[el('bdi',{dir:'ltr'},x),el('button',{type:'button',title:'حذف',click:()=>{d.custom=d.custom.filter(y=>y!==x);draw();}},'×')]))):
    node('div','np-wan-note','مثلاً سایت بانک یا سامانه‌ای که با VPN باز نمی‌شود را اینجا اضافه کن.')
  ]):null,
  b.download_log||b.install_log?el('details',{'class':'np-set-card np-set-more'},[el('summary',{},'گزارش آخرین دریافت و نصب'),
   b.download_log?el('pre',{'class':'np-srv-conf',dir:'ltr'},b.download_log):null,b.install_log?el('pre',{'class':'np-srv-conf',dir:'ltr'},b.install_log):null]):null
 ]);
}
async function loadSystem(){try{const r=await manager.system_status();if(!r?.ok)throw Error(r?.message||'خطا');systemState=r;if(current==='system')draw();}catch(e){info(e.message,true);}}
let logFilter='',logLevel='all',logBusy=false;
function faNum(n,d=0){return Number(n||0).toLocaleString('fa-IR',{maximumFractionDigits:d,minimumFractionDigits:d});}
function uptimeText(sec){
 sec=Number(sec)||0;const d=Math.floor(sec/86400),h=Math.floor(sec%86400/3600),m=Math.floor(sec%3600/60);
 return [d?faNum(d)+' روز':'',h?faNum(h)+' ساعت':'',!d&&m?faNum(m)+' دقیقه':''].filter(Boolean).join(' و ')||'کمتر از یک دقیقه';
}
function gauge(label,pct,main,sub,icon){
 pct=Math.max(0,Math.min(100,pct||0));const tone=pct>=90?'bad':pct>=75?'warn':'good';
 return node('div','np-gauge '+tone,[node('div','np-gauge-head',[node('span','np-gauge-ico',icon),node('span','',label),node('b','',faNum(pct)+'٪')]),
  node('div','np-gauge-bar',el('i',{style:'width:'+pct+'%'},[])),node('div','np-gauge-foot',[node('strong','',main),node('small','',sub)])]);
}
async function loadLog(){
 if(logBusy)return;logBusy=true;draw();
 try{const r=await manager.system_log();if(!r?.ok)throw Error(r?.message||'خطا');systemLog=r.output||'';}catch(e){info(e.message,true);}finally{logBusy=false;draw();}
}
function logLines(){
 const q=logFilter.trim().toLowerCase();
 return String(systemLog||'').split('\n').filter(Boolean).map(l=>({l,lvl:/\b(err|error|crit|alert|emerg|fail(ed|ure)?)\b/i.test(l)?'err':/\b(warn|warning|notice)\b/i.test(l)?'warn':'info'}))
  .filter(x=>(logLevel==='all'||(logLevel==='err'?x.lvl==='err':x.lvl!=='info'))&&(!q||x.l.toLowerCase().includes(q)));
}
function logPanel(){
 const lines=systemLog?logLines():[],all=systemLog?String(systemLog).split('\n').filter(Boolean):[],errs=all.filter(l=>/\b(err|error|crit|fail(ed|ure)?)\b/i.test(l)).length;
 return node('div','np-panel np-log-panel',[
  node('div','np-log-head',[node('div','',[node('h3','','گزارش سیستم'),node('p','','۱۰۰ رویداد آخر روتر؛ سطرهایی که رمز یا کلید دارند حذف می‌شوند.')]),
   node('div','np-actions',[button(logBusy?'در حال خواندن…':systemLog?'↻ خواندن دوباره':'خواندن گزارش',loadLog,systemLog?'np-light':'np-primary'),
    systemLog?button('⬇ ذخیره',()=>{const url=URL.createObjectURL(new Blob([systemLog],{type:'text/plain'}));const a=document.createElement('a');a.href=url;a.download='netpilot-log-'+new Date().toISOString().slice(0,16).replace(/[:T]/g,'-')+'.txt';a.click();setTimeout(()=>URL.revokeObjectURL(url),2000);},'np-light'):null])]),
  systemLog?node('div','np-log-tools',[
   node('div','np-chips',[['all','همه ('+faNum(all.length)+')'],['warn','هشدار و خطا'],['err','فقط خطا ('+faNum(errs)+')']].map(([k,l])=>button(l,()=>{logLevel=k;draw();},'np-chip'+(logLevel===k?' on':'')))),
   el('input',{'class':'np-search',type:'search',placeholder:'جستجو در گزارش…',value:logFilter,input:e=>{logFilter=e.target.value;const box=$('np-log-box');if(box){box.replaceChildren(...logLines().map(x=>node('div','np-log-line '+x.lvl,x.l)));}}},[])]):null,
  systemLog?el('div',{id:'np-log-box','class':'np-log',dir:'ltr'},lines.length?lines.map(x=>node('div','np-log-line '+x.lvl,x.l)):[node('div','np-log-empty','موردی پیدا نشد.')]):
   node('div','np-log-placeholder',[node('span','','📄'),node('p','','گزارش فقط وقتی خوانده می‌شود که بخواهی؛ برای رفع مشکل یا فرستادن برای پشتیبان مفید است.')])]);
}
function system(){
 const s=systemState||{},mem=s.memory||{},disk=s.disk||{},ready=!!s.board;
 const memUsed=Math.max(0,(mem.total||0)-(mem.available??mem.free??0)),memPct=mem.total?memUsed/mem.total*100:0;
 const diskPct=disk.total?disk.used/disk.total*100:0,cpus=s.cpus||1,load=(s.load||[])[0]||0,loadPct=load/cpus*100;
 const temp=s.temperature,ver=setupState.version||'',target='نسخه '+(setupState.target==='x86-64'?'VMware / x86':setupState.target==='whw01'?'WHW01':setupState.target==='mx2000'?'MX2000':'OpenWrt');
 return node('div','np-page',[
  heading('وضعیت سیستم','سلامت سخت‌افزار و نرم‌افزار روتر، زنده',button('↻ تازه‌سازی',loadSystem,'np-light')),
  node('div','np-sys-top',[
   node('div','np-sys-hero',[
    node('div','np-sys-model',[node('small','','دستگاه'),node('strong','',ready?s.board:'در حال خواندن…'),node('span','',target)]),
    node('div','np-sys-facts',[
     node('div','',[node('small','','روشن از'),node('b','',ready?uptimeText(s.uptime):'—')]),
     node('div','',[node('small','','NetPilot'),el('b',{dir:'ltr'},ver||'—')]),
     node('div','',[node('small','','OpenWrt'),el('b',{dir:'ltr'},s.release?.version||'—')]),
     node('div','',[node('small','','هسته لینوکس'),el('b',{dir:'ltr'},s.kernel||'—')])]),
    node('div','np-sys-hero-actions',[button('راه‌اندازی دوباره',()=>{if(confirm('روتر راه‌اندازی دوباره شود؟ اینترنت همه دستگاه‌ها حدود یک تا دو دقیقه قطع می‌شود.'))execute(plus.reboot,[],()=>info('روتر در حال راه‌اندازی دوباره است؛ یکی دو دقیقه بعد صفحه را تازه کن.'));},'np-sys-reboot')])]),
   node('div','np-sys-gauges',[
    gauge('پردازنده',loadPct,'بار '+faNum(load,2),faNum(cpus)+' هسته؛ میانگین ۱ دقیقه','⚙'),
    gauge('حافظه RAM',memPct,fmtBytes(memUsed),'از '+fmtBytes(mem.total||0),'▤'),
    gauge('فضای ذخیره',diskPct,fmtBytes(disk.used||0),'آزاد: '+fmtBytes(disk.free||0),'▥'),
    temp!=null?gauge('دما',temp/90*100,faNum(temp)+'°C',temp>=75?'داغ است؛ تهویه را بررسی کن':'در محدوده عادی','🌡'):
     node('div','np-gauge muted',[node('div','np-gauge-head',[node('span','np-gauge-ico','🌡'),node('span','','دما')]),node('div','np-gauge-foot',[node('strong','','بدون حسگر'),node('small','','این دستگاه دما گزارش نمی‌کند')])])])]),
  node('div','np-panel np-sys-traffic',[node('div','np-log-head',[node('div','',[node('h3','','ترافیک زنده اینترنت'),node('p','','دریافت و ارسال روی WAN از زمانی که این صفحه باز است.')])]),buildPlot()]),
  logPanel()]);
}
/* ---- Setup wizard, DNS protection, backup and health check (netpilot_setup) ---- */
function wizardDraft(){
 const st=setupState,k='setup:wizard';
 if(!formDrafts[k])formDrafts[k]={lan_ip:st.lan?.ip||'',lan_mask:st.lan?.mask||'255.255.255.0',wan_proto:st.wan?.proto||'dhcp',wan_ip:st.wan?.ip||'',wan_mask:st.wan?.mask||'255.255.255.0',wan_gateway:st.wan?.gateway||'',wan_dns:(st.wan?.dns||[]).join(' '),pppoe_username:st.wan?.username||'',pppoe_password:'',hostname:st.hostname||'',timezone:st.timezone||'Asia/Tehran',password:'',password2:''};
 return formDrafts[k];
}
function wfield(label,key,placeholder='',type='text',help=''){
 const d=wizardDraft(),input=el('input',{id:'wz-'+key,type,placeholder,value:d[key]||'',autocomplete:type==='password'?'new-password':'off',dir:'ltr'},[]);
 input.addEventListener('input',e=>{d[key]=e.target.value;});
 return node('label','np-field',[node('span','',label),input,help?node('small','np-field-help',help):null]);
}
function wizardSteps(){
 const names=['شبکه داخلی','اینترنت','امنیت و سیستم','بازبینی'];
 return node('ol','np-steps',names.map((n,i)=>el('li',{'class':i===wizardStep?'active':i<wizardStep?'done':''},[node('span','np-step-num',i<wizardStep?'✓':String(i+1).replace(/\d/g,c=>'۰۱۲۳۴۵۶۷۸۹'[c])),node('span','',n)])));
}
function wizardBody(){
 const d=wizardDraft(),st=setupState;
 if(wizardStep===0)return [
  hint('این آدرسی است که کامپیوترها و گوشی‌های شبکه برای ورود به پنل استفاده می‌کنند. اگر نمی‌دانی، همین مقدار فعلی را نگه دار.'),
  node('div','np-form-grid',[wfield('IP ثابت روتر','lan_ip','192.168.1.1','text','مثال: 192.168.1.1 یا 10.10.0.1'),wfield('ماسک شبکه','lan_mask','255.255.255.0','text','برای اغلب شبکه‌ها 255.255.255.0')]),
  (st.ports||[]).length?node('div','np-ports',(st.ports||[]).map(p=>node('span','np-port '+(p.link?'up':'down'),[node('b','',p.name),node('small','',p.link?'لینک برقرار':'بدون کابل')]))):null,
  hint('پس از ذخیره، پنل به آدرس جدید منتقل می‌شود و باید ظرف ۵ دقیقه آن را تأیید کنی؛ در غیر این صورت آدرس قبلی خودکار برمی‌گردد و دسترسی از دست نمی‌رود.','info')];
 if(wizardStep===1){
  const proto=d.wan_proto;
  return [
  node('div','np-segmented',[['dhcp','خودکار (DHCP)'],['static','IP ثابت'],['pppoe','PPPoE']].map(([v,t])=>button(t,()=>{d.wan_proto=v;draw();},proto===v?'np-primary':'np-light'))),
  proto==='dhcp'?hint('آدرس از مودم یا شبکه بالادستی گرفته می‌شود. در VMware با شبکه NAT یا Bridged همین گزینه درست است.'):null,
  proto==='static'?node('div','np-form-grid',[wfield('IP اینترنت','wan_ip','192.168.0.2'),wfield('ماسک','wan_mask','255.255.255.0'),wfield('Gateway','wan_gateway','192.168.0.1')]):null,
  proto==='pppoe'?node('div','np-form-grid',[wfield('نام کاربری PPPoE','pppoe_username'),wfield('رمز PPPoE','pppoe_password','بدون تغییر','password')]):null,
  wfield('DNS دلخواه (اختیاری)','wan_dns','1.1.1.1 9.9.9.9','text','خالی بماند تا DNS سرویس‌دهنده استفاده شود'),
  node('div','np-keyvalue',[node('span','','وضعیت فعلی WAN'),node('strong','',st.wan?.status?.up?('متصل — '+(st.wan.status.ip||'')):'قطع')])];
 }
 if(wizardStep===2)return [
  node('div','np-form-grid',[wfield('رمز جدید مدیر','password','حداقل ۸ کاراکتر','password',st.password_set?'خالی بماند تا رمز فعلی حفظ شود':'برای امنیت پنل الزامی است'),wfield('تکرار رمز','password2','','password')]),
  node('div','np-form-grid',[wfield('نام دستگاه','hostname','NetPilot'),node('label','np-field',[node('span','','منطقه زمانی'),(()=>{const sel=el('select',{id:'wz-timezone'},(st.timezones||['Asia/Tehran','UTC']).map(z=>el('option',{value:z},z)));sel.value=d.timezone;sel.addEventListener('change',e=>{d.timezone=e.target.value;});return sel;})()])])];
 const lanChanged=d.lan_ip&&(d.lan_ip!==st.lan?.ip||d.lan_mask!==st.lan?.mask);
 return [node('div','np-review',[
  node('div','np-keyvalue',[node('span','','شبکه داخلی'),node('strong','np-mono',d.lan_ip+' / '+d.lan_mask+(lanChanged?'  (تغییر)':''))]),
  node('div','np-keyvalue',[node('span','','اینترنت'),node('strong','',{dhcp:'DHCP خودکار',static:'IP ثابت '+d.wan_ip,pppoe:'PPPoE '+d.pppoe_username}[d.wan_proto])]),
  node('div','np-keyvalue',[node('span','','رمز مدیر'),node('strong','',d.password?'تغییر می‌کند':(st.password_set?'بدون تغییر':'⚠ تنظیم نشده'))]),
  node('div','np-keyvalue',[node('span','','نام و منطقه زمانی'),node('strong','',(d.hostname||'—')+' · '+d.timezone)])]),
  lanChanged?hint('بعد از ذخیره به http://'+d.lan_ip+'/ منتقل می‌شوی. اگر کامپیوترت IP ثابت دارد، آن را روی «خودکار» بگذار یا دستی در همان شبکه تنظیم کن.','warn'):null];
}
function wizardValid(){
 const d=wizardDraft(),ipre=/^(\d{1,3}\.){3}\d{1,3}$/,ok=v=>ipre.test(v)&&v.split('.').every(n=>+n<=255);
 if(wizardStep===0&&(!ok(d.lan_ip)||!ok(d.lan_mask)))return 'IP یا ماسک شبکه داخلی نامعتبر است.';
 if(wizardStep===1&&d.wan_proto==='static'&&(!ok(d.wan_ip)||!ok(d.wan_mask)||!ok(d.wan_gateway)))return 'IP، ماسک یا Gateway اینترنت نامعتبر است.';
 if(wizardStep===1&&d.wan_proto==='pppoe'&&!d.pppoe_username)return 'نام کاربری PPPoE را وارد کن.';
 if(wizardStep===1&&d.wan_dns&&!d.wan_dns.split(/[ ,]+/).filter(Boolean).every(ok))return 'آدرس DNS نامعتبر است.';
 if(wizardStep===2&&d.password&&d.password.length<8)return 'رمز باید دست‌کم ۸ کاراکتر باشد.';
 if(wizardStep===2&&d.password!==d.password2)return 'تکرار رمز با رمز یکسان نیست.';
 if(wizardStep===2&&d.hostname&&!/^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$/.test(d.hostname))return 'نام دستگاه فقط حروف انگلیسی، عدد و خط تیره.';
 return '';
}
async function wizardApply(){
 const d=wizardDraft(),st=setupState,changedWan=d.wan_proto!==st.wan?.proto||d.wan_proto!=='dhcp'||(d.wan_dns||'')!==(st.wan?.dns||[]).join(' ');
 if(loading)return;loading=true;
 try{
  const r=await setup.apply(d.lan_ip,d.lan_mask,changedWan?d.wan_proto:'',d.wan_ip,d.wan_mask,d.wan_gateway,d.wan_dns,d.pppoe_username,d.pppoe_password,d.hostname!==st.hostname?d.hostname:'',d.timezone!==st.timezone?d.timezone:'',d.password);
  if(!r?.ok)throw Error(r?.message||'پاسخ نامعتبر');
  info(r.message);delete formDrafts['setup:wizard'];wizardStep=0;
  if(r.redirect){showRedirect(r.redirect);return;}
  await loadSetup();
 }catch(e){info('ذخیره ناموفق: '+e.message,true);}finally{loading=false;}
}
function showRedirect(url){
 const root=$('np-root');if(!root)return;
 let left=20;const count=node('strong','np-countdown','۲۰');
 root.replaceChildren(node('div','np-redirect',[node('h2','','آدرس روتر تغییر کرد'),node('p','','شبکه در حال راه‌اندازی دوباره است. اگر کامپیوترت آدرس را از روتر می‌گیرد، کابل یا Wi-Fi را یک بار قطع و وصل کن.'),count,el('a',{href:url,'class':'np-button np-primary'},'رفتن به '+url),node('small','','در صفحه جدید «تأیید آدرس جدید» را بزن؛ بدون تأیید، آدرس قبلی پس از ۵ دقیقه برمی‌گردد.')]));
 const t=setInterval(()=>{left--;count.textContent=String(Math.max(left,0)).replace(/\d/g,c=>'۰۱۲۳۴۵۶۷۸۹'[c]);if(left<=0){clearInterval(t);window.location.href=url;}},1000);
}
function dnsCard(){
 const d=setupState.dns||{},servers=(d.servers||[]).join(' ');
 return card('محافظت از نشت DNS','در حالت‌های VPN، پرس‌وجوهای DNS خود روتر هم از داخل تونل به DNS عمومی ارسال می‌شوند',[
  toggle('محافظت DNS فعال باشد','dns-protect',d.protect!==false,on=>{formDrafts['setup:dns-protect']=on;}),
  field('سرورهای DNS (حداکثر ۴)','dns-servers','1.1.1.1 9.9.9.9','text',servers),
  node('div','np-inline',[node('span','np-pill '+(d.active?'good':''),d.active?'اکنون از مسیر تونل':'در انتظار روشن شدن VPN'),button('ذخیره و اعمال',()=>execute(setup.dns,[formDrafts['setup:dns-protect']??(d.protect!==false),value('dns-servers')],()=>loadSetup()),'np-primary')]),
  hint('اگر تونل قطع شود، ترافیک کاربران مسدود می‌ماند ولی DNS روتر موقتاً از اینترنت مستقیم پاسخ می‌گیرد تا اتصال دوباره VPN ممکن باشد.')]);
}
function backupCard(){
 return card('پشتیبان و بازگردانی','پروفایل‌ها، اشتراک‌ها، کلیدها و تنظیمات NetPilot؛ تنظیمات شبکه و Wi-Fi شامل نمی‌شوند',[
  node('div','np-inline',[
   button('⬇ دریافت فایل پشتیبان',async()=>{try{const r=await setup.backup();if(!r?.ok)throw Error(r?.message);const bin=Uint8Array.from(atob(r.data),c=>c.charCodeAt(0));const url=URL.createObjectURL(new Blob([bin],{type:'application/gzip'}));const a=document.createElement('a');a.href=url;a.download=r.filename;a.click();setTimeout(()=>URL.revokeObjectURL(url),2000);info(r.message);}catch(e){info('پشتیبان‌گیری ناموفق: '+e.message,true);}},'np-primary'),
   el('label',{'class':'np-button np-light np-file'},['⬆ بازگردانی از فایل',el('input',{type:'file',accept:'.gz,.tgz,application/gzip',change:e=>{const f=e.target.files?.[0];e.target.value='';if(!f)return;if(f.size>6*1024*1024){info('فایل بیش از حد بزرگ است.',true);return;}if(!confirm('تنظیمات فعلی NetPilot با «'+f.name+'» جایگزین شود؟ یک نسخه از تنظیمات فعلی روی روتر نگه داشته می‌شود.'))return;const rd=new FileReader();rd.onload=()=>execute(setup.restore,[String(rd.result).split(',')[1]||''],()=>loadSetup());rd.readAsDataURL(f);}},[])])]),
  hint('فایل پشتیبان کلیدهای خصوصی و رمزهای VPN را دارد؛ آن را جایی امن نگه دار و برای کسی نفرست.','warn')]);
}
function setupPage(){
 const st=setupState;
 if(!st.ok)return node('div','np-page',[heading('راه‌اندازی و پشتیبان','در حال دریافت وضعیت…'),button('تلاش دوباره',loadSetup,'np-light')]);
 return node('div','np-page',[
 heading('راه‌اندازی و پشتیبان','آدرس شبکه، اینترنت، رمز مدیر، محافظت DNS و پشتیبان تنظیمات',button('↻ تازه‌سازی',loadSetup,'np-light')),
 st.lan?.pending?node('div','np-onboard warn',[node('div','',[node('strong','','آدرس جدید شبکه داخلی منتظر تأیید است'),node('p','','اگر این صفحه را از آدرس '+st.lan.pending+' می‌بینی، تأیید کن تا تغییر دائمی شود.')]),button('تأیید آدرس جدید',()=>execute(setup.confirm,[],()=>loadSetup()),'np-primary')]):null,
 card(st.setup_done?'تنظیمات پایه روتر':'راه‌اندازی اولیه',st.setup_done?'هر زمان می‌توانی این مراحل را دوباره انجام دهی':'چهار قدم کوتاه؛ هیچ چیز تا مرحله آخر ذخیره نمی‌شود',[
  wizardSteps(),node('div','np-wizard-body',wizardBody()),
  node('div','np-wizard-actions',[
   wizardStep>0?button('→ قبلی',()=>{wizardStep--;draw();},'np-light'):node('span','',''),
   wizardStep<3?button('بعدی ←',()=>{const e=wizardValid();if(e){info(e,true);return;}wizardStep++;draw();},'np-primary'):button('✓ ذخیره و اعمال',wizardApply,'np-primary')])],'np-wizard'),
 node('div','np-grid-two',[dnsCard(),backupCard()]),
 card('راه‌اندازی از کنسول','برای VMware یا وقتی پنل در دسترس نیست',[node('pre','np-code','netpilot-setup            منوی راه‌اندازی\nnetpilot-setup --status   نمایش آدرس‌ها'),hint('در نسخه OVF، کارت شبکه ۱ (eth0) شبکه داخلی و کارت شبکه ۲ (eth1) اینترنت است.')]),
 ]);
}
/* Health check (0.15): a score, checks grouped by area, a fix button per problem and a copyable report. */
const healthGroups=[
 ['net','🌐','اتصال اینترنت',['wan','gateway','internet','dns']],
 ['vpn','🛡','VPN',['tunnel','dnsguard']],
 ['sys','⚙','روتر',['clock','storage','iranlist','password']]];
const healthFix={wan:['تنظیم اینترنت','internet'],gateway:['تنظیم اینترنت','internet'],internet:['تنظیم اینترنت','internet'],dns:['DNS','security'],
 tunnel:['مرکز VPN','vpn'],dnsguard:['امنیت و DNS','security'],clock:['وضعیت سیستم','system'],storage:['وضعیت سیستم','system'],iranlist:['مسیریابی','routing'],password:['گذاشتن رمز','settings']};
function healthReport(r){
 const lines=['NetPilot '+(setupState.version||'')+' · '+(setupState.target||'')+' · '+new Date((r.time||Date.now()/1000)*1000).toLocaleString('en-GB'),r.message,''];
 for(const c of r.checks||[])lines.push((c.ok?'[OK]   ':'[FAIL] ')+c.label+': '+c.detail);
 return lines.join('\n');
}
function health(){
 const r=healthResult,checks=r?.checks||[],ok=checks.filter(c=>c.ok).length,bad=checks.length-ok;
 const pct=checks.length?Math.round(ok/checks.length*100):0,known=new Set(healthGroups.flatMap(g=>g[3]));
 const groups=healthGroups.map(([id,ico,title,ids])=>[id,ico,title,checks.filter(c=>ids.includes(c.id))]);
 const extra=checks.filter(c=>!known.has(c.id));if(extra.length)groups.push(['other','•','سایر',extra]);
 const row=c=>{const fix=healthFix[c.id];return node('div','np-hc-row'+(c.ok?'':' bad'),[
  node('span','np-hc-ico',c.ok?'✓':'!'),
  node('div','np-hc-text',[node('strong','',c.label),el('small',{dir:'auto'},c.detail||''),!c.ok&&c.fix?node('p','',c.fix):null]),
  !c.ok&&fix?button(fix[0]+' ←',()=>go(fix[1]),'np-small np-light'):null]);};
 return node('div','np-page',[
  heading('بررسی سلامت','اینترنت، DNS، تونل، ساعت و فضای روتر در چند ثانیه'),
  node('section','np-sec-hero np-hc-hero'+(!r?' idle':bad?' warn':''),[
   node('div','np-sec-ring',[el('div',{'class':'np-hc-gauge',style:'--p:'+(r?pct:0)},[node('b','',r?faNum(ok)+'/'+faNum(checks.length):healthBusy?'…':'؟')])]),
   node('div','np-hc-hero-text',[
    node('strong','',healthBusy&&!r?'در حال بررسی…':!r?'هنوز بررسی نشده':bad?faNum(bad)+' مورد نیاز به توجه دارد':'همه‌چیز سالم است'),
    node('p','',r?'آخرین بررسی: '+new Date((r.time||Date.now()/1000)*1000).toLocaleTimeString('fa-IR',{hour:'2-digit',minute:'2-digit'}):'حدود ۱۰ ثانیه طول می‌کشد.'),
    node('div','np-hc-actions',[
     el('button',{type:'button','class':'np-button np-hc-run',disabled:healthBusy,click:runHealth},healthBusy?'در حال بررسی…':'↻ بررسی دوباره'),
     r?el('button',{type:'button','class':'np-button np-hc-copy',click:()=>{const t=healthReport(r);try{navigator.clipboard.writeText(t).then(()=>info('گزارش کپی شد؛ برای پشتیبان بفرست.'),()=>downloadText('netpilot-health.txt',t));}catch(e){downloadText('netpilot-health.txt',t);}}},'⧉ کپی گزارش'):null])])
  ]),
  healthBusy&&!r?node('div','np-hc-skeleton',[0,1,2].map(()=>node('div','',''))):null,
  r?node('div','np-hc-groups',groups.filter(g=>g[3].length).map(([id,ico,title,list])=>{const gbad=list.filter(c=>!c.ok).length;
   return node('section','np-set-card np-hc-group'+(gbad?' bad':''),[
    node('div','np-hc-ghead',[node('span','np-set-ico',ico),node('h3','',title),node('span','np-hc-badge'+(gbad?' bad':''),gbad?faNum(gbad)+' مشکل':'سالم')]),
    ...list.sort((a,b)=>(a.ok?1:0)-(b.ok?1:0)).map(row)]);})):null,
  r&&!checks.some(c=>c.id==='tunnel')?node('small','np-dhcp-help','VPN خاموش است؛ بررسی تونل و محافظت DNS انجام نشد.'):null
 ]);
}
function draw(){
 const root=$('np-root');if(!root)return;
 root.className='np-shell '+(theme==='dark'?'dark':'light')+' font-'+fontPreference+' text-'+fontSizePreference;
 branding();
 const pages={dashboard,health,setup:setupPage,devices,dhcp,vpn,vpnserver,wifi,remote,routing,bypass,system,internet,security,settings};
 root.replaceChildren(nav(),node('main','np-main',[headerBar(),node('div','np-content',(pages[current]||dashboard)())]));
 const active=root.querySelector('.np-navitem.selected'),bar=active?.parentElement;
 if(bar&&bar.scrollWidth>bar.clientWidth)bar.scrollLeft=active.offsetLeft-(bar.clientWidth-active.offsetWidth)/2;
}
return view.extend({
 load:()=>Promise.all([base.status(),plus.monitor(),plus.routes(),next.status().catch(()=>({})),next.profiles().catch(()=>({profiles:[]})),manager.state().catch(()=>({})),setup.state().catch(()=>({}))]),
 render:function(data){
  sys=data[0]||{};stats=data[1]||{};routeState=data[2]||{rules:[]};diagnostics=data[3]||{};storedProfiles=data[4]?.profiles||[];controlState=data[5]||{};setupState=data[6]||{};lastDiag=Date.now();
  if(setupState.ok&&!setupState.setup_done)current='setup';
  try{themePref=localStorage.getItem('netpilot-theme')||'light';if(['light','dark','auto'].indexOf(themePref)<0)themePref='light';theme=resolveTheme();try{window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change',()=>{if(themePref==='auto'){theme=resolveTheme();draw();}});}catch(e){}if(localStorage.getItem('netpilot-font-schema')!=='0130'){localStorage.setItem('netpilot-font','iransans');localStorage.setItem('netpilot-font-schema','0130');}fontPreference=localStorage.getItem('netpilot-font')||'iransans';fontSizePreference=localStorage.getItem('netpilot-font-size')||'normal';}catch(e){}
  let fonts=document.createElement('link');fonts.rel='stylesheet';fonts.href=L.resource('netpilot/fonts.css')+'?v=0130';document.head.appendChild(fonts);
  for(const sheet of ['console.css','v09-additions.css','v014.css','theme.css']){const link=document.createElement('link');link.rel='stylesheet';link.href=L.resource('netpilot/'+sheet)+'?v=0162';document.head.appendChild(link);}
  let root=el('div',{id:'np-root',dir:'rtl','class':'np-shell light'},[]);
  requestAnimationFrame(draw);
  // No polling while the tab is hidden: each status call starts several processes on the router.
  poll.add(()=>document.hidden?Promise.resolve():refresh(false),5);
  document.addEventListener('visibilitychange',()=>{if(!document.hidden)refresh(true);});
  return root;
 },handleSave:null,handleSaveApply:null,handleReset:null
});
