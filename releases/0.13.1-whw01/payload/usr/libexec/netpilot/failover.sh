#!/bin/sh
# Persistent health state is private; routes remain guarded during every switch.
set -eu
umask 077
RUN="${NP_FAILOVER_STATE:-/var/run/netpilot-failover}"
mkdir -p "$RUN"
exec 9>"$RUN/lock"
flock -n 9 || exit 0
[ "$(uci -q get netpilot.failover.enabled || echo 0)" = 1 ] || exit 0
ORDER="$(uci -q get netpilot.failover.order || echo 'wireguard proxy')"
for ITEM in $ORDER; do case "$ITEM" in wireguard|proxy|openvpn|openconnect|awg|l2tp|pptp) :;; *) exit 1;; esac; done
PRIMARY="${ORDER%% *}"
ACTIVE="$(uci -q get netpilot.main.proxy_mode || echo blocked)"
FAILURES="$(cat "$RUN/failures" 2>/dev/null || echo 0)"
NOW="$(cut -d. -f1 "${NP_UPTIME_FILE:-/proc/uptime}")"
CONTROL="${NP_CONTROL:-/usr/libexec/netpilot/vpn-control.sh}"
APPLY="${NP_APPLY:-/usr/libexec/netpilot/apply-mode.sh}"
switch_to() {
 [ "$(uci -q get netpilot.failover.enabled || echo 0)" = 1 ] || return 1
 if NP_FAILOVER_SWITCH=1 "$APPLY" "$1" >"$RUN/switch.log" 2>&1; then
  [ "$(uci -q get netpilot.failover.enabled || echo 0)" = 1 ] || return 1
  uci set "netpilot.main.proxy_mode=$1"; uci commit netpilot
  echo 0 >"$RUN/failures"
  rm -f "$RUN/primary-since"
  logger -t netpilot-failover "VPN switched from $ACTIVE to $1"
  printf '%s %s\n' "$NOW" "$1" >"$RUN/last-switch"
  return 0
 fi
 return 1
}
if [ "$ACTIVE" != blocked ] && "$CONTROL" probe "$ACTIVE" >/dev/null 2>&1; then
 echo 0 >"$RUN/failures"
else
 FAILURES=$((FAILURES + 1)); echo "$FAILURES" >"$RUN/failures"
 if [ "$FAILURES" -ge 3 ] || [ "$ACTIVE" = blocked ]; then
  FOUND=0
  for CANDIDATE in $ORDER; do
   [ "$CANDIDATE" != "$ACTIVE" ] || continue
   "$CONTROL" start "$CANDIDATE" >/dev/null 2>&1 || continue
   if "$CONTROL" probe "$CANDIDATE" >/dev/null 2>&1 && switch_to "$CANDIDATE"; then FOUND=1; break; fi
  done
  if [ "$FOUND" = 0 ] && [ "$ACTIVE" != blocked ]; then switch_to blocked || true; fi
 fi
fi
# Require five minutes of continuously successful primary probes before return.
if [ "$ACTIVE" != "$PRIMARY" ]; then
 "$CONTROL" start "$PRIMARY" >/dev/null 2>&1 || true
 if "$CONTROL" probe "$PRIMARY" >/dev/null 2>&1; then
  [ -f "$RUN/primary-since" ] || echo "$NOW" >"$RUN/primary-since"
  SINCE="$(cat "$RUN/primary-since")"
  [ $((NOW - SINCE)) -lt 300 ] || { switch_to "$PRIMARY" || true; }
 else rm -f "$RUN/primary-since"; fi
fi
