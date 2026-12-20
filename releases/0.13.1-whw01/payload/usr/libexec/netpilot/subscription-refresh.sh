#!/bin/sh
set -eu
umask 077
exec 6>/var/lock/netpilot-subscription.lock
flock -x 6
ucode /usr/libexec/netpilot/subscriptions.uc refresh "$1" >/dev/null 2>&1
