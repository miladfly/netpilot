#!/bin/sh
set -eu
command -v wg >/dev/null 2>&1 || { echo 'ERROR: install wireguard-tools first'; exit 1; }
umask 077
mkdir -p /etc/netpilot
if [ ! -s /etc/netpilot/wgserver.key ]; then wg genkey > /etc/netpilot/wgserver.key || exit 1; fi
PRIVATE="$(cat /etc/netpilot/wgserver.key)"
wg pubkey < /etc/netpilot/wgserver.key > /etc/netpilot/wgserver.pub
uci -q delete network.wgserver || true
uci set network.wgserver=interface
uci set network.wgserver.proto=wireguard
uci set network.wgserver.private_key="$PRIVATE"
uci set network.wgserver.listen_port=51820
uci add_list network.wgserver.addresses=10.91.0.1/24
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
uci -q delete firewall.netpilot_server_to_lan || true
uci set firewall.netpilot_server_to_lan=forwarding
uci set firewall.netpilot_server_to_lan.src=netpilot_server
uci set firewall.netpilot_server_to_lan.dest=lan
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1 || true
/sbin/ifup wgserver >/dev/null 2>&1 || true
echo 'OK: WireGuard server initialized'
