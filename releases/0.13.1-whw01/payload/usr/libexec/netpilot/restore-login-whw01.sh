#!/bin/sh
set -eu
cp -p /etc/netpilot-whw01-backup/files/usr/share/ucode/luci/template/themes/bootstrap/sysauth.ut /usr/share/ucode/luci/template/themes/bootstrap/sysauth.ut
/etc/init.d/uhttpd restart
echo 'Original login restored'