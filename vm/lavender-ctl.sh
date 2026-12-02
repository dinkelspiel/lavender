#!/usr/bin/env bash
# Run lavenderctl (or any command with the session's Wayland env) inside the VM.
#   vm/lavender-ctl.sh workspace 2
#   vm/lavender-ctl.sh --raw 'wtype hello'
cd "$(dirname "$0")/.."
ENV='export XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0 LAVENDER_SOCKET=/run/user/1000/lavender/wayland-0.sock;'
if [[ "${1:-}" == "--raw" ]]; then shift; exec vm/ssh.sh "$ENV $*"; fi
exec vm/ssh.sh "$ENV /mnt/lavender/build/lavenderctl $(printf '%q ' "$@")"
