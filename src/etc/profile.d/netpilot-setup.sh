# shellcheck shell=sh
# Offers the NetPilot console setup on the first local console login.
if [ -z "${SSH_CONNECTION:-}" ] && [ ! -f /etc/netpilot/setup-done ] && [ "$(id -u)" = 0 ] && [ -t 0 ] && [ -x /usr/sbin/netpilot-setup ]; then
 echo
 echo 'NetPilot: this device has not been set up yet. Starting the console setup...'
 echo '(It can be run again any time with: netpilot-setup)'
 /usr/sbin/netpilot-setup
fi
