#!/bin/sh
# Xray links, configs and the auto-best round, end to end with a real Xray:
#  1. every supported link type turns into a config that "xray run -test" accepts
#  2. links that must be refused are refused
#  3. subscription-test.sh measures real traffic through local Xray servers
#     (one fast, one behind a 400 ms delay relay, one dead)
#  4. the auto-best decision keeps, switches or stays idle as it should
#
#   sh tests/xray.test.sh        (needs xray in PATH or $XRAY, python3, curl, ucode)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
XRAY="${XRAY:-$(command -v xray || true)}"
[ -n "$XRAY" ] && [ -x "$XRAY" ] || { echo '  SKIP xray not installed'; exit 0; }
UCODE="$(command -v ucode)"
W="$(mktemp -d)"; PIDS=''
trap 'for p in $PIDS; do kill "$p" 2>/dev/null; done; rm -rf "$W"' EXIT
FAIL=0
ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; FAIL=1; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
SHARE="$REPO/src/usr/share/netpilot"
UUID=6f1c2a7e-3b4d-4e5f-8a9b-0c1d2e3f4a5b

# --- 1. link types -> valid Xray configs
VM="$(printf '{"v":"2","ps":"VM","add":"127.0.0.1","port":"32003","id":"%s","aid":"0","net":"ws","path":"/vm","host":"","tls":""}' "$UUID" | base64 -w0)"
SS="$(printf 'aes-128-gcm:pass1234' | base64 -w0)"
cat > "$W/links.txt" <<L
vless://$UUID@127.0.0.1:32001?type=tcp&security=none#Fast VLESS
vmess://$VM
ss://$SS@127.0.0.1:32004#Fast SS
vless://$UUID@127.0.0.1:32099?type=tcp&security=none#Dead
trojan://secret@example.com:443?type=ws&path=%2Ft&security=tls&sni=example.com#Trojan WS TLS
vless://$UUID@example.com:443?type=grpc&serviceName=g&security=tls&sni=example.com#gRPC
vless://$UUID@example.com:443?type=xhttp&path=%2Fx&security=tls&sni=example.com&alpn=h2#XHTTP
vless://$UUID@example.com:443?type=httpupgrade&path=%2Fh&host=cdn.example.com&security=tls#HTTPUpgrade
vless://$UUID@example.com:443?type=tcp&security=tls&sni=example.com&allowInsecure=1#Insecure asked
vless://$UUID@1.2.3.4:443?type=tcp&security=reality&sni=www.example.com&fp=chrome&pbk=SbVKOEMjK0sIlbwg4akyBg5mL5KZwwB-ed4eEE7YnRc&sid=ab&flow=xtls-rprx-vision#Reality
L
$UCODE -e "
 let fs=require('fs'),P=loadfile('$SHARE/proxy-link.uc')(),X=loadfile('$SHARE/xray-config.uc')();
 let d=P.document(fs.readfile('$W/links.txt')),i=0;
 for(let e in d.entries){i++;fs.writefile('$W/cfg'+i+'.json',sprintf('%J',X.prepared(e.outbound).xray));fs.writefile('$W/entry'+i+'.json',sprintf('%J',e));}
 print(length(d.entries),' ',length(d.errors),'\n');" > "$W/parsed" 2>&1
check 'all 10 sample links parsed' '[ "$(cat "$W/parsed")" = "10 0" ]'
N=0; for f in "$W"/cfg*.json; do "$XRAY" run -test -config "$f" >/dev/null 2>&1 || { bad "xray rejects $(basename "$f")"; N=1; }; done
[ "$N" = 0 ] && ok 'xray run -test accepts every generated config'
check 'allowInsecure is refused and reported' 'grep -q "\"allowInsecure\": false" "$W/cfg9.json" && grep -q tls-verification-enforced "$W/entry9.json"'

# --- 2. links that must be refused
VMOLD="$(printf '{"v":"2","add":"a.example","port":"443","id":"%s","aid":"64","net":"tcp"}' "$UUID" | base64 -w0)"
for bad_link in "vmess://$VMOLD" "vless://not-a-uuid@a.example:443?type=tcp#x" "vless://$UUID@a.example:443?type=kcp#x" "vless://$UUID@a.example:70000?type=tcp#x" "ss://$SS@a.example:8388?plugin=obfs#x" "vless://$UUID@a.example:443?security=reality&pbk=short#x"; do
 R="$($UCODE -e "try{loadfile('$SHARE/proxy-link.uc')().parse(ARGV[0],1);print('accepted');}catch(e){print('refused');}" "$bad_link")"
 check "refused: $(echo "$bad_link" | cut -c1-40)" '[ "$R" = refused ]'
done

# --- 3. real traffic through local servers
mkdir -p "$W/www/cdn-cgi" "$W/run" "$W/lock" "$W/etc/profiles" "$W/etc/subscriptions" "$W/bin" "$W/mock"
printf 'ip=203.0.113.9\nloc=DE\n' > "$W/www/cdn-cgi/trace"
python3 -m http.server 18181 --bind 127.0.0.1 --directory "$W/www" >/dev/null 2>&1 & PIDS="$PIDS $!"
cat > "$W/server.json" <<J
{"log":{"loglevel":"none"},"inbounds":[
{"port":32001,"listen":"127.0.0.1","protocol":"vless","settings":{"clients":[{"id":"$UUID"}],"decryption":"none"}},
{"port":32002,"listen":"127.0.0.1","protocol":"vmess","settings":{"clients":[{"id":"$UUID"}]},"streamSettings":{"network":"ws","wsSettings":{"path":"/vm"}}},
{"port":32004,"listen":"127.0.0.1","protocol":"shadowsocks","settings":{"method":"aes-128-gcm","password":"pass1234","network":"tcp"}}],
"outbounds":[{"protocol":"freedom","settings":{"finalRules":[{"action":"allow","ip":["127.0.0.0/8"]}]}}]}
J
"$XRAY" run -config "$W/server.json" >/dev/null 2>&1 & PIDS="$PIDS $!"
# 32003 relays to the VMess server with 400 ms added to every new connection.
python3 - >/dev/null 2>&1 <<'PY' & PIDS="$PIDS $!"
import asyncio
async def pipe(r, w):
    try:
        while (d := await r.read(65536)): w.write(d); await w.drain()
    finally: w.close()
async def handle(r, w):
    await asyncio.sleep(0.4)
    ur, uw = await asyncio.open_connection('127.0.0.1', 32002)
    await asyncio.gather(pipe(r, uw), pipe(ur, w), return_exceptions=True)
async def main():
    s = await asyncio.start_server(handle, '127.0.0.1', 32003)
    async with s: await s.serve_forever()
asyncio.run(main())
PY
sleep 1.5

cp "$HERE"/mock/bin/uci "$HERE"/mock/bin/jsonfilter "$W/bin/"
printf '#!/bin/sh\nexec %s -L %s "$@"\n' "$UCODE" "$HERE/ucode-stubs" > "$W/bin/ucode"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/flock"
cat > "$W/bin/profile-control.sh" <<'M'
#!/bin/sh
echo "profile-control $*" >> "$NP_MOCK/calls"
uci set "netpilot.main.active_profile=$2"; uci set netpilot.main.proxy_mode=proxy; echo OK
M
printf '#!/bin/sh\necho "refresh $*" >> "$NP_MOCK/calls"\n' > "$W/bin/subscription-refresh.sh"
fix() { sed -e "s|/var/run/netpilot-subtest|$W/run/subtest|g" -e "s|/var/run/netpilot-autobest|$W/run/autobest|g" \
 -e "s|/var/lock/|$W/lock/|g" -e "s|/etc/netpilot|$W/etc|g" -e "s|/usr/share/netpilot/|$SHARE/|g" \
 -e "s|/usr/libexec/netpilot/|$W/bin/|g" "$1" > "$W/bin/$(basename "$1")"; }
for f in subscriptions.uc subscription-test.sh autobest.sh; do fix "$REPO/src/usr/libexec/netpilot/$f"; done
chmod +x "$W/bin/"*
export NP_MOCK="$W/mock" NP_UCI_JSON="$W/mock/uci.json" PATH="$W/bin:$PATH" NP_XRAY="$XRAY" NP_SUBTEST_URL=http://127.0.0.1:18181/cdn-cgi/trace
# Profiles: fast VLESS, slow VMess (via the delay relay), fast Shadowsocks, dead.
$UCODE -e "
 let fs=require('fs'),db={netpilot:{main:{'.type':'netpilot',proxy_mode:'off'},failover:{'.type':'failover',enabled:'0'},
  autobest:{'.type':'autobest',enabled:'1',group:'all',margin:'150',timeout:'3',refresh_hours:'0'},
  s000000000001:{'.type':'vpn_subscription',name:'Sub',updated:'0'}}},ids=['p00000000000a','p00000000000b','p00000000000c','p00000000000d'];
 for(let i=0;i<4;i++){let e=json(fs.readfile('$W/entry'+(i+1)+'.json'));if(i==1)e.outbound.settings.vnext[0].port=32003;
  db.netpilot[ids[i]]={'.type':'vpn_profile',name:e.name,mode:'proxy',subscription:'s000000000001'};
  fs.writefile('$W/etc/profiles/'+ids[i]+'.json',sprintf('%J',{config:{engine:'xray',xray:{outbounds:[e.outbound]}}}));}
 fs.writefile('$W/mock/uci.json',sprintf('%J',db));"
FAST=p00000000000a SLOW=p00000000000b SSF=p00000000000c DEAD=p00000000000d
sh "$W/bin/subscription-test.sh" all 0 3; RC=$?
check 'subscription test finishes' '[ "$RC" = 0 ] && grep -q "\"status\": \"done\"" "$W/run/subtest/status.json"'
res() { jsonfilter -i "$W/run/subtest/result-$1.json" -e "@.$2"; }
check 'fast VLESS passes through a real tunnel' '[ "$(res $FAST passed)" = true ]'
check 'VMess over WebSocket passes' '[ "$(res $SLOW passed)" = true ]'
check 'Shadowsocks passes' '[ "$(res $SSF passed)" = true ]'
check 'dead server fails' '[ "$(res $DEAD passed)" = false ]'
check 'delayed server measures slower (>= 400 ms)' '[ "$(res $SLOW ms)" -ge 400 ] && [ "$(res $FAST ms)" -lt 300 ]'
BEST="$(jsonfilter -i "$W/run/subtest/status.json" -e @.best)"
check 'best pick is a fast server' '[ "$BEST" = $FAST ] || [ "$BEST" = $SSF ]'

# --- 4. decisions
dec() { ucode "$W/bin/subscriptions.uc" decide "${1:-150}" | jsonfilter -e @.action; }
setm() { uci set "netpilot.main.proxy_mode=$1"; if [ -n "${2:-}" ]; then uci set "netpilot.main.active_profile=$2"; else uci -q delete netpilot.main.active_profile; fi; }
setm off;           check 'VPN off: test only, no connect' '[ "$(dec)" = idle ]'
setm proxy $SLOW;   check 'slow active server: switch' '[ "$(dec)" = switch ]'
setm proxy $SLOW;   check 'huge margin keeps a working server' '[ "$(dec 2000)" = kept ]'
setm proxy "$BEST"; check 'already on the best server: keep' '[ "$(dec)" = kept ]'
setm blocked $DEAD; check 'tunnel blocked on a dead server: switch' '[ "$(dec)" = switch ]'
setm wireguard p0000000000ff; check 'another VPN type is left alone' '[ "$(dec)" = other ]'
uci set netpilot.failover.enabled=1; setm proxy $SLOW
check 'Failover on: auto-best does not switch' '[ "$(dec)" = failover ]'
uci set netpilot.failover.enabled=0

# Full round: slow server active -> switch to the best one, logged in history.
: > "$W/mock/calls"; setm proxy $SLOW
OUT="$(sh "$W/bin/autobest.sh" run manual)"
check 'round reports a switch' '[ "$OUT" = "OK: switch" ]'
check 'round connected the best server' 'grep -Eq "profile-control connect ($FAST|$SSF)" "$W/mock/calls"'
check 'history records the round' '[ "$(jsonfilter -i "$W/run/autobest/history.json" -e @.0.action)" = switch ]'
OUT="$(sh "$W/bin/autobest.sh" run schedule)"
check 'next round keeps the new server' '[ "$OUT" = "OK: kept" ] && [ "$(grep -c profile-control "$W/mock/calls")" = 1 ]'
uci set netpilot.autobest.refresh_hours=6
sh "$W/bin/autobest.sh" run schedule >/dev/null
check 'stale subscription is refreshed before testing' 'grep -q "refresh s000000000001" "$W/mock/calls"'
check 'history is newest first' '[ "$(python3 -c "import json;h=json.load(open(\"$W/run/autobest/history.json\"));print(len(h), h[0][\"reason\"], h[-1][\"reason\"])")" = "3 schedule manual" ]'
exit "$FAIL"
