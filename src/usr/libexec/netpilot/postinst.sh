#!/bin/sh
# Shared post-install step for the tarball installer and for firmware images
# (OVF / Image Builder, where it runs from /etc/uci-defaults on first boot).
#
#   postinst.sh            installed on a running router: enable and start services
#   postinst.sh --image    first boot of a built image: enable only, nothing is started
#
# It never changes LAN/WAN addressing, DNS or VPN routing. Those stay under the
# user's control (setup wizard, panel).
set -eu
umask 077
MODE="${1:-}"

# Permissions: private state is root-only; scripts are root-only executables.
mkdir -p /etc/netpilot /etc/netpilot/profiles /etc/netpilot/imports/openvpn /etc/netpilot/subscriptions
chmod 700 /etc/netpilot /etc/netpilot/profiles /etc/netpilot/imports /etc/netpilot/imports/openvpn /etc/netpilot/subscriptions
[ ! -f /etc/config/netpilot ] || chmod 600 /etc/config/netpilot
chmod 700 /usr/libexec/netpilot/*.sh
chmod 644 /etc/hotplug.d/iface/96-netpilot 2>/dev/null || true
chmod 755 /etc/init.d/netpilot* /usr/sbin/netpilot-setup 2>/dev/null || true
[ ! -f /usr/bin/netpilot-awg ] || chmod 755 /usr/bin/netpilot-awg

# Options added after 0.13 get safe defaults without touching existing values.
uci -q get netpilot.main >/dev/null || uci set netpilot.main=settings
uci -q get netpilot.main.proxy_mode >/dev/null || uci set netpilot.main.proxy_mode=off
uci -q get netpilot.failover >/dev/null || { uci set netpilot.failover=failover; uci set netpilot.failover.enabled=0; }
uci -q get netpilot.autobest >/dev/null || { uci set netpilot.autobest=autobest; uci set netpilot.autobest.enabled=0; }
uci -q get netpilot.bypass >/dev/null || { uci set netpilot.bypass=bypass; uci set netpilot.bypass.enabled=0; }
if ! uci -q get netpilot.dns >/dev/null; then
 uci set netpilot.dns=dns
 uci set netpilot.dns.protect=1
 uci add_list netpilot.dns.server=1.1.1.1
 uci add_list netpilot.dns.server=9.9.9.9
fi
uci commit netpilot

# Profiles saved by 0.12 and older are imported into the profile store once.
ucode /usr/libexec/netpilot/migrate.uc >/dev/null 2>&1 || true
ucode /usr/libexec/netpilot/profiles.uc migrate >/dev/null 2>&1 || true

# Every service NetPilot relies on, including the ones 0.13 never enabled:
#  boot-guard     closes VPN-only routes before the network starts (fail-closed)
#  netpilot       re-applies the selected mode after boot
#  controller     health probes, route repair, accounting and support expiry
#  failover       profile failover worker (idle while failover is disabled)
#  autobest       picks the best subscription server on a schedule (idle while off)
#  support-guard  revokes timed remote support on every boot
SERVICES='netpilot-boot-guard netpilot netpilot-controller netpilot-failover netpilot-autobest netpilot-support-guard'
for extra in ${NP_TARGET_SERVICES:-}; do SERVICES="$SERVICES $extra"; done
for service in $SERVICES; do
 [ -x "/etc/init.d/$service" ] || continue
 "/etc/init.d/$service" enable
done

# Branded login only on the Bootstrap theme; the original is kept for restore.
if [ "$(uci -q get luci.main.mediaurlbase || echo /luci-static/bootstrap)" = /luci-static/bootstrap ]; then
 NO_RESTART=1 /usr/libexec/netpilot/enable-login.sh >/dev/null 2>&1 || true
fi

# A router that already has an admin password was set up by its owner; the
# console wizard then stays out of the way. Fresh images always offer it.
if [ "$MODE" != --image ] && ! grep -Eq '^root:(\*|!)?:' /etc/shadow 2>/dev/null; then
 [ -f /etc/netpilot/setup-done ] || date +%s > /etc/netpilot/setup-done
fi
chmod 644 /etc/profile.d/netpilot-setup.sh 2>/dev/null || true

if [ "$MODE" != --image ]; then
 for service in netpilot-controller netpilot-failover netpilot-autobest ${NP_TARGET_SERVICES:-}; do
  [ -x "/etc/init.d/$service" ] || continue
  "/etc/init.d/$service" restart >/dev/null 2>&1 || true
 done
fi
echo 'OK: NetPilot services enabled'
