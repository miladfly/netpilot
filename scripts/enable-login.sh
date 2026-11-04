#!/bin/sh
# Opt-in LuCI 25.12 Bootstrap theme override; reversible and preserves backend authentication.
set -eu
[ "$(id -u)" = 0 ] || exit 1
cd "$(dirname "$0")/.."
THEME="$(uci -q get luci.main.mediaurlbase || echo /luci-static/bootstrap)"
[ "$THEME" = /luci-static/bootstrap ] || {
 echo "Current theme is $THEME (not Bootstrap). Login override skipped." >&2; exit 2;
}
FILE=/usr/share/ucode/luci/template/themes/bootstrap/sysauth.ut
BACK=/etc/netpilot/login-before-v0.9.ut
[ ! -e "$BACK" ] || { echo 'Login backup exists; already enabled?' >&2; exit 1; }
mkdir -p "$(dirname "$FILE")" /etc/netpilot
if [ -f "$FILE" ]; then cp "$FILE" "$BACK"; else : > "$BACK"; fi
cp login/sysauth.ut "$FILE"
chmod 644 "$FILE"
rm -f /tmp/luci-modulecache/* /tmp/luci-indexcache 2>/dev/null || true
/etc/init.d/uhttpd restart
echo 'Branded login enabled. Keep the active SSH session until a separate browser login succeeds.'
echo 'If login fails, run: sh scripts/disable-login.sh'
