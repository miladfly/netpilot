#!/bin/sh
# Runs every NetPilot check that works without a router.
#
#   sh tests/run-all.sh
#
# Needs: busybox, shellcheck, ucode, nft, node, jq, python3, qemu-img, xmllint,
# and for the remote support test openssh-server, dropbear-bin and curl.
# The Xray test needs xray in PATH (or $XRAY) and is skipped without it.
# nft -c needs CAP_NET_ADMIN, so run as root (CI uses sudo).
set -u
cd "$(dirname "$0")/.."
FAIL=0
step() { printf '\n== %s\n' "$1"; }
bad() { echo "  FAIL $*"; FAIL=1; }

SHELLS="$(grep -rlE '^#!/bin/sh' src installer tools targets tests hub | grep -v '/mock/' | LC_ALL=C sort)
src/etc/profile.d/netpilot-setup.sh"

step 'shell syntax (busybox ash, as on OpenWrt)'
for f in $SHELLS; do busybox sh -n "$f" || bad "$f"; done
echo "  $(echo "$SHELLS" | wc -l) scripts"

step 'shellcheck (warnings and errors)'
# SC2086/SC2046: word splitting of uci lists is intended. SC1008: rc.common shebang.
# SC2034: loop counters that are only waited on. SC3043: 'local' exists in ash.
# SC2155/SC2140/SC1090/SC2044/SC2164: style only in this code base.
shellcheck -s sh -S warning -e SC2086,SC2046,SC1008,SC2034,SC3043,SC2015,SC2010,SC2154,SC2155,SC2140,SC1090,SC2044,SC2164 $SHELLS || FAIL=1

step 'ucode syntax'
for f in $(find src -name '*.uc' | LC_ALL=C sort); do
 ucode -c -o /tmp/np-check.ucb "$f" 2>&1 | sed "s|^|  $f: |" | grep . && FAIL=1
done
rm -f /tmp/np-check.ucb
echo '  done'

step 'JavaScript syntax'
for f in $(find src -name '*.js'); do node --check "$f" || bad "$f"; done
echo '  done'

step 'JSON files'
for f in $(find src -name '*.json'); do jq empty "$f" >/dev/null || bad "$f"; done
echo '  done'

step 'routing rules (apply-mode.sh against nft -c)'
sh tests/apply-mode.test.sh || FAIL=1

step 'setup module (validation, backup, restore)'
sh tests/setup-module.test.sh || FAIL=1

step 'LAN address in CIDR form (OpenWrt 25.12)'
sh tests/lan-cidr.test.sh || FAIL=1

step 'console setup language (VGA console is ASCII only)'
sh tests/console-setup.test.sh || FAIL=1

step 'OVA site preset (site-defaults.sh)'
sh tests/site-preset.test.sh || FAIL=1

step 'Xray links, subscription test and auto-best (real Xray)'
sh tests/xray.test.sh || FAIL=1

step 'support hub (Python syntax)'
python3 -m py_compile hub/netpilot-hub.py && echo '  done' || bad hub/netpilot-hub.py

step 'remote support end to end (sshd, dropbear tunnel, hub, router module)'
sh tests/support-hub.test.sh || FAIL=1

step 'release build'
sh tests/build.test.sh || FAIL=1

echo
[ "$FAIL" = 0 ] && echo 'ALL CHECKS PASSED' || echo 'SOME CHECKS FAILED'
exit "$FAIL"
