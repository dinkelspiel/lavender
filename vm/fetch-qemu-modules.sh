#!/usr/bin/env bash
# Vendor QEMU UI / virtio-gpu / audio modules (+ virglrenderer, vte3) without root.
#
# The host's qemu-base ships no display backends and no virtio-gpu devices.
# We download the matching Arch packages, extract their modules into
# vendor/qemu/ and their shared libraries into vendor/qemu/lib/, and point
# QEMU at them with QEMU_MODULE_DIR + LD_LIBRARY_PATH (see vm/qemu-env.sh).
#
# Idempotent: re-running only downloads what is missing.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PKGDIR="$REPO/vendor/pkgs/qemu"
MODDIR="$REPO/vendor/qemu"
LIBDIR="$MODDIR/lib"
STAMP="$MODDIR/.stamp"

PKGS=(
    qemu-ui-gtk qemu-ui-opengl qemu-ui-sdl qemu-ui-egl-headless
    qemu-hw-display-virtio-gpu qemu-hw-display-virtio-gpu-gl
    qemu-hw-display-virtio-gpu-pci qemu-hw-display-virtio-gpu-pci-gl
    qemu-hw-display-virtio-vga qemu-hw-display-virtio-vga-gl
    qemu-audio-pipewire virglrenderer
)

log() { printf '\033[1;35m[fetch-qemu-modules]\033[0m %s\n' "$*"; }

host_qemu_ver="$(pacman -Q qemu-base 2>/dev/null | awk '{print $2}' || true)"
[[ -n "$host_qemu_ver" ]] || host_qemu_ver="$(pacman -Q qemu-desktop 2>/dev/null | awk '{print $2}' || true)"

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$host_qemu_ver" ]] \
   && QEMU_MODULE_DIR="$MODDIR" LD_LIBRARY_PATH="$LIBDIR" qemu-system-x86_64 -display help 2>/dev/null | grep -q '^gtk'; then
    log "modules already vendored for qemu $host_qemu_ver"
    exit 0
fi

mkdir -p "$PKGDIR" "$MODDIR" "$LIBDIR"

# pacman -Sp resolves URLs (including deps missing on the host, e.g. vte3) without root.
mapfile -t URLS < <(pacman -Sp "${PKGS[@]}" 2>/dev/null | grep -E '^(https?|file)://')
[[ ${#URLS[@]} -gt 0 ]] || { echo "pacman -Sp returned no URLs" >&2; exit 1; }

for url in "${URLS[@]}"; do
    file="${url##*/}"
    name="$(sed -E 's/-[^-]+-[^-]+-[^-]+\.pkg\.tar\.zst$//' <<<"$file")"
    ver="$(sed -E 's/^.*-([^-]+-[^-]+)-[^-]+\.pkg\.tar\.zst$/\1/' <<<"$file")"
    # QEMU modules must match the host QEMU build exactly; pin to the host version.
    if [[ "$name" == qemu-* && -n "$host_qemu_ver" && "$ver" != "$host_qemu_ver" ]]; then
        log "repo has $name $ver but host qemu is $host_qemu_ver; using archive.archlinux.org"
        file="$name-$host_qemu_ver-x86_64.pkg.tar.zst"
        url="https://archive.archlinux.org/packages/${name:0:1}/$name/$file"
    fi
    if [[ ! -s "$PKGDIR/$file" ]]; then
        log "downloading $file"
        curl -fsSL --retry 3 -o "$PKGDIR/$file.part" "$url" \
            || curl -fsSL --retry 3 -o "$PKGDIR/$file.part" "https://archive.archlinux.org/packages/${name:0:1}/$name/$file"
        mv "$PKGDIR/$file.part" "$PKGDIR/$file"
    fi
    log "extracting $file"
    tmp="$(mktemp -d)"
    bsdtar -xf "$PKGDIR/$file" -C "$tmp" usr/lib 2>/dev/null || true
    if compgen -G "$tmp/usr/lib/qemu/*.so" >/dev/null; then
        cp -f "$tmp"/usr/lib/qemu/*.so "$MODDIR/"
    fi
    # Shared libraries (virglrenderer, vte3, ...). Keep symlinks.
    find "$tmp/usr/lib" -maxdepth 1 -name '*.so*' -exec cp -af {} "$LIBDIR/" \;
    rm -rf "$tmp"
done

# QEMU_MODULE_DIR replaces the default module dir, so link in any host modules too.
for m in /usr/lib/qemu/*.so; do
    [[ -e "$m" ]] || continue
    [[ -e "$MODDIR/${m##*/}" ]] || ln -sf "$m" "$MODDIR/${m##*/}"
done

# Report unresolved shared-library deps.
missing=0
for so in "$MODDIR"/*.so "$LIBDIR"/*.so*; do
    [[ -f "$so" ]] || continue
    if LD_LIBRARY_PATH="$LIBDIR" ldd "$so" 2>/dev/null | grep -q 'not found'; then
        echo "WARNING: $so has missing deps:" >&2
        LD_LIBRARY_PATH="$LIBDIR" ldd "$so" | grep 'not found' >&2
        missing=1
    fi
done

disp="$(QEMU_MODULE_DIR="$MODDIR" LD_LIBRARY_PATH="$LIBDIR" qemu-system-x86_64 -display help 2>&1 || true)"
devs="$(QEMU_MODULE_DIR="$MODDIR" LD_LIBRARY_PATH="$LIBDIR" qemu-system-x86_64 -device help 2>&1 || true)"
grep -q '^gtk' <<<"$disp" || { echo "ERROR: gtk display not available after vendoring:"; echo "$disp"; exit 1; } >&2
grep -q 'virtio-vga-gl' <<<"$devs" || { echo "ERROR: virtio-vga-gl not available after vendoring" >&2; exit 1; }
log "display backends: $(grep -E "^[a-z-]+$" <<<"$disp" | tr '\n' ' ')"
log "virtio-gpu devices: $(grep -oE '"virtio-(vga|gpu)[^"]*"' <<<"$devs" | tr -d '"' | tr '\n' ' ')"
[[ $missing -eq 0 ]] || log "some libraries have unresolved deps (see above); GUI may still work"
echo "$host_qemu_ver" > "$STAMP"
log "done"
