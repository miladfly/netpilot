#!/bin/sh
# Builds the release tarballs and the OVF packaging from a dummy disk, then
# checks their contents: checksums, manifest, required files, nothing secret.
set -u
cd "$(dirname "$0")/.."
FAIL=0
ok() { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; FAIL=1; }
W="$(mktemp -d)"; trap 'rm -rf "$W" dist' EXIT
VERSION="$(cat VERSION)"

sh tools/build-release.sh >/dev/null || { bad 'build-release.sh failed'; exit 1; }
for target in whw01 x86-64 mx2000; do
 T="dist/netpilot-$VERSION-$target.tar.gz"
 [ -f "$T" ] || { bad "$target: tarball missing"; continue; }
 (cd dist && sha256sum -c "netpilot-$VERSION-$target.tar.gz.sha256" >/dev/null) && ok "$target: tarball checksum" || bad "$target: tarball checksum"
 rm -rf "$W/x"; mkdir -p "$W/x"; tar -xzf "$T" -C "$W/x"
 P="$W/x/netpilot-$VERSION-$target"
 (cd "$P" && sha256sum -c SHA256SUMS >/dev/null 2>&1) && ok "$target: SHA256SUMS verifies" || bad "$target: SHA256SUMS"
 [ "$(wc -l < "$P/manifest.txt")" = "$(cd "$P/payload" && find . -type f | wc -l)" ] && ok "$target: manifest lists every payload file" || bad "$target: manifest mismatch"
 for f in usr/share/rpcd/ucode/netpilot_setup.uc usr/sbin/netpilot-setup usr/libexec/netpilot/dns-guard.sh etc/profile.d/netpilot-setup.sh usr/share/netpilot/VERSION www/luci-static/resources/netpilot/v014.css www/luci-static/resources/netpilot/theme.css usr/libexec/netpilot/support-hub.uc etc/init.d/netpilot-support-tunnel lib/upgrade/keep.d/netpilot-support; do
  grep -qx "$f" "$P/manifest.txt" || bad "$target: $f missing"
 done
 [ "$(cat "$P/payload/usr/share/netpilot/TARGET")" = "$target" ] && ok "$target: target marker" || bad "$target: target marker"
 if [ "$target" = whw01 ]; then grep -q whw01-led "$P/manifest.txt" && ok 'whw01: LED service included' || bad 'whw01: LED service missing'
 else grep -q whw01 "$P/manifest.txt" && bad "$target: WHW01 files leaked in" || ok "$target: no WHW01 files"; fi
 if grep -rlE 'BEGIN (OPENSSH|RSA|EC) PRIVATE KEY|PrivateKey *= *[A-Za-z0-9+/]{43}=' "$P/payload" >/dev/null; then bad "$target: private key material in payload"; else ok "$target: no key material"; fi
done

H="dist/netpilot-hub-$VERSION.tar.gz"
if [ -f "$H" ]; then
 tar -tzf "$H" | grep -q "netpilot-hub-$VERSION/netpilot-hub.py" && tar -tzf "$H" | grep -q 'install.sh' && ok 'support hub package' || bad 'support hub package contents'
else bad 'support hub package missing'; fi
grep -q 'support-hub.json' dist/*/manifest.txt 2>/dev/null && bad 'hub token in a default build' || ok 'default build carries no hub token'
SUPPORT_HUB_URL=https://support.example.com SUPPORT_HUB_TOKEN=abcdefghijklmnopqrstuvwxyz012345 sh tools/build-release.sh x86-64 >/dev/null || bad 'build with a support hub preset failed'
tar -xzOf "dist/netpilot-$VERSION-x86-64.tar.gz" "netpilot-$VERSION-x86-64/payload/usr/share/netpilot/support-hub.json" 2>/dev/null | grep -q '"url": "https://support.example.com"' && ok 'hub preset built in on request' || bad 'hub preset missing'
SUPPORT_HUB_URL='http://x;reboot' SUPPORT_HUB_TOKEN=abcdefghijklmnopqrstuvwxyz012345 sh tools/build-release.sh x86-64 >/dev/null 2>&1 && bad 'bad hub URL accepted' || ok 'bad hub URL refused'

dd if=/dev/zero of="$W/disk.img" bs=1M count=8 status=none
sh tools/ovf/build-ovf.sh --image "$W/disk.img" >/dev/null || bad 'build-ovf.sh failed'
O="dist/netpilot-$VERSION-vmware"
if [ -f "$O.ova" ]; then
 [ "$(tar -tf "$O.ova" | head -1)" = "netpilot-$VERSION-vmware.ovf" ] && ok 'OVA starts with the descriptor' || bad 'OVA member order'
 xmllint --noout "$O/netpilot-$VERSION-vmware.ovf" && ok 'OVF is well-formed XML' || bad 'OVF XML'
 grep -q '@[A-Z_]*@' "$O/netpilot-$VERSION-vmware.ovf" && bad 'OVF has unfilled placeholders' || ok 'OVF placeholders filled'
 (cd "$O" && sed 's/^SHA256(\(.*\))= \(.*\)/\2  \1/' "netpilot-$VERSION-vmware.mf" | sha256sum -c - >/dev/null) && ok 'OVF manifest verifies' || bad 'OVF manifest'
 qemu-img info "$O/netpilot-$VERSION-vmware-disk1.vmdk" | grep -q 'file format: vmdk' && ok 'disk is VMDK' || bad 'disk format'
else
 bad 'OVA not produced'
fi
[ "$FAIL" = 0 ] && echo 'build: all passed' || echo 'build: FAILURES'
exit "$FAIL"
