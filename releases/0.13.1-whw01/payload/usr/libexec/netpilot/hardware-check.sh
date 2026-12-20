#!/bin/sh
# Read-only diagnostics: report differences between expected hardware profile and UCI.
set -eu
BOARD="$(cat /tmp/sysinfo/board_name 2>/dev/null || echo unknown)"
printf 'NetPilot hardware check\nBoard: %s\n' "$BOARD"
/usr/libexec/netpilot/device-info.sh info
printf '\nConfigured WAN logical interface:\n'
uci -q show network.wan || true
printf '\nConfigured LAN logical interface:\n'
uci -q show network.lan || true
printf '\nConfigured LAN bridge members:\n'
uci -q show network | grep -e '\.ports=' -e '\.ports+=' || true
printf '\nPhysical link state:\n'
for dev in eth0 eth1 wan lan1 lan2 lan3; do
  [ -d "/sys/class/net/$dev" ] || continue
  state="$(cat "/sys/class/net/$dev/operstate" 2>/dev/null || echo unknown)"
  printf '%s: %s\n' "$dev" "$state"
done
if [ "$BOARD" = 'google,wifi' ] || [ "$BOARD" = 'google_wifi' ]; then
  physical="$(uci -q get network.wan.device || uci -q get network.wan.ifname || :)"
  if [ "$physical" = eth0 ]; then
    echo 'Google Wifi WAN mapping: OK (eth0)'
  else
    printf 'WARNING: expected Google Wifi WAN=eth0, but current WAN device is "%s". Nothing changed.\n' "$physical"
  fi
  echo 'Expected Google Wifi LAN physical Ethernet: eth1 (usually member of br-lan).'
fi
