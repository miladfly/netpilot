#!/bin/sh
set -eu
command -v wg >/dev/null 2>&1 || { echo 'ERROR: install wireguard-tools first'; exit 1; }
umask 077
exec 5>/var/lock/netpilot-wg-server.lock
flock -x 5
mkdir -p /etc/netpilot
if [ ! -s /etc/netpilot/wgserver.key ]; then wg genkey > /etc/netpilot/wgserver.key || exit 1; fi
PRIVATE="$(cat /etc/netpilot/wgserver.key)"
wg pubkey < /etc/netpilot/wgserver.key > /etc/netpilot/wgserver.pub
ADDRESS="$(uci -q get network.wgserver.addresses || echo 10.91.0.1/24)"
if ! uci -q get network.wgserver.proto >/dev/null && ip -4 addr show | grep -q 'inet 10\.91\.';then ADDRESS=10.203.91.1/24;fi
uci -q delete network.wgserver || true
uci set network.wgserver=interface
uci set network.wgserver.proto=wireguard
uci set network.wgserver.private_key="$PRIVATE"
uci set network.wgserver.listen_port=51820
uci add_list "network.wgserver.addresses=$ADDRESS"
uci commit network
# Dedicated NAT/forwarding zone, with named sections for idempotence.
uci -q delete firewall.netpilot_server_zone || true
uci set firewall.netpilot_server_zone=zone
uci set firewall.netpilot_server_zone.name=netpilot_server
uci add_list firewall.netpilot_server_zone.network=wgserver
uci set firewall.netpilot_server_zone.input=REJECT
uci set firewall.netpilot_server_zone.output=ACCEPT
uci set firewall.netpilot_server_zone.forward=REJECT
uci set firewall.netpilot_server_zone.masq=1
uci -q delete firewall.netpilot_server_forward || true
uci set firewall.netpilot_server_forward=forwarding
uci set firewall.netpilot_server_forward.src=netpilot_server
uci set firewall.netpilot_server_forward.dest=wan
uci -q delete firewall.netpilot_wg_in || true
uci set firewall.netpilot_wg_in=rule
uci set firewall.netpilot_wg_in.name='NetPilot-WireGuard-Server'
uci set firewall.netpilot_wg_in.src=wan
uci set firewall.netpilot_wg_in.proto=udp
uci set firewall.netpilot_wg_in.dest_port=51820
uci set firewall.netpilot_wg_in.target=ACCEPT
# Remote clients reach only the internet by default. Access to the home LAN
# is opt-in: uci set netpilot.main.server_lan_access=1
uci -q delete firewall.netpilot_server_to_lan || true
if [ "$(uci -q get netpilot.main.server_lan_access || echo 0)" = 1 ]; then
 uci set firewall.netpilot_server_to_lan=forwarding
 uci set firewall.netpilot_server_to_lan.src=netpilot_server
 uci set firewall.netpilot_server_to_lan.dest=lan
fi
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1 || { echo 'ERROR: server firewall reload failed';exit 1; }
ubus call network reload '{}' >/dev/null
for WAIT in $(seq 1 15);do ubus list network.interface.wgserver | grep -q . && break;sleep 1;done
if ! ip -o link show dev wgserver 2>/dev/null | grep -q '<[^>]*UP';then
 /sbin/ifup wgserver >/dev/null 2>&1 || { echo 'ERROR: WireGuard server failed to start';exit 1; }
fi
for WAIT in $(seq 1 15);do ip -o link show dev wgserver 2>/dev/null | grep -q '<[^>]*UP' && break;sleep 1;done
ip -o link show dev wgserver 2>/dev/null | grep -q '<[^>]*UP' || { echo 'ERROR: server interface is not up';exit 1; }
echo 'OK: WireGuard server initialized'
