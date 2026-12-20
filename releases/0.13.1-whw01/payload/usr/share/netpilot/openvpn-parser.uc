'use strict';
// Parse provider configs as data. No imported directive can execute a command.
function tokens(line) {
 let out=[],word='',quote='',escaped=false;
 for(let i=0;i<length(line);i++){
  let ch=substr(line,i,1);
  if(escaped){word+=ch;escaped=false;continue;}
  if(ch=='\\'&&quote!="'"){escaped=true;continue;}
  if(quote){if(ch==quote)quote='';else word+=ch;continue;}
  if(ch=='"'||ch=="'"){quote=ch;continue;}
  if((ch=='#'||ch==';')&&!length(word))break;
  if(ch==' '||ch=='\t'){if(length(word)){push(out,word);word='';}continue;}
  word+=ch;
 }
 if(quote||escaped)die('نقل‌قول یا escape ناقص در کانفیگ OpenVPN');
 if(length(word))push(out,word);return out;
}
function q(s){return '"'+replace(replace(s,/\\/g,'\\\\'),/"/g,'\\"')+'"';}
function parse(a){
 if(type(a.content)!='string'||!length(a.content)||length(a.content)>262144||index(a.content,chr(0))>=0)die('فایل OpenVPN باید متن و حداکثر ۲۵۶KB باشد.');
 let text=replace(replace(a.content,/^\xEF\xBB\xBF/,''),/\r/g,''),files=a.files||{},out=[],warnings=[],inside='',block=[],client=false,remote=false,trust=false,auth=false,connection=false,username=a.username||'',password=a.password||'',keypass=a.key_password||'';
 for(let v in [username,password,keypass])if(type(v)!='string'||length(v)>256||match(v,/[\r\n]/)||index(v,chr(0))>=0)die('اطلاعات ورود نامعتبر');
 let blocks=['ca','cert','key','tls-auth','tls-crypt','tls-crypt-v2','extra-certs','crl-verify','auth-user-pass'];
 let safe=['client','tls-client','dev','dev-type','proto','remote','port','remote-random','remote-random-hostname','resolv-retry','nobind','persist-key','persist-tun','auth','cipher','data-ciphers','data-ciphers-fallback','auth-nocache','remote-cert-tls','remote-cert-ku','remote-cert-eku','verify-x509-name','peer-fingerprint','verb','mute','mute-replay-warnings','explicit-exit-notify','key-direction','tls-version-min','tls-version-max','tls-cipher','tls-ciphersuites','tls-cert-profile','float','connect-retry','connect-retry-max','connect-timeout','server-poll-timeout','inactive','reneg-sec','reneg-bytes','reneg-pkts','pull','route-nopull','ping','ping-restart','ping-exit','keepalive','sndbuf','rcvbuf','mssfix','tun-mtu','tun-mtu-extra','fragment','auth-retry','auth-user-pass','comp-lzo','compress','allow-compression','pull-filter','replay-window','replay-persist','tcp-nodelay','fast-io','auth-gen-token'];
 let ignored=['setenv','setenv-safe','ignore-unknown-option','block-outside-dns','register-dns','windows-driver','ip-win32','dhcp-option','redirect-gateway','redirect-private','route','route-ipv6','route-delay','route-method','ifconfig','ifconfig-ipv6','ifconfig-noexec','route-noexec','script-security','disable-dco'];
 // File-output directives are intentionally not allowed (including replay-persist).
 safe=filter(safe,k=>k!='replay-persist');
 let lines=split(text,'\n');
 for(let n=0;n<length(lines);n++){
  let line=trim(lines[n]);
  if(inside){
   if(line=='</'+inside+'>'){
    let content=join('\n',block)+'\n';
    if(inside=='auth-user-pass'){let rows=filter(split(content,'\n'),x=>length(x));if(length(rows)!=2)die('بلوک اطلاعات ورود باید دو خط داشته باشد.');if(!username){username=rows[0];password=rows[1];}push(out,'auth-user-pass');auth=true;}
    else {push(out,'<'+inside+'>\n'+content+'</'+inside+'>');if(inside=='ca')trust=true;}
    inside='';block=[];
   }else {if(match(line,/^<\/?[A-Za-z]/))die('بلوک گواهی نامعتبر در خط '+(n+1));push(block,lines[n]);}
   continue;
  }
  if(!length(line)||match(line,/^[#;]/))continue;
  if(line=='<connection>'){if(connection)die('بلوک connection تودرتو مجاز نیست.');connection=true;push(out,line);continue;}
  if(line=='</connection>'){if(!connection)die('بلوک connection نامعتبر');connection=false;push(out,line);continue;}
  let tag=match(line,/^<([a-z-]+)>$/);
  if(tag){if(index(blocks,tag[1])<0)die('بلوک پشتیبانی‌نشده در خط '+(n+1));inside=tag[1];continue;}
  let args=tokens(line);if(!length(args))continue;
  let key=replace(args[0],/^--/,'');
  if(index(ignored,key)>=0){if(index(warnings,key)<0)push(warnings,key);continue;}
  if(index(blocks,key)>=0&&key!='auth-user-pass'){
   if(args[1]=='[inline]')continue;
   if(key=='ca'&&args[1]=='/etc/ssl/certs/ca-certificates.crt'){trust=true;push(out,'ca '+q(args[1]));continue;}
   let name=args[1]||'';
   if(!length(name)||index(name,'/')>=0||index(name,'\\')>=0||type(files[name])!='string')die('فایل همراه برای '+key+' را نیز انتخاب کنید (خط '+(n+1)+').');
   let content=replace(files[name],/\r/g,'');
   if(length(content)>262144||match(content,/<\/?[a-z-]+>/)||index(content,chr(0))>=0)die('فایل همراه '+key+' نامعتبر است.');
   push(out,'<'+key+'>\n'+content+'\n</'+key+'>');if(key=='ca')trust=true;
   if(key=='tls-auth'&&args[2])push(out,'key-direction '+q(args[2]));continue;
  }
  if(index(safe,key)<0)die('دستور پشتیبانی‌نشده یا اجرایی «'+key+'» در خط '+(n+1)+'؛ فایل وارد نشد.');
  if(key=='client')client=true;
  if(key=='tls-client')client=true;
  if(key=='remote'){
   if(!args[1]||!match(args[1],/^[A-Za-z0-9][A-Za-z0-9._:-]*$/))die('آدرس remote نامعتبر در خط '+(n+1));
   if(args[2]&&(!match(args[2],/^[0-9]{1,5}$/)||+args[2]<1||+args[2]>65535))die('پورت remote نامعتبر');
   remote=true;
  }
  if(key=='dev'||key=='dev-type'){if(!match(args[1]||'',/^tun[0-9]*$/))die('فقط اتصال لایه ۳ با dev tun پشتیبانی می‌شود.');continue;}
  if(key=='auth-user-pass'){
   auth=true;
   if(args[1]&&args[1]!='[inline]'&&!username){
    let name=args[1];if(index(name,'/')>=0||index(name,'\\')>=0||type(files[name])!='string')die('اطلاعات ورود را در فرم وارد کنید یا فایل همراه auth-user-pass را انتخاب کنید.');
    let rows=split(trim(replace(files[name],/\r/g,'')),'\n');if(length(rows)!=2)die('فایل اطلاعات ورود باید دو خط داشته باشد.');if(!username){username=rows[0];password=rows[1];}
   }
   push(out,'auth-user-pass');continue;
  }
  if(key=='peer-fingerprint')trust=true;
  push(out,key+(length(args)>1?' '+join(' ',map(slice(args,1),q)):''));
 }
 if(inside||connection)die('بلوک گواهی یا connection بسته نشده است.');
 if(!client||!remote)die('کانفیگ باید client و remote معتبر داشته باشد.');
 if(!trust)die('گواهی CA، فایل همراه CA یا peer-fingerprint معتبر سرور لازم است.');
 if(auth&&(!username||!password))die('این کانفیگ نام کاربری و رمز می‌خواهد؛ فیلدهای ورود را تکمیل کنید.');
 for(let v in [username,password,keypass])if(length(v)>256||match(v,/[\r\n]/)||index(v,chr(0))>=0)die('اطلاعات ورود نامعتبر');
 let content=join('\n',out)+'\n';
 if((index(content,'ENCRYPTED PRIVATE KEY')>=0||index(content,'Proc-Type: 4,ENCRYPTED')>=0)&&!keypass)die('کلید رمزگذاری‌شده است؛ رمز کلید خصوصی را وارد کنید.');
 return {content:content,auth:username?username+'\n'+password+'\n':'',key_password:keypass,warnings:warnings};
}
return {parse:parse};
