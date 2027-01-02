#!/bin/sh
set -eu
umask 077
RUN="${NP_FAILOVER_STATE:-/var/run/netpilot-failover}"
mkdir -p "$RUN"
exec 9>"$RUN/lock"
flock -n 9 || exit 0
[ "$(uci -q get netpilot.failover.enabled || echo 0)" = 1 ] || exit 0
ORDER="$(uci -q get netpilot.failover.profile_order || true)"
[ -n "$ORDER" ] || exit 0
for ID in $ORDER; do
 case "$ID" in p????????????) :;; *) exit 1;; esac
 case "$ID" in *[!p0-9a-f]*) exit 1;; esac
 uci -q get "netpilot.$ID.mode" >/dev/null || exit 1
done
PRIMARY="${ORDER%% *}"
ACTIVE="$(uci -q get netpilot.main.active_profile || true)"
MODE="$(uci -q get netpilot.main.proxy_mode || echo blocked)"
CONTROL="${NP_PROFILE_CONTROL:-/usr/libexec/netpilot/profile-control.sh}"
APPLY="${NP_APPLY:-/usr/libexec/netpilot/apply-mode.sh}"
NOW="$(cut -d. -f1 "${NP_UPTIME_FILE:-/proc/uptime}")"
FAILURES="$(cat "$RUN/failures" 2>/dev/null || echo 0)"
THRESHOLD="$(uci -q get netpilot.failover.failures || echo 3)"
RECOVERY="$(uci -q get netpilot.failover.recovery || echo 300)"
RETURN_MODE="$(uci -q get netpilot.failover.return_mode || echo auto)"
export NP_HEALTH_TIMEOUT="$(uci -q get netpilot.failover.timeout || echo 4)"
export NP_HEALTH_METHOD="$(uci -q get netpilot.failover.probe_method || echo https)"
export NP_HEALTH_TARGET="$(uci -q get netpilot.failover.probe_target || echo 1.1.1.1)"
case "$THRESHOLD:$RECOVERY:$NP_HEALTH_TIMEOUT" in *[!0-9:]*) exit 1;;esac
[ "$THRESHOLD" -ge 1 ] && [ "$THRESHOLD" -le 20 ] && [ "$RECOVERY" -ge 10 ] && [ "$RECOVERY" -le 3600 ] || exit 1
export NP_FAILOVER_ORDER="$ORDER"
enabled(){ [ "$(uci -q get netpilot.failover.enabled || echo 0)" = 1 ] && [ "$(uci -q get netpilot.failover.profile_order || true)" = "$ORDER" ]; }
probe(){ "$CONTROL" probe "$1" >/dev/null 2>&1; }
switch_to(){
 enabled || return 1
 NP_FAILOVER_SWITCH=1 "$CONTROL" connect "$1" >"$RUN/switch.log" 2>&1 || return 1
 enabled || return 1
 echo 0 >"$RUN/failures"; rm -f "$RUN/primary-since"
 printf '%s %s\n' "$NOW" "$1" >"$RUN/last-switch"
 logger -t netpilot-failover "Profile switched from $ACTIVE to $1"
}
if [ "$MODE" != blocked ] && [ -n "$ACTIVE" ] && probe "$ACTIVE"; then
 echo 0 >"$RUN/failures"
else
 FAILURES=$((FAILURES+1));echo "$FAILURES" >"$RUN/failures"
 if [ "$FAILURES" -ge "$THRESHOLD" ] || [ "$MODE" = blocked ]; then
  FOUND=0
  for ID in $ORDER; do
   [ "$ID" != "$ACTIVE" ] || [ "$MODE" = blocked ] || continue
   CANDIDATE_MODE="$(uci -q get "netpilot.$ID.mode" || true)"
   [ -n "$CANDIDATE_MODE" ] || continue
   # Independent interfaces can be tested without moving current traffic.
   case "$CANDIDATE_MODE" in wireguard|openconnect|l2tp|pptp)
    if ! probe "$ID"; then continue; fi;; esac
   if switch_to "$ID"; then
    # Give a newly started TLS/userspace engine time to become usable.
    for WAIT in 1 2 3; do if probe "$ID"; then FOUND=1;break;fi;done
    [ "$FOUND" = 0 ] || break
   fi
  done
  if [ "$FOUND" = 0 ]; then
   enabled || exit 0
   NP_FAILOVER_SWITCH=1 "$APPLY" blocked >/dev/null
   enabled || exit 0
   uci set netpilot.main.proxy_mode=blocked;uci commit netpilot
   rm -f "$RUN/primary-since"
  fi
  exit 0
 fi
fi
# Automatic failback is non-disruptive: independent WG/netifd profiles or a
# different engine can be monitored while the backup continues carrying data.
if [ "$ACTIVE" != "$PRIMARY" ] && [ "$RETURN_MODE" = auto ]; then
 P_MODE="$(uci -q get "netpilot.$PRIMARY.mode" || true)"
 case "$P_MODE" in proxy|openvpn|awg) [ "$P_MODE" != "$MODE" ] || exit 0;; esac
 if probe "$PRIMARY"; then
  [ -f "$RUN/primary-since" ] || echo "$NOW" >"$RUN/primary-since"
  SINCE="$(cat "$RUN/primary-since")"
  [ $((NOW-SINCE)) -lt "$RECOVERY" ] || switch_to "$PRIMARY"
 else rm -f "$RUN/primary-since";fi
fi
