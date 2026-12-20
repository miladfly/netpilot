let fs=require('fs');
let path='/etc/netpilot/sing-box.json';
if(fs.stat(path)) {
 let cfg=json(fs.readfile(path));
 let ours=false;
 for(let inbound in cfg.inbounds||[])if(inbound.tag=='netpilot-in') {inbound.auto_route=false;inbound.auto_redirect=false;inbound.stack='gvisor';inbound.mtu=inbound.mtu||1400;ours=true;}
 if(ours&&cfg.dns)for(let server in cfg.dns.servers||[])if(server.tag=='bootstrap')delete server.detour;
 if(ours&&cfg.route){cfg.route.auto_detect_interface=false;cfg.route.rules=filter(cfg.route.rules||[],r=>r.outbound!='direct');cfg.route.rule_set=[];}
 fs.writefile(path,sprintf('%J',cfg));fs.chmod(path,0o600);
}
