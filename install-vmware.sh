#!/bin/sh
set -eu
. /etc/openwrt_release
[ "${DISTRIB_TARGET:-}" = 'x86/64' ] || { echo 'Not an x86-64 OpenWrt image' >&2; exit 2; }
exec sh "$(dirname "$0")/install.sh" --keep-lan-ip
