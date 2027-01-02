#!/bin/sh
# Runs auto-best rounds on the chosen interval. Between rounds it checks the
# live Xray tunnel every minute and starts a round at once after two failures.
RUN=/var/run/netpilot-autobest
mkdir -p "$RUN"
FAILS=0
while :;do
 if [ "$(uci -q get netpilot.autobest.enabled || echo 0)" = 1 ];then
  INTERVAL="$(uci -q get netpilot.autobest.interval || echo 60)"
  case "$INTERVAL" in ''|*[!0-9]*) INTERVAL=60;;esac
  [ "$INTERVAL" -ge 5 ] && [ "$INTERVAL" -le 1440 ] || INTERVAL=60
  LAST="$(cat "$RUN/last-run" 2>/dev/null || echo 0)";case "$LAST" in ''|*[!0-9]*) LAST=0;;esac
  NOW="$(date +%s)"
  echo $((LAST+INTERVAL*60)) >"$RUN/next-run"
  if [ $((NOW-LAST)) -ge $((INTERVAL*60)) ];then
   FAILS=0;/usr/libexec/netpilot/autobest.sh run schedule >/dev/null 2>&1
  elif [ "$(uci -q get netpilot.autobest.on_failure || echo 1)" = 1 ] && [ "$(uci -q get netpilot.main.proxy_mode || echo off)" = proxy ];then
   if /usr/libexec/netpilot/vpn-control.sh probe proxy >/dev/null 2>&1;then FAILS=0;else FAILS=$((FAILS+1));fi
   if [ "$FAILS" -ge 2 ];then FAILS=0;/usr/libexec/netpilot/autobest.sh run down >/dev/null 2>&1;fi
  fi
 else rm -f "$RUN/next-run";FAILS=0
 fi
 sleep 60
done
