#!/bin/sh
# Replaces dnsmasq with dnsmasq-full, which domain bypass needs for nftset.
#
# The router's own DNS goes through dnsmasq, so once dnsmasq is removed the
# package repository can no longer be resolved. Both packages are therefore
# downloaded first (apk checks the signature of every package it installs), and
# the swap itself runs with --no-network. If dnsmasq-full fails to install, the
# original dnsmasq is put back from the same download, and as a last resort the
# saved binary is restored, so DHCP and DNS on the LAN never stay down.
set -u
umask 077
exec 9>/var/lock/netpilot-install.lock
flock -n 9 || { echo 'ERROR: another install is running'; exit 1; }

if dnsmasq --version 2>/dev/null | head -2 | grep -Eq '(^| )nftset( |$)'; then
 echo 'OK: DNS nftset support already available'; exit 0
fi

BACK=/etc/netpilot/dns-engine-backup
PKG="$(mktemp -d /tmp/np-dns.XXXXXX)"
trap 'rm -rf "$PKG"' EXIT HUP INT TERM
mkdir -p "$BACK"
cp -p /etc/config/dhcp "$BACK/dhcp"
[ ! -f /etc/dnsmasq.conf ] || cp -p /etc/dnsmasq.conf "$BACK/dnsmasq.conf"
cp -p /usr/sbin/dnsmasq "$BACK/dnsmasq.bin" 2>/dev/null || true
cp -p /etc/init.d/dnsmasq "$BACK/dnsmasq.init" 2>/dev/null || true

restore_config() {
 cp -p "$BACK/dhcp" /etc/config/dhcp
 [ ! -f "$BACK/dnsmasq.conf" ] || cp -p "$BACK/dnsmasq.conf" /etc/dnsmasq.conf
}

apk update >/dev/null 2>&1 || { echo 'ERROR: package index could not be updated; check the internet connection'; exit 1; }
( cd "$PKG" && apk fetch dnsmasq-full dnsmasq >/dev/null 2>&1 ) || { echo 'ERROR: dnsmasq-full could not be downloaded'; exit 1; }
FULL="$(ls "$PKG"/dnsmasq-full-*.apk 2>/dev/null | head -1)"
ORIG="$(ls "$PKG"/dnsmasq-[0-9]*.apk 2>/dev/null | head -1)"
[ -n "$FULL" ] && [ -n "$ORIG" ] || { echo 'ERROR: downloaded packages are incomplete'; exit 1; }

apk del dnsmasq >/dev/null 2>&1 || { echo 'ERROR: dnsmasq could not be removed; nothing was changed'; exit 1; }
if ! apk add --no-network "$FULL" >"$BACK/install.log" 2>&1; then
 if ! apk add --no-network "$ORIG" >>"$BACK/install.log" 2>&1; then
  # Last resort: the binary and init script that were running a minute ago.
  [ ! -f "$BACK/dnsmasq.bin" ] || { cp -p "$BACK/dnsmasq.bin" /usr/sbin/dnsmasq; chmod 755 /usr/sbin/dnsmasq; }
  [ ! -f "$BACK/dnsmasq.init" ] || { cp -p "$BACK/dnsmasq.init" /etc/init.d/dnsmasq; chmod 755 /etc/init.d/dnsmasq; }
 fi
 restore_config
 /etc/init.d/dnsmasq enable >/dev/null 2>&1 || true
 /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
 echo "ERROR: dnsmasq-full install failed; the original DNS server was restored (log: $BACK/install.log)"
 exit 1
fi
restore_config
/etc/init.d/dnsmasq enable
/etc/init.d/dnsmasq restart
/usr/libexec/netpilot/bypass.sh apply
echo 'OK: DNS nftset engine ready; DHCP configuration retained'
