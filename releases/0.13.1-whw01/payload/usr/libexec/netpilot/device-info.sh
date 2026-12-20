#!/bin/sh
# Exact OpenWrt board profile allowlist. No firmware flashing or port rewiring.
set -eu
BOARD="$(cat /tmp/sysinfo/board_name 2>/dev/null || echo unknown)"
MODEL="$(cat /tmp/sysinfo/model 2>/dev/null || echo unknown)"
SUPPORTED=yes
# On virtual x86, the board_name may be absent; the OpenWrt target is reliable.
TARGET=""
if [ -r /etc/openwrt_release ]; then
  . /etc/openwrt_release
  TARGET="${DISTRIB_TARGET:-}"
fi
case "$TARGET" in
  x86/64) FAMILY='VMware / x86-64'; WIFI='No physical Wi-Fi in VM'; WAN='eth1 (recommended)'; LAN='eth0 (recommended)' ;;
  *) : ;;
esac
case "$BOARD" in
  linksys,whw01) FAMILY='Linksys WHW01 V1'; WIFI='2.4GHz + 5GHz'; WAN='board-default'; LAN='board-default' ;;
  linksys,whw03|linksys_whw03)
    FAMILY='Linksys Velop WHW03 V1'; WIFI='2.4GHz + 5GHz + 5GHz'; WAN='board-default'; LAN='board-default' ;;
  linksys,whw03v2|linksys_whw03v2)
    FAMILY='Linksys Velop WHW03 V2'; WIFI='2.4GHz + 5GHz + 5GHz'; WAN='board-default'; LAN='board-default' ;;
  linksys,mx2000|linksys_mx2000)
    FAMILY='Linksys MX2000 (Atlas 6)'; WIFI='2.4GHz + 5GHz (Wi-Fi 6)'; WAN='board-default'; LAN='board-default' ;;
  google,wifi|google_wifi)
    FAMILY='Google Wifi first generation (AC-1304 / NLS-1304)'; WIFI='2.4GHz + 5GHz'; WAN='eth0'; LAN='eth1' ;;
  *) if [ "$TARGET" != 'x86/64' ]; then FAMILY='Unverified hardware'; WIFI='unknown'; WAN='unknown'; LAN='unknown'; SUPPORTED=no; fi ;;
esac
case "$BOARD $MODEL" in
  *[Nn]est*|*GJ2CQ*) SUPPORTED=no; FAMILY='Google Nest/GJ2CQ or unverified model' ;;
esac
case "${1:-info}" in
  check)
    printf 'Board: %s\nModel: %s\nProfile: %s\n' "$BOARD" "$MODEL" "$FAMILY"
    if [ "$SUPPORTED" != yes ]; then
      echo 'ERROR: board/model not explicitly supported; no changes applied.' >&2
      exit 2
    fi ;;
  info)
    printf 'board=%s\nmodel=%s\nprofile=%s\nsupported=%s\nwifi=%s\nwan_expected=%s\nlan_expected=%s\n' \
      "$BOARD" "$MODEL" "$FAMILY" "$SUPPORTED" "$WIFI" "$WAN" "$LAN" ;;
  *) echo 'Usage: device-info.sh [info|check]' >&2; exit 2 ;;
esac
