#!/bin/sh
# tools/ovf/site-defaults.sh: validation, and the generated first-boot script
# applied to an OpenWrt 25.12 default config (list ipaddr CIDR).
#
#   sh tests/site-preset.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
FAIL=0
GEN="$REPO/tools/ovf/site-defaults.sh"
export NP_MOCK="$W"
PATH="$HERE/mock/bin:$PATH"; export PATH
check() { if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1: expected '$2', got '$3'"; FAIL=1; fi; }
refuse() { # name site-lines...
 N="$1"; shift; printf '%s\n' SITE_NAME=t LAN_IP=192.168.12.252 LAN_MASK=255.255.255.248 "$@" > "$W/bad.conf"
 if sh "$GEN" "$W/bad.conf" >/dev/null 2>&1; then echo "  FAIL accepted: $N"; FAIL=1; else echo "  ok   refused: $N"; fi
}

refuse 'LAN network address' LAN_IP=192.168.12.248
refuse 'LAN broadcast'       LAN_IP=192.168.12.255
refuse 'gateway outside WAN' WAN_PROTO=static WAN_IP=192.168.14.253 WAN_MASK=255.255.255.252 WAN_GATEWAY=192.168.15.1
refuse 'WAN overlaps LAN'    WAN_PROTO=static WAN_IP=192.168.12.253 WAN_MASK=255.255.255.252 WAN_GATEWAY=192.168.12.254
refuse 'route gateway off LAN' 'ROUTES=10.0.0.0/8 via 192.168.14.254'
refuse 'bad DNS'             'WAN_DNS=1.1.1.1 evil'
refuse 'unknown key'         'EVIL=$(reboot)'
refuse 'bad site name'       'SITE_NAME=a;b'

sh "$GEN" "$REPO/tools/ovf/site.conf.example" > "$W/91-site" || { echo '  FAIL example rejected'; FAIL=1; }
cat > "$W/uci.json" <<'J'
{"network":{"lan":{".type":"interface","device":"br-lan","proto":"static","ipaddr":["192.168.1.1/24"]},
 "wan":{".type":"interface","device":"eth1","proto":"dhcp"}},
 "dhcp":{"lan":{".type":"dhcp","interface":"lan","start":"100","limit":"150"}},
 "system":{"s":{".type":"system","hostname":"NetPilot"}}}
J
mkdir -p "$W/etc"
sed "s|/etc/netpilot|$W/etc/netpilot|g" "$W/91-site" > "$W/run.sh"
sh "$W/run.sh" || { echo '  FAIL first-boot script failed'; FAIL=1; }
check 'LAN address'   '192.168.12.252 255.255.255.248' "$(uci get network.lan.ipaddr) $(uci get network.lan.netmask)"
check 'WAN static'    'static 192.168.14.253 192.168.14.254' "$(uci get network.wan.proto) $(uci get network.wan.ipaddr) $(uci get network.wan.gateway)"
check 'WAN DNS'       '1.1.1.1 8.8.8.8 0' "$(uci get network.wan.dns) $(uci get network.wan.peerdns)"
check 'routes'        '192.168.0.0/16>192.168.12.254 10.81.250.0/24>192.168.12.254' \
 "$(uci show network | sed -n "s/^network\.\([^.=]*\)=route$/\1/p" | while read -r S; do printf '%s>%s ' "$(uci get network.$S.target)" "$(uci get network.$S.gateway)"; done | sed 's/ $//')"
check 'DHCP off'      '1' "$(uci get dhcp.lan.ignore)"
[ -f "$W/etc/netpilot/setup-done" ] && echo '  ok   setup marked done' || { echo '  FAIL setup-done missing'; FAIL=1; }
sh "$REPO/src/usr/sbin/netpilot-setup" --lang en --status > "$W/st.txt" 2>&1
grep -q '192.168.12.252/255.255.255.248' "$W/st.txt" && echo '  ok   console shows the preset LAN' || { echo '  FAIL console status'; cat "$W/st.txt"; FAIL=1; }

[ "$FAIL" = 0 ] && echo 'site-preset: all passed'
exit "$FAIL"
