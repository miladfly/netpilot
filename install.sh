#!/bin/sh
# NetPilot v0.9 integrated test addon for OpenWrt 25.12.x; no firmware flashing.
set -eu
umask 077
cd "$(dirname "$0")"
[ "$(id -u)" = 0 ] || { echo 'Run as root.' >&2; exit 1; }
[ -r /etc/openwrt_release ] || { echo 'OpenWrt required.' >&2; exit 1; }
. /etc/openwrt_release
case "${DISTRIB_RELEASE:-}" in 25.12.*) :;; *) echo 'Requires OpenWrt 25.12.x.' >&2; exit 1;; esac
case "${1:-}" in ''|--keep-lan-ip) :;; *) echo 'Usage: sh install.sh [--keep-lan-ip]' >&2; exit 2;; esac
if [ -n "${EXPECTED_TARGET:-}" ] && [ "${DISTRIB_TARGET:-}" != "$EXPECTED_TARGET" ]; then
  echo "ERROR: target ${DISTRIB_TARGET:-unknown} is not $EXPECTED_TARGET" >&2; exit 1
fi
sh core/root/usr/libexec/netpilot/device-info.sh check || exit 1
for exe in apk uci ubus nft; do command -v "$exe" >/dev/null 2>&1 || { echo "ERROR: missing $exe" >&2; exit 1; }; done
avail="$(df -k / | awk 'END { print $4+0 }')"
[ "$avail" -ge 10240 ] || { echo "ERROR: under 10 MiB free on root ($avail KiB), installation aborted." >&2; exit 1; }
BACK='/etc/netpilot/backup-v0.9'
[ ! -e "$BACK" ] || { echo 'Previous v0.9 backup exists. Run rollback-v0.9.sh before reinstall.' >&2; exit 1; }
if ! command -v ucode >/dev/null 2>&1 || [ ! -f /usr/share/luci/menu.d/luci-app-netpilot.json ]; then
  echo 'Installing LuCI and rpcd-mod-ucode prerequisites from official repositories...'
  apk update
  apk add luci rpcd-mod-ucode curl ca-bundle ip-full
fi
mkdir -p "$BACK/files" "$BACK/meta" /etc/netpilot/imports/openvpn
[ -f /etc/init.d/netpilot ] && echo yes > "$BACK/meta/old-init" || echo no > "$BACK/meta/old-init"
[ -f /etc/crontabs/root ] && cp -p /etc/crontabs/root "$BACK/meta/crontab" || true
chmod 700 /etc/netpilot /etc/netpilot/imports /etc/netpilot/imports/openvpn
: > "$BACK/meta/created"
: > "$BACK/meta/replaced"
# Back up every path modified by this installer before copying it.
for dir in core/root overlay/root; do
  find "$dir" -type f | while IFS= read -r file; do
    target="/${file#"$dir"/}"
    if [ "$target" = /etc/config/netpilot ] && [ -e "$target" ]; then continue; fi
    if [ -e "$target" ]; then
      mkdir -p "$BACK/files$(dirname "$target")"
      cp -p "$target" "$BACK/files$target"
      echo "$target" >> "$BACK/meta/replaced"
    else
      echo "$target" >> "$BACK/meta/created"
    fi
  done
done
# Copy core only when NetPilot base is absent; always apply current UI and RPC overlay.
if [ ! -f /usr/share/rpcd/ucode/netpilot.uc ]; then
  cp -R core/root/. /
  echo 'Core NetPilot installed.'
else
  echo 'Existing NetPilot core retained.'
fi
cp -R overlay/root/. /
chmod 700 /usr/libexec/netpilot/*.sh 2>/dev/null || true
chmod 600 /etc/config/netpilot 2>/dev/null || true
chmod 600 /etc/netpilot/manual4.rules 2>/dev/null || true
cp rollback-v0.9.sh /usr/libexec/netpilot/rollback-v0.9.sh
cp scripts/disable-login.sh /usr/libexec/netpilot/disable-login.sh
chmod 700 /usr/libexec/netpilot/rollback-v0.9.sh /usr/libexec/netpilot/disable-login.sh
[ ! -x /etc/init.d/netpilot ] || /etc/init.d/netpilot enable
if command -v crond >/dev/null 2>&1 && [ -x /usr/libexec/netpilot/update-iran.sh ]; then
    mkdir -p /etc/crontabs
    [ -f /etc/crontabs/root ] || : > /etc/crontabs/root
    if ! grep -q 'NetPilot Iran update' /etc/crontabs/root; then
       echo '15 4 * * * /usr/libexec/netpilot/update-iran.sh >/tmp/netpilot-update.log 2>&1 # NetPilot Iran update' >> /etc/crontabs/root
    fi
    /etc/init.d/cron restart 2>/dev/null || true
fi
# No new WAN input rule, no DNS override, no routes applied, no LAN address mutation.
/etc/init.d/rpcd restart
/etc/init.d/uhttpd restart
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null || true
printf '%s\n' 'NetPilot v0.9 test files installed.' 'WAN, LAN, DHCP and VPN routing were not changed by installer.' 'Open: http://192.168.41.1/cgi-bin/luci/admin/netpilot' 'Custom login theme is optional: sh scripts/enable-login.sh'
