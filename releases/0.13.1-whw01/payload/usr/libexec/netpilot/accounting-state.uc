let fs=require('fs');
let data=json(fs.readfile('/var/run/netpilot-accounting-nft.json')||'{}');
let devices={};
for(let entry in data.nftables||[]) {
 let c=entry.counter;
 if(!c)continue;
 let m=match(c.name,/^([uv])_([0-9_]+)$/);
 if(!m)continue;
 let ip=replace(m[2],/_/g,'.');
 devices[ip]??={ip:ip,upload:0,download:0};
 devices[ip][m[1]=='u'?'upload':'download']=+c.bytes||0;
}
fs.writefile('/var/run/netpilot-accounting.json',sprintf('%J',{devices:devices,period:'since-boot-or-limit-edit'}));
