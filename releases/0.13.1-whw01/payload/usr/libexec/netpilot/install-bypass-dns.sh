#!/bin/sh
# Use the signed official repository index; never allow untrusted APKs.
set -eu
umask 077
exec 9>/var/lock/netpilot-install.lock
flock -n 9 || { echo 'ERROR: another install is running';exit 1; }
case "$(uname -m)" in x86_64) ARCH=amd64;;armv7*) ARCH=armv7;;*) echo 'ERROR: unsupported architecture';exit 1;;esac
DIR="/usr/share/netpilot/packages/$ARCH"
[ -f "$DIR/packages.adb" ] || { echo 'ERROR: signed offline DNS packages are missing; install the full 0.12 update';exit 1; }
if dnsmasq --version | head -2 | grep -Eq '(^| )nftset( |$)';then echo 'OK: DNS nftset support already available';exit 0;fi
BACK=/etc/netpilot/dns-engine-backup
mkdir -p "$BACK"
cp -p /etc/config/dhcp "$BACK/dhcp"
[ ! -f /etc/dnsmasq.conf ] || cp -p /etc/dnsmasq.conf "$BACK/dnsmasq.conf"
printf '%s\n%s\n' "$DIR/packages.adb" "$DIR/kmods/packages.adb" >"$BACK/repositories"
apk verify "$DIR/packages.adb" "$DIR/kmods/packages.adb"
# Simulate the transaction first. Existing dependencies must already be installed
# or available in this signed offline package directory.
apk --no-network --repositories-file "$BACK/repositories" add --simulate dnsmasq-full >"$BACK/simulate.log" 2>&1 || { cat "$BACK/simulate.log";exit 1; }
apk del dnsmasq
if ! apk --no-network --repositories-file "$BACK/repositories" add dnsmasq-full;then
 apk --no-network --repositories-file "$BACK/repositories" add dnsmasq || true
 cp -p "$BACK/dhcp" /etc/config/dhcp
 [ ! -f "$BACK/dnsmasq.conf" ] || cp -p "$BACK/dnsmasq.conf" /etc/dnsmasq.conf
 /etc/init.d/dnsmasq restart || true
 echo 'ERROR: DNS engine install failed; original configuration restored';exit 1
fi
cp -p "$BACK/dhcp" /etc/config/dhcp
[ ! -f "$BACK/dnsmasq.conf" ] || cp -p "$BACK/dnsmasq.conf" /etc/dnsmasq.conf
/etc/init.d/dnsmasq enable
/etc/init.d/dnsmasq restart
/usr/libexec/netpilot/bypass.sh apply
printf 'OK: DNS nftset engine ready; DHCP configuration retained\n'
