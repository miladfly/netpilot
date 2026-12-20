#!/bin/sh
set -eu
umask 077
CC="${1:-}"
case "$CC" in ru|tr|ae|sa|af|iq|qa) :;; *) exit 1;; esac
exec 6>/var/lock/netpilot-country.lock
flock -n 6 || { echo 'ERROR: another country download is running';exit 1; }
TMP="$(mktemp /tmp/netpilot-country.XXXXXX)"
trap 'rm -f "$TMP"' EXIT
curl --proto '=https' --tlsv1.2 -fsSL --connect-timeout 10 --max-time 35 --max-filesize 4000000 "https://www.ipdeny.com/ipblocks/data/countries/$CC.zone" -o "$TMP"
ucode /usr/libexec/netpilot/bypass.uc country "$CC" "$TMP"
echo 'OK: country IPv4 prefixes downloaded and validated'
