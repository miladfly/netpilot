#!/bin/sh
# Runs apply-mode.sh against mocked OpenWrt commands and checks the generated
# nftables transaction with the real `nft -c` parser.
#
#   sh tests/apply-mode.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
FAIL=0
pass() { echo "  ok   $1"; }
fail() { echo "  FAIL $1"; FAIL=1; }

setup() {
 W="$(mktemp -d)"
 export NP_MOCK="$W/mock"
 mkdir -p "$NP_MOCK" "$W/root/etc/netpilot" "$W/root/run" "$W/root/lock" "$W/root/init.d" "$W/bin"
 cp "$HERE"/mock/bin/* "$W/bin/"
 # nft: validate with the real parser, record what would be applied.
 cat > "$W/bin/nft" <<EOF
#!/bin/sh
case "\$1" in
 -c) shift; [ "\$1" = -f ] && exec /usr/sbin/nft -c -f "\$2";;
 -f) cp "\$2" "$NP_MOCK/applied.nft"; exit 0;;
 list) exit 1;;
esac
exit 0
EOF
 chmod +x "$W/bin/nft"
 printf '#!/bin/sh\necho "dnsmasq $*" >> "$NP_MOCK/calls"\n' > "$W/root/init.d/dnsmasq"
 printf '#!/bin/sh\necho "firewall $*" >> "$NP_MOCK/calls"\n' > "$W/root/init.d/firewall"
 cat > "$W/root/vpn-control.sh" <<'EOF'
#!/bin/sh
[ "$1" = device ] && echo wgclient
exit 0
EOF
 printf '#!/bin/sh\ncat "$NP_MOCK/device-rules" 2>/dev/null; exit 0\n' > "$W/bin/ucode"
 chmod +x "$W"/root/init.d/* "$W/root/vpn-control.sh" "$W/bin/ucode"
 for f in apply-mode.sh dns-guard.sh; do
  sed -e "s|/usr/libexec/netpilot/vpn-control.sh|$W/root/vpn-control.sh|g" \
      -e "s|/usr/libexec/netpilot/dns-guard.sh|$W/root/dns-guard.sh|g" \
      -e "s|/etc/init.d/|$W/root/init.d/|g" \
      -e "s|/var/lock/|$W/root/lock/|g" -e "s|/var/run/|$W/root/run/|g" \
      -e "s|DIR=/etc/netpilot|DIR=$W/root/etc/netpilot|" \
      -e "s|mktemp /tmp/|mktemp $W/|" \
      "$REPO/src/usr/libexec/netpilot/$f" > "$W/root/$f"
  chmod +x "$W/root/$f"
 done
 cp "$REPO/src/etc/netpilot/iran4.txt" "$W/root/etc/netpilot/iran4.txt"
 cat > "$NP_MOCK/uci.json" <<'EOF'
{
 "network": {"lan": {".type": "interface", "device": "br-lan", "proto": "static"},
             "guest": {".type": "interface", "device": "br-guest", "proto": "static"},
             "wan": {".type": "interface", "device": "eth1", "proto": "dhcp"}},
 "firewall": {"cfg01": {".type": "defaults", "flow_offloading": "1"},
              "cfg02": {".type": "zone", "name": "lan", "network": ["lan"]},
              "cfg03": {".type": "zone", "name": "wan", "network": ["wan"]},
              "cfg04": {".type": "zone", "name": "guest", "network": ["guest"]},
              "cfg05": {".type": "forwarding", "src": "lan", "dest": "wan"},
              "cfg06": {".type": "forwarding", "src": "guest", "dest": "wan"}},
 "dhcp": {"cfg10": {".type": "dnsmasq", "server": ["/corp.lan/10.0.0.53", "5.200.200.200"]}},
 "netpilot": {"main": {".type": "netpilot", "proxy_mode": "off"},
              "dns": {".type": "dns", "protect": "1", "server": ["1.1.1.1", "9.9.9.9"]}}
}
EOF
 echo wgclient > "$NP_MOCK/up"
 export PATH="$W/bin:$PATH"
}
q() { python3 -c "import json,sys; d=json.load(open('$NP_MOCK/uci.json')); print(eval(sys.argv[1]))" "$1"; }
run() { sh "$W/root/apply-mode.sh" "$@" > "$NP_MOCK/out" 2>&1; }

echo 'apply-mode: wireguard with a guest network'
setup
if run wireguard; then pass 'transaction validates with nft -c'; else fail "apply failed: $(cat "$NP_MOCK/out")"; fi
grep -q 'iifname { "br-lan", "br-guest" } meta nfproto ipv6 drop' "$NP_MOCK/applied.nft" && pass 'guest network is guarded' || fail 'guest network is not guarded'
grep -q 'meta skuid 453 .* udp dport 53 meta mark set 0x6f' "$NP_MOCK/applied.nft" && pass 'resolver queries are marked for the tunnel' || fail 'resolver marking missing'
grep -q 'ip -4 route replace default dev wgclient table 22068' "$NP_MOCK/calls" && pass 'DNS table routes into the tunnel' || fail 'DNS route missing'
[ "$(q "d['dhcp']['cfg10']['server']")" = "['/corp.lan/10.0.0.53', '1.1.1.1', '9.9.9.9']" ] && pass 'public resolvers set, domain forwarder kept' || fail "resolver list: $(q "d['dhcp']['cfg10']['server']")"
[ "$(q "d['netpilot']['main']['saved_flow_offloading']")" = 1 ] && pass 'original flow offloading remembered' || fail 'flow offloading not saved'
[ "$(q "'np_forward_guest' in d['firewall']")" = True ] && pass 'guest zone forwards into the tunnel' || fail 'guest forwarding missing'

echo 'apply-mode: back to off'
if run off; then pass 'off validates'; else fail "off failed: $(cat "$NP_MOCK/out")"; fi
[ "$(q "d['dhcp']['cfg10']['server']")" = "['/corp.lan/10.0.0.53', '5.200.200.200']" ] && pass 'original resolvers restored' || fail "resolver list: $(q "d['dhcp']['cfg10']['server']")"
[ "$(q "d['firewall']['cfg01']['flow_offloading']")" = 1 ] && pass 'flow offloading restored' || fail 'flow offloading not restored'
grep -q netpilot_dns "$NP_MOCK/applied.nft" && fail 'DNS table left in off mode' || pass 'no DNS table in off mode'
[ "$(q "[k for k in d['firewall'] if k.startswith('np_forward_')]")" = '[]' ] && pass 'tunnel forwardings removed' || fail 'stale tunnel forwardings'

echo 'apply-mode: blocked with an excluded network and device rules'
setup
python3 - "$NP_MOCK/uci.json" <<'EOF'
import json,sys; p=sys.argv[1]; d=json.load(open(p)); d['netpilot']['main']['guard_exclude']=['guest']; json.dump(d,open(p,'w'))
EOF
printf '192.168.1.50 direct aa:bb:cc:dd:ee:ff\n192.168.1.60 vpn aa:bb:cc:dd:ee:00\n' > "$NP_MOCK/device-rules"
if run blocked; then pass 'blocked validates'; else fail "blocked failed: $(cat "$NP_MOCK/out")"; fi
grep -q 'br-guest' "$NP_MOCK/applied.nft" && fail 'excluded network still guarded' || pass 'excluded network left alone'
grep -q 'ip saddr 192.168.1.50 return' "$NP_MOCK/applied.nft" && pass 'direct device rule present' || fail 'device rule missing'
grep -q netpilot_dns "$NP_MOCK/applied.nft" && fail 'DNS redirected while blocked' || pass 'DNS not redirected while blocked'

echo 'apply-mode: invalid mode is refused'
run 'off; reboot' && fail 'invalid mode accepted' || pass 'invalid mode refused'

[ "$FAIL" = 0 ] && echo 'apply-mode: all passed' || echo 'apply-mode: FAILURES'
exit "$FAIL"
