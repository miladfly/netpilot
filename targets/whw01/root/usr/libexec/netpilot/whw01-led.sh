#!/bin/sh
# WAN and VPN probes remain bound to their respective interfaces.
set -u
# Colours: green = HTTPS probe through the tunnel succeeded, blue = direct WAN
# only, red = neither. The LEDs' original state is saved once and put back on stop.
BACK=/etc/netpilot/led-original
if [ ! -d "$BACK" ]; then
 mkdir -p "$BACK"
 if [ -d /etc/netpilot-whw01-backup ]; then
  # Saved by the 0.13.1 installer, before NetPilot ever drove the LEDs.
  cp -p /etc/netpilot-whw01-backup/*.brightness /etc/netpilot-whw01-backup/*.trigger "$BACK/" 2>/dev/null || true
 else
  for color in red green blue; do
   led="/sys/class/leds/$color:power"
   [ -d "$led" ] || continue
   cat "$led/brightness" > "$BACK/$color.brightness"
   sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$led/trigger" > "$BACK/$color.trigger"
  done
 fi
fi
restore() {
 for color in red green blue; do
  led="/sys/class/leds/$color:power"
  [ -d "$led" ] || continue
  echo none > "$led/trigger"
  [ ! -f "$BACK/$color.brightness" ] || cat "$BACK/$color.brightness" > "$led/brightness"
  [ ! -s "$BACK/$color.trigger" ] || cat "$BACK/$color.trigger" > "$led/trigger"
 done
}
if [ "${1:-}" = restore ]; then restore; exit 0; fi
trap 'restore; exit 0' 1 2 15
last=''
while :; do
 color=red
 wan="$(ubus call network.interface.wan status 2>/dev/null | jsonfilter -e '@.l3_device')"
 case "$wan" in ''|*[!a-zA-Z0-9_.:-]*) :;; *)
  if curl -4 -fsS --interface "if!$wan" --connect-timeout 2 --max-time 4 https://1.1.1.1/cdn-cgi/trace 2>/dev/null | grep -q '^ip='; then color=blue; fi;; esac
 mode="$(uci -q get netpilot.main.proxy_mode || echo off)"
 case "$mode" in wireguard|proxy|openvpn|awg)
  if /usr/libexec/netpilot/vpn-control.sh probe "$mode" >/dev/null 2>&1; then color=green; fi;; esac
 if [ "$color" != "$last" ]; then
  for c in red green blue; do
   led="/sys/class/leds/$c:power"
   [ -d "$led" ] || continue
   echo none > "$led/trigger"
   echo 0 > "$led/brightness"
  done
  cat "/sys/class/leds/$color:power/max_brightness" > "/sys/class/leds/$color:power/brightness"
  last="$color"
 fi
 sleep 15
done
