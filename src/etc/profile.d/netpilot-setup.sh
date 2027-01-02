# shellcheck shell=sh
# Opens the NetPilot console menu on every local console login (VMware screen,
# monitor, serial), so the LAN/WAN addresses can be fixed there in an emergency.
# Not over SSH. Option 0 leaves the menu for the normal shell.
if [ -z "${SSH_CONNECTION:-}" ] && [ "$(id -u)" = 0 ] && [ -t 0 ] && [ -x /usr/sbin/netpilot-setup ] && [ -z "${NETPILOT_NO_MENU:-}" ]; then
 echo
 if [ ! -f /etc/netpilot/setup-done ]; then
  echo 'NetPilot: this device has not been set up yet. Starting the console setup...'
 else
  echo 'NetPilot console menu (0 = exit to the shell; run it again with: netpilot-setup)'
 fi
 /usr/sbin/netpilot-setup
fi
