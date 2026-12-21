#!/bin/sh
# End-to-end test of remote support through the hub, all on this machine:
# a real OpenSSH server as the hub's SSH side, hub/netpilot-hub.py, the router
# module support-hub.uc (with uci/ubus stand-ins) and its dropbear tunnel, and
# a fake LuCI panel behind it.
#
#   sudo sh tests/support-hub.test.sh
#
# Needs root (a system user for sshd), sshd, dbclient, dropbearkey, curl, python3, ucode.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
for t in sshd dbclient dropbearkey curl python3 ucode; do
 command -v "$t" >/dev/null 2>&1 || [ -x "/usr/sbin/$t" ] || { echo "  skip: $t not installed"; exit 0; }
done
[ "$(id -u)" = 0 ] || { echo '  skip: needs root'; exit 0; }
HOSTKEY=/etc/ssh/ssh_host_ed25519_key
[ -f "$HOSTKEY" ] || ssh-keygen -q -t ed25519 -N '' -f "$HOSTKEY"
mkdir -p /run/sshd

W="$(mktemp -d)"; chmod 755 "$W"
PIDS=""
cleanup() { for p in $PIDS; do kill "$p" 2>/dev/null; done; pkill -f "$W/" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT
FAIL=0
ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; FAIL=1; }
check() { if echo "$3" | grep -Eq "$2"; then ok "$1"; else bad "$1: $(echo "$3" | head -c 400)"; fi; }
freeport() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])'; }

USER=nphubtest
id "$USER" >/dev/null 2>&1 || useradd -r -M -d /nonexistent -s /usr/sbin/nologin "$USER"
usermod -p '*' "$USER"
SSHP=$(freeport); PORTAL=$(freeport); PROXY=$(freeport); PANEL=$(freeport)
mkdir -p "$W/hub"; chmod 755 "$W/hub"
touch "$W/hub/authorized_keys"; chmod 600 "$W/hub/authorized_keys"
# As in production the hub runs as the SSH user: sshd reads authorized_keys as that user.
cp "$REPO/hub/netpilot-hub.py" "$W/netpilot-hub.py"
chown -R "$USER" "$W/hub"

# --- hub side: sshd with the same Match block as hub/install.sh
sed -n '/^Match User npsupport/,/^EOF/p' "$REPO/hub/install.sh" | grep -v '^EOF' |
 sed -e "s/npsupport/$USER/" -e "s|\$DATA|$W/hub|" > "$W/match.conf"
grep -q 'AllowTcpForwarding remote' "$W/match.conf" || bad 'could not read the sshd block from hub/install.sh'
# StrictModes off only because the test lives under /tmp (sticky, world-writable).
{ printf 'Port %s\nListenAddress 127.0.0.1\nHostKey %s\nPidFile %s/sshd.pid\nUsePAM no\nPasswordAuthentication no\nStrictModes no\n' "$SSHP" "$HOSTKEY" "$W"
  cat "$W/match.conf"; } > "$W/sshd_config"
/usr/sbin/sshd -t -f "$W/sshd_config" || bad 'sshd config invalid'
/usr/sbin/sshd -f "$W/sshd_config" -E "$W/sshd.log"

TOKEN=test-token-0123456789abcdefghij
cat > "$W/hub.json" <<EOF
{"portal_listen":"127.0.0.1:$PORTAL","proxy_listen":"127.0.0.1:$PROXY","public_url":"http://127.0.0.1:$PORTAL",
 "proxy_url":"http://127.0.0.1:$PROXY","ssh_host":"127.0.0.1","ssh_port":$SSHP,"ssh_user":"$USER",
 "enroll_token":"$TOKEN","port_min":$(freeport),"port_max":65000,"data_dir":"$W/hub",
 "authorized_keys":"$W/hub/authorized_keys","host_key_file":"$HOSTKEY.pub"}
EOF
chmod 644 "$W/hub.json"
HUB="runuser -u $USER -- python3 $W/netpilot-hub.py --config $W/hub.json"
echo 'staff-password-1' | $HUB adduser alice --password-stdin >/dev/null
$HUB serve 2>"$W/hub.log" & PIDS="$PIDS $!"

# --- the customer's panel: echoes the cookies the router receives
cat > "$W/panel.py" <<'EOF'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        body = ("<html><body><h1>NETPILOT-PANEL</h1><pre>COOKIE[%s]</pre></body></html>" % self.headers.get("Cookie", "")).encode()
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.send_header("Content-Length", str(len(body)))
        self.send_header("Set-Cookie", "sysauth_http=fromrouter; Path=/cgi-bin/luci/"); self.end_headers(); self.wfile.write(body)
    do_POST = do_GET
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
EOF
python3 "$W/panel.py" "$PANEL" & PIDS="$PIDS $!"

# --- router side: support-hub.uc with paths moved into $W
R="$W/router"; mkdir -p "$R/run" "$R/support" "$R/share" "$W/bin" "$W/stubs"
export NP_UCI_JSON="$W/uci.json"
printf '{"system":{"s":{".type":"system","hostname":"shop-router"}},"uhttpd":{"main":{".type":"uhttpd","listen_http":["0.0.0.0:%s"]}},"netpilot":{},"rpcd":{}}' "$PANEL" > "$NP_UCI_JSON"
echo 0.15.0 > "$R/share/VERSION"
SID=0123456789abcdef0123456789abcdef
cat > "$W/stubs/ubus.uc" <<EOF
// session login hands out a fixed session id; the tunnel counts as running while dbclient is alive.
let fs = require('fs');
return { connect: () => ({ call: (o, m, a) => {
	if (o == 'session' && m == 'login') { fs.writefile('$W/login-seen', a.username + ' ' + (a.timeout || 0)); return { ubus_rpc_session: '$SID' }; }
	if (o == 'session' && m == 'destroy') { fs.writefile('$W/login-destroyed', a.ubus_rpc_session); return {}; }
	if (o == 'service' && m == 'list') { let p = fs.popen('cat $R/run/tunnel.pid 2>/dev/null'); let pid = trim(p.read('all')); p.close();
		return (pid && fs.stat('/proc/' + pid)) ? { 'netpilot-support-tunnel': { instances: { i: { running: true } } } } : {}; }
	return {};
} }) };
EOF
cp "$HERE/ucode-stubs/uci.uc" "$W/stubs/uci.uc"
printf '#!/bin/sh\n[ "$1" = -m ] && echo "\\$1\\$abcdefgh\\$0123456789abcdefghijkl"\n' > "$W/bin/uhttpd"
cat > "$W/bin/tunnel" <<EOF
#!/bin/sh
# Stand-in for /etc/init.d/netpilot-support-tunnel: the same dbclient command, without procd.
RUN=$R/run
case "\$1" in
 start) . "\$RUN/tunnel.env"
  HOME="\$RUN" dbclient -N -T -K 25 -I 0 -o ExitOnForwardFailure=yes -i "\$RUN/id_ed25519" -p "\$NP_SSH_PORT" \
   -R "127.0.0.1:\$NP_PORT:127.0.0.1:\$NP_TARGET" "\$NP_USER@\$NP_HOST" >"$W/dbclient.log" 2>&1 </dev/null &
  echo \$! > "\$RUN/tunnel.pid";;
 stop) [ -f "\$RUN/tunnel.pid" ] && kill "\$(cat "\$RUN/tunnel.pid")" 2>/dev/null; rm -f "\$RUN/tunnel.pid";;
esac
EOF
chmod +x "$W/bin/"*
sed -e "s|'/etc/netpilot/support'|'$R/support'|" -e "s|'/var/run/netpilot-support'|'$R/run'|" \
    -e "s|'/etc/init.d/netpilot-support-tunnel'|'$W/bin/tunnel'|" -e "s|/usr/share/netpilot/|$R/share/|g" \
    -e "s|fs.mkdir('/etc/netpilot'); ||" -e "s|const SYS = '/sys';|const SYS = '$W/sys';|" \
    "$REPO/src/usr/libexec/netpilot/support-hub.uc" > "$W/support-hub.uc"
# Hardware the code is derived from: one physical NIC with a factory MAC, plus a bridge that must be ignored.
mkdir -p "$W/sys/class/net/eth0/device" "$W/sys/class/net/br-lan"
echo 0 > "$W/sys/class/net/eth0/addr_assign_type"; echo '94:83:c4:12:34:56' > "$W/sys/class/net/eth0/address"
echo 0 > "$W/sys/class/net/br-lan/addr_assign_type"; echo '00:00:5e:00:00:01' > "$W/sys/class/net/br-lan/address"
dev() { PATH="$W/bin:$PATH" NP_SUPPORT_ALLOW_HTTP=1 ucode -L "$W/stubs" "$W/support-hub.uc" "$@" 2>&1; }
field() { python3 -c 'import json,sys;d=json.loads(sys.stdin.read());print(d.get(sys.argv[1],""))' "$1"; }

for i in 1 2 3 4 5 6 7 8 9 10; do curl -fs "http://127.0.0.1:$PORTAL/healthz" >/dev/null && break; sleep 0.3; done

echo 'support hub: router'
I="$(dev info)"
CODE="$(echo "$I" | field device_id)"
check 'device code generated' '^NP-[0-9A-HJKMNP-TV-Z]{4}-[0-9A-HJKMNP-TV-Z]{4}$' "$CODE"
check 'device code is stable' "$CODE" "$(dev info | field device_id)"
check 'device code comes from the hardware' 'True' "$(dev info | field device_id_hardware)"
rm -f "$R/support/device.id" "$R/support/device.key"
check 'same code after a factory reset' "^$CODE\$" "$(dev info | field device_id)"
echo '94:83:c4:12:34:57' > "$W/sys/class/net/eth0/address"
OTHER="$(dev info | field device_id)"
[ "$OTHER" != "$CODE" ] && ok 'another box gets another code' || bad 'two MACs gave the same code'
echo '94:83:c4:12:34:56' > "$W/sys/class/net/eth0/address"
mkdir -p "$W/sys/class/dmi/id"; echo '564d1a2b-3c4d-5e6f-7081-92a3b4c5d6e7' > "$W/sys/class/dmi/id/product_uuid"
VMCODE="$(dev info | field device_id)"
[ "$VMCODE" != "$CODE" ] && ok 'virtual machines use the firmware UUID' || bad 'UUID ignored'
rm -rf "$W/sys/class/dmi"
check 'code back to the NIC-based one' "^$CODE\$" "$(dev info | field device_id)"
check 'start refused without a hub' '"ok": false' "$(dev start 600 1)"
check 'http hub refused without the lab switch' '"ok": false' "$(PATH="$W/bin:$PATH" ucode -L "$W/stubs" "$W/support-hub.uc" configure "http://127.0.0.1:$PORTAL" "$TOKEN" 2>&1)"
check 'short token refused' '"ok": false' "$(dev configure "http://127.0.0.1:$PORTAL" short)"
dev configure "http://127.0.0.1:$PORTAL" wrong-token-0123456789abcdefgh >/dev/null
check 'wrong enrol token refused by hub' 'نپذیرفت' "$(dev start 600 1)"
[ ! -s "$R/run/session.json" ] && ok 'no session left after a refused start' || bad 'session left after refusal'
dev configure "http://127.0.0.1:$PORTAL" "$TOKEN" >/dev/null
S="$(dev start 600 1)"
check 'session started' '"active": true' "$S"
PIN="$(echo "$S" | field pin)"
check 'six-digit PIN' '^[0-9]{6}$' "$PIN"
check 'staff login session made through rpcd' '^netpilot-support 600$' "$(cat "$W/login-seen" 2>/dev/null)"
check 'one-shot rpcd account removed again' '"rpcd": \{ *\}' "$(tr -d '\n' < "$NP_UCI_JSON")"
check 'hub allows exactly this router key and port' '^restrict,port-forwarding,permitlisten="127.0.0.1:[0-9]+" ssh-ed25519 [^ ]+ np:NP-' "$(cat "$W/hub/authorized_keys")"
UP=""; for i in $(seq 1 40); do ST="$(dev status)"; echo "$ST" | grep -q '"hub": { "tunnel": true' && UP=1 && break; sleep 0.3; done
[ -n "$UP" ] && ok 'tunnel up, seen by the hub' || { bad "tunnel not up: $ST"; cat "$W/dbclient.log"; tail -5 "$W/sshd.log"; }

echo 'support hub: staff portal'
J="$W/jar"; P="http://127.0.0.1:$PORTAL"
check 'portal asks for sign-in' 'name=.password.' "$(curl -s "$P/")"
check 'wrong staff password refused' 'درست نیست' "$(curl -s -c "$J" -d 'user=alice&password=nope' "$P/login")"
curl -s -c "$J" -b "$J" -d 'user=alice&password=staff-password-1' "$P/login" -o /dev/null
D="$(curl -s -b "$J" "$P/")"
check 'dashboard lists the open session' "$CODE" "$D"
CSRF="$(echo "$D" | grep -o "name='csrf' value='[^']*'" | head -1 | sed "s/.*value='//; s/'//")"
check 'connect without CSRF token ignored' '^303 /$' "$(curl -s -b "$J" -o /dev/null -w '%{http_code} %{redirect_url}' -d "code=$CODE&pin=$PIN" "$P/connect" | sed "s|$P||")"
WRONG=$(printf %06d $(( (1$PIN - 1000000 + 1) % 1000000 )))
L="$(curl -s -b "$J" -o /dev/null -w '%{redirect_url}' -d "csrf=$CSRF&code=$CODE&pin=$WRONG" "$P/connect")"
check 'wrong PIN refused' 'err=' "$L"
LOWER="$(echo "$CODE" | tr 'A-Z' 'a-z' | tr -d '-')"
L="$(curl -s -b "$J" -o /dev/null -w '%{redirect_url}' -d "csrf=$CSRF&code=$LOWER&pin=$PIN" "$P/connect")"
check 'right PIN (code typed loosely) gives a proxy ticket' "^http://127.0.0.1:$PROXY/__nphub/enter\?t=" "$L"
K="$W/pjar"
PAGE="$(curl -s -L -c "$K" -b "$K" "$L")"
check 'staff browser reaches the router panel' 'NETPILOT-PANEL' "$PAGE"
check 'router sees the one-time login session' "COOKIE\[.*sysauth_http=$SID" "$PAGE"
check 'proxy cookie not passed to the router' '^[^n]*$' "$(echo "$PAGE" | grep -o 'COOKIE\[[^]]*' | grep -o nphub || true)"
check 'support banner injected' 'nphub-bar' "$PAGE"
check 'ticket is single-use' 'منقضی' "$(curl -s "$L")"
check 'proxy without a ticket refused' 'تمام شده' "$(curl -s "http://127.0.0.1:$PROXY/cgi-bin/luci/")"
check 'router sees the staff member' '"user": "alice"' "$(dev status)"
check 'audit log records the visit' 'viewer-enter' "$(cat "$W/hub/audit.log")"

echo 'support hub: device identity'
KEY="$(cat "$R/support/device.key")"
FAKE="$(curl -s -d "{\"token\":\"$TOKEN\",\"device_id\":\"$CODE\",\"device_key\":\"$(echo "$KEY" | tr 0-9a-f 1-9a-f0)\"}" "$P/api/v1/close")"
check 'another device cannot close or take over this code' '"denied": true' "$FAKE"

echo 'support hub: factory reset of the router'
dev stop >/dev/null
rm -f "$R/support/device.key"
R1="$(dev start 600 1)"
check 'new key on a known code waits for staff' 'تأیید' "$R1"
[ ! -s "$R/run/session.json" ] && ok 'no session while waiting' || bad 'session opened with an unapproved key'
D="$(curl -s -b "$J" "$P/")"
check 'portal shows the router waiting for approval' "منتظر تأیید.*$CODE" "$(echo "$D" | tr -d '\n')"
curl -s -b "$J" -o /dev/null -d "code=$CODE" "$P/rekey/approve"
check 'approval needs the CSRF token' 'تأیید' "$(dev start 600 1)"
curl -s -b "$J" -o /dev/null -d "csrf=$CSRF&code=$CODE" "$P/rekey/approve"
S="$(dev start 600 1)"
check 'approved router opens a session again' '"active": true' "$S"
PIN="$(echo "$S" | field pin)"
check 'approval is in the audit log' 'rekey-approved' "$(cat "$W/hub/audit.log")"
L="$(curl -s -b "$J" -o /dev/null -w '%{redirect_url}' -d "csrf=$CSRF&code=$CODE&pin=$PIN" "$P/connect")"
UP=""; for i in $(seq 1 40); do case "$L" in *__nphub/enter*) UP=1; break;; esac; sleep 0.3
 L="$(curl -s -b "$J" -o /dev/null -w '%{redirect_url}' -d "csrf=$CSRF&code=$CODE&pin=$PIN" "$P/connect")"; done
K="$W/pjar2"; PAGE="$(curl -s -L -c "$K" -b "$K" "$L")"
check 'staff reach the reset router with the same code' 'NETPILOT-PANEL' "$PAGE"

echo 'support hub: ending'
check 'customer ends the session' '"active": false' "$(dev stop)"
check 'login session destroyed' "$SID" "$(cat "$W/login-destroyed" 2>/dev/null)"
check 'router key removed from the hub' '^$' "$(cat "$W/hub/authorized_keys")"
check 'staff browser locked out at once' 'تمام شده' "$(curl -s -b "$K" "http://127.0.0.1:$PROXY/cgi-bin/luci/")"
sleep 0.5; [ ! -f "$R/run/tunnel.pid" ] && ! pgrep -f "$R/run/id_ed25519" >/dev/null && ok 'tunnel stopped' || bad 'tunnel still running'
dev start 300 0 >/dev/null
python3 - "$R/run/session.json" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p)); d["expires"] = 1; json.dump(d, open(p, "w"))
EOF
dev expire >/dev/null
check 'session ends itself when time is up' '"active": false' "$(dev info)"
check 'expired session closed on the hub too' '^$' "$(cat "$W/hub/authorized_keys")"

[ "$FAIL" = 0 ]
