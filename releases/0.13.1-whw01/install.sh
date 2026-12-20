#!/bin/sh
set -eu
umask 077
cd "$(dirname "$0")"
BACK=/etc/netpilot-whw01-backup
[ "$(id -u)" = 0 ] || exit 1
. /etc/openwrt_release
[ "$(cat /tmp/sysinfo/board_name)" = 'linksys,whw01' ] && [ "$DISTRIB_RELEASE" = 25.12.6 ] && [ "$DISTRIB_TARGET" = ipq40xx/generic ] || { echo 'Wrong device/build'; exit 1; }
[ ! -e "$BACK" ] || { echo 'Backup exists: do not reinstall'; exit 1; }
[ ! -e /etc/config/netpilot ] && [ ! -e /etc/netpilot ] || { echo 'Existing operational configuration: stop'; exit 1; }
for cmd in ucode ubus nft ip wg flock curl jsonfilter; do command -v "$cmd" >/dev/null || { echo "Missing: $cmd"; exit 1; }; done
[ "$(df -k /overlay | awk 'END{print $4}')" -ge 16384 ] || { echo 'Need at least 16 MiB free for files, backup and working reserve'; exit 1; }
sha256sum -c SHA256SUMS >/dev/null || exit 1
for path in $(find payload -name '*.sh') payload/etc/init.d/*; do sh -n "$path" || exit 1; done
for path in $(find payload -name '*.uc'); do ucode -c -o /tmp/np-port-check.ucb "$path" || exit 1; done
rm -f /tmp/np-port-check.ucb
[ "$(uci -q get luci.main.mediaurlbase)" = /luci-static/bootstrap ] || { echo 'Bootstrap theme required'; exit 1; }
[ -r /usr/share/ucode/luci/template/themes/bootstrap/sysauth.ut ] || { echo 'Login template not found; stop'; exit 1; }
if [ "${1:-}" = --check ]; then echo 'Preflight OK; nothing installed'; exit 0; fi
[ "$#" = 0 ] || exit 1
mkdir -m 700 "$BACK" "$BACK/files" "$BACK/config"
cp manifest.txt "$BACK/manifest.txt"
cp rollback.sh "$BACK/rollback.sh"
chmod 700 "$BACK/rollback.sh"
# Snapshot every overwritten file before any mutation. Files not in this snapshot were newly created.
while IFS= read -r path; do
 if [ -e "/$path" ]; then mkdir -p "$BACK/files/$(dirname "$path")"; cp -p "/$path" "$BACK/files/$path"; fi
done < manifest.txt
for name in network firewall dhcp wireless; do [ ! -f "/etc/config/$name" ] || cp -p "/etc/config/$name" "$BACK/config/$name"; done
sysupgrade -b "$BACK/openwrt-config.tar.gz"
apk info > "$BACK/packages.txt"
for color in red green blue; do
 led="/sys/class/leds/$color:power"
 if [ -d "$led" ]; then
  sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$led/trigger" > "$BACK/$color.trigger"
  cat "$led/brightness" > "$BACK/$color.brightness"
 fi
done
touch "$BACK/snapshot-ready"
trap 'rc=$?; if [ "$rc" != 0 ]; then sh "$BACK/rollback.sh" --install-failure || true; fi' 0
trap 'exit 1' 1 2 15
umask 022
while IFS= read -r path; do
 mkdir -p "$(dirname "/$path")"
 cp "payload/$path" "/$path"
 chmod 644 "/$path"
done < manifest.txt
chmod 755 /etc/init.d/netpilot* /etc/hotplug.d/iface/96-netpilot /usr/bin/netpilot-awg
chmod 700 /usr/libexec/netpilot/*.sh
chmod 700 /etc/netpilot
chmod 600 /etc/config/netpilot
mkdir -p /etc/netpilot/profiles /etc/netpilot/imports/openvpn
chmod 700 /etc/netpilot/profiles /etc/netpilot/imports /etc/netpilot/imports/openvpn
# No network reload, DNS changes, tunnel startup, or firewall changes during installation.
/etc/init.d/rpcd restart
sleep 2
for probe in 'netpilot status' 'netpilot_plus monitor' 'netpilot_control state'; do
 set -- $probe
 echo "Checking: $probe"
 ubus call "$1" "$2" >/dev/null
done
# The boot guard is installed but left disabled until first VPN activation.
/etc/init.d/netpilot-whw01-led enable
/etc/init.d/netpilot-whw01-led start
/etc/init.d/uhttpd restart
touch "$BACK/complete"
trap - 0 1 2 15
echo 'Installed: WHW01 port of NetPilot 0.13 + AWG fix 0.13.1.'
echo 'VPN remains OFF. Re-login to refresh RPC permissions.'
echo 'Rollback: sh /etc/netpilot-whw01-backup/rollback.sh'
