#!/bin/sh
# Restore the state saved by install.sh.
#
#   sh /etc/netpilot-backup/latest/rollback.sh
#
# Installed files are restored or removed, the network, firewall, dhcp, wireless
# and netpilot configs return to the install-time snapshot, and NetPilot's routing
# tables are removed. Changes made to those configs after installation are undone.
# A copy of /etc/netpilot (profiles, keys) is kept in the backup folder.
set -eu
FAILURE=0
if [ "${1:-}" = --install-failure ]; then FAILURE=1; shift; fi
BACK="${1:-$(cd "$(dirname "$0")" && pwd -P)}"
[ -f "$BACK/snapshot-ready" ] && [ -f "$BACK/manifest.txt" ] || { echo 'ERROR: no complete NetPilot snapshot in '"$BACK" >&2; exit 1; }
[ ! -f "$BACK/rolled-back" ] || { echo 'ERROR: this snapshot was already rolled back' >&2; exit 1; }
UPGRADE="$(cat "$BACK/upgrade" 2>/dev/null || echo 0)"

# Stop and disable services this installation could have started.
for service in /etc/init.d/netpilot*; do
 [ -f "$service" ] || continue
 case "$service" in /etc/init.d/netpilot|/etc/init.d/netpilot-boot-guard|/etc/init.d/netpilot-lan-guard|/etc/init.d/netpilot-support-guard) :;; *) "$service" stop >/dev/null 2>&1 || true;; esac
 "$service" disable >/dev/null 2>&1 || true
done

if [ "$FAILURE" = 0 ]; then
 [ ! -d /etc/netpilot ] || tar -czf "$BACK/netpilot-data-at-rollback.tar.gz" /etc/netpilot 2>/dev/null || true
 if [ "$UPGRADE" = 0 ]; then
  # A fresh install leaves no NetPilot routing behind.
  for dev in $(uci -q show netpilot | sed -n "s/.*\.device='\([^']*\)'/\1/p"); do
   case "$dev" in nw????????????|nv????????????) ifdown "$dev" 2>/dev/null || true;; esac
  done
  for table in netpilot netpilot_guard netpilot_bypass netpilot_devices; do nft delete table inet "$table" 2>/dev/null || true; done
  nft delete table ip netpilot_dns 2>/dev/null || true
  nft delete table ip6 netpilot_dns 2>/dev/null || true
  while ip -4 rule del fwmark 0x6e table 22067 2>/dev/null; do :; done
  while ip -4 rule del fwmark 0x6d table main 2>/dev/null; do :; done
  ip -4 route flush table 22067 2>/dev/null || true
  ip -4 rule show | awk '/oif (nw[0-9a-f]+|nv[0-9a-f]+|awgclient|np-tun|np-ovpn|wgclient) lookup / {if (($NF>=23000&&$NF<=23099)||($NF>=22100&&$NF<=22190)) {gsub(":","",$1); print $1}}' | while read -r priority; do ip -4 rule del priority "$priority" || true; done
 fi
 for name in network firewall dhcp wireless netpilot; do
  if [ -f "$BACK/config/$name" ]; then cp -p "$BACK/config/$name" "/etc/config/$name"
  elif [ "$name" = netpilot ]; then rm -f /etc/config/netpilot; fi
 done
fi

# The branded login replaced a LuCI theme file outside the manifest.
if [ "$UPGRADE" = 0 ] && [ -f /etc/netpilot/login-before-v0.9.ut ] && [ -f /usr/libexec/netpilot/disable-login.sh ]; then
 sh /usr/libexec/netpilot/disable-login.sh >/dev/null 2>&1 || true
fi

while IFS= read -r path; do
 case "$path" in ''|*..*|/*) echo 'ERROR: unsafe manifest entry' >&2; exit 1;; esac
 if [ -f "$BACK/files/$path" ]; then
  cp -p "$BACK/files/$path" "/$path"
  continue
 fi
 # Not present before this installation. On an upgrade, user data stays.
 if [ "$UPGRADE" = 1 ]; then
  case "$path" in etc/config/netpilot|etc/netpilot/*) continue;; esac
 fi
 rm -f "/$path"
done < "$BACK/manifest.txt"

# Files the installer removed because this version replaced them.
if [ -f "$BACK/obsolete" ]; then
 while IFS= read -r path; do
  case "$path" in ''|*..*|/*) continue;; esac
  [ ! -f "$BACK/files/$path" ] || { mkdir -p "$(dirname "/$path")"; cp -p "$BACK/files/$path" "/$path"; }
 done < "$BACK/obsolete"
fi

# Re-enable what was enabled before an upgrade.
if [ -f "$BACK/enabled-services" ]; then
 while IFS= read -r service; do [ ! -x "/etc/init.d/$service" ] || "/etc/init.d/$service" enable || true; done < "$BACK/enabled-services"
fi

rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null || true
/etc/init.d/rpcd restart
/etc/init.d/uhttpd restart
if [ "$FAILURE" = 0 ]; then
 ubus call network reload '{}' >/dev/null 2>&1 || true
 /etc/init.d/firewall restart >/dev/null 2>&1 || true
 /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
 if [ "$UPGRADE" = 1 ] && [ -x /etc/init.d/netpilot ]; then /etc/init.d/netpilot start >/dev/null 2>&1 || true; fi
fi
touch "$BACK/rolled-back"
[ "$(readlink /etc/netpilot-backup/latest 2>/dev/null)" != "$BACK" ] || rm -f /etc/netpilot-backup/latest
if [ "$UPGRADE" = 1 ]; then echo "NetPilot: restored version $(cat "$BACK/previous-version" 2>/dev/null)."
else echo 'NetPilot: removed. Network configuration restored to the install-time snapshot.'; fi
echo 'Engine packages installed with apk (sing-box, OpenVPN, ...) are kept.'
