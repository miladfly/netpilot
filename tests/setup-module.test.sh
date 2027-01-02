#!/bin/sh
# Exercises netpilot_setup.uc with stub uci/ubus modules: input validation,
# backup round trip and the restore checks that keep archives inside NetPilot's paths.
#
#   sh tests/setup-module.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
FAIL=0
R="$W/root"
mkdir -p "$R/etc/config" "$R/etc/netpilot/clients" "$R/tmp" "$W/a"
echo "config netpilot 'main'" > "$R/etc/config/netpilot"
echo 'secret-key' > "$R/etc/netpilot/clients/c1.key"
mkdir -p "$R/etc/netpilot/dns-engine-backup"; echo big > "$R/etc/netpilot/dns-engine-backup/dnsmasq.bin"
export NP_UCI_JSON="$W/uci.json"
cat > "$NP_UCI_JSON" <<'J'
{"network":{"lan":{".type":"interface","ipaddr":"192.168.1.1","netmask":"255.255.255.0"},"wan":{".type":"interface","proto":"dhcp"}},
 "system":{"cfg01":{".type":"system","hostname":"OpenWrt"}},"netpilot":{"main":{".type":"netpilot","proxy_mode":"off"}}}
J
# Point the module's absolute paths into the test root; stub external scripts.
mkdir -p "$W/bin"
printf '#!/bin/sh\necho "OK: mode $1"\n' > "$W/bin/apply-mode.sh"
printf '#!/bin/sh\n[ "$1" = preflight ] && [ "$2" = 10.9.9.9 ] && echo "NetPilot LAN: overlap"\nexit 0\n' > "$W/bin/set-lan-ip.sh"
chmod +x "$W/bin/"*
sed -e "s|/usr/libexec/netpilot/|$W/bin/|g" -e "s|/etc/netpilot|$R/etc/netpilot|g" -e "s|/etc/config/netpilot|$R/etc/config/netpilot|g" \
    -e "s|-C / |-C $R |g" -e "s|/tmp/np-|$R/tmp/np-|g" -e "s|/etc/init.d/netpilot restart|true|" \
    -e "s|cp -p $R/etc/config/netpilot|cp -p $R/etc/config/netpilot|" \
    -e "s|\$S$R/etc|\$S/etc|g" \
    "$REPO/src/usr/share/rpcd/ucode/netpilot_setup.uc" > "$W/module.uc"

call() { # method json-args
 ucode -L "$HERE/ucode-stubs" -e "let m = loadfile('$W/module.uc')(); print(sprintf('%J', m.netpilot_setup['$1'].call({args: $2})));" 2>&1
}
check() { # name expected-regex output
 if echo "$3" | grep -Eq "$2"; then echo "  ok   $1"; else echo "  FAIL $1: $3"; FAIL=1; fi
}

echo 'setup: input validation'
check 'bad hostname refused'    '"ok": false' "$(call apply '{hostname:"bad name;reboot"}')"
check 'short password refused'  '"ok": false' "$(call apply '{password:"123"}')"
check 'unknown timezone refused' '"ok": false' "$(call apply '{timezone:"Mars/Base"}')"
check 'gateway outside subnet refused' 'همان شبکه' "$(call apply '{wan_proto:"static",wan_ip:"10.0.0.2",wan_mask:"255.255.255.0",wan_gateway:"10.0.1.1"}')"
check 'non-contiguous mask refused' '"ok": false' "$(call apply '{wan_proto:"static",wan_ip:"10.0.0.2",wan_mask:"255.0.255.0",wan_gateway:"10.0.0.1"}')"
check 'LAN overlap reported'    'overlap' "$(call apply '{lan_ip:"10.9.9.9",lan_mask:"255.255.255.0"}')"
check 'bad DNS refused'         '"ok": false' "$(call dns '{protect:true,servers:"1.1.1.1 evil"}')"
check 'hostname saved'          '"ok": true' "$(call apply '{hostname:"netpilot-lab",timezone:"Asia/Tehran"}')"
grep -q 'netpilot-lab' "$NP_UCI_JSON" && grep -q '<+0330>-3:30' "$NP_UCI_JSON" && echo '  ok   system settings written' || { echo '  FAIL system settings not written'; FAIL=1; }

echo 'setup: backup and restore'
OUT="$(call backup '{}')"
check 'backup created' '"ok": true' "$OUT"
echo "$OUT" | python3 -c 'import json,sys,base64; open(sys.argv[1],"wb").write(base64.b64decode(json.load(sys.stdin)["data"]))' "$W/b.tgz"
tar -tzf "$W/b.tgz" | grep -q 'clients/c1.key' && echo '  ok   backup holds profiles and keys' || { echo '  FAIL keys missing from backup'; FAIL=1; }
tar -tzf "$W/b.tgz" | grep -q 'dns-engine-backup' && { echo '  FAIL backup includes dnsmasq binary copy'; FAIL=1; } || echo '  ok   engine backup left out'
b64() { base64 -w0 "$1"; }
restore() { call restore "{data:\"$(b64 "$1")\"}"; }
# Hostile archives.
( cd "$W/a" && mkdir -p etc/config && echo x > etc/config/netpilot && ln -sf /etc/shadow etc/config/link && tar -czf "$W/sym.tgz" etc/config/netpilot etc/config/link )
check 'symlink refused' '"ok": false' "$(restore "$W/sym.tgz")"
( cd "$W/a" && mkdir -p etc/init.d && echo evil > etc/init.d/x && tar -czf "$W/out.tgz" etc/config/netpilot etc/init.d/x )
check 'path outside NetPilot refused' 'غیرمجاز' "$(restore "$W/out.tgz")"
( cd "$W/a" && tar -czf "$W/dots.tgz" etc/config/netpilot --transform 's|etc/config/netpilot|etc/netpilot/../../root/x|' etc/config/netpilot 2>/dev/null )
check 'parent path refused' '"ok": false' "$(restore "$W/dots.tgz")"
( cd "$W/a" && mkdir -p etc/netpilot && echo y > etc/netpilot/f && tar -czf "$W/nocfg.tgz" etc/netpilot/f )
check 'archive without config refused' '"ok": false' "$(restore "$W/nocfg.tgz")"
check 'garbage refused' '"ok": false' "$(call restore '{data:"not base64 !!"}')"
rm -f "$R/etc/netpilot/clients/c1.key"
check 'genuine backup restored' '"ok": true' "$(restore "$W/b.tgz")"
[ -f "$R/etc/netpilot/clients/c1.key" ] && echo '  ok   key file is back' || { echo '  FAIL key file not restored'; FAIL=1; }

[ "$FAIL" = 0 ] && echo 'setup: all passed' || echo 'setup: FAILURES'
exit "$FAIL"
