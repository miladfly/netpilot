#!/bin/sh
# NetPilot installer for OpenWrt 25.12.x. Runs from an extracted release tarball:
#
#   sh install.sh --check          verify only, change nothing
#   sh install.sh                  install, or upgrade an existing NetPilot
#   sh install.sh --install-deps   also install missing OpenWrt packages with apk
#
# Every file that gets overwritten, plus the network, firewall, dhcp, wireless
# and netpilot configs, is saved first. A failure part-way rolls back automatically.
set -eu
umask 077
cd "$(dirname "$0")"

CHECK=0; DEPS=0
for arg in "$@"; do
 case "$arg" in
  --check) CHECK=1;;
  --install-deps) DEPS=1;;
  *) echo "Usage: sh install.sh [--check] [--install-deps]" >&2; exit 2;;
 esac
done

die() { echo "ERROR: $*" >&2; exit 1; }
say() { echo "NetPilot: $*"; }

[ "$(id -u)" = 0 ] || die 'run as root'
[ -r /etc/openwrt_release ] || die 'OpenWrt is required'
for f in VERSION target.conf manifest.txt SHA256SUMS rollback.sh; do [ -f "$f" ] || die "release file missing: $f"; done
VERSION="$(cat VERSION)"
. ./target.conf
. /etc/openwrt_release

# 1. Device and firmware.
BOARD="$(cat /tmp/sysinfo/board_name 2>/dev/null || echo unknown)"
case "${DISTRIB_RELEASE:-}" in 25.12.*) :;; *) die "OpenWrt 25.12.x required, found ${DISTRIB_RELEASE:-unknown}";; esac
[ "${DISTRIB_TARGET:-}" = "$TARGET_DISTRIB" ] || die "this package is for $TARGET_TITLE ($TARGET_DISTRIB), device is ${DISTRIB_TARGET:-unknown}"
if [ "$TARGET_BOARDS" != '*' ]; then
 ok=0; for b in $TARGET_BOARDS; do [ "$BOARD" = "$b" ] && ok=1; done
 [ "$ok" = 1 ] || die "board $BOARD is not supported by the $TARGET_NAME package"
fi
say "device $BOARD, OpenWrt $DISTRIB_RELEASE, package $VERSION for $TARGET_TITLE"

# 2. Package integrity and syntax, before anything is touched.
sha256sum -c SHA256SUMS >/dev/null 2>&1 || { sha256sum -c SHA256SUMS 2>&1 | grep -v ': OK$' >&2; die 'checksum mismatch; download the release again'; }
while IFS= read -r path; do
 case "$path" in ''|/*|*..*) die "unsafe manifest entry: $path";; esac
 [ -f "payload/$path" ] || die "manifest file missing: $path"
done < manifest.txt
for path in $(grep -E '\.sh$|^etc/init\.d/|^usr/sbin/netpilot-setup$' manifest.txt); do sh -n "payload/$path" || die "shell syntax: $path"; done

# 3. Dependencies.
MISSING=''
for pair in ucode:ucode ubus:ubus nft:nftables ip:ip-full flock:flock curl:curl jsonfilter:jsonfilter; do
 command -v "${pair%%:*}" >/dev/null 2>&1 || MISSING="$MISSING ${pair#*:}"
done
[ -e /usr/lib/rpcd/ucode.so ] || MISSING="$MISSING rpcd-mod-ucode"
[ -d /www/luci-static/resources ] || MISSING="$MISSING luci"
if [ -n "$MISSING" ]; then
 if [ "$DEPS" = 1 ] && [ "$CHECK" = 0 ]; then
  say "installing:$MISSING"
  apk update && apk add $MISSING ca-bundle || die 'package installation failed'
 else
  die "missing packages:$MISSING (run: apk update && apk add$MISSING ca-bundle, or use --install-deps)"
 fi
fi
for path in $(grep '\.uc$' manifest.txt); do ucode -c -o /tmp/np-syntax.ucb "payload/$path" >/dev/null 2>&1 || { rm -f /tmp/np-syntax.ucb; die "ucode syntax: $path"; }; done
rm -f /tmp/np-syntax.ucb
command -v wg >/dev/null 2>&1 || say 'note: wireguard-tools is not installed; WireGuard profiles stay unavailable until it is'

# 4. Space: payload size plus backup plus a working reserve.
NEED_KB=$(( $(du -sk payload | awk '{print $1}') * 2 + 4096 ))
FREE_KB="$(df -k /overlay 2>/dev/null | awk 'END{print $4}')"
[ -n "$FREE_KB" ] || FREE_KB="$(df -k / | awk 'END{print $4}')"
[ "$FREE_KB" -ge "$NEED_KB" ] || die "not enough space: ${FREE_KB} KiB free, ${NEED_KB} KiB needed"

UPGRADE=0
if [ -f /etc/config/netpilot ] || [ -f /usr/share/rpcd/ucode/netpilot.uc ]; then UPGRADE=1; fi
OLD="$(cat /usr/share/netpilot/VERSION 2>/dev/null || echo 'older than 0.14')"
if [ "$CHECK" = 1 ]; then
 [ "$UPGRADE" = 1 ] && say "check passed: would upgrade NetPilot $OLD to $VERSION" || say "check passed: would install NetPilot $VERSION"
 say 'nothing was changed'
 exit 0
fi

# 5. Snapshot.
STAMP="$(date +%Y%m%d-%H%M%S)"
BACK="/etc/netpilot-backup/$VERSION-$STAMP"
mkdir -p /etc/netpilot-backup
chmod 700 /etc/netpilot-backup
mkdir -m 700 "$BACK" "$BACK/files" "$BACK/config"
cp manifest.txt VERSION target.conf "$BACK/"
cp rollback.sh "$BACK/rollback.sh"
chmod 700 "$BACK/rollback.sh"
echo "$UPGRADE" > "$BACK/upgrade"
echo "$OLD" > "$BACK/previous-version"
while IFS= read -r path; do
 if [ -e "/$path" ]; then mkdir -p "$BACK/files/$(dirname "$path")"; cp -p "/$path" "$BACK/files/$path"; fi
done < manifest.txt
for name in network firewall dhcp wireless netpilot; do [ ! -f "/etc/config/$name" ] || cp -p "/etc/config/$name" "$BACK/config/$name"; done
: > "$BACK/enabled-services"
for service in /etc/init.d/netpilot*; do
 [ -x "$service" ] || continue
 if "$service" enabled; then basename "$service" >> "$BACK/enabled-services"; fi
done
# Files that 0.13.1 shipped and this version replaces; saved so rollback can return them.
OBSOLETE='usr/libexec/netpilot/restore-login-whw01.sh www/luci-static/resources/view/netpilot/console-v013.js www/luci-static/resources/view/netpilot/dashboard.js www/luci-static/resources/netpilot/ui.css usr/share/rpcd/acl.d/luci-app-netpilot-next.json usr/share/rpcd/acl.d/luci-app-netpilot-plus.json'
: > "$BACK/obsolete"
for path in $OBSOLETE; do
 [ -e "/$path" ] || continue
 mkdir -p "$BACK/files/$(dirname "$path")"; cp -p "/$path" "$BACK/files/$path"; echo "$path" >> "$BACK/obsolete"
done
touch "$BACK/snapshot-ready"
ln -sfn "$BACK" /etc/netpilot-backup/latest
trap 'rc=$?; if [ "$rc" != 0 ]; then echo "NetPilot: installation failed, rolling back" >&2; sh "$BACK/rollback.sh" --install-failure "$BACK" || true; fi' 0
trap 'exit 1' 1 2 15

# 6. Copy. User data (config, lists, profiles) is never overwritten on upgrade.
umask 022
while IFS= read -r path; do
 if [ "$UPGRADE" = 1 ]; then
  case "$path" in etc/config/netpilot|etc/netpilot/*) [ ! -e "/$path" ] || continue;; esac
 fi
 mkdir -p "$(dirname "/$path")"
 cp "payload/$path" "/$path.np-new"
 case "$path" in usr/share/netpilot/support-hub.json) chmod 600 "/$path.np-new";; *) chmod 644 "/$path.np-new";; esac
 mv -f "/$path.np-new" "/$path"
done < manifest.txt
for path in $OBSOLETE; do rm -f "/$path"; done
umask 077
NP_TARGET_SERVICES="$TARGET_SERVICES" sh /usr/libexec/netpilot/postinst.sh

# 7. Activate and verify the RPC layer.
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null || true
/etc/init.d/rpcd restart
sleep 2
for probe in 'netpilot status' 'netpilot_plus monitor' 'netpilot_control state' 'netpilot_setup state'; do
 set -- $probe
 ubus call "$1" "$2" >/dev/null || die "RPC check failed: $probe"
done
/etc/init.d/uhttpd restart
touch "$BACK/complete"
trap - 0 1 2 15
LAN="$(uci -q get network.lan.ipaddr || echo 192.168.1.1)"
say "NetPilot $VERSION installed. LAN, WAN, DNS and VPN routing were not changed."
say "open http://$LAN/cgi-bin/luci/admin/netpilot and sign in again to refresh permissions"
say "rollback: sh $BACK/rollback.sh"
