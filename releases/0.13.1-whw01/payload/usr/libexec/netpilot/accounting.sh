#!/bin/sh
# Named nft counters survive sync; only explicit limit edits reset a device.
set -eu
umask 077
exec 9>/var/lock/netpilot-accounting.lock
flock -n 9 || exit 0
if ! nft list table inet netpilot_devices >/dev/null 2>&1; then
 nft add table inet netpilot_devices
 nft 'add set inet netpilot_devices limited6 { type ether_addr; }'
 nft 'add chain inet netpilot_devices forward { type filter hook forward priority -10; policy accept; }'
 nft 'add rule inet netpilot_devices forward meta nfproto ipv6 ether saddr @limited6 drop'
 nft 'add rule inet netpilot_devices forward meta nfproto ipv6 ether daddr @limited6 drop'
fi
if [ "${1:-}" = reset ]; then
 IP="${2:-}"
 printf '%s\n' "$IP" | awk -F. 'NF!=4 {exit 1} {for(i=1;i<=4;i++)if($i!~/^[0-9]+$/||$i>255)exit 1}' || exit 1
 ID="$(echo "$IP" | tr . _)"
 # Keep dispatch rules and replace only this chain's policy and counters.
 nft flush chain inet netpilot_devices "d_$ID" 2>/dev/null || true
 nft delete counter inet netpilot_devices "u_$ID" 2>/dev/null || true
 nft delete counter inet netpilot_devices "v_$ID" 2>/dev/null || true
 nft delete quota inet netpilot_devices "q_$ID" 2>/dev/null || true
fi
LIST="$(mktemp /tmp/netpilot-devices.XXXXXX)"
trap 'rm -f "$LIST" "$LIST.rules"' EXIT
{
 [ ! -f /tmp/dhcp.leases ] || awk '{print $3}' /tmp/dhcp.leases
 LAN="$(uci -q get network.lan.device || uci -q get network.lan.ifname || echo br-lan)"
 awk -v lan="$LAN" 'NR>1 && $3=="0x2" && ($6==lan || $6=="br-npout") {print $1}' /proc/net/arp
 uci -q show netpilot | sed -n "s/.*\.ip='\([0-9.]*\)'/\1/p"
} | sort -u >"$LIST"
while read -r IP; do
 printf '%s\n' "$IP" | awk -F. 'NF!=4 {exit 1} {for(i=1;i<=4;i++)if($i!~/^[0-9]+$/||$i>255)exit 1}' || continue
 ID="$(echo "$IP" | tr . _)"
 if nft list counter inet netpilot_devices "u_$ID" >/dev/null 2>&1; then continue; fi
 SECTION="$(uci -q show netpilot | sed -n "s/^netpilot\.\([^=]*\)\.ip='$IP'$/\1/p" | head -1)"
 RATE=0; QUOTA=0
 if [ -n "$SECTION" ]; then RATE="$(uci -q get "netpilot.$SECTION.rate" || echo 0)"; QUOTA="$(uci -q get "netpilot.$SECTION.quota" || echo 0)"; fi
 case "$RATE:$QUOTA" in *[!0-9:]*) continue;; esac
 CHAIN_EXISTS=0
 nft list chain inet netpilot_devices "d_$ID" >/dev/null 2>&1 && CHAIN_EXISTS=1 || true
 {
  echo "add counter inet netpilot_devices u_$ID"
  echo "add counter inet netpilot_devices v_$ID"
  if [ "$CHAIN_EXISTS" = 0 ]; then
   echo "add chain inet netpilot_devices d_$ID"
   echo "add rule inet netpilot_devices forward ip saddr $IP jump d_$ID"
   echo "add rule inet netpilot_devices forward ip daddr $IP jump d_$ID"
  fi
  if [ "$QUOTA" -gt 0 ]; then
   echo "add quota inet netpilot_devices q_$ID { over $((QUOTA * 1048576)) bytes; }"
   echo "add rule inet netpilot_devices d_$ID quota name q_$ID drop"
  fi
  if [ "$RATE" -gt 0 ]; then
   BYTES=$((RATE * 125000))
   echo "add rule inet netpilot_devices d_$ID ip saddr $IP limit rate over $BYTES bytes/second burst $((BYTES * 2)) bytes drop"
   echo "add rule inet netpilot_devices d_$ID ip daddr $IP limit rate over $BYTES bytes/second burst $((BYTES * 2)) bytes drop"
  fi
  echo "add rule inet netpilot_devices d_$ID ip saddr $IP counter name u_$ID"
  echo "add rule inet netpilot_devices d_$ID ip daddr $IP counter name v_$ID"
 } >"$LIST.rules"
 nft -c -f "$LIST.rules" && nft -f "$LIST.rules"
done <"$LIST"
{
 echo 'flush set inet netpilot_devices limited6'
 for SECTION in $(uci -q show netpilot | sed -n 's/^netpilot\.\([^=]*\)=device_limit$/\1/p'); do
  MAC="$(uci -q get "netpilot.$SECTION.mac" || true)"
  RATE="$(uci -q get "netpilot.$SECTION.rate" || echo 0)"
  QUOTA="$(uci -q get "netpilot.$SECTION.quota" || echo 0)"
  case "$RATE:$QUOTA" in *[!0-9:]*) continue;; esac
  case "$MAC" in *[!a-fA-F0-9:]*) continue;; esac
  if [ "$RATE" -gt 0 ] || [ "$QUOTA" -gt 0 ]; then echo "add element inet netpilot_devices limited6 { $MAC }"; fi
 done
} >"$LIST.rules"
nft -f "$LIST.rules"
nft -j list table inet netpilot_devices >/var/run/netpilot-accounting-nft.json
ucode /usr/libexec/netpilot/accounting-state.uc
echo 'OK: accounting policies updated' 
