#!/bin/sh
# OpenWrt 25.12 stores the LAN as `list ipaddr '192.168.1.1/24'` with no netmask.
# Checks that every NetPilot reader understands that form as well as the older
# ipaddr + netmask one, and that set-lan-ip.sh rewrites it without changing it.
#
#   sh tests/lan-cidr.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
FAIL=0
check() { # name expected actual
 if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1: expected '$2', got '$3'"; FAIL=1; fi
}

echo 'lan-cidr: npAddr in every rpcd module'
UC="$REPO/src/usr/share/rpcd/ucode"
FIRST=''
for f in netpilot.uc netpilot_control.uc netpilot_plus.uc netpilot_setup.uc; do
 sed -n '/^function npAddr(/,/^}/p' "$UC/$f" > "$W/$f.fn"
 [ -s "$W/$f.fn" ] || { echo "  FAIL $f has no npAddr"; FAIL=1; continue; }
 if [ -z "$FIRST" ]; then FIRST="$W/$f.fn"; else cmp -s "$FIRST" "$W/$f.fn" || { echo "  FAIL $f npAddr differs from netpilot.uc"; FAIL=1; }; fi
 # No reader may take network.lan.ipaddr directly any more.
 grep -nE "get\('network', ?'lan', ?'ipaddr'\)" "$UC/$f" | grep -v '^[0-9]*:	let v = ' && { echo "  FAIL $f still reads lan ipaddr directly"; FAIL=1; }
done
addr() { # ipaddr-json netmask-json -> "ip mask"
 ucode -e "$(cat "$FIRST")
let c = { get: function(p, s, o) { return o == 'ipaddr' ? $1 : $2; } };
let r = npAddr(c, 'lan'); print(r[0] + ' ' + r[1]);"
}
check '25.12 list with CIDR'     '192.168.1.1 255.255.255.0' "$(addr '["192.168.1.1/24"]' null)"
check 'CIDR /16 string'          '10.0.0.1 255.255.0.0'      "$(addr '"10.0.0.1/16"' null)"
check 'CIDR /27'                 '192.168.5.1 255.255.255.224' "$(addr '"192.168.5.1/27"' null)"
check 'classic ipaddr + netmask' '192.168.8.1 255.255.0.0'   "$(addr '"192.168.8.1"' '"255.255.0.0"')"
check 'no address'               ' 255.255.255.0'            "$(addr null null)"
check 'several addresses: first' '192.168.1.1 255.255.255.0' "$(addr '["192.168.1.1/24","10.1.1.1/8"]' null)"

echo 'lan-cidr: set-lan-ip.sh normalize'
export NP_MOCK="$W"
PATH="$HERE/mock/bin:$PATH"; export PATH
lan() { printf '{"network":{"lan":{".type":"interface","proto":"static","ipaddr":%s}}}' "$1" > "$W/uci.json"; }
got() { printf '%s %s' "$(uci -q get network.lan.ipaddr)" "$(uci -q get network.lan.netmask || echo -)"; }
lan '["192.168.1.1/24"]'; sh "$REPO/src/usr/libexec/netpilot/set-lan-ip.sh" normalize
check 'list CIDR rewritten'  '192.168.1.1 255.255.255.0' "$(got)"
python3 -c 'import json,sys; v=json.load(open(sys.argv[1]))["network"]["lan"]["ipaddr"]; sys.exit(0 if isinstance(v,str) else 1)' "$W/uci.json" \
 && echo '  ok   ipaddr is a single option afterwards' || { echo '  FAIL ipaddr is still a list'; FAIL=1; }
lan '"172.16.4.1/20"'; sh "$REPO/src/usr/libexec/netpilot/set-lan-ip.sh" normalize
check 'option CIDR /20'      '172.16.4.1 255.255.240.0' "$(got)"
lan '["192.168.1.1/24","10.1.1.1/8"]'; sh "$REPO/src/usr/libexec/netpilot/set-lan-ip.sh" normalize
check 'several addresses left alone' '192.168.1.1/24 10.1.1.1/8 -' "$(got)"
printf '{"network":{"lan":{".type":"interface","ipaddr":"192.168.3.1","netmask":"255.255.255.0"}}}' > "$W/uci.json"
sh "$REPO/src/usr/libexec/netpilot/set-lan-ip.sh" normalize
check 'classic form unchanged' '192.168.3.1 255.255.255.0' "$(got)"

echo 'lan-cidr: console setup reads CIDR'
sed -n '/^lan_addr() {/,/^}/p' "$REPO/src/usr/sbin/netpilot-setup" > "$W/lan_addr.sh"
lan '["192.168.1.1/24"]'
check 'netpilot-setup lan_addr' '192.168.1.1 255.255.255.0' "$(sh -c ". '$W/lan_addr.sh'; lan_addr; echo \"\$LANIP \$MASK\"")"

[ "$FAIL" = 0 ] && echo 'lan-cidr: all passed'
exit "$FAIL"
