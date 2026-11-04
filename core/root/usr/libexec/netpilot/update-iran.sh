#!/bin/sh
# Downloads and validates public IR IPv4 prefix data. No executable remote script is used.
set -eu
umask 077
DIR=/etc/netpilot
TMP="$(mktemp -d /tmp/np-iran.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
URL='https://raw.githubusercontent.com/farshidmousavii/iran-ip-ranges/main/dist/raw/ipv4.txt'
command -v curl >/dev/null 2>&1 || { echo 'ERROR: curl is missing'; exit 1; }
mkdir -p "$DIR"
curl --proto '=https' --tlsv1.2 --connect-timeout 12 --max-time 24 -fsSL "$URL" -o "$TMP/original" || { echo 'ERROR: cannot retrieve Iranian IP list'; exit 1; }
# Validate every nonempty row, not only the lines which happen to match a regex.
awk '
/^[[:space:]]*(#|$)/ { next }
{
 gsub(/\r/, "", $0);
 if ($0 !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\/[0-9]+$/) exit 2;
 split($0,a,"/"); split(a[1],o,".");
 if (a[2] < 0 || a[2] > 32) exit 2;
 for(i=1;i<=4;i++) if(o[i] < 0 || o[i] > 255) exit 2;
 print $0
}' "$TMP/original" > "$TMP/ir4" || { echo 'ERROR: invalid CIDR list'; exit 1; }
COUNT="$(wc -l < "$TMP/ir4" | tr -d ' ')"
[ "$COUNT" -ge 80 ] && [ "$COUNT" -le 50000 ] || { echo 'ERROR: abnormal number of CIDRs'; exit 1; }
# Make the local sing-box binary rule-set (v3 source format, compatible with 1.11+).
if command -v sing-box >/dev/null 2>&1; then
  {
    printf '{"version":3,"rules":[{"ip_cidr":['
    awk '{ printf "%s\"%s\"", (NR==1?"":","), $0 }' "$TMP/ir4"
    printf ']}]}\n'
  } > "$TMP/iran.json"
  sing-box rule-set compile --output "$TMP/iran.srs" "$TMP/iran.json" >/dev/null 2>&1 || { echo 'ERROR: sing-box rule-set compile failed'; exit 1; }
  [ -s "$TMP/iran.srs" ] || { echo 'ERROR: compiled rule-set is empty'; exit 1; }
  mv "$TMP/iran.srs" "$DIR/iran.srs"
fi
mv "$TMP/ir4" "$DIR/iran4.txt"
printf '%s\n' "$COUNT" > "$DIR/iran-count"
date -u '+%Y-%m-%d %H:%M UTC' > "$DIR/iran-updated"
# Apply current mode only if it is active; avoid restarting the network unnecessarily.
MODE="$(uci -q get netpilot.main.proxy_mode || echo off)"
if [ "$MODE" = wireguard ]; then
  /usr/libexec/netpilot/apply-mode.sh wireguard >/dev/null || true
elif [ "$MODE" = proxy ] && [ -s "$DIR/iran.srs" ]; then
  /usr/libexec/netpilot/apply-mode.sh proxy >/dev/null || true
fi
echo "OK: Iranian IPv4 prefixes updated ($COUNT ranges)"
