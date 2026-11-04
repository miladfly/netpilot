#!/bin/sh
# Optional, explicit feature engine installation. Does not enable VPN/ports/routes.
set -eu
[ "$(id -u)" = 0 ] || exit 1
case "${1:-}" in
 wireguard) set -- wireguard-tools kmod-wireguard luci-proto-wireguard ;;
 openvpn) set -- openvpn-openssl ;;
 openconnect) set -- openconnect ;;
 singbox) set -- sing-box kmod-tun ;;
 tailscale) set -- tailscale ;;
 *) echo 'Usage: sh scripts/install-vpn-packages.sh wireguard|openvpn|openconnect|singbox|tailscale' >&2; exit 2;;
esac
apk update
apk add "$@"
echo 'Packages installed (if successful). No VPN profile was started or firewall port opened.'
