#!/usr/bin/env bash
# Fetch build/runtime deps the dev host lacks (no sudo needed): wlroots 0.20 + deps, foot, grim → vendor/sysroot.
set -euo pipefail
cd "$(dirname "$0")/.."
PKGS=(wlroots0.20 libliftoff xcb-util-errors grim foot fcft wtype)
mkdir -p vendor/pkgs vendor/sysroot
for url in $(pacman -Sp "${PKGS[@]}" 2>/dev/null | grep '^https'); do
  f=vendor/pkgs/$(basename "$url")
  [[ -f $f ]] || curl -sfLo "$f" "$url"
  tar --zstd -xf "$f" -C vendor/sysroot --exclude='.PKGINFO' --exclude='.BUILDINFO' --exclude='.MTREE' --exclude='.INSTALL'
done
ln -sf libwlroots-0.20.so vendor/sysroot/usr/lib/libwlroots_0_20.so
echo "vendor/sysroot ready"
