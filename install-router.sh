#!/bin/sh
set -eu
. /etc/openwrt_release
[ "${DISTRIB_TARGET:-}" != 'x86/64' ] || { echo 'Use install-vmware.sh on x86-64.' >&2; exit 2; }
sh "$(dirname "$0")/core/root/usr/libexec/netpilot/device-info.sh" check || exit 2
exec sh "$(dirname "$0")/install.sh" --keep-lan-ip
