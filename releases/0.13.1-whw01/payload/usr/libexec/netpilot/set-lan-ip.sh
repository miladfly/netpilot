#!/bin/sh
# Transactional LAN IP switch for default OpenWrt lan interface.
# The LuCI 'Confirm new LAN address' action cancels the rollback timer.
set -eu
TARGET='192.168.41.1'
BASE='/etc/netpilot/lan-migration'
TIMEOUT=300
log() { echo "NetPilot LAN: $*"; }
preflight() {
  [ -f /etc/openwrt_release ] || { log 'OpenWrt required'; return 1; }
  [ "$(uci -q get network.lan.proto)" = static ] || { log 'network.lan must use static IPv4; nothing changed'; return 1; }
  [ -n "$(uci -q get network.lan.ipaddr)" ] || { log 'LAN has no IPv4 address'; return 1; }
  [ "$(uci -q get network.lan.ipaddr)" = "$TARGET" ] && return 0
  [ -n "$(uci -q get dhcp.lan)" ] || { log 'DHCP LAN section missing'; return 1; }
  wanip="$(uci -q get network.wan.ipaddr || :)"
  case "$wanip" in 192.168.41.*) log 'WAN static subnet conflicts with 192.168.41.0/24'; return 1 ;; esac
  # Current DHCP/PPPoE WAN may acquire a conflicting subnet; inspect it before use.
  if ip -4 route 2>/dev/null | grep -q '^192\.168\.41\.0/24.*dev ' ; then
    log 'A 192.168.41.0/24 route already exists; check overlap before switching'
    return 1
  fi
  return 0
}
case "${1:-}" in
  preflight) preflight ;;
  start)
    preflight || exit 1
    if [ "$(uci -q get network.lan.ipaddr)" = "$TARGET" ]; then
      log "LAN already uses $TARGET; migration unnecessary"
      exit 0
    fi
    [ ! -e "$BASE/pending" ] || { log 'LAN migration already pending'; exit 1; }
    mkdir -p "$BASE"
    chmod 700 "$BASE"
    cp -p /etc/config/network "$BASE/network.before"
    cp -p /etc/config/dhcp "$BASE/dhcp.before"
    printf '%s\n' "$(uci -q get network.lan.ipaddr)" > "$BASE/old-ip"
    printf '%s\n' "$TARGET" > "$BASE/pending"
    chmod 600 "$BASE"/*
    uci set network.lan.ipaddr="$TARGET"
    uci set network.lan.netmask='255.255.255.0'
    uci set dhcp.lan.start='100'
    uci set dhcp.lan.limit='150'
    uci commit network
    uci commit dhcp
    /etc/init.d/netpilot-lan-guard start || { log 'Cannot start rollback guard'; "$0" rollback; exit 1; }
    log "Switching from $(cat "$BASE/old-ip") to $TARGET. Confirm in NetPilot within $TIMEOUT seconds."
    /etc/init.d/network reload || { "$0" rollback; exit 1; }
    /etc/init.d/dnsmasq restart || true
    log 'Browse http://192.168.41.1/cgi-bin/luci/admin/netpilot and confirm new address.'
    ;;
  confirm)
    [ -f "$BASE/pending" ] || { log 'No LAN migration pending'; exit 0; }
    [ "$(uci -q get network.lan.ipaddr)" = "$TARGET" ] || { log 'LAN IP does not match pending target'; exit 1; }
    rm -f "$BASE/pending"
    /etc/init.d/netpilot-lan-guard stop 2>/dev/null || true
    rm -f "$BASE/network.before" "$BASE/dhcp.before" "$BASE/old-ip"
    log "Confirmed $TARGET"
    ;;
  rollback)
    [ -f "$BASE/pending" ] || exit 0
    [ -s "$BASE/network.before" ] && [ -s "$BASE/dhcp.before" ] || { log 'Missing rollback backup'; exit 1; }
    cp -p "$BASE/network.before" /etc/config/network
    cp -p "$BASE/dhcp.before" /etc/config/dhcp
    rm -f "$BASE/pending" "$BASE/network.before" "$BASE/dhcp.before" "$BASE/old-ip"
    [ "${NP_GUARD:-0}" = 1 ] || /etc/init.d/netpilot-lan-guard stop 2>/dev/null || true
    /etc/init.d/network reload || true
    /etc/init.d/dnsmasq restart || true
    log 'Restored original LAN and DHCP configuration'
    ;;
  status)
    if [ -f "$BASE/pending" ]; then printf 'PENDING: %s\n' "$TARGET"; else printf 'CONFIRMED: %s\n' "$(uci -q get network.lan.ipaddr || echo unknown)"; fi
    ;;
  *) echo 'Usage: set-lan-ip.sh preflight|start|confirm|rollback|status' >&2; exit 2 ;;
esac
