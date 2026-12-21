#!/bin/sh
# Background loop (procd, every 10 s): domain bypass upkeep, Tailscale status,
# support expiry, traffic accounting, tunnel route repair and health probes.
while :; do
 /usr/libexec/netpilot/bypass.sh ensure >/dev/null 2>&1
 if command -v tailscale >/dev/null 2>&1; then
  tailscale status --json >/var/run/netpilot-tailscale.json.tmp 2>/dev/null && mv /var/run/netpilot-tailscale.json.tmp /var/run/netpilot-tailscale.json
 fi
 /usr/libexec/netpilot/support.sh expire >/dev/null 2>&1
 [ ! -s /var/run/netpilot-support/session.json ] || /usr/bin/ucode /usr/libexec/netpilot/support-hub.uc expire >/dev/null 2>&1
 /usr/libexec/netpilot/accounting.sh sync >/dev/null 2>&1
 MODE="$(uci -q get netpilot.main.proxy_mode || echo off)"
 case "$MODE" in off|blocked) :;; *)
  DEV="$(/usr/libexec/netpilot/vpn-control.sh device "$MODE" 2>/dev/null)"
  case "$DEV" in ''|*[!a-zA-Z0-9_.:-]*) :;; *)
   if ip -o link show dev "$DEV" 2>/dev/null | grep -q '<[^>]*UP'; then
    if [ "$(cat /var/run/netpilot-active-device 2>/dev/null)" != "$DEV" ]; then
     /usr/libexec/netpilot/apply-mode.sh "$MODE" >/dev/null 2>&1
    else
     # A tunnel interface that was recreated loses its routes; put them back.
     ip -4 route replace default dev "$DEV" table 22067 metric 10
     ! ip -4 rule show 2>/dev/null | grep -q 'fwmark 0x6f lookup 22068' || ip -4 route replace default dev "$DEV" table 22068 metric 10
    fi
   fi;; esac;; esac
 if [ "$(uci -q get netpilot.failover.enabled || echo 0)" != 1 ]; then
  case "$MODE" in off|blocked) :;; *) /usr/libexec/netpilot/vpn-control.sh probe "$MODE" >/dev/null 2>&1;; esac
 fi
 sleep 10
done
