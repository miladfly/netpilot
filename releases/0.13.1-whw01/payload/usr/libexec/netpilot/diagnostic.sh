#!/bin/sh
# Diagnostic sockets are bound to a device with a tunnel-only routing table.
set -eu
ROUTE="${1:-active}";METHOD="${2:-ping}";HOST="${3:-1.1.1.1}"
case "$METHOD" in ping|https) :;; *) exit 1;; esac
case "$HOST" in ''|-*|*[!A-Za-z0-9.:-]*) echo 'ERROR: invalid host';exit 1;; esac
[ "${#HOST}" -le 253 ] || exit 1
case "$HOST" in *:*) echo 'ERROR: use an IPv4 address or hostname';exit 1;; esac
CONTROL=/usr/libexec/netpilot/vpn-control.sh
if [ "$ROUTE" = wan ]; then
 DEV="$(ubus call network.interface.wan status | jsonfilter -e '@.l3_device')"
 case "$DEV" in ''|*[!A-Za-z0-9_.:-]*) echo 'ERROR: WAN unavailable';exit 1;; esac
 GW="$(ip -4 route show default dev "$DEV" | awk '/via/{print $3;exit}')"
 ip -4 route replace unreachable default table 22190 metric 500
 if [ -n "$GW" ]; then
  ip -4 route replace default via "$GW" dev "$DEV" onlink table 22190 metric 10
 else ip -4 route replace default dev "$DEV" table 22190 metric 10;fi
 ip -4 rule show | grep -q "oif $DEV lookup 22190" || ip -4 rule add priority 10590 oif "$DEV" table 22190
else
 if [ "$ROUTE" != active ]; then
  case "$ROUTE" in p????????????) :;; *) echo 'ERROR: invalid profile';exit 1;; esac
  case "$ROUTE" in *[!p0-9a-f]*) exit 1;; esac
  export NP_PROFILE="$ROUTE"
  MODE="$(uci -q get "netpilot.$ROUTE.mode" || true)"
  ACTIVE="$(uci -q get netpilot.main.active_profile || true)"
  if [ "$ROUTE" != "$ACTIVE" ]; then
   [ "$MODE" = wireguard ] || { echo 'ERROR: connect this profile before testing it';exit 1; }
   # This creates only the independent probe interface; selected output stays unchanged.
   /usr/libexec/netpilot/profile-control.sh probe "$ROUTE" >/dev/null 2>&1 || true
  fi
 else MODE="$(uci -q get netpilot.main.proxy_mode || echo off)";fi
 case "$MODE" in off|blocked|'') echo 'ERROR: no active VPN';exit 1;; esac
 DEV="$("$CONTROL" device "$MODE")"
 "$CONTROL" prepare "$MODE" >/dev/null
fi
printf 'Route: %s | Device: %s | Target: %s | Test: %s\n' "$ROUTE" "$DEV" "$HOST" "$METHOD"
if [ "$METHOD" = ping ]; then
 if ping -4 -I "$DEV" -c 4 -W 2 "$HOST" 2>&1; then echo 'RESULT: PASS';else echo 'RESULT: FAIL';fi
else
 PATH_PART=/
 case "$HOST" in 1.1.1.1|1.0.0.1) PATH_PART=/cdn-cgi/trace;; esac
 BODY="$(mktemp /tmp/netpilot-diag.XXXXXX)";trap 'rm -f "$BODY"' EXIT
 if CODE="$(curl -4 -sS --proto '=https' --connect-timeout 3 --max-time 10 --interface "if!$DEV" --output "$BODY" --write-out '%{http_code}' "https://$HOST$PATH_PART")";then
  printf 'HTTPS status: %s\n' "$CODE"
  case "$CODE" in 2??|3??) [ "$PATH_PART" != /cdn-cgi/trace ] || sed -n '/^ip=/p' "$BODY";echo 'RESULT: PASS';; *) echo 'RESULT: FAIL';; esac
 else echo 'RESULT: FAIL';fi
fi
