#!/bin/sh
set -eu
uci -q delete firewall.netpilot_client_zone || true
uci set firewall.netpilot_client_zone=zone
uci set firewall.netpilot_client_zone.name=netpilot_client
uci add_list firewall.netpilot_client_zone.network=wgclient
uci set firewall.netpilot_client_zone.input=REJECT
uci set firewall.netpilot_client_zone.output=ACCEPT
uci set firewall.netpilot_client_zone.forward=REJECT
uci set firewall.netpilot_client_zone.masq=1
uci set firewall.netpilot_client_zone.mtu_fix=1
uci -q delete firewall.netpilot_client_forward || true
uci set firewall.netpilot_client_forward=forwarding
uci set firewall.netpilot_client_forward.src=lan
uci set firewall.netpilot_client_forward.dest=netpilot_client
uci commit firewall
/etc/init.d/firewall reload >/dev/null 2>&1 || true
echo 'OK: WireGuard firewall zone configured'
