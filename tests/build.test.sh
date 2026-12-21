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
for target in whw01 x86-64; do
 T="dist/netpilot-$VERSION-$target.tar.gz"
 [ -f "$T" ] || { bad "$target: tarball missing"; continue; }
 (cd dist && sha256sum -c "netpilot-$VERSION-$target.tar.gz.sha256" >/dev/null) && ok "$target: tarball checksum" || bad "$target: tarball checksum"
 rm -rf "$W/x"; mkdir -p "$W/x"; tar -xzf "$T" -C "$W/x"
 P="$W/x/netpilot-$VERSION-$target"
 (cd "$P" && sha256sum -c SHA256SUMS >/dev/null 2>&1) && ok "$target: SHA256SUMS verifies" || bad "$target: SHA256SUMS"
 [ "$(wc -l < "$P/manifest.txt")" = "$(cd "$P/payload" && find . -type f | wc -l)" ] && ok "$target: manifest lists every payload file" || bad "$target: manifest mismatch"
 for f in usr/share/rpcd/ucode/netpilot_setup.uc usr/sbin/netpilot-setup usr/libexec/netpilot/dns-guard.sh etc/profile.d/netpilot-setup.sh usr/share/netpilot/VERSION www/luci-static/resources/netpilot/v014.css www/luci-static/resources/netpilot/theme.css; do
  grep -qx "$f" "$P/manifest.txt" || bad "$target: $f missing"
 done
 [ "$(cat "$P/payload/usr/share/netpilot/TARGET")" = "$target" ] && ok "$target: target marker" || bad "$target: target marker"
 if [ "$target" = whw01 ]; then grep -q whw01-led "$P/manifest.txt" && ok 'whw01: LED service included' || bad 'whw01: LED service missing'
 else grep -q whw01 "$P/manifest.txt" && bad 'x86-64: WHW01 files leaked in' || ok 'x86-64: no WHW01 files'; fi
 if grep -rlE 'BEGIN (OPENSSH|RSA|EC) PRIVATE KEY|PrivateKey *= *[A-Za-z0-9+/]{43}=' "$P/payload" >/dev/null; then bad "$target: private key material in payload"; else ok "$target: no key material"; fi
done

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
