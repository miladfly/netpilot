#!/bin/sh
# Downloads and validates public IR IPv4 prefix data. No executable remote script is used.
set -u
umask 077
DIR=/etc/netpilot
TMP="$(mktemp -d /tmp/np-iran.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
# The source can be changed with: uci set netpilot.main.iran_url='https://...'
URL="$(uci -q get netpilot.main.iran_url || echo 'https://raw.githubusercontent.com/farshidmousavii/iran-ip-ranges/main/dist/raw/ipv4.txt')"
case "$URL" in https://*) :;; *) echo 'ERROR: list URL must use HTTPS'; exit 1;; esac
command -v curl >/dev/null 2>&1 || { echo 'ERROR: curl is missing'; exit 1; }
mkdir -p "$DIR" || exit 1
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
 # Every listed range is sent around the VPN. A short prefix such as 0.0.0.0/1
 # would silently disable the VPN for half the internet, so anything wider
 # than /8 is refused, and so are private, loopback and multicast ranges.
 if (a[2] < 8) exit 3;
 if (o[1] == 0 || o[1] == 10 || o[1] == 127 || o[1] >= 224) exit 3;
 if ((o[1] == 172 && o[2] >= 16 && o[2] <= 31) || (o[1] == 192 && o[2] == 168) || (o[1] == 169 && o[2] == 254)) exit 3;
 n = 1; for (k = a[2]; k < 32; k++) n *= 2; total += n;
 print $0
}
END { if (total > MAX) exit 4 }' MAX="${NP_IRAN_MAX_ADDRESSES:-67108864}" "$TMP/original" > "$TMP/ir4"
RC=$?
case "$RC" in
 0) :;;
 3) echo 'ERROR: list contains a range that is too wide or not public; refused'; exit 1;;
 4) echo 'ERROR: list covers far more addresses than Iran has; refused'; exit 1;;
 *) echo 'ERROR: invalid CIDR list'; exit 1;;
esac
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
  mv "$TMP/iran.srs" "$DIR/iran.srs" || { echo "ERROR: cannot write rule-set"; exit 1; }
fi
mv "$TMP/ir4" "$DIR/iran4.txt" || { echo "ERROR: cannot write list"; exit 1; }
printf '%s\n' "$COUNT" > "$DIR/iran-count"
date -u '+%Y-%m-%d %H:%M UTC' > "$DIR/iran-updated"
# Apply current mode only if it is active; avoid restarting the network unnecessarily.
MODE="$(uci -q get netpilot.main.proxy_mode || echo off)"
case "$MODE" in off) :;; *) /usr/libexec/netpilot/apply-mode.sh "$MODE" >/dev/null || { echo 'ERROR: list downloaded but routing refresh failed';exit 1; };; esac
echo "OK: Iranian IPv4 prefixes updated ($COUNT ranges)"
