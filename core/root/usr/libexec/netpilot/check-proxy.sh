#!/bin/sh
set -eu
DIR=/etc/netpilot
CFG="$DIR/sing-box.json.tmp"
[ -s "$CFG" ] || { echo 'ERROR: missing draft config'; exit 1; }
command -v sing-box >/dev/null 2>&1 || { echo 'ERROR: install sing-box first'; exit 1; }
[ -s "$DIR/iran.srs" ] || { echo 'ERROR: update Iranian IP list first'; exit 1; }
sing-box check -c "$CFG" >/dev/null 2>&1 || { echo 'ERROR: sing-box rejected the profile; check protocol and TLS options'; exit 1; }
chmod 600 "$CFG"
mv "$CFG" "$DIR/sing-box.json"
echo 'OK: VPN profile saved and validated'
