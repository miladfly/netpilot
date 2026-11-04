from pathlib import Path
import json, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
for p in root.rglob('*.json'):
    json.loads(p.read_text())
assert (root/'install-vmware.sh').exists()
assert (root/'install-router.sh').exists()
assert (root/'overlay/root/usr/share/rpcd/ucode/netpilot_next.uc').exists()
for p in root.rglob('*.sh'):
    subprocess.run(['busybox','ash','-n',str(p)],check=True)
for p in root.rglob('*.js'):
    subprocess.run(['node','--check',str(p)],check=True)
for p in root.rglob('*.uc'):
    subprocess.run(['node','--check'],input=p.read_text(),text=True,check=True)
# Identical ACL set should grant only authenticated users declared menu functionality.
acl=json.loads((root/'overlay/root/usr/share/rpcd/acl.d/luci-app-netpilot.json').read_text())['luci-app-netpilot']
assert 'netpilot_next' in acl['read']['ubus']
assert 'openvpn_import' in acl['write']['ubus']['netpilot_next']
# no automatic WAN-opening route change in installer
installer=(root/'install.sh').read_text()
assert 'uci set network.' not in installer
assert 'firewall restart' not in installer
assert 'cp -R overlay/root/.' in installer
print('PASS: JS/ucode JS-like syntax, BusyBox shell, JSON, installer checks')
