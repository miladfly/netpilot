#!/bin/sh
set -eu
umask 077
exec 2>&1
RUN=/var/run/netpilot-bypass
mkdir -p "$RUN"
exec 6>/var/lock/netpilot-bypass.lock
flock -x 6
if [ "${1:-}" = ensure ] && nft list table inet netpilot_bypass >/dev/null 2>&1;then exit 0;fi
LAN="$(uci -q get network.lan.device || echo br-lan)"
case "$LAN" in ''|*[!a-zA-Z0-9_.:-]*) exit 1;; esac
if ! ucode /usr/libexec/netpilot/bypass.uc render >"$RUN/render.json";then cat "$RUN/render.json";exit 1;fi
if ! nft list table inet netpilot_bypass >/dev/null 2>&1;then
 nft -f - <<'NFT'
table inet netpilot_bypass {
 set direct4 { type ipv4_addr; flags interval; auto-merge; }
 set domains4 { type ipv4_addr; flags timeout; timeout 1h; gc-interval 1m; }
 chain mark_direct { type filter hook prerouting priority -150; policy accept; }
}
NFT
fi
{
 echo 'flush set inet netpilot_bypass direct4'
 if [ -s "$RUN/static4.txt" ];then
  printf 'add element inet netpilot_bypass direct4 { '
  awk '{printf "%s%s",(NR>1?",":""),$0}' "$RUN/static4.txt"
  printf ' }\n'
 fi
 echo 'flush chain inet netpilot_bypass mark_direct'
 if [ "$(uci -q get netpilot.bypass.enabled || echo 0)" = 1 ];then
  printf 'add rule inet netpilot_bypass mark_direct iifname "%s" ip daddr @direct4 counter meta mark set 0x6d\n' "$LAN"
  printf 'add rule inet netpilot_bypass mark_direct iifname "%s" ip daddr @domains4 counter meta mark set 0x6d\n' "$LAN"
 fi
} >"$RUN/rules.nft"
nft -c -f "$RUN/rules.nft"
nft -f "$RUN/rules.nft"
# Domain-set answers must be relearned when the selected domain list changes.
HASH="$(sha256sum "$RUN/domains.txt" | cut -d' ' -f1)"
if [ "$(cat "$RUN/domain-hash" 2>/dev/null)" != "$HASH" ];then nft flush set inet netpilot_bypass domains4;echo "$HASH" >"$RUN/domain-hash";fi
cp "$RUN/render.json" "$RUN/applied.json"
[ "${NP_NO_DNS_RESTART:-0}" = 1 ] || /etc/init.d/dnsmasq restart >/dev/null 2>&1
printf 'OK: bypass applied on LAN; firewall handoff remains VPN-only\n'
