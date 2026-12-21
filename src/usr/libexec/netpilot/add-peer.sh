#!/bin/sh
# stdout = WireGuard client profile; never log output or the private key.
set -eu
exec 5>/var/lock/netpilot-wg-server.lock
flock -x 5
ENDPOINT="${1:-}"
NAME="${2:-user}"
case "$ENDPOINT" in ''|*[!A-Za-z0-9.:-]*) echo 'ERROR: invalid public endpoint'; exit 1;; esac
case "$NAME" in ''|*[!A-Za-z0-9_-]*) echo 'ERROR: invalid peer name'; exit 1;; esac
[ ${#ENDPOINT} -le 253 ] && [ ${#NAME} -le 30 ] || { echo 'ERROR: invalid value length'; exit 1; }
[ -s /etc/netpilot/wgserver.pub ] || { echo 'ERROR: initialize WireGuard server first'; exit 1; }
command -v wg >/dev/null 2>&1 || { echo 'ERROR: missing wg command'; exit 1; }
umask 077
mkdir -p /etc/netpilot/clients
COUNT="$(cat /etc/netpilot/next-peer 2>/dev/null || echo 2)"
case "$COUNT" in ''|*[!0-9]*) echo 'ERROR: invalid peer counter'; exit 1;; esac
[ "$COUNT" -ge 2 ] && [ "$COUNT" -le 254 ] || { echo 'ERROR: peer limit reached'; exit 1; }
PRIVFILE="/etc/netpilot/clients/$COUNT.key"
PUBFILE="/etc/netpilot/clients/$COUNT.pub"
[ ! -e "$PRIVFILE" ] && [ ! -e "$PUBFILE" ] || { echo 'ERROR: duplicate client slot'; exit 1; }
trap '[ "${DONE:-0}" = 1 ] || rm -f "$PRIVFILE" "$PUBFILE"' EXIT
wg genkey > "$PRIVFILE"
wg pubkey < "$PRIVFILE" > "$PUBFILE"
CLIENT_PRIVATE="$(cat "$PRIVFILE")"
# The router never needs the client private key again: it is shown once, then removed.
rm -f "$PRIVFILE"
PUBLIC="$(cat "$PUBFILE")"
SERVERPUB="$(cat /etc/netpilot/wgserver.pub)"
SERVER_ADDRESS="$(uci -q get network.wgserver.addresses || echo 10.91.0.1/24)"
PREFIX="${SERVER_ADDRESS%/*}";PREFIX="${PREFIX%.*}"
case "$PREFIX" in ''|*[!0-9.]*) echo 'ERROR: server subnet invalid';exit 1;;esac
DISPLAY_ENDPOINT="$ENDPOINT";case "$ENDPOINT" in *:*) DISPLAY_ENDPOINT="[$ENDPOINT]";;esac
uci set network."npwgserver_peer_$COUNT"=wireguard_wgserver
uci set network."npwgserver_peer_$COUNT".description="$NAME"
uci set network."npwgserver_peer_$COUNT".public_key="$PUBLIC"
uci add_list network."npwgserver_peer_$COUNT".allowed_ips="$PREFIX.$COUNT/32"
uci set network."npwgserver_peer_$COUNT".route_allowed_ips=1
uci commit network
# Apply live before netifd reload so existing peers keep their handshake.
wg set wgserver peer "$PUBLIC" allowed-ips "$PREFIX.$COUNT/32" || { echo 'ERROR: server is not running';exit 1; }
ubus call network reload '{}' >/dev/null
echo $((COUNT+1)) > /etc/netpilot/next-peer
DONE=1
printf 'OK: Configuration generated\n'
cat <<CONFIG
[Interface]
PrivateKey = $CLIENT_PRIVATE
Address = $PREFIX.$COUNT/32
DNS = 1.1.1.1

[Peer]
PublicKey = $SERVERPUB
Endpoint = ${DISPLAY_ENDPOINT}:51820
AllowedIPs = 0.0.0.0/0
PersistentKeepalive = 25
CONFIG
