#!/bin/sh
# Launched by procd so SSH disconnect does not kill the rollback watchdog.
sleep 300
[ -f /etc/netpilot/lan-migration/pending ] || exit 0
NP_GUARD=1 /usr/libexec/netpilot/set-lan-ip.sh rollback >> /tmp/netpilot-lan-rollback.log 2>&1
