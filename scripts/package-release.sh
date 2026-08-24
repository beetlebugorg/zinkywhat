#!/usr/bin/env bash
# Stage a built tree into the release archive for one target, and — when a
# Debian architecture is given — the matching .deb. Run it after
# `zig build -Dtarget=<target> -Doptimize=ReleaseFast`; everything lands in
# dist/. Invoked per target by .github/workflows/release.yml.
#
# Usage: package-release.sh <version> <target> [deb-arch]
set -euo pipefail

version="$1"
target="$2"
deb_arch="${3:-}"

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/dist"
name="zinkywhat-$version-$target"
stage="$out/$name"

rm -rf "$stage"
mkdir -p "$stage/bin"
cp "$root/zig-out/bin/zinky" "$stage/bin/"
cp "$root/LICENSE" "$root/README.md" "$stage/"

cd "$out"
tar czf "$name.tar.gz" "$name"

# The same payload under /usr, for `apt install ./zinkywhat_*.deb`. There is no
# apt repository — the .deb is a release asset. Raspberry Pi OS is Debian, so
# this is the form most users of this driver will actually want.
if [ -n "$deb_arch" ]; then
  # dpkg reads `0.2.0-rc1` as upstream 0.2.0 with revision rc1, which sorts
  # AFTER plain 0.2.0 and makes the real release look like a downgrade. `~`
  # sorts before, so 0.2.0~rc1 upgrades to 0.2.0.
  deb_version="$(printf '%s' "$version" | sed 's/-/~/')"
  pkg="$out/deb"
  rm -rf "$pkg"
  mkdir -p "$pkg/DEBIAN" "$pkg/usr/bin" "$pkg/usr/share/doc/zinkywhat"
  install -m755 "$stage/bin/zinky" "$pkg/usr/bin/"
  install -m644 "$root/LICENSE" "$pkg/usr/share/doc/zinkywhat/copyright"
  cat > "$pkg/DEBIAN/control" <<CONTROL
Package: zinkywhat
Version: $deb_version
Section: utils
Priority: optional
Architecture: $deb_arch
Maintainer: Jeremy Collins <jeremy.collins@beetlebug.org>
Description: Driver for the Pimoroni Inky wHAT e-paper display
 Draws to a 400x300 Inky wHAT over SPI and the GPIO character device,
 repainting only the pixels that changed. Includes a command-line tool
 for showing images, a clock, and system status.
CONTROL
  dpkg-deb --build --root-owner-group "$pkg" "$out/zinkywhat_${deb_version}_${deb_arch}.deb"
  rm -rf "$pkg"
fi

rm -rf "$stage"
