#!/bin/sh
# Applies a routing mode: off, blocked, or one of the tunnel kinds.
# Guard replacement is a single nft transaction. No switch ever opens WAN fallback.
#
#   mark 0x6e -> table 22067  tunnel, or unreachable (fail-closed)
#   mark 0x6d -> table main   direct exceptions
#   mark 0x6f -> table 22068  the router's own DNS queries (falls back to main)
set -eu
umask 077
exec 8>/var/lock/netpilot-route.lock
flock -x 8
if [ "${NP_FAILOVER_SWITCH:-0}" = 1 ] && [ "$(uci -q get netpilot.failover.enabled || echo 0)" != 1 ]; then exit 1; fi
DIR=/etc/netpilot
mkdir -p "$DIR"
MODE="${1:-off}"
case "$MODE" in off|blocked|proxy|wireguard|openvpn|openconnect|awg|l2tp|pptp) :;; *) echo 'ERROR: invalid mode'; exit 1;; esac
LAN="$(uci -q get network.lan.device || echo br-lan)"
case "$LAN" in ''|*[!a-zA-Z0-9_.:-]*) echo 'ERROR: invalid LAN device'; exit 1;; esac
# Every firewall zone that may forward to the internet is guarded, not just the
# LAN: a guest Wi-Fi or VLAN would otherwise leave through WAN unprotected.
# Networks can be left out on purpose with: uci add_list netpilot.main.guard_exclude=<network>
GUARD_ZONES='lan'
for FWD in $(uci -q show firewall | sed -n 's/^firewall\.\([A-Za-z0-9_]*\)=forwarding$/\1/p'); do
 [ "$(uci -q get "firewall.$FWD.dest")" = wan ] || continue
 ZONE="$(uci -q get "firewall.$FWD.src" || true)"
 case "$ZONE" in ''|wan|npout|np_tunnel|netpilot_server|*[!A-Za-z0-9_]*) continue;; esac
 case " $GUARD_ZONES " in *" $ZONE "*) :;; *) GUARD_ZONES="$GUARD_ZONES $ZONE";; esac
done
EXCLUDE=" $(uci -q get netpilot.main.guard_exclude || true) "
GUARD_DEVS="$LAN"; GUARD_NETS=''
add_dev() {
 case "$1" in ''|*[!a-zA-Z0-9_.:-]*) return;; esac
 case " $GUARD_DEVS " in *" $1 "*) :;; *) GUARD_DEVS="$GUARD_DEVS $1";; esac
}
for SEC in $(uci -q show firewall | sed -n 's/^firewall\.\([A-Za-z0-9_]*\)=zone$/\1/p'); do
 case " $GUARD_ZONES " in *" $(uci -q get "firewall.$SEC.name") "*) :;; *) continue;; esac
 for DEV in $(uci -q get "firewall.$SEC.device" || true); do add_dev "$DEV"; done
 for NET in $(uci -q get "firewall.$SEC.network"); do
  case "$EXCLUDE" in *" $NET "*) continue;; esac
  GUARD_NETS="$GUARD_NETS $NET"
  DEV="$(ifstatus "$NET" 2>/dev/null | jsonfilter -q -e '@.l3_device' 2>/dev/null || true)"
  [ -n "$DEV" ] || DEV="$(uci -q get "network.$NET.device" || true)"
  add_dev "$DEV"
 done
done
SRC="{ $(for DEV in $GUARD_DEVS; do printf '"%s", ' "$DEV"; done | sed 's/, $//') }"
TUNIF=np-unavailable
if [ "$MODE" != off ] && [ "$MODE" != blocked ]; then
 /usr/libexec/netpilot/vpn-control.sh start "$MODE" >/dev/null || { echo 'ERROR: failed to start VPN'; exit 1; }
 TUNIF="$(/usr/libexec/netpilot/vpn-control.sh device "$MODE")"
 [ -n "$TUNIF" ] || TUNIF=np-unavailable
fi
case "$TUNIF" in *[!a-zA-Z0-9_.:-]*) exit 1;; esac
if [ "$MODE" != off ] && [ "$MODE" != blocked ]; then
 for WAIT in 1 2 3 4 5; do
  ip -o link show dev "$TUNIF" 2>/dev/null | grep -q '<[^>]*UP' && break
  sleep 1
 done
fi
MANUAL="$DIR/manual4.rules"
[ -f "$MANUAL" ] || : >"$MANUAL"
emit_set() {
 printf 'set %s { type ipv4_addr; flags interval; auto-merge;\n' "$1"
 if [ "$1" = iran4 ]; then
  ELEMENTS="$(if [ -f "$DIR/iran4.txt" ]; then awk '/^[0-9.]+\/[0-9]+$/ {if(n++)printf ","; printf "%s",$0}' "$DIR/iran4.txt"; fi)"
 else
  ELEMENTS="$(awk -v route="$2" '$2==route && $1 ~ /^[0-9.]+(\/[0-9]+)?$/ {if(n++)printf ",";printf "%s",$1}' "$MANUAL")"
 fi
 [ -z "$ELEMENTS" ] || printf 'elements = { %s }\n' "$ELEMENTS"
 printf '}\n'
}
DEVICE_RULES="$(ucode /usr/libexec/netpilot/device-policy.uc)"
DNS_PROTECT=0; DNS_UID=''
case "$MODE" in off|blocked) :;; *)
 if [ "$(uci -q get netpilot.dns.protect || echo 1)" = 1 ]; then
  DNS_UID="$(id -u dnsmasq 2>/dev/null || true)"
  case "$DNS_UID" in ''|0|*[!0-9]*) DNS_UID='';; *) DNS_PROTECT=1;; esac
 fi;;
esac
PUBLIC='ip daddr != { 0.0.0.0/8, 10.0.0.0/8, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 255.255.255.255/32 }'
RULES="$(mktemp /tmp/netpilot-rules.XXXXXX)"
trap 'rm -f "$RULES"' EXIT
{
 nft list table inet netpilot_guard >/dev/null 2>&1 && echo 'delete table inet netpilot_guard' || true
 echo 'table inet netpilot_guard {'
 emit_set iran4 ''
 emit_set manual_direct direct
 emit_set manual_vpn vpn
 echo 'chain forward_guard { type filter hook forward priority -140; policy accept;'
 # Explicit per-device choices override destination bypass; IPv6 cannot evade a forced VPN.
 echo "$DEVICE_RULES" | while read -r ADDRESS POLICY MAC; do
  [ -n "$ADDRESS" ] || continue
  for SOURCE in "$SRC" '"br-npout"'; do
   if [ "$POLICY" = direct ]; then
    printf 'iifname %s ip saddr %s return\n' "$SOURCE" "$ADDRESS"
   else
    printf 'iifname %s ether saddr %s meta nfproto ipv6 drop\n' "$SOURCE" "$MAC"
    printf 'iifname %s ip saddr %s %s oifname != "%s" drop\n' "$SOURCE" "$ADDRESS" "$PUBLIC" "$TUNIF"
   fi
  done
 done
 # The dedicated firewall handoff is always VPN-only, including mode=off.
 if [ "$MODE" = off ] || [ "$MODE" = blocked ]; then
  echo 'iifname "br-npout" drop'
 else
  printf 'iifname "br-npout" meta nfproto ipv6 drop\niifname "br-npout" oifname != "%s" drop\n' "$TUNIF"
 fi
 if [ "$MODE" != off ]; then
  printf 'iifname %s meta nfproto ipv6 drop\n' "$SRC"
  printf 'iifname %s meta mark 0x6d return\n' "$SRC"
  printf 'iifname %s oifname != "%s" ip daddr @manual_vpn drop\n' "$SRC" "$TUNIF"
  printf 'iifname %s oifname != "%s" ip daddr != @iran4 ip daddr != @manual_direct ip daddr != { 0.0.0.0/8, 10.0.0.0/8, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 255.255.255.255/32 } drop\n' "$SRC" "$TUNIF"
 fi
 echo '}'
 if [ "$MODE" != off ] || [ -n "$DEVICE_RULES" ]; then
  echo 'chain mark_vpn { type filter hook prerouting priority -140; policy accept;'
  echo "$DEVICE_RULES" | while read -r ADDRESS POLICY MAC; do
   [ -n "$ADDRESS" ] || continue
   MARK=0x6e; [ "$POLICY" != direct ] || MARK=0x6d
   for SOURCE in "$SRC" '"br-npout"'; do
    printf 'iifname %s ip saddr %s %s meta mark set %s return\n' "$SOURCE" "$ADDRESS" "$PUBLIC" "$MARK"
   done
  done
  if [ "$MODE" != off ]; then
  echo 'iifname "br-npout" meta nfproto ipv4 meta mark set 0x6e'
  printf 'iifname %s ip daddr @manual_vpn meta mark set 0x6e return\n' "$SRC"
  printf 'iifname %s meta mark 0x6d return\n' "$SRC"
  printf 'iifname %s ip daddr @manual_direct return\n' "$SRC"
  printf 'iifname %s ip daddr != @iran4 ip daddr != { 0.0.0.0/8, 10.0.0.0/8, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/4, 255.255.255.255/32 } meta mark set 0x6e\n' "$SRC"
  fi
  echo '}'
 fi
 echo '}'
 # DNS leak protection: the router's own resolver (dnsmasq) sends its upstream
 # queries into the tunnel too. Table 22068 holds only the tunnel route, so while
 # the tunnel is down the lookup falls through to the main table and names still
 # resolve, which keeps hostname endpoints reconnectable.
 nft list table ip netpilot_dns >/dev/null 2>&1 && echo 'delete table ip netpilot_dns' || true
 if [ "$DNS_PROTECT" = 1 ]; then
  echo 'table ip netpilot_dns {'
  echo 'chain output { type route hook output priority -150; policy accept;'
  printf 'meta skuid %s %s udp dport 53 meta mark set 0x6f\n' "$DNS_UID" "$PUBLIC"
  printf 'meta skuid %s %s tcp dport 53 meta mark set 0x6f\n' "$DNS_UID" "$PUBLIC"
  echo '}'
  echo '}'
 fi
} >"$RULES"
nft -c -f "$RULES" || { echo 'ERROR: guard validation failed; old guard retained'; exit 1; }
nft -f "$RULES" || { echo 'ERROR: guard transaction failed'; exit 1; }
# Remove only our legacy rule table, never the OpenWrt firewall.
nft delete table inet netpilot 2>/dev/null || true
while ip -4 rule del fwmark 0x6e table 22067 2>/dev/null; do :; done
ip -4 route flush table 22067 2>/dev/null || true
if [ "$MODE" != off ] || [ -n "$DEVICE_RULES" ]; then
 ip -4 route add unreachable default table 22067 metric 500
 if [ "$MODE" != blocked ] && ip -o link show dev "$TUNIF" 2>/dev/null | grep -q '<[^>]*UP'; then
  ip -4 route replace default dev "$TUNIF" table 22067 metric 10
 fi
 ip -4 rule add priority 10050 fwmark 0x6e table 22067
fi
while ip -4 rule del fwmark 0x6f table 22068 2>/dev/null; do :; done
ip -4 route flush table 22068 2>/dev/null || true
if [ "$DNS_PROTECT" = 1 ]; then
 if ip -o link show dev "$TUNIF" 2>/dev/null | grep -q '<[^>]*UP'; then
  ip -4 route replace default dev "$TUNIF" table 22068 metric 10
 fi
 ip -4 rule add priority 10045 fwmark 0x6f table 22068
fi
/usr/libexec/netpilot/dns-guard.sh "$DNS_PROTECT" >/dev/null 2>&1 || echo 'WARNING: resolver settings could not be updated'
# WAN mark uses only the main WAN table and overrides any VPN default.
while ip -4 rule del fwmark 0x6d table main 2>/dev/null; do :; done
ip -4 rule add priority 10040 fwmark 0x6d table main
# Grant WAN access to explicitly selected source IPs on the dedicated handoff only.
for SECTION in $(uci -q show firewall | sed -n 's/^firewall\.\(np_device_[^=]*\)=rule$/\1/p'); do uci -q delete "firewall.$SECTION"; done
echo "$DEVICE_RULES" | while read -r ADDRESS POLICY MAC; do
 [ "$POLICY" = direct ] || continue
 SECTION="np_device_$(echo "$ADDRESS" | tr . _)"
 uci set "firewall.$SECTION=rule"
 uci set "firewall.$SECTION.src=npout"
 uci set "firewall.$SECTION.dest=wan"
 uci set "firewall.$SECTION.src_ip=$ADDRESS"
 uci set "firewall.$SECTION.family=ipv4"
 uci set "firewall.$SECTION.proto=all"
 uci set "firewall.$SECTION.target=ACCEPT"
done
for SECTION in $(uci -q show firewall | sed -n 's/^firewall\.\(np_forward_[A-Za-z0-9_]*\)=forwarding$/\1/p'); do uci -q delete "firewall.$SECTION"; done
if [ "$MODE" = off ] && SAVED="$(uci -q get netpilot.main.saved_flow_offloading)"; then
 uci set "firewall.@defaults[0].flow_offloading=$SAVED"
 uci set "firewall.@defaults[0].flow_offloading_hw=$(uci -q get netpilot.main.saved_flow_offloading_hw || echo 0)"
 uci -q delete netpilot.main.saved_flow_offloading
 uci -q delete netpilot.main.saved_flow_offloading_hw
 uci commit netpilot
fi
if [ "$MODE" != off ] && [ "$MODE" != blocked ]; then
 uci -q delete firewall.np_tunnel_zone || true
 uci set firewall.np_tunnel_zone=zone
 uci set firewall.np_tunnel_zone.name=np_tunnel
 uci set "firewall.np_tunnel_zone.device=$TUNIF"
 uci set firewall.np_tunnel_zone.input=REJECT
 uci set firewall.np_tunnel_zone.output=ACCEPT
 uci set firewall.np_tunnel_zone.forward=REJECT
 uci set firewall.np_tunnel_zone.masq=1
 uci set firewall.np_tunnel_zone.mtu_fix=1
 for SOURCE in $GUARD_ZONES npout; do
  uci set "firewall.np_forward_$SOURCE=forwarding"
  uci set "firewall.np_forward_$SOURCE.src=$SOURCE"
  uci set "firewall.np_forward_$SOURCE.dest=np_tunnel"
 done
 # Flow offloading bypasses the marks the split routing relies on. The user's
 # original setting is remembered and returned when NetPilot is switched off.
 if ! uci -q get netpilot.main.saved_flow_offloading >/dev/null; then
  uci set "netpilot.main.saved_flow_offloading=$(uci -q get 'firewall.@defaults[0].flow_offloading' || echo 0)"
  uci set "netpilot.main.saved_flow_offloading_hw=$(uci -q get 'firewall.@defaults[0].flow_offloading_hw' || echo 0)"
  uci commit netpilot
 fi
 uci set 'firewall.@defaults[0].flow_offloading=0'
 uci set 'firewall.@defaults[0].flow_offloading_hw=0'
 # Retire the old WireGuard-only zone to avoid a duplicate device assignment.
 uci -q delete firewall.netpilot_client_zone || true
 uci -q delete firewall.netpilot_client_forward || true
fi
uci commit firewall
# At boot (boot-guard, START=18) the firewall is not running yet and netifd has no
# interfaces, so fw4 cannot reload; it starts next (START=19) from the config committed above.
if [ "${NP_BOOT:-0}" != 1 ]; then
 /etc/init.d/firewall reload >/dev/null 2>&1 || { echo 'ERROR: firewall reload failed'; exit 1; }
fi
# Proxy must not capture locally originated VPN endpoints or Tailscale traffic.
echo "$TUNIF" >/var/run/netpilot-active-device
echo "$GUARD_NETS" >/var/run/netpilot-guard-networks
echo "$GUARD_DEVS" >/var/run/netpilot-guard-devices
printf 'OK: mode %s; firewall handoff remains VPN-only\n' "$MODE"
