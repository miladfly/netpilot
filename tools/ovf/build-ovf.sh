#!/bin/sh
# Build a VMware-ready NetPilot appliance (OVA, plus OVF + VMDK + manifest).
#
#   tools/ovf/build-ovf.sh                       full build with the OpenWrt Image Builder
#   tools/ovf/build-ovf.sh --image disk.img.gz   package an image built elsewhere
#   tools/ovf/build-ovf.sh --site site.conf      preset LAN/WAN/routes (tools/ovf/site.conf.example);
#                                                the console setup then does not start by itself
#
# Environment:
#   OPENWRT_VERSION  OpenWrt release for the Image Builder (default below)
#   OPENWRT_MIRROR   default https://downloads.openwrt.org
#   VM_MEMORY_MB     default 512      VM_CPUS  default 1
#   VM_DISK_MB       root partition size in MiB, default 256
#
# The full build needs: make, gcc, perl, python3, rsync, unzip, zstd, wget or curl,
# qemu-img (qemu-utils) and the NetPilot x86-64 release from tools/build-release.sh.
#
# The appliance has two network cards. In VMware they appear in this order:
#   Network adapter 1 -> eth0 -> LAN  (connect it to the network of the clients)
#   Network adapter 2 -> eth1 -> WAN  (connect it to the uplink / NAT / bridged)
# On first console login the NetPilot console setup starts by itself.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VERSION="$(cat "$ROOT/VERSION")"
OPENWRT_VERSION="${OPENWRT_VERSION:-25.12.7}"
OPENWRT_MIRROR="${OPENWRT_MIRROR:-https://downloads.openwrt.org}"
VM_MEMORY_MB="${VM_MEMORY_MB:-512}"
VM_CPUS="${VM_CPUS:-1}"
VM_DISK_MB="${VM_DISK_MB:-256}"
OUT="$ROOT/dist"
NAME="netpilot-$VERSION-vmware"
IMAGE=''
SITE=''

while [ $# -gt 0 ]; do
 case "$1" in
  --image) IMAGE="$2"; shift 2;;
  --site) SITE="$2"; shift 2;;
  -h|--help) sed -n '2,20p' "$0"; exit 0;;
  *) echo "unknown option: $1" >&2; exit 2;;
 esac
done
if [ -n "$SITE" ]; then
 [ -z "$IMAGE" ] || { echo '--site needs a full build, not --image' >&2; exit 2; }
 SITE_SCRIPT="$(sh "$ROOT/tools/ovf/site-defaults.sh" "$SITE")" || exit 1
 NAME="$NAME-$(sed -n 's/^SITE_NAME=//p' "$SITE" | tr -d "\"'")"
fi
command -v qemu-img >/dev/null || { echo 'qemu-img is required (apt install qemu-utils)' >&2; exit 1; }
mkdir -p "$OUT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Packages added to the default x86-64 set. dnsmasq-full replaces dnsmasq so
# domain bypass works out of the box; open-vm-tools gives clean VMware shutdown.
PACKAGES='luci luci-ssl rpcd-mod-ucode ucode-mod-fs ucode-mod-uci ucode-mod-ubus
 curl ca-bundle ip-full flock jsonfilter nftables
 kmod-wireguard wireguard-tools luci-proto-wireguard kmod-tun
 -dnsmasq dnsmasq-full
 kmod-e1000 kmod-e1000e kmod-vmxnet3 open-vm-tools'

if [ -z "$IMAGE" ]; then
 TARBALL="$OUT/netpilot-$VERSION-x86-64.tar.gz"
 [ -f "$TARBALL" ] || "$ROOT/tools/build-release.sh" x86-64
 echo "NetPilot: preparing files from $(basename "$TARBALL")"
 tar -xzf "$TARBALL" -C "$WORK"
 FILES="$WORK/files"
 cp -R "$WORK/netpilot-$VERSION-x86-64/payload" "$FILES"
 mkdir -p "$FILES/etc/uci-defaults"
 cp "$ROOT/tools/ovf/90-netpilot-appliance" "$FILES/etc/uci-defaults/90-netpilot-appliance"
 [ -z "$SITE" ] || { printf '%s\n' "$SITE_SCRIPT" > "$FILES/etc/uci-defaults/91-netpilot-site"; echo "NetPilot: site preset $(basename "$SITE")"; }

 IB="openwrt-imagebuilder-$OPENWRT_VERSION-x86-64.Linux-x86_64"
 URL="$OPENWRT_MIRROR/releases/$OPENWRT_VERSION/targets/x86/64"
 if [ ! -d "$OUT/cache/$IB" ]; then
  mkdir -p "$OUT/cache"
  echo "NetPilot: downloading the OpenWrt $OPENWRT_VERSION Image Builder"
  for EXT in tar.zst tar.xz; do
   if curl -fL --proto '=https' -o "$OUT/cache/$IB.$EXT" "$URL/$IB.$EXT"; then
    curl -fsSL --proto '=https' "$URL/sha256sums" | grep " \*\?$IB.$EXT\$" | sed "s#\*\?$IB#$OUT/cache/$IB#" | sha256sum -c - \
     || { echo 'Image Builder checksum mismatch' >&2; rm -f "$OUT/cache/$IB.$EXT"; exit 1; }
    tar -xf "$OUT/cache/$IB.$EXT" -C "$OUT/cache"
    break
   fi
  done
  [ -d "$OUT/cache/$IB" ] || { echo "Image Builder not found at $URL" >&2; exit 1; }
 fi
 echo 'NetPilot: building the firmware image'
 make -C "$OUT/cache/$IB" image PROFILE=generic FILES="$FILES" \
  PACKAGES="$(echo $PACKAGES)" ROOTFS_PARTSIZE="$VM_DISK_MB" EXTRA_IMAGE_NAME=netpilot >"$WORK/imagebuilder.log" 2>&1 \
  || { tail -40 "$WORK/imagebuilder.log" >&2; exit 1; }
 IMAGE=''
 for f in "$OUT/cache/$IB"/bin/targets/x86/64/*netpilot*squashfs-combined.img.gz; do
  case "$f" in *efi*) :;; *) [ -f "$f" ] && IMAGE="$f";; esac
 done
 [ -n "$IMAGE" ] || { echo 'built image not found' >&2; exit 1; }
fi

[ -f "$IMAGE" ] || { echo "image not found: $IMAGE" >&2; exit 1; }
echo "NetPilot: converting $(basename "$IMAGE")"
case "$IMAGE" in
 *.gz) gzip -dc "$IMAGE" > "$WORK/disk.img" || [ -s "$WORK/disk.img" ];;  # OpenWrt images carry trailing padding
 *) cp "$IMAGE" "$WORK/disk.img";;
esac
# Grow the virtual disk to a round size so VMware shows a sensible capacity.
qemu-img resize -f raw "$WORK/disk.img" 1G >/dev/null
qemu-img convert -f raw -O vmdk -o subformat=streamOptimized,adapter_type=ide "$WORK/disk.img" "$WORK/$NAME-disk1.vmdk"
CAPACITY="$(qemu-img info --output=json "$WORK/disk.img" | jq -r '."virtual-size"')"
VMDK_SIZE="$(stat -c %s "$WORK/$NAME-disk1.vmdk")"

sed -e "s|@NAME@|$NAME|g" -e "s|@VERSION@|$VERSION|g" -e "s|@OPENWRT@|$OPENWRT_VERSION|g" \
    -e "s|@CAPACITY@|$CAPACITY|g" -e "s|@VMDK_SIZE@|$VMDK_SIZE|g" \
    -e "s|@MEMORY@|$VM_MEMORY_MB|g" -e "s|@CPUS@|$VM_CPUS|g" \
    "$ROOT/tools/ovf/netpilot.ovf.in" > "$WORK/$NAME.ovf"
if command -v xmllint >/dev/null; then xmllint --noout "$WORK/$NAME.ovf"; fi
(cd "$WORK" && for f in "$NAME.ovf" "$NAME-disk1.vmdk"; do printf 'SHA256(%s)= %s\n' "$f" "$(sha256sum "$f" | cut -d' ' -f1)"; done > "$NAME.mf")

# An OVA is a tar whose first member is the descriptor.
rm -rf "${OUT:?}/${NAME:?}"; mkdir -p "$OUT/$NAME"
cp "$WORK/$NAME.ovf" "$WORK/$NAME-disk1.vmdk" "$WORK/$NAME.mf" "$OUT/$NAME/"
(cd "$WORK" && tar --format=ustar --owner=0 --group=0 --numeric-owner -cf "$OUT/$NAME.ova" "$NAME.ovf" "$NAME.mf" "$NAME-disk1.vmdk")
(cd "$OUT" && sha256sum "$NAME.ova" > "$NAME.ova.sha256")
echo "NetPilot: $OUT/$NAME.ova"
echo "          $OUT/$NAME/ (OVF, VMDK, manifest)"
