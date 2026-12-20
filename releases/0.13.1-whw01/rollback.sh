#!/bin/sh
set -eu
BACK=/etc/netpilot-whw01-backup
[ -f "$BACK/snapshot-ready" ] || { echo 'No complete snapshot'; exit 1; }
for service in /etc/init.d/netpilot*; do
 [ -f "$service" ] || continue
 if [ "${1:-}" != --install-failure ] || [ "$service" = /etc/init.d/netpilot-whw01-led ]; then
  case "$service" in /etc/init.d/netpilot|/etc/init.d/netpilot-boot-guard|/etc/init.d/netpilot-lan-guard) :;; *) "$service" stop >/dev/null 2>&1 || true;; esac
 fi
 "$service" disable >/dev/null 2>&1 || true
done
if [ "${1:-}" != --install-failure ]; then
 # Preserve new private profiles for recovery; do not discard them on rollback.
 [ ! -d /etc/netpilot ] || tar -czf "$BACK/profiles-at-rollback.tar.gz" /etc/netpilot
 for dev in $(uci -q show netpilot | sed -n "s/.*\.device='\([^']*\)'/\1/p"); do
  case "$dev" in nw????????????|nv????????????) ifdown "$dev" 2>/dev/null || true;; esac
 done
 for table in netpilot netpilot_guard netpilot_bypass netpilot_devices; do nft delete table inet "$table" 2>/dev/null || true; done
 while ip -4 rule del fwmark 0x6e table 22067 2>/dev/null; do :; done
 while ip -4 rule del fwmark 0x6d table main 2>/dev/null; do :; done
 ip -4 route flush table 22067 2>/dev/null || true
 # Only probe rules in NetPilot's assigned range with its interface names.
 ip -4 rule show | awk '/oif (nw[0-9a-f]+|nv[0-9a-f]+|awgclient|np-tun|np-ovpn|wgclient) lookup / {if (($NF>=23000&&$NF<=23099)||($NF>=22100&&$NF<=22106)) {gsub(":","",$1); print $1}}' | while read -r priority; do ip -4 rule del priority "$priority" || true; done
 for name in network firewall dhcp wireless; do [ ! -f "$BACK/config/$name" ] || cp -p "$BACK/config/$name" "/etc/config/$name"; done
fi
while IFS= read -r path; do
 case "$path" in *..*|/*) echo 'Unsafe manifest'; exit 1;; esac
 if [ -f "$BACK/files/$path" ]; then cp -p "$BACK/files/$path" "/$path"; else rm -f "/$path"; fi
done < "$BACK/manifest.txt"
/etc/init.d/rpcd restart
/etc/init.d/uhttpd restart
if [ "${1:-}" != --install-failure ]; then
 ubus call network reload '{}' >/dev/null
 /etc/init.d/firewall restart >/dev/null
 /etc/init.d/dnsmasq restart >/dev/null
fi
touch "$BACK/rolled-back"
echo 'Previous files and network configuration restored. Engine packages retained.'
