#!/bin/sh
set -eu
exec 9>/var/lock/netpilot-install.lock
flock -n 9 || { echo 'ERROR: another install is running'; exit 1; }
case "${1:-}" in
 wireguard) set -- wireguard-tools kmod-wireguard luci-proto-wireguard;;
 singbox) set -- sing-box kmod-tun;;
 openvpn) set -- openvpn-openssl;;
 openconnect) set -- openconnect luci-proto-openconnect;;
 tailscale) set -- tailscale;;
 l2tp) set -- xl2tpd ppp-mod-pppol2tp;;
 pptp) set -- ppp-mod-pptp;;
 *) exit 2;;
esac
apk update
apk add "$@"
echo 'OK: engine installed; import a profile before connecting'
