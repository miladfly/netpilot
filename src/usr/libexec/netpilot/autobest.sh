#!/bin/sh
# One auto-best round: optionally refresh subscriptions, probe every config of
# the chosen group, and move to the best one only when it is clearly better.
#   autobest.sh run [reason]
set -u
umask 077
RUN=/var/run/netpilot-autobest
SUBS="${NP_SUBSCRIPTIONS:-/usr/libexec/netpilot/subscriptions.uc}"
TEST="${NP_SUBTEST:-/usr/libexec/netpilot/subscription-test.sh}"
CONNECT="${NP_PROFILE_CONTROL:-/usr/libexec/netpilot/profile-control.sh}"
mkdir -p "$RUN"
exec 8>/var/lock/netpilot-autobest.lock
flock -n 8 || { echo 'ERROR: a round is already running'; exit 1; }
REASON="${2:-schedule}"
case "$REASON" in schedule|manual|down) :;; *) REASON=schedule;; esac
get(){ v="$(uci -q get "netpilot.autobest.$1" || true)";[ -n "$v" ] && echo "$v" || echo "$2"; }
GROUP="$(get group all)";MARGIN="$(get margin 150)";TIMEOUT="$(get timeout 5)";REFRESH="$(get refresh_hours 0)"
case "$GROUP" in all|manual|s????????????) :;; *) GROUP=all;; esac
case "$REFRESH" in 0|6|12|24) :;; *) REFRESH=0;; esac
NOW="$(date +%s)"
printf '{"status":"running","started":%s,"reason":"%s"}\n' "$NOW" "$REASON" >"$RUN/round.json"

# Refresh subscriptions that are older than the chosen age.
if [ "$REFRESH" != 0 ];then
 for S in $(uci show netpilot 2>/dev/null | sed -n 's/^netpilot\.\(s[0-9a-f]\{12\}\)=vpn_subscription$/\1/p');do
  [ "$GROUP" = all ] || [ "$GROUP" = "$S" ] || continue
  UPDATED="$(uci -q get "netpilot.$S.updated" || echo 0)";case "$UPDATED" in ''|*[!0-9]*) UPDATED=0;;esac
  [ $((NOW-UPDATED)) -ge $((REFRESH*3600)) ] || continue
  /usr/libexec/netpilot/subscription-refresh.sh "$S" >/dev/null 2>&1 || true
 done
fi

ACTION=error;DECISION='{}'
if "$TEST" "$GROUP" 0 "$TIMEOUT" >/dev/null 2>&1;then
 DECISION="$(ucode "$SUBS" decide "$MARGIN" 2>/dev/null)" || DECISION='{}'
 ACTION="$(echo "$DECISION" | jsonfilter -e '@.action' 2>/dev/null || echo error)"
 BEST="$(echo "$DECISION" | jsonfilter -e '@.best' 2>/dev/null || true)"
 if [ "$ACTION" = switch ];then
  case "$BEST" in p????????????) :;; *) ACTION=error;; esac
  if [ "$ACTION" = switch ] && ! "$CONNECT" connect "$BEST" >/dev/null 2>&1;then ACTION=switch_failed;fi
 fi
fi
[ -n "$DECISION" ] || DECISION='{}'
ENTRY="$(ucode -e "
 let d=json(ARGV[0]||'{}')||{};d.time=+ARGV[1];d.reason=ARGV[2];d.action=ARGV[3];d.group=ARGV[4];
 print(sprintf('%J',d));" "$DECISION" "$NOW" "$REASON" "$ACTION" "$GROUP" 2>/dev/null)" || ENTRY="{\"time\":$NOW,\"action\":\"error\",\"reason\":\"$REASON\"}"
ucode -e "
 let fs=require('fs'),f=ARGV[0],h=[];try{h=json(fs.readfile(f)||'[]');}catch(e){h=[];}
 if(type(h)!='array')h=[];unshift(h,json(ARGV[1]));h=slice(h,0,20);fs.writefile(f+'.tmp',sprintf('%J',h));fs.rename(f+'.tmp',f);" "$RUN/history.json" "$ENTRY"
echo "$NOW" >"$RUN/last-run"
printf '{"status":"idle","finished":%s}\n' "$(date +%s)" >"$RUN/round.json"
echo "OK: $ACTION"
