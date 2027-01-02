#!/bin/sh
set -eu
umask 077
EXPIRES=/etc/netpilot/support.expires
disable() {
 uci -q delete firewall.np_support || true
 uci -q delete firewall.np_support_zone || true
 uci commit firewall
 /etc/init.d/firewall reload >/dev/null 2>&1
 rm -f "$EXPIRES" /etc/netpilot/support.admin
 logger -t netpilot-support 'Remote support access revoked'
}
case "${1:-}" in
 login)
  command -v tailscale >/dev/null || { echo 'ERROR: install Tailscale first'; exit 1; }
  /etc/init.d/tailscale enable; /etc/init.d/tailscale start
  tailscale up --ssh=false --accept-dns=false --accept-routes=false --netfilter-mode=off --timeout=5s >/etc/netpilot/tailscale-login.log 2>&1 &
  echo 'OK: Tailscale login requested; refresh to see authorization link';;
 enable)
  ADMIN="${2:-}"; DURATION="${3:-3600}"
  printf '%s\n' "$ADMIN" | awk -F. 'NF!=4 {exit 1} {for(i=1;i<=4;i++) if($i !~ /^[0-9]+$/ || $i>255) exit 1; if($1!=100 || $2<64 || $2>127) exit 1}' || exit 1
  case "$DURATION" in ''|*[!0-9]*) exit 1;; esac
  [ "$DURATION" -ge 300 ] && [ "$DURATION" -le 86400 ] || exit 1
  tailscale ip -4 >/dev/null 2>&1 || { echo 'ERROR: Tailscale is not connected'; exit 1; }
  # Prevent tailscaled's own permissive input rules from bypassing this window.
  tailscale set --ssh=false --netfilter-mode=off
  uci -q delete firewall.np_support_zone || true
  uci set firewall.np_support_zone=zone
  uci set firewall.np_support_zone.name=np_support
  uci add_list firewall.np_support_zone.device=tailscale0
  uci set firewall.np_support_zone.input=REJECT
  uci set firewall.np_support_zone.output=ACCEPT
  uci set firewall.np_support_zone.forward=REJECT
  uci set firewall.np_support=rule
  uci set firewall.np_support.name='NetPilot timed remote support'
  uci set firewall.np_support.src=np_support
  uci set "firewall.np_support.src_ip=$ADMIN"
  uci set firewall.np_support.proto=tcp
  uci set firewall.np_support.dest_port='22 80 443'
  uci set firewall.np_support.target=ACCEPT
  uci commit firewall
  echo $(( $(date +%s) + DURATION )) >"$EXPIRES"
  echo "$ADMIN" >/etc/netpilot/support.admin
  /etc/init.d/firewall reload >/dev/null 2>&1
  logger -t netpilot-support "Support granted to $ADMIN for $DURATION seconds"
  echo 'OK: timed support enabled';;
 disable) disable; echo 'OK: support disabled';;
 expire)
  if [ ! -f "$EXPIRES" ]; then
   if uci -q get firewall.np_support >/dev/null 2>&1; then disable; fi
   exit 0
  fi
  [ "$(date +%s)" -lt "$(cat "$EXPIRES")" ] || disable;;
 *) exit 2;;
esac
