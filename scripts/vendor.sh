#!/usr/bin/env bash
# Fetch build/runtime deps the dev host lacks (no sudo needed): wlroots 0.20 + deps, foot, grim → vendor/sysroot.
set -euo pipefail
cd "$(dirname "$0")/.."
PKGS=(wlroots0.20 libliftoff xcb-util-errors grim foot fcft wtype)
mkdir -p vendor/pkgs vendor/sysroot
# pacman -Sp prints file:// URLs for packages already in the local cache (e.g. when they're installed), https:// otherwise.
for url in $(pacman -Sp "${PKGS[@]}" 2>/dev/null | grep -E '^(https|file)://'); do
  f=vendor/pkgs/$(basename "$url")
  if [[ ! -f $f ]]; then
    case "$url" in
      file://*) cp "${url#file://}" "$f" ;;
      *)        curl -sfLo "$f" "$url" ;;
    esac
  fi
  tar --zstd -xf "$f" -C vendor/sysroot --exclude='.PKGINFO' --exclude='.BUILDINFO' --exclude='.MTREE' --exclude='.INSTALL'
done
[[ -f vendor/sysroot/usr/lib/libwlroots-0.20.so ]] || { echo "vendor.sh: libwlroots-0.20.so missing (pacman -Sy?)" >&2; exit 1; }
ln -sf libwlroots-0.20.so vendor/sysroot/usr/lib/libwlroots_0_20.so
echo "vendor/sysroot ready"
