'use strict';
function bridge(){return {
 log:{level:'warn'},dns:{servers:[{type:'udp',tag:'bootstrap',server:'1.1.1.1'},{type:'udp',tag:'remote',server:'1.1.1.1',detour:'proxy'}],final:'remote',strategy:'ipv4_only'},
 inbounds:[{type:'tun',tag:'netpilot-in',interface_name:'np-tun',address:['172.19.0.1/30'],auto_route:false,auto_redirect:false,strict_route:true,mtu:1400,stack:'gvisor'}],
 outbounds:[{type:'socks',tag:'proxy',server:'127.0.0.1',server_port:20809,version:'5'},{type:'direct',tag:'direct'}],
 route:{default_domain_resolver:'bootstrap',auto_detect_interface:false,rules:[{action:'sniff'},{protocol:'dns',action:'hijack-dns'}],rule_set:[],final:'proxy'}
};}
function config(outbound,port){return {log:{loglevel:'warning'},inbounds:[{tag:'netpilot-socks',listen:'127.0.0.1',port:port||20809,protocol:'socks',settings:{auth:'noauth',udp:true}}],outbounds:[outbound]};}
function prepared(outbound){return {engine:'xray',singbox:bridge(),xray:config(outbound,20809)};}
return {bridge:bridge,config:config,prepared:prepared};
