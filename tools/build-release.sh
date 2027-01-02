#!/bin/sh
# Build installable NetPilot release tarballs.
#
#   tools/build-release.sh              all targets
#   tools/build-release.sh whw01        one target
#
# Output: dist/netpilot-<version>-<target>.tar.gz and a .sha256 next to it.
# The tarball holds install.sh, rollback.sh, target.conf, VERSION, manifest.txt,
# SHA256SUMS and payload/ (the files copied to the router's root).
#
# Optional engine binaries are not stored in git. Put a verified binary at
#   engines/<arch>/netpilot-awg
# (or set AWG_BINARY=/path) and it is included when its SHA-256 matches
# src/usr/share/netpilot/awg-engine.json. Without it the package is built
# without AmneziaWG; a mismatching binary stops the build.
#
# Remote support: set SUPPORT_HUB_URL=https://support.example.com and
# SUPPORT_HUB_TOKEN=<enrol token> to build routers that already know your
# support hub (customers then only press "start session"). Keep such builds
# to yourself: the token lets a router register on your hub.
# The hub itself is packed as dist/netpilot-hub-<version>.tar.gz.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="$(cat VERSION)"
OUT="$ROOT/dist"
TARGETS="${*:-$(ls targets)}"
mkdir -p "$OUT"

sha256() { sha256sum "$1" | cut -d' ' -f1; }

for target in $TARGETS; do
 [ -f "targets/$target/target.conf" ] || { echo "unknown target: $target" >&2; exit 1; }
 . "targets/$target/target.conf"
 NAME="netpilot-$VERSION-$target"
 STAGE="$(mktemp -d)"
 trap 'rm -rf "$STAGE"' EXIT
 PKG="$STAGE/$NAME"
 mkdir -p "$PKG/payload"
 cp -R src/. "$PKG/payload/"
 [ ! -d "targets/$target/root" ] || cp -R "targets/$target/root/." "$PKG/payload/"
 mkdir -p "$PKG/payload/usr/share/netpilot"
 printf '%s\n' "$VERSION" > "$PKG/payload/usr/share/netpilot/VERSION"
 printf '%s\n' "$target" > "$PKG/payload/usr/share/netpilot/TARGET"
 if [ -n "${SUPPORT_HUB_URL:-}" ]; then
  printf '%s' "$SUPPORT_HUB_URL" | grep -Eq '^https://[A-Za-z0-9.-]+(:[0-9]+)?$' || { echo 'SUPPORT_HUB_URL must look like https://support.example.com' >&2; exit 1; }
  printf '%s' "${SUPPORT_HUB_TOKEN:-}" | grep -Eq '^[A-Za-z0-9_-]{24,128}$' || { echo 'SUPPORT_HUB_TOKEN is missing or malformed' >&2; exit 1; }
  jq -n --arg url "$SUPPORT_HUB_URL" --arg token "$SUPPORT_HUB_TOKEN" '{url:$url,token:$token}' > "$PKG/payload/usr/share/netpilot/support-hub.json"
 fi

 AWG="${AWG_BINARY:-engines/$TARGET_ARCH/netpilot-awg}"
 EXPECT="$(jq -r --arg a "$TARGET_ARCH" '.sha256[$a] // empty' src/usr/share/netpilot/awg-engine.json)"
 if [ -f "$AWG" ]; then
  [ -n "$EXPECT" ] || { echo "$target: no expected AWG hash for $TARGET_ARCH" >&2; exit 1; }
  [ "$(sha256 "$AWG")" = "$EXPECT" ] || { echo "$target: $AWG does not match awg-engine.json (truncated or wrong build)" >&2; exit 1; }
  mkdir -p "$PKG/payload/usr/bin"
  cp "$AWG" "$PKG/payload/usr/bin/netpilot-awg"
  AWG_STATE="included"
 else
  rm -rf "$PKG/payload/usr/share/licenses/netpilot-awg"
  AWG_STATE="not included (no verified binary)"
 fi

 cp installer/install.sh installer/rollback.sh "$PKG/"
 cp "targets/$target/target.conf" "$PKG/target.conf"
 printf '%s\n' "$VERSION" > "$PKG/VERSION"
 (cd "$PKG/payload" && find . -type f | sed 's#^\./##' | LC_ALL=C sort) > "$PKG/manifest.txt"
 (cd "$PKG" && { for f in install.sh rollback.sh target.conf VERSION manifest.txt; do sha256sum "$f"; done
                 sed 's#^#payload/#' manifest.txt | while IFS= read -r f; do sha256sum "$f"; done; } > SHA256SUMS)

 # Reproducible archive: fixed order, owner and timestamp.
 EPOCH="$(git log -1 --format=%ct 2>/dev/null || echo 0)"
 tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$EPOCH" -C "$STAGE" -cf - "$NAME" | gzip -9n > "$OUT/$NAME.tar.gz"
 (cd "$OUT" && sha256sum "$NAME.tar.gz" > "$NAME.tar.gz.sha256")
 echo "$OUT/$NAME.tar.gz  ($(wc -l < "$PKG/manifest.txt") files, AmneziaWG $AWG_STATE)"
 rm -rf "$STAGE"; trap - EXIT
done

# The support hub (runs on your own server, not on routers).
HUB="netpilot-hub-$VERSION"
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/$HUB"
cp hub/netpilot-hub.py hub/install.sh hub/Caddyfile.example "$STAGE/$HUB/"
cp docs/remote-support.md "$STAGE/$HUB/README.md"
EPOCH="$(git log -1 --format=%ct 2>/dev/null || echo 0)"
tar --sort=name --owner=0 --group=0 --numeric-owner --mtime="@$EPOCH" -C "$STAGE" -cf - "$HUB" | gzip -9n > "$OUT/$HUB.tar.gz"
(cd "$OUT" && sha256sum "$HUB.tar.gz" > "$HUB.tar.gz.sha256")
echo "$OUT/$HUB.tar.gz  (support hub)"
rm -rf "$STAGE"; trap - EXIT
