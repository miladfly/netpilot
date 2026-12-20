let c=require('uci').cursor();
c.foreach('netpilot','device_route',s=>{if(match(s.ip||'',/^[0-9.]{7,15}$/)&&match(s.mac||'',/^[a-f0-9]{2}(:[a-f0-9]{2}){5}$/)&&index(['direct','vpn'],s.route)>=0)printf('%s %s %s\n',s.ip,s.route,s.mac);});
