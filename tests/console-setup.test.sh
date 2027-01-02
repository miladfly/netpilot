#!/bin/sh
# netpilot-setup on the Linux text console: the VGA font has no Persian glyphs,
# so English mode must print ASCII only; Persian mode stays the default elsewhere.
#
#   sh tests/console-setup.test.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$HERE")"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
FAIL=0
export NP_MOCK="$W"
PATH="$HERE/mock/bin:$PATH"; export PATH
printf '{"network":{"lan":{".type":"interface","proto":"static","ipaddr":["192.168.1.1/24"]},"wan":{".type":"interface","proto":"dhcp","device":"eth1"}},"system":{"c":{".type":"system","hostname":"NetPilot"}}}' > "$W/uci.json"
SETUP="$REPO/src/usr/sbin/netpilot-setup"
nonascii() { LC_ALL=C grep -c '[^ -~]' "$1"; }

sh "$SETUP" --lang en --status > "$W/en.txt" 2>&1
[ "$(nonascii "$W/en.txt")" = 0 ] && echo '  ok   --lang en status is ASCII only' || { echo '  FAIL non-ASCII in English status:'; LC_ALL=C grep -n '[^ -~]' "$W/en.txt"; FAIL=1; }
grep -q 'LAN (local network): *192.168.1.1/255.255.255.0' "$W/en.txt" && echo '  ok   English status shows the LAN' || { echo '  FAIL English LAN line'; cat "$W/en.txt"; FAIL=1; }

printf '0\n' | sh "$SETUP" --lang en > "$W/menu.txt" 2>&1
[ "$(nonascii "$W/menu.txt")" = 0 ] && echo '  ok   --lang en menu is ASCII only' || { echo '  FAIL non-ASCII in English menu:'; LC_ALL=C grep -n '[^ -~]' "$W/menu.txt"; FAIL=1; }
grep -q 'Quick setup (all steps)' "$W/menu.txt" && echo '  ok   English menu' || { echo '  FAIL English menu missing'; FAIL=1; }

NETPILOT_LANG=fa sh "$SETUP" --status > "$W/fa.txt" 2>&1
grep -q 'شبکه داخلی' "$W/fa.txt" && echo '  ok   NETPILOT_LANG=fa is Persian' || { echo '  FAIL Persian status'; FAIL=1; }
TERM=xterm-256color sh "$SETUP" --status < /dev/null > "$W/auto.txt" 2>&1
grep -q 'شبکه داخلی' "$W/auto.txt" && echo '  ok   SSH-like terminal: Persian by default' || { echo '  FAIL default language'; FAIL=1; }
TERM=linux sh "$SETUP" --status < /dev/null > "$W/vga.txt" 2>&1
[ "$(nonascii "$W/vga.txt")" = 0 ] && grep -q 'LAN (local network)' "$W/vga.txt" && echo '  ok   TERM=linux (text console): English' || { echo '  FAIL TERM=linux should be English'; FAIL=1; }

printf 'L\n0\n' | TERM=xterm NETPILOT_LANG=fa sh "$SETUP" > "$W/switch.txt" 2>&1
grep -q 'Quick setup (all steps)' "$W/switch.txt" && echo '  ok   L switches to English' || { echo '  FAIL language switch'; FAIL=1; }

[ "$FAIL" = 0 ] && echo 'console-setup: all passed'
exit "$FAIL"
