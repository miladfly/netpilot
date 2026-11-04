#!/bin/sh
set -eu
FILE=/usr/share/ucode/luci/template/themes/bootstrap/sysauth.ut
BACK=/etc/netpilot/login-before-v0.9.ut
[ -f "$BACK" ] || { echo 'Login backup does not exist' >&2; exit 1; }
if [ -s "$BACK" ]; then cp "$BACK" "$FILE"; else rm -f "$FILE"; fi
rm -f "$BACK"
rm -f /tmp/luci-modulecache/* /tmp/luci-indexcache 2>/dev/null || true
/etc/init.d/uhttpd restart
echo 'Original LuCI login restored.'
