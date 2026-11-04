#!/bin/sh
set -eu
BACK=/etc/netpilot/backup-v0.9
[ -d "$BACK/files" ] && [ -f "$BACK/meta/created" ] || { echo 'Backup not found' >&2; exit 1; }
# Restore old paths, delete only new files created by the installer.
# If NetPilot service was introduced by this installer, disable it before files are removed.
if [ "$(cat "$BACK/meta/old-init" 2>/dev/null)" = no ] && [ -x /etc/init.d/netpilot ]; then
  /etc/init.d/netpilot disable 2>/dev/null || true
fi
if [ -d "$BACK/files" ]; then cp -R "$BACK/files/." /; fi
while IFS= read -r file; do
  case "$file" in /etc/*|/usr/*|/www/*) [ ! -f "$BACK/files$file" ] && rm -f "$file" ;; esac
done < "$BACK/meta/created"
# Restore crontab as it was before the installation.
if [ -f "$BACK/meta/crontab" ]; then
    cp -p "$BACK/meta/crontab" /etc/crontabs/root
else
    [ ! -f /etc/crontabs/root ] || sed -i '/# NetPilot Iran update$/d' /etc/crontabs/root
fi
/etc/init.d/cron restart 2>/dev/null || true
# Do not remove user-created OpenVPN configs nor persistent UCI settings.
/etc/init.d/rpcd restart
/etc/init.d/uhttpd restart
rm -f /tmp/luci-indexcache /tmp/luci-modulecache/* 2>/dev/null || true
echo 'Previous NetPilot files restored. Network settings unchanged.'
