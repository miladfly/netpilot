#!/bin/sh
set -eu
umask 077
GROUP="${1:-manual}";AUTO="${2:-0}";TIMEOUT="${3:-5}"
case "$GROUP" in manual|s????????????) :;;*) exit 1;;esac
case "$TIMEOUT" in 3|4|5|6|7|8|9|10|11|12|13|14|15) :;;*) exit 1;;esac
RUN=/var/run/netpilot-subtest
mkdir -p "$RUN"
exec 6>/var/lock/netpilot-subtest.lock
flock -n 6 || exit 1
PID=''
cleanup(){ [ -z "$PID" ] || kill "$PID" 2>/dev/null || true;rm -f "$RUN/engine.json"; }
trap cleanup EXIT
ucode /usr/libexec/netpilot/subscriptions.uc test-config "$GROUP" "$$" >/dev/null
/usr/bin/xray run -config "$RUN/engine.json" >/dev/null 2>&1 & PID="$!"
sleep 1
kill -0 "$PID" 2>/dev/null || exit 1
probe(){
 ID="$1";PORT="$2";BODY="$RUN/body-$ID"
 if SECONDS_TOTAL="$(curl -4 -fsS --socks5-hostname "127.0.0.1:$PORT" --connect-timeout "$TIMEOUT" --max-time "$TIMEOUT" --output "$BODY" --write-out '%{time_total}' https://1.1.1.1/cdn-cgi/trace 2>/dev/null)" && grep -q '^ip=' "$BODY";then
  MS="$(awk -v s="$SECONDS_TOTAL" 'BEGIN {printf "%d",s*1000}')"
  printf '{"id":"%s","passed":true,"ms":%s}\n' "$ID" "$MS" >"$RUN/result-$ID.json.tmp"
 else printf '{"id":"%s","passed":false,"ms":0}\n' "$ID" >"$RUN/result-$ID.json.tmp";fi
 rm -f "$BODY";mv "$RUN/result-$ID.json.tmp" "$RUN/result-$ID.json"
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
ucode /usr/libexec/netpilot/subscriptions.uc finish >"$RUN/finish.json"
BEST="$(jsonfilter -i "$RUN/finish.json" -e '@.best')"
if [ "$AUTO" = 1 ] && [ -n "$BEST" ];then
 uci set netpilot.failover.enabled=0;uci commit netpilot
 /usr/libexec/netpilot/profile-control.sh connect "$BEST" >/dev/null 2>&1
fi
