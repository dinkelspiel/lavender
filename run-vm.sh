#!/usr/bin/env bash
# run-vm.sh — boot the lavender test VM.
#
# Usage: ./run-vm.sh [options] [-- extra qemu args]
#
#   (no options)    GUI window (virtio-vga-gl + gtk,gl=on; falls back to
#                   sdl,gl=on, then virtio-vga/VGA without GL)
#   --headless      no window: VNC on 127.0.0.1:5905 (display :5), QMP socket at
#                   vm/images/qmp.sock, serial log at vm/images/serial.log.
#                   Runs in the background and waits until ssh is up.
#   --gl            with --headless: use virtio-vga-gl + egl-headless (host GPU)
#   --fresh         throwaway overlay; nothing is written to the VM disk
#   --display X     force a GUI backend: gtk | sdl | gtk-nogl | vga
#   --env K=V       pass an env var to the guest session (repeatable), e.g.
#                   --env WLR_RENDERER=pixman --env LAVENDER_DEBUG=1
#   --no-build      don't try to build build/lavender first
#   --ssh [cmd]     ssh into the running VM (or run cmd there)
#   --stop          shut down a running VM (ACPI powerdown via QMP)
#   --status        say whether the VM is running
#   -h, --help      this help
#
# Guest login: lavender / lavender (passwordless sudo). The host repo is mounted
# read-only in the guest at /mnt/lavender; build on the host, then in the guest
# run `lavender-session` (tty1 autologin starts it at boot).
#
# Keyboard: the GNOME host may grab Super (and other shortcuts) before QEMU sees
# them. In the QEMU GTK window press Ctrl+Alt+G to grab input (accept GNOME's
# "inhibit shortcuts" prompt) — then Super and friends go to the guest.
# Ctrl+Alt+G again releases the grab.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/vm/common.sh"

HEADLESS=0 FRESH=0 GL_HEADLESS=0 BUILD=1 FORCE_DISPLAY=""
GUEST_ENV=()
EXTRA=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --headless) HEADLESS=1 ;;
        --gl) GL_HEADLESS=1 ;;
        --fresh) FRESH=1 ;;
        --no-build) BUILD=0 ;;
        --display) FORCE_DISPLAY="${2:?--display needs a value}"; shift ;;
        --env) GUEST_ENV+=("${2:?--env needs KEY=VALUE}"); shift ;;
        --ssh) shift; exec "$VM_DIR/ssh.sh" "$@" ;;
        --stop)
            vm_running || { log "VM is not running"; exit 0; }
            log "sending ACPI powerdown"
            python3 -I "$VM_DIR/qmp.py" "$QMP_SOCK" system_powerdown >/dev/null
            pid="$(cat "$PID_FILE")"
            for _ in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || { log "VM stopped"; exit 0; }; sleep 1; done
            warn "guest did not power off in 60s; quitting QEMU"
            python3 -I "$VM_DIR/qmp.py" "$QMP_SOCK" quit >/dev/null || kill "$pid"
            exit 0 ;;
        --status)
            if vm_running; then echo "running (pid $(cat "$PID_FILE"))"; else echo "stopped"; fi
            exit 0 ;;
        -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
        --) shift; EXTRA=("$@"); break ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
    shift
done

need qemu-system-x86_64 qemu-img python3 ssh
vm_running && die "VM already running (pid $(cat "$PID_FILE")). Use --ssh, --stop, or vm/screenshot.sh."

# 1. provision on first use
if [[ ! -f "$PROVISIONED_MARKER" || ! -f "$DISK_IMG" ]]; then
    log "VM image not provisioned yet; running vm/create.sh"
    "$VM_DIR/create.sh"
fi

# 2. vendored QEMU display/GPU modules
"$VM_DIR/fetch-qemu-modules.sh"

# 3. try to build the compositor if it isn't built yet
if [[ $BUILD -eq 1 && ! -x "$LAVENDER_REPO/build/lavender" ]]; then
    if [[ -x "$HOME/jai/bin/jai-linux" && -x "$LAVENDER_REPO/build.sh" ]]; then
        log "build/lavender missing; running ./build.sh"
        (cd "$LAVENDER_REPO" && ./build.sh) || warn "build failed; the VM will drop to a shell"
    else
        warn "build/lavender not found (and no ./build.sh + ~/jai/bin/jai-linux); the VM will drop to a shell"
    fi
fi

ensure_ovmf_vars
DISK="$DISK_IMG" VARS="$OVMF_VARS"
if [[ $FRESH -eq 1 ]]; then
    TMP_DIR="$(mktemp -d "$IMG_DIR/fresh.XXXXXX")"
    trap 'rm -rf "$TMP_DIR"' EXIT
    DISK="$TMP_DIR/overlay.qcow2"
    VARS="$TMP_DIR/OVMF_VARS.fd"
    qemu-img create -q -f qcow2 -b "$DISK_IMG" -F qcow2 "$DISK"
    cp "$OVMF_VARS" "$VARS"
    log "--fresh: using throwaway overlay $DISK"
fi

# Session env for the guest (read by lavender-host-env.service via fw_cfg).
ENV_FILE="$IMG_DIR/guest.env"
: > "$ENV_FILE"
if [[ $HEADLESS -eq 1 && $GL_HEADLESS -eq 0 ]]; then
    echo "WLR_RENDERER=pixman" >> "$ENV_FILE"   # no virgl without a GL display
fi
for kv in "${GUEST_ENV[@]}" ${LAVENDER_GUEST_ENV:-}; do echo "$kv" >> "$ENV_FILE"; done

rm -f "$QMP_SOCK"
disk_args "$DISK"; net_args "hostfwd=tcp:127.0.0.1:$SSH_PORT-:22"
BASE_ARGS=(
    -name lavender,process=lavender-vm
    -machine q35,accel=kvm -cpu host -smp 4 -m 4G
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE"
    -drive if=pflash,format=raw,file="$VARS"
    "${DISK_ARGS[@]}" "${NET_ARGS[@]}"
    -device virtio-rng-pci
    -device virtio-keyboard-pci
    -device virtio-tablet-pci
    -device intel-hda
    -virtfs local,path="$LAVENDER_REPO",mount_tag=lavender,security_model=none,readonly=on
    -fw_cfg name=opt/lavender/env,file="$ENV_FILE"
    -qmp unix:"$QMP_SOCK",server=on,wait=off
    -serial file:"$SERIAL_LOG"
    -pidfile "$PID_FILE"
)

# ---------------------------------------------------------------- headless
if [[ $HEADLESS -eq 1 ]]; then
    if [[ $GL_HEADLESS -eq 1 ]]; then
        GPU=(-device virtio-vga-gl -display egl-headless)
    else
        GPU=(-device virtio-vga -display none)
    fi
    log "starting headless VM (VNC 127.0.0.1:5905, QMP $QMP_SOCK, serial $SERIAL_LOG)"
    qemu-system-x86_64 "${BASE_ARGS[@]}" "${GPU[@]}" \
        -vnc 127.0.0.1:5 \
        -audiodev none,id=snd0 -device hda-duplex,audiodev=snd0 \
        -daemonize "${EXTRA[@]}"
    if [[ $FRESH -eq 1 ]]; then
        # The overlay must outlive this script; clean it up when QEMU exits.
        trap - EXIT
        pid="$(cat "$PID_FILE")"
        nohup bash -c "while kill -0 $pid 2>/dev/null; do sleep 2; done; rm -rf '$TMP_DIR'" >/dev/null 2>&1 &
    fi
    log "waiting for ssh on 127.0.0.1:$SSH_PORT ..."
    if wait_for_ssh "$SSH_PORT" 240; then
        log "VM up. vm/ssh.sh <cmd> | vm/screenshot.sh out.png | ./run-vm.sh --stop"
    else
        warn "ssh not reachable yet; check $SERIAL_LOG"
    fi
    exit 0
fi

# ---------------------------------------------------------------------- GUI
if [[ -S "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/pipewire-0" ]]; then
    AUDIO=(-audiodev pipewire,id=snd0)
else
    warn "no pipewire socket; guest audio disabled"
    AUDIO=(-audiodev none,id=snd0)
fi
AUDIO+=(-device hda-duplex,audiodev=snd0)

declare -A CANDIDATES=(
    [gtk]="-device virtio-vga-gl -display gtk,gl=on,zoom-to-fit=off"
    [sdl]="-device virtio-vga-gl -display sdl,gl=on"
    [gtk-nogl]="-device virtio-vga -display gtk,zoom-to-fit=off"
    [vga]="-device VGA,vgamem_mb=64 -display gtk"
)
ORDER=(gtk sdl gtk-nogl vga)
[[ -n "$FORCE_DISPLAY" ]] && { [[ -n "${CANDIDATES[$FORCE_DISPLAY]:-}" ]] || die "bad --display $FORCE_DISPLAY"; ORDER=("$FORCE_DISPLAY"); }

ERR_LOG="$IMG_DIR/qemu-stderr.log"
for name in "${ORDER[@]}"; do
    read -r -a DISP <<<"${CANDIDATES[$name]}"
    log "starting VM with display '$name' (${CANDIDATES[$name]})"
    [[ "$name" == gtk-nogl || "$name" == vga ]] && echo "WLR_RENDERER=pixman" >> "$ENV_FILE"
    rm -f "$QMP_SOCK"
    qemu-system-x86_64 "${BASE_ARGS[@]}" "${DISP[@]}" "${AUDIO[@]}" "${EXTRA[@]}" 2> >(tee "$ERR_LOG" >&2) &
    QPID=$!
    # If QEMU survives the first seconds the display came up; hand over.
    for _ in $(seq 1 8); do kill -0 "$QPID" 2>/dev/null || break; sleep 0.5; done
    if kill -0 "$QPID" 2>/dev/null; then
        log "VM running (pid $QPID). ssh: ./run-vm.sh --ssh   Grab keyboard: Ctrl+Alt+G"
        rc=0; wait "$QPID" || rc=$?
        rm -f "$PID_FILE" "$QMP_SOCK"
        exit "$rc"
    fi
    rc=0; wait "$QPID" || rc=$?
    rm -f "$PID_FILE"
    warn "display '$name' failed (exit $rc); trying next"
done
die "no working QEMU display backend; see $ERR_LOG (or use --headless)"
