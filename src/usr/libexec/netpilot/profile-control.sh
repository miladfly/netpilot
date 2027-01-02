#!/bin/sh
# Serialize profile materialization with manual selection, diagnostics and failover.
set -eu
umask 077
exec 7>/var/lock/netpilot-profile.lock
flock -x 7
ACTION="${1:-}"
ID="${2:-}"
step(){ printf '%s\t%s\n' "$(date +%s)" "$1" >>"/var/run/netpilot-connect.${ID:-off}"; }

if [ "$ACTION" = disconnect ]; then
 : >/var/run/netpilot-connect.off
 uci set netpilot.failover.enabled=0;uci commit netpilot
 /usr/libexec/netpilot/apply-mode.sh off >/dev/null
 for mode in wireguard proxy openvpn openconnect awg l2tp pptp; do /usr/libexec/netpilot/vpn-control.sh stop "$mode" >/dev/null 2>&1 || true;done
 for name in $(uci show netpilot | sed -n 's/^netpilot\.\(p[0-9a-f]*\)=vpn_profile$/\1/p'); do
  dev="$(uci -q get "netpilot.$name.device" || true)";[ -z "$dev" ] || ifdown "$dev" >/dev/null 2>&1 || true
 done
 uci set netpilot.main.proxy_mode=off;uci -q delete netpilot.main.active_profile || true;uci commit netpilot
 step disconnected
 echo 'OK: VPN disconnected; firewall output remains blocked';exit 0
fi
case "$ID" in p????????????) :;; *) echo 'ERROR: invalid profile'; exit 1;; esac
case "$ID" in *[!p0-9a-f]*) exit 1;; esac
MODE="$(uci -q get "netpilot.$ID.mode" || true)"
case "$MODE" in wireguard|proxy|openvpn|openconnect|awg|l2tp|pptp) :;; *) exit 1;; esac
CONTROL="${NP_CONTROL:-/usr/libexec/netpilot/vpn-control.sh}"
APPLY="${NP_APPLY:-/usr/libexec/netpilot/apply-mode.sh}"
CLI="${NP_PROFILES:-/usr/libexec/netpilot/profiles.uc}"
export NP_PROFILE="$ID"
check_enabled(){
 [ "${NP_FAILOVER_SWITCH:-0}" != 1 ] || {
  [ "$(uci -q get netpilot.failover.enabled || echo 0)" = 1 ] &&
  { [ -z "${NP_FAILOVER_ORDER:-}" ] || [ "$(uci -q get netpilot.failover.profile_order || true)" = "$NP_FAILOVER_ORDER" ]; }
 }
}
check_enabled || exit 1
prepare(){
 # WireGuard and netifd profiles each own an independent interface. Repeated
 # health checks never reload netifd or replace another profile's credentials.
 DEV="$(uci -q get "netpilot.$ID.device" || true)"
 if { [ -n "$DEV" ] && ! uci -q get "network.$DEV.proto" >/dev/null; } || { [ -z "$DEV" ] && [ "$(cat "/var/run/netpilot-materialized.$MODE" 2>/dev/null)" != "$ID" ]; }; then
  ucode "$CLI" materialize "$ID" | grep -q '"ok": true\|"ok":true' || return 1
  echo "$ID" >"/var/run/netpilot-materialized.$MODE"
  case "$MODE" in wireguard|openconnect|l2tp|pptp)
   ubus call network reload '{}' >/dev/null
   for WAIT in 1 2 3; do ubus list "network.interface.$DEV" | grep -q . && break;sleep 1;done;; esac
 fi
 "$CONTROL" start "$MODE" >/dev/null
}
case "$ACTION" in
 probe)
  # Non-netifd engines share their runtime instance. Never replace an active
  # same-engine profile just to probe an inactive profile.
  ACTIVE="$(uci -q get netpilot.main.active_profile || true)"
  ACTIVE_MODE="$(uci -q get netpilot.main.proxy_mode || echo off)"
  case "$MODE" in proxy|openvpn|awg)
   [ "$ACTIVE" = "$ID" ] || [ "$ACTIVE_MODE" != "$MODE" ] || { echo 'ERROR: shared engine busy'; exit 1; };; esac
  prepare
  "$CONTROL" probe "$MODE";;
 connect)
  /etc/init.d/netpilot-boot-guard enable
  : >"/var/run/netpilot-connect.$ID"
  step selected
  check_enabled || exit 1
  OLD="$(uci -q get netpilot.main.active_profile || true)"
  # Install a closed guard before touching a shared instance or its config.
  "$APPLY" blocked >/dev/null
  step guard
  case "$MODE" in proxy|openvpn|awg) "$CONTROL" stop "$MODE" >/dev/null 2>&1 || true;; esac
  if ! prepare; then
   uci set netpilot.main.proxy_mode=blocked;uci commit netpilot
   echo 'ERROR: profile engine failed to start';exit 1
  fi
  check_enabled || exit 1
  step prepared
  if "$APPLY" "$MODE" >/dev/null; then
   check_enabled || { "$APPLY" blocked >/dev/null; exit 1; }
   uci set "netpilot.main.active_profile=$ID"
   uci set "netpilot.main.proxy_mode=$MODE"
   uci commit netpilot
   date +%s > /var/run/netpilot-profile-connected
   rm -f "/var/run/netpilot-health.$ID"
   step routed
   if "$CONTROL" probe "$MODE" >/dev/null 2>&1;then step probe_ok;else step probe_failed;fi
   echo 'OK: profile selected; inspect tunnel health for verified connectivity'
  else
   uci set netpilot.main.proxy_mode=blocked; uci commit netpilot
   "$APPLY" blocked >/dev/null
   exit 1
  fi;;
 *) exit 2;;
esac
