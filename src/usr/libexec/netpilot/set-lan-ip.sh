#!/bin/sh
# Transactional change of the LAN address.
#
#   set-lan-ip.sh start [ip] [netmask]   switch, with automatic rollback after 300 s
#   set-lan-ip.sh apply ip netmask       switch now, no rollback (local console only)
#   set-lan-ip.sh confirm                keep the new address
#   set-lan-ip.sh rollback               return to the previous address
#   set-lan-ip.sh preflight [ip] [mask]  check only
#   set-lan-ip.sh status
#   set-lan-ip.sh normalize              store ipaddr/netmask instead of CIDR (same address)
#
# A change made from the web panel cuts the browser off the old address. Unless
# it is confirmed from the new address within $TIMEOUT seconds, the watchdog
# (netpilot-lan-guard) restores the previous network and DHCP configuration.
set -eu
BASE='/etc/netpilot/lan-migration'
TIMEOUT=300
log() { echo "NetPilot LAN: $*"; }

ip2int() {
 echo "$1" | awk -F. '{ print (($1 * 256 + $2) * 256 + $3) * 256 + $4 }'
}
valid_ip() {
 echo "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || return 1
 echo "$1" | awk -F. '{ for (i = 1; i <= 4; i++) if ($i > 255) exit 1 }'
}
prefix_of() {
 # Netmask to prefix length; fails for a non-contiguous mask.
 N="$(ip2int "$1")"; P=0; SEEN0=0
 for BIT in 31 30 29 28 27 26 25 24 23 22 21 20 19 18 17 16 15 14 13 12 11 10 9 8 7 6 5 4 3 2 1 0; do
  V=$(( (N >> BIT) & 1 ))
  if [ "$V" = 1 ]; then [ "$SEEN0" = 0 ] || return 1; P=$((P + 1)); else SEEN0=1; fi
 done
 echo "$P"
}

mask_of_prefix() {
 M=$(( (0xffffffff << (32 - $1)) & 0xffffffff ))
 echo "$(( (M >> 24) & 255 )).$(( (M >> 16) & 255 )).$(( (M >> 8) & 255 )).$(( M & 255 ))"
}
# OpenWrt 25.12 writes the LAN as `list ipaddr '192.168.1.1/24'` with no netmask.
# Every NetPilot reader expects ipaddr + netmask, so a single CIDR entry is
# rewritten into that equivalent form. Several addresses are left alone.
normalize() {
 V="$(uci -q get network.lan.ipaddr || true)"
 [ "$(echo "$V" | wc -w)" = 1 ] || return 0
 case "$V" in */*) :;; *) return 0;; esac
 A="${V%/*}"; P="${V#*/}"
 valid_ip "$A" || return 0
 case "$P" in ''|*[!0-9]*) return 0;; esac
 [ "$P" -ge 1 ] && [ "$P" -le 32 ] || return 0
 uci -q delete network.lan.ipaddr
 uci set network.lan.ipaddr="$A"
 uci set network.lan.netmask="$(mask_of_prefix "$P")"
 uci commit network
}

TARGET="${2:-192.168.41.1}"
MASK="${3:-255.255.255.0}"

preflight() {
 [ -f /etc/openwrt_release ] || { log 'OpenWrt required'; return 1; }
 [ "$(uci -q get network.lan.proto || true)" = static ] || { log 'network.lan must use static IPv4; nothing changed'; return 1; }
 [ -n "$(uci -q get dhcp.lan || true)" ] || { log 'DHCP LAN section missing'; return 1; }
 valid_ip "$TARGET" || { log "invalid address: $TARGET"; return 1; }
 valid_ip "$MASK" || { log "invalid netmask: $MASK"; return 1; }
 PREFIX="$(prefix_of "$MASK")" || { log "invalid netmask: $MASK"; return 1; }
 [ "$PREFIX" -ge 8 ] && [ "$PREFIX" -le 30 ] || { log 'netmask must be between /8 and /30'; return 1; }
 FIRST="$(echo "$TARGET" | cut -d. -f1)"; SECOND="$(echo "$TARGET" | cut -d. -f2)"
 case "$FIRST" in
  10) :;;
  172) [ "$SECOND" -ge 16 ] && [ "$SECOND" -le 31 ] || { log 'use a private address (10/8, 172.16/12, 192.168/16)'; return 1; };;
  192) [ "$SECOND" = 168 ] || { log 'use a private address (10/8, 172.16/12, 192.168/16)'; return 1; };;
  *) log 'use a private address (10/8, 172.16/12, 192.168/16)'; return 1;;
 esac
 T="$(ip2int "$TARGET")"; M="$(ip2int "$MASK")"
 HOST=$(( T & ~M & 0xffffffff ))
 [ "$HOST" != 0 ] && [ "$HOST" != $(( ~M & 0xffffffff )) ] || { log 'address is the network or broadcast address'; return 1; }
 NET=$(( T & M ))
 # The new LAN must not overlap a subnet reached through any other interface.
 LANDEV="$(uci -q get network.lan.device || echo br-lan)"
 OVERLAP="$(ip -4 route show 2>/dev/null | awk -v landev="$LANDEV" '
  $1 ~ /^[0-9.]+\/[0-9]+$/ && $0 !~ (" dev " landev "( |$)") { print $1 }' | while read -r R; do
   RN="$(ip2int "${R%/*}")"; RP="${R#*/}"
   SHORT="$PREFIX"; [ "$RP" -lt "$SHORT" ] && SHORT="$RP"
   SM=$(( (0xffffffff << (32 - SHORT)) & 0xffffffff ))
   [ $(( RN & SM )) != $(( NET & SM )) ] || echo "$R"
  done | head -1)"
 [ -z "$OVERLAP" ] || { log "the new LAN overlaps $OVERLAP, which is reached through another interface"; return 1; }
 return 0
}

write_config() {
 # Keep the DHCP pool inside the new subnet: start at .100 for /24 and wider,
 # otherwise from the second host, and never past the last usable address.
 PREFIX="$(prefix_of "$MASK")"
 SIZE=$(( 1 << (32 - PREFIX) ))
 if [ "$SIZE" -ge 256 ]; then START=100; LIMIT=150; else START=2; LIMIT=$(( SIZE - 4 )); [ "$LIMIT" -ge 1 ] || LIMIT=1; fi
 uci -q delete network.lan.ipaddr
 uci set network.lan.ipaddr="$TARGET"
 uci set network.lan.netmask="$MASK"
 uci set dhcp.lan.start="$START"
 uci set dhcp.lan.limit="$LIMIT"
 uci commit network
 uci commit dhcp
}

case "${1:-}" in
 preflight) preflight ;;
 normalize) normalize ;;
 start)
  normalize
  preflight || exit 1
  if [ "$(uci -q get network.lan.ipaddr || true)" = "$TARGET" ] && [ "$(uci -q get network.lan.netmask || true)" = "$MASK" ]; then
   log "LAN already uses $TARGET; nothing to change"; exit 0
  fi
  [ ! -e "$BASE/pending" ] || { log 'a LAN change is already waiting for confirmation'; exit 1; }
  mkdir -p "$BASE"; chmod 700 "$BASE"
  cp -p /etc/config/network "$BASE/network.before"
  cp -p /etc/config/dhcp "$BASE/dhcp.before"
  uci -q get network.lan.ipaddr > "$BASE/old-ip" || true
  printf '%s\n' "$TARGET" > "$BASE/pending"
  chmod 600 "$BASE"/*
  write_config
  /etc/init.d/netpilot-lan-guard start || { log 'cannot start rollback guard'; "$0" rollback; exit 1; }
  log "switching to $TARGET; confirm from http://$TARGET/ within $TIMEOUT seconds or it is undone"
  /etc/init.d/network reload || { "$0" rollback; exit 1; }
  /etc/init.d/dnsmasq restart || true
  ;;
 apply)
  [ $# -ge 3 ] || { echo 'Usage: set-lan-ip.sh apply ip netmask' >&2; exit 2; }
  normalize
  preflight || exit 1
  write_config
  /etc/init.d/network reload || true
  /etc/init.d/dnsmasq restart || true
  log "LAN address is now $TARGET/$MASK"
  ;;
 confirm)
  [ -f "$BASE/pending" ] || { log 'no LAN change pending'; exit 0; }
  [ "$(uci -q get network.lan.ipaddr || true)" = "$(cat "$BASE/pending")" ] || { log 'LAN address does not match the pending change'; exit 1; }
  rm -f "$BASE/pending"
  /etc/init.d/netpilot-lan-guard stop 2>/dev/null || true
  rm -f "$BASE/network.before" "$BASE/dhcp.before" "$BASE/old-ip"
  log "confirmed $(uci -q get network.lan.ipaddr)"
  ;;
 rollback)
  [ -f "$BASE/pending" ] || exit 0
  [ -s "$BASE/network.before" ] && [ -s "$BASE/dhcp.before" ] || { log 'missing rollback backup'; exit 1; }
  cp -p "$BASE/network.before" /etc/config/network
  cp -p "$BASE/dhcp.before" /etc/config/dhcp
  rm -f "$BASE/pending" "$BASE/network.before" "$BASE/dhcp.before" "$BASE/old-ip"
  [ "${NP_GUARD:-0}" = 1 ] || /etc/init.d/netpilot-lan-guard stop 2>/dev/null || true
  /etc/init.d/network reload || true
  /etc/init.d/dnsmasq restart || true
  log 'restored the previous LAN and DHCP configuration'
  ;;
 status)
  if [ -f "$BASE/pending" ]; then printf 'PENDING: %s\n' "$(cat "$BASE/pending")"
  else printf 'CONFIRMED: %s\n' "$(uci -q get network.lan.ipaddr || echo unknown)"; fi
  ;;
 *) echo 'Usage: set-lan-ip.sh preflight|start|apply|confirm|rollback|status|normalize [ip] [netmask]' >&2; exit 2 ;;
esac
