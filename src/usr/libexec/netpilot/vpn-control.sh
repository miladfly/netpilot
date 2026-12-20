#!/bin/sh
# One execution path for manual switching and the failover controller.
set -eu
umask 077
MODE="${2:-}"
case "$MODE" in wireguard|proxy|openvpn|openconnect|awg|l2tp|pptp) :;; *) echo 'ERROR: invalid VPN'; exit 1;; esac
PROFILE="${NP_PROFILE:-$(uci -q get netpilot.main.active_profile || true)}"
PROFILE_DEV=''
PROFILE_TABLE=''
case "$PROFILE" in p????????????)
 case "$PROFILE" in *[!p0-9a-f]*) exit 1;; esac
 if [ "$(uci -q get "netpilot.$PROFILE.mode" || true)" = "$MODE" ]; then
  PROFILE_DEV="$(uci -q get "netpilot.$PROFILE.device" || true)"
  PROFILE_TABLE="$(uci -q get "netpilot.$PROFILE.table" || true)"
 else PROFILE='';fi;; esac
device() {
 if [ -n "$PROFILE_DEV" ]; then
  case "$MODE" in wireguard) echo "$PROFILE_DEV";; *) ubus call "network.interface.$PROFILE_DEV" status 2>/dev/null | jsonfilter -e '@.l3_device';; esac
  return
 fi
 case "$MODE" in
  wireguard) echo wgclient;; proxy) echo np-tun;; openvpn) echo np-ovpn;; openconnect) ubus call network.interface.np_openconnect status 2>/dev/null | jsonfilter -e '@.l3_device';; awg) echo awgclient;;
  l2tp|pptp) ubus call "network.interface.np_$MODE" status 2>/dev/null | jsonfilter -e '@.l3_device';;
 esac
}
netif_start() {
 ubus call "network.interface.$1" status 2>/dev/null | jsonfilter -e '@.up' -e '@.pending' | grep -q true || ifup "$1"
}
start() {
 case "$MODE" in
  wireguard) netif_start "${PROFILE_DEV:-wgclient}";;
  proxy)
   if [ "$(cat /etc/netpilot/proxy-engine 2>/dev/null)" = xray ];then
    XHASH="$(sha256sum /etc/netpilot/xray.json | cut -d' ' -f1)"
    if [ "$(cat /var/run/netpilot-xray.sha 2>/dev/null)" != "$XHASH" ] || ! /etc/init.d/netpilot-xray running;then /etc/init.d/netpilot-xray restart;echo "$XHASH" >/var/run/netpilot-xray.sha;fi
   else /etc/init.d/netpilot-xray stop >/dev/null 2>&1 || true;fi
   HASH="$(sha256sum /etc/netpilot/sing-box.json | cut -d' ' -f1)"
   if [ "$(cat /var/run/netpilot-proxy.sha 2>/dev/null)" != "$HASH" ] || ! /etc/init.d/netpilot-proxy running; then
    /etc/init.d/netpilot-proxy restart
    echo "$HASH" >/var/run/netpilot-proxy.sha
   fi
   for WAIT in 1 2 3; do ip link show np-tun >/dev/null 2>&1 && break; sleep 1; done
   ip link show np-tun >/dev/null 2>&1;;
  openvpn) /etc/init.d/netpilot-openvpn start;;
  openconnect) netif_start "${PROFILE_DEV:-np_openconnect}";;
  awg) if command -v netpilot-awg >/dev/null 2>&1; then /etc/init.d/netpilot-awg running || /etc/init.d/netpilot-awg restart; else command -v awg-quick >/dev/null && { ip link show awgclient >/dev/null 2>&1 || awg-quick up /etc/netpilot/awg/awgclient.conf; }; fi;;
  l2tp|pptp) netif_start "${PROFILE_DEV:-np_$MODE}";;
 esac
}
case "${1:-}" in
 device) device;;
 start) start >/dev/null 2>&1 || { echo 'ERROR: VPN engine/profile failed to start'; exit 1; }; echo 'OK: VPN startup requested';;
 stop)
  case "$MODE" in wireguard) ifdown "${PROFILE_DEV:-wgclient}";; proxy) /etc/init.d/netpilot-proxy stop;/etc/init.d/netpilot-xray stop;; openvpn) /etc/init.d/netpilot-openvpn stop;; openconnect) ifdown "${PROFILE_DEV:-np_openconnect}";; awg) if command -v netpilot-awg >/dev/null 2>&1; then /etc/init.d/netpilot-awg stop; else awg-quick down /etc/netpilot/awg/awgclient.conf; fi;; l2tp|pptp) ifdown "${PROFILE_DEV:-np_$MODE}";; esac;;
 probe|prepare)
  DEV="$(device)"
  case "$DEV" in ''|*[!a-zA-Z0-9_.:-]*) exit 1;; esac
  ip link show dev "$DEV" >/dev/null 2>&1 || exit 1
  case "$MODE" in wireguard) N=0;; proxy) N=1;; openvpn) N=2;; openconnect) N=3;; awg) N=4;; l2tp) N=5;; pptp) N=6;; esac
  TABLE=$((22100 + N)); PRIORITY=$((10600 + N))
  if [ -n "$PROFILE_TABLE" ]; then
   case "$PROFILE_TABLE" in 230[0-9][0-9]) TABLE="$PROFILE_TABLE"; PRIORITY="$PROFILE_TABLE";; *) exit 1;; esac
  fi
  HEALTH="${PROFILE:-$MODE}"
  # A restarted shared TUN may reuse its name. Retire only our previous
  # per-device probe rules so an old unreachable table cannot shadow this one.
  ip -4 rule show | awk -v dev="$DEV" -v current="$TABLE" '
   index($0,"oif " dev " lookup ") && $NF!=current && (($NF>=22100 && $NF<=22190)||($NF>=23000 && $NF<=23099)) {gsub(":","",$1);print $1, $NF}' | while read -r old_priority old_table; do
   ip -4 rule del priority "$old_priority" oif "$DEV" table "$old_table" 2>/dev/null || true
  done
  # Socket-bound probes have a tunnel-only table, including an unreachable
  # fallback. A healthy WAN alone can never satisfy a VPN health check.
  ip -4 route replace unreachable default table "$TABLE" metric 500
  ip -4 route replace default dev "$DEV" table "$TABLE" metric 10
  ip -4 rule show | grep -q "oif $DEV lookup $TABLE" || ip -4 rule add priority "$PRIORITY" oif "$DEV" lookup "$TABLE"
  [ "$1" != prepare ] || { echo 'OK: probe routes prepared'; exit 0; }
  TIMEOUT="${NP_HEALTH_TIMEOUT:-4}"
  case "$TIMEOUT" in ''|*[!0-9]*) exit 1;;esac
  [ "$TIMEOUT" -ge 2 ] && [ "$TIMEOUT" -le 15 ] || exit 1
  if [ "${NP_HEALTH_METHOD:-https}" = ping ];then
   TARGET="${NP_HEALTH_TARGET:-1.1.1.1}"
   case "$TARGET" in ''|*[!0-9.]*) exit 1;;esac
   if ping -4 -I "$DEV" -c 1 -W "$TIMEOUT" "$TARGET" >/dev/null 2>&1;then echo "$(date +%s) ok" >"/var/run/netpilot-health.$HEALTH";echo 'OK: tunnel ICMP probe passed';exit 0;fi
   echo "$(date +%s) failed" >"/var/run/netpilot-health.$HEALTH";exit 1
  fi
  TARGET="${NP_HEALTH_TARGET:-1.1.1.1}"
  case "$TARGET" in ''|*[!0-9.]*) exit 1;;esac
  ADDRESSES="$TARGET";[ "$TARGET" != 1.1.1.1 ] || ADDRESSES='1.1.1.1 1.0.0.1'
  for ADDRESS in $ADDRESSES; do
   if curl -4 -fsS --connect-timeout 2 --max-time "$TIMEOUT" --interface "if!$DEV" "https://$ADDRESS/cdn-cgi/trace" 2>/dev/null | grep -q '^ip='; then echo "$(date +%s) ok" >"/var/run/netpilot-health.$HEALTH"; echo 'OK: tunnel HTTPS probe passed'; exit 0; fi
  done
  echo "$(date +%s) failed" >"/var/run/netpilot-health.$HEALTH"
  exit 1;;
 *) exit 2;;
esac
