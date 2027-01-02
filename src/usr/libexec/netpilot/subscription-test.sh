#!/bin/sh
# Probe every Xray config of a group through a separate engine, without
# touching the live connection. GROUP is manual, all or a subscription id.
# With AUTO=1 the fastest healthy config is connected afterwards.
set -eu
umask 077
GROUP="${1:-manual}";AUTO="${2:-0}";TIMEOUT="${3:-5}"
case "$GROUP" in manual|all|s????????????) :;;*) exit 1;;esac
case "$TIMEOUT" in 3|4|5|6|7|8|9|10|11|12|13|14|15) :;;*) exit 1;;esac
RUN=/var/run/netpilot-subtest
URL="${NP_SUBTEST_URL:-https://1.1.1.1/cdn-cgi/trace}"
SUBS="${NP_SUBSCRIPTIONS:-/usr/libexec/netpilot/subscriptions.uc}"
mkdir -p "$RUN"
exec 6>/var/lock/netpilot-subtest.lock
flock -n 6 || exit 1
PID='';DONE=0
cleanup(){
 [ -z "$PID" ] || kill "$PID" 2>/dev/null || true
 rm -f "$RUN/engine.json"
 [ "$DONE" = 1 ] || ucode "$SUBS" fail >/dev/null 2>&1 || true
}
trap cleanup EXIT
ucode "$SUBS" test-config "$GROUP" "$$" >/dev/null
"${NP_XRAY:-/usr/bin/xray}" run -config "$RUN/engine.json" >/dev/null 2>&1 & PID="$!"
sleep 1
kill -0 "$PID" 2>/dev/null || exit 1
once(){
 BODY="$RUN/body-$1-$3"
 if S="$(curl -4 -fsS --noproxy '' --socks5-hostname "127.0.0.1:$2" --connect-timeout "$TIMEOUT" --max-time "$TIMEOUT" --output "$BODY" --write-out '%{time_total}' "$URL" 2>/dev/null)" && grep -q '^ip=' "$BODY";then
  rm -f "$BODY";awk -v s="$S" 'BEGIN {printf "%d",s*1000}'
 else rm -f "$BODY";return 1;fi
}
probe(){
 ID="$1";PORT="$2";A='';B='';LOSS=0
 A="$(once "$ID" "$PORT" 1)" || LOSS=1
 B="$(once "$ID" "$PORT" 2)" || LOSS=$((LOSS+1))
 if [ -n "$A" ] && [ -n "$B" ];then MS=$(((A+B)/2));elif [ -n "$A$B" ];then MS="$A$B";else MS=0;fi
 if [ "$LOSS" -lt 2 ];then printf '{"id":"%s","passed":true,"ms":%s,"loss":%s}\n' "$ID" "$MS" "$LOSS" >"$RUN/result-$ID.json.tmp"
 else printf '{"id":"%s","passed":false,"ms":0,"loss":2}\n' "$ID" >"$RUN/result-$ID.json.tmp";fi
 mv "$RUN/result-$ID.json.tmp" "$RUN/result-$ID.json"
}
COUNT=0
CHILDREN=''
while read -r ID PORT;do
 case "$ID" in p????????????) :;;*) exit 1;;esac
 probe "$ID" "$PORT" &
 CHILDREN="$CHILDREN $!"
 COUNT=$((COUNT+1));[ $((COUNT%4)) != 0 ] || { for CHILD in $CHILDREN;do wait "$CHILD" || true;done;CHILDREN=''; }
done <"$RUN/targets"
for CHILD in $CHILDREN;do wait "$CHILD" || true;done
ucode "$SUBS" finish >"$RUN/finish.json"
DONE=1
BEST="$(jsonfilter -i "$RUN/finish.json" -e '@.best')"
if [ "$AUTO" = 1 ] && [ -n "$BEST" ] && [ "$BEST" != "$(uci -q get netpilot.main.active_profile || true)" ];then
 uci set netpilot.failover.enabled=0;uci commit netpilot
 /usr/libexec/netpilot/profile-control.sh connect "$BEST" >/dev/null 2>&1
fi
