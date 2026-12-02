# Shared settings for the lavender VM scripts. Source, don't execute.
# shellcheck shell=bash

LAVENDER_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VM_DIR="$LAVENDER_REPO/vm"
IMG_DIR="$VM_DIR/images"

BASE_IMG_URL="https://geo.mirror.pkgbuild.com/images/latest/Arch-Linux-x86_64-cloudimg.qcow2"
BASE_IMG="$IMG_DIR/Arch-Linux-x86_64-cloudimg.qcow2"
DISK_IMG="$IMG_DIR/lavender.qcow2"
DISK_SIZE="${LAVENDER_DISK_SIZE:-20G}"
SEED_ISO="$IMG_DIR/seed.iso"
SSH_KEY="$IMG_DIR/id_ed25519"
PROVISIONED_MARKER="$IMG_DIR/.provisioned"
QMP_SOCK="$IMG_DIR/qmp.sock"
SERIAL_LOG="$IMG_DIR/serial.log"
PID_FILE="$IMG_DIR/qemu.pid"
SSH_PORT="${LAVENDER_SSH_PORT:-2222}"

OVMF_CODE="${OVMF_CODE:-/usr/share/edk2/x64/OVMF_CODE.4m.fd}"
OVMF_VARS_TEMPLATE="${OVMF_VARS_TEMPLATE:-/usr/share/edk2/x64/OVMF_VARS.4m.fd}"
OVMF_VARS="$IMG_DIR/OVMF_VARS.4m.fd"

# Vendored QEMU UI/virtio-gpu modules (see vm/fetch-qemu-modules.sh).
export QEMU_MODULE_DIR="$LAVENDER_REPO/vendor/qemu"
export LD_LIBRARY_PATH="$LAVENDER_REPO/vendor/qemu/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

log()  { printf '\033[1;35m[lavender-vm]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33m[lavender-vm] WARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[lavender-vm] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

need() {
    local missing=()
    for c in "$@"; do command -v "$c" >/dev/null 2>&1 || missing+=("$c"); done
    [[ ${#missing[@]} -eq 0 ]] || die "missing host tools: ${missing[*]}"
}

# Sets the SSH_ARGS array (optional arg: port).
ssh_args() {
    SSH_ARGS=(-i "$SSH_KEY" -p "${1:-$SSH_PORT}"
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
        -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes)
}

vm_running() {
    [[ -f "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null
}

ensure_ovmf_vars() {
    [[ -f "$OVMF_CODE" ]] || die "OVMF not found at $OVMF_CODE (install edk2-ovmf)"
    [[ -f "$OVMF_VARS" ]] || cp "$OVMF_VARS_TEMPLATE" "$OVMF_VARS"
}

# Disk with an explicit boot index (otherwise OVMF may try PXE/HTTP boot first
# once its NVRAM has entries, which takes minutes to time out).
# Sets DISK_ARGS. $1 = qcow2 path.
disk_args() {
    DISK_ARGS=(-drive id=hd0,if=none,file="$1",format=qcow2,discard=unmap
               -device virtio-blk-pci,drive=hd0,bootindex=0)
}

# User-mode NIC without an option ROM (no network boot). Sets NET_ARGS.
# $1 = optional extra netdev options, e.g. hostfwd=tcp:127.0.0.1:2222-:22
net_args() {
    NET_ARGS=(-netdev "user,id=net0${1:+,$1}" -device virtio-net-pci,netdev=net0,romfile=)
}

# Wait until sshd in the guest answers (port: $1, timeout seconds: $2).
wait_for_ssh() {
    local port="${1:-$SSH_PORT}" timeout="${2:-180}" start=$SECONDS
    while (( SECONDS - start < timeout )); do
        ssh_args "$port"
        if ssh "${SSH_ARGS[@]}" lavender@127.0.0.1 true 2>/dev/null </dev/null; then
            return 0
        fi
        sleep 2
    done
    return 1
}
