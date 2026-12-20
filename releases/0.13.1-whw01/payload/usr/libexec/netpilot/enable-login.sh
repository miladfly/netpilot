#!/bin/sh
set -eu
FILE=/usr/share/ucode/luci/template/themes/bootstrap/sysauth.ut
BACK=/etc/netpilot/login-before-v0.9.ut
[ "$(uci -q get luci.main.mediaurlbase || echo /luci-static/bootstrap)" = /luci-static/bootstrap ] || { echo 'ERROR: NetPilot login requires Bootstrap theme'; exit 1; }
mkdir -p /etc/netpilot "$(dirname "$FILE")"
if [ ! -e "$BACK" ]; then
 if [ -f "$FILE" ]; then cp -p "$FILE" "$BACK"; else : >"$BACK"; fi
fi
cp /usr/share/netpilot/sysauth.ut "$FILE"
chmod 644 "$FILE"
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null || true
[ "${NO_RESTART:-0}" = 1 ] || /etc/init.d/uhttpd restart
echo 'OK: NetPilot login enabled with original LuCI authentication'
