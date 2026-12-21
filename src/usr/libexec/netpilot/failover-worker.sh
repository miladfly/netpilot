#!/bin/sh
while :;do
 WAIT=5
 if [ "$(uci -q get netpilot.failover.enabled || echo 0)" = 1 ];then
  WAIT="$(uci -q get netpilot.failover.interval || echo 10)"
  case "$WAIT" in ''|*[!0-9]*) WAIT=10;;esac
  [ "$WAIT" -ge 5 ] && [ "$WAIT" -le 300 ] || WAIT=10
  if [ -n "$(uci -q get netpilot.failover.profile_order || true)" ];then /usr/libexec/netpilot/profile-failover.sh >/dev/null 2>&1
  else /usr/libexec/netpilot/failover.sh >/dev/null 2>&1;fi
 fi
 sleep "$WAIT"
done
