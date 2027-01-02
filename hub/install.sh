#!/bin/sh
# Install the NetPilot support hub on a Debian or Ubuntu server.
#
#   sudo sh install.sh --domain support.example.com [--ssh-port 22] [--proxy-port 8443]
#
# What it does (and nothing else):
#  * creates the system user 'npsupport' (no password, no shell)
#  * copies netpilot-hub.py to /usr/local/lib/netpilot-hub and writes
#    /etc/netpilot-hub/config.json with a random enrol token (kept if present)
#  * adds /etc/ssh/sshd_config.d/netpilot-hub.conf: that user may only publish
#    one remote port per router key, no shell, no other forwarding
#  * installs and starts the systemd unit netpilot-hub.service
# TLS is left to Caddy (see Caddyfile.example) or to tls_cert/tls_key in the config.
set -eu
DOMAIN=""; SSH_PORT=22; PROXY_PORT=8443
while [ $# -gt 0 ]; do
 case "$1" in
  --domain) DOMAIN="$2"; shift 2;;
  --ssh-port) SSH_PORT="$2"; shift 2;;
  --proxy-port) PROXY_PORT="$2"; shift 2;;
  *) echo "unknown option: $1" >&2; exit 2;;
 esac
done
[ "$(id -u)" = 0 ] || { echo 'run as root' >&2; exit 1; }
[ -n "$DOMAIN" ] || { echo 'usage: install.sh --domain support.example.com' >&2; exit 2; }
HERE="$(cd "$(dirname "$0")" && pwd)"
command -v python3 >/dev/null || { echo 'python3 is required (apt install python3)' >&2; exit 1; }
command -v sshd >/dev/null || [ -x /usr/sbin/sshd ] || { echo 'OpenSSH server is required (apt install openssh-server)' >&2; exit 1; }

DATA=/var/lib/netpilot-hub
CONF=/etc/netpilot-hub/config.json
if ! id npsupport >/dev/null 2>&1; then
 useradd --system --home-dir "$DATA" --create-home --shell /usr/sbin/nologin npsupport
fi
# A locked account ('!') is refused by sshd even with a valid key; '*' only disables passwords.
usermod -p '*' npsupport
install -d -m 700 -o npsupport -g npsupport "$DATA"
install -d -m 755 /usr/local/lib/netpilot-hub /etc/netpilot-hub
install -m 755 "$HERE/netpilot-hub.py" /usr/local/lib/netpilot-hub/netpilot-hub.py
cat > /usr/local/bin/netpilot-hub <<'EOF'
#!/bin/sh
# Run hub commands as the service user so its files keep the right owner.
if [ "$(id -u)" = 0 ]; then exec runuser -u npsupport -- /usr/bin/python3 /usr/local/lib/netpilot-hub/netpilot-hub.py "$@"; fi
exec /usr/bin/python3 /usr/local/lib/netpilot-hub/netpilot-hub.py "$@"
EOF
chmod 755 /usr/local/bin/netpilot-hub
if [ ! -f "$CONF" ]; then
 python3 /usr/local/lib/netpilot-hub/netpilot-hub.py --config "$CONF" init --domain "$DOMAIN" --ssh-port "$SSH_PORT" --proxy-port "$PROXY_PORT" >/dev/null
fi
chown root:npsupport "$CONF"; chmod 640 "$CONF"
touch "$DATA/authorized_keys"; chown npsupport:npsupport "$DATA/authorized_keys"; chmod 600 "$DATA/authorized_keys"

cat > /etc/ssh/sshd_config.d/netpilot-hub.conf <<EOF
# NetPilot support hub: routers publish their panel on one hub-local port each.
Match User npsupport
	AuthorizedKeysFile $DATA/authorized_keys
	PasswordAuthentication no
	KbdInteractiveAuthentication no
	AllowTcpForwarding remote
	GatewayPorts no
	PermitTTY no
	X11Forwarding no
	AllowAgentForwarding no
	AllowStreamLocalForwarding no
	PermitTunnel no
	ForceCommand /bin/false
	ClientAliveInterval 30
	ClientAliveCountMax 3
EOF
grep -qs '^Include /etc/ssh/sshd_config.d/\*.conf' /etc/ssh/sshd_config || {
 echo 'warning: /etc/ssh/sshd_config does not include sshd_config.d; add the block above to its end.' >&2; }
sshd -t
systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true

cat > /etc/systemd/system/netpilot-hub.service <<'EOF'
[Unit]
Description=NetPilot support hub
After=network-online.target
Wants=network-online.target

[Service]
User=npsupport
Group=npsupport
ExecStart=/usr/bin/python3 /usr/local/lib/netpilot-hub/netpilot-hub.py --config /etc/netpilot-hub/config.json serve
Restart=always
RestartSec=3
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ReadWritePaths=/var/lib/netpilot-hub
ProtectKernelTunables=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now netpilot-hub.service
systemctl restart netpilot-hub.service

echo
echo "NetPilot hub installed."
echo "  1. Add a staff account:   sudo netpilot-hub adduser NAME"
echo "  2. Put TLS in front (Caddy): see Caddyfile.example; open ports 443, $PROXY_PORT and $SSH_PORT"
echo "  3. Enrol token for routers (keep it private):"
echo "       $(python3 /usr/local/lib/netpilot-hub/netpilot-hub.py --config "$CONF" token)"
echo "     In each router: Remote support -> Support server -> https://$DOMAIN and this token."
