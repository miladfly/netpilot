#!/bin/sh
# Points the router's resolver at public DNS servers while a tunnel is active.
#
#   dns-guard.sh 1   use netpilot.dns.server (queries leave through the tunnel)
#   dns-guard.sh 0   return the resolver to the settings it had before
#
# The ISP's resolvers usually refuse queries that arrive from a VPN address, so
# routing dnsmasq through the tunnel (apply-mode.sh) is paired with public
# servers here. Domain-specific entries (server=/example.lan/10.0.0.1) are kept.
# The original server list and noresolv value are stored once and restored on 0.
set -u
WANT="${1:-0}"
SEC="$(uci -q show dhcp | sed -n 's/^dhcp\.\([^.=]*\)=dnsmasq$/\1/p' | head -1)"
[ -n "$SEC" ] || exit 0
SAVED="$(uci -q get netpilot.dns.saved || echo 0)"
CHANGED=0

if [ "$WANT" = 1 ]; then
 SERVERS=''
 for S in $(uci -q get netpilot.dns.server); do
  case "$S" in *[!0-9.]*|'') continue;; esac
  SERVERS="$SERVERS $S"
 done
 [ -n "$SERVERS" ] || SERVERS=' 1.1.1.1 9.9.9.9'
 if [ "$SAVED" != 1 ]; then
  uci -q delete netpilot.dns.saved_server
  for S in $(uci -q get "dhcp.$SEC.server"); do uci add_list "netpilot.dns.saved_server=$S"; done
  uci set "netpilot.dns.saved_noresolv=$(uci -q get "dhcp.$SEC.noresolv" || echo 0)"
  uci set netpilot.dns.saved=1
  uci commit netpilot
 fi
 # Keep domain-specific forwarders, replace the plain upstream list.
 KEEP=''
 for S in $(uci -q get netpilot.dns.saved_server); do case "$S" in /*) KEEP="$KEEP $S";; esac; done
 NEW="$(echo $KEEP $SERVERS)"
 if [ "$(echo $(uci -q get "dhcp.$SEC.server"))" != "$NEW" ] || [ "$(uci -q get "dhcp.$SEC.noresolv")" != 1 ]; then
  uci -q delete "dhcp.$SEC.server"
  for S in $NEW; do uci add_list "dhcp.$SEC.server=$S"; done
  uci set "dhcp.$SEC.noresolv=1"
  CHANGED=1
 fi
elif [ "$SAVED" = 1 ]; then
 uci -q delete "dhcp.$SEC.server"
 for S in $(uci -q get netpilot.dns.saved_server); do uci add_list "dhcp.$SEC.server=$S"; done
 if [ "$(uci -q get netpilot.dns.saved_noresolv || echo 0)" = 1 ]; then uci set "dhcp.$SEC.noresolv=1"; else uci -q delete "dhcp.$SEC.noresolv"; fi
 uci -q delete netpilot.dns.saved_server
 uci -q delete netpilot.dns.saved_noresolv
 uci set netpilot.dns.saved=0
 uci commit netpilot
 CHANGED=1
fi

if [ "$CHANGED" = 1 ]; then
 uci commit dhcp
 [ "${NP_NO_DNS_RESTART:-0}" = 1 ] || /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
fi
echo "OK: resolver protection $WANT"
