#!/usr/bin/env bash
# vm/screenshot.sh [out.png] — capture the guest display.
#
# Uses QMP `screendump` on vm/images/qmp.sock (created by ./run-vm.sh in both
# GUI and --headless mode). With a GL display (virtio-vga-gl) QEMU has no 2D
# surface to dump, so it falls back to running `grim` inside the guest
# against the running Wayland compositor over ssh.
# Writes PNG (or PPM if the name ends in .ppm). Default: vm/images/screenshot.png
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
out="${1:-$IMG_DIR/screenshot.png}"
[[ "$out" = /* ]] || out="$PWD/$out"
fmt=png; [[ "$out" == *.ppm ]] && fmt=ppm
[[ -S "$QMP_SOCK" ]] || die "no QMP socket at $QMP_SOCK — is the VM running (./run-vm.sh --headless)?"
rm -f "$out"
if err="$(python3 -I "$VM_DIR/qmp.py" "$QMP_SOCK" screendump "{\"filename\": \"$out\", \"format\": \"$fmt\"}" 2>&1 >/dev/null)"; then
    for _ in $(seq 1 20); do [[ -s "$out" ]] && break; sleep 0.1; done
fi
if [[ ! -s "$out" ]]; then
    warn "QMP screendump failed (${err:-no file}); trying grim in the guest"
    ssh_args
    ssh "${SSH_ARGS[@]}" lavender@127.0.0.1 '
        export XDG_RUNTIME_DIR=/run/user/$(id -u)
        sock=$(ls "$XDG_RUNTIME_DIR" 2>/dev/null | grep -m1 -E "^wayland-[0-9]+$") || { echo "no Wayland compositor running in guest" >&2; exit 1; }
        WAYLAND_DISPLAY=$sock grim -t '"$fmt"' -' > "$out" </dev/null || { rm -f "$out"; die "screenshot failed"; }
fi
echo "$out"
