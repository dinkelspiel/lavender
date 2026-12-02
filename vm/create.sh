#!/usr/bin/env bash
# Provision the lavender test VM (one-time, idempotent, no root needed on the host).
#
#   vm/create.sh           provision if vm/images/lavender.qcow2 isn't provisioned yet
#   vm/create.sh --force   throw away the disk and provision from scratch
#
# Steps: download + verify the official Arch cloud image, copy it to
# vm/images/lavender.qcow2 (resized to 20G), build a cloud-init NoCloud seed ISO
# from vm/guest/*, boot headless so cloud-init installs everything and powers
# off, then boot once more and verify over ssh.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

FORCE=0
for a in "$@"; do
    case "$a" in
        --force) FORCE=1 ;;
        -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
        *) die "unknown argument: $a" ;;
    esac
done

need qemu-system-x86_64 qemu-img genisoimage ssh-keygen ssh curl sha256sum base64

if [[ -f "$PROVISIONED_MARKER" && -f "$DISK_IMG" && $FORCE -eq 0 ]]; then
    log "VM already provisioned ($DISK_IMG). Use --force to rebuild."
    exit 0
fi
vm_running && die "a lavender VM is running (pid $(cat "$PID_FILE")); stop it first"
[[ -r /dev/kvm && -w /dev/kvm ]] || die "/dev/kvm not accessible"

mkdir -p "$IMG_DIR"
GUEST="$VM_DIR/guest"

# --- 1. base image -----------------------------------------------------------
log "checking Arch cloud image"
curl -fsSL -o "$BASE_IMG.SHA256.new" "$BASE_IMG_URL.SHA256"
if [[ -f "$BASE_IMG.SHA256" ]] && ! cmp -s "$BASE_IMG.SHA256" "$BASE_IMG.SHA256.new"; then
    log "a newer cloud image is available; re-downloading"
    rm -f "$BASE_IMG"
fi
mv "$BASE_IMG.SHA256.new" "$BASE_IMG.SHA256"
if [[ ! -f "$BASE_IMG" ]] || ! (cd "$IMG_DIR" && sha256sum -c --status "${BASE_IMG##*/}.SHA256"); then
    log "downloading $BASE_IMG_URL"
    curl -fL --progress-bar -o "$BASE_IMG.part" "$BASE_IMG_URL"
    mv "$BASE_IMG.part" "$BASE_IMG"
    (cd "$IMG_DIR" && sha256sum -c "${BASE_IMG##*/}.SHA256") || die "checksum mismatch for $BASE_IMG"
fi
log "base image OK: $BASE_IMG"

# --- 2. disk -----------------------------------------------------------------
rm -f "$PROVISIONED_MARKER" "$DISK_IMG" "$OVMF_VARS"
log "creating $DISK_IMG ($DISK_SIZE)"
qemu-img convert -O qcow2 "$BASE_IMG" "$DISK_IMG"
qemu-img resize -q "$DISK_IMG" "$DISK_SIZE"
ensure_ovmf_vars

# --- 3. ssh key --------------------------------------------------------------
if [[ ! -f "$SSH_KEY" ]]; then
    log "generating automation ssh key $SSH_KEY"
    ssh-keygen -q -t ed25519 -N '' -C lavender-vm-automation -f "$SSH_KEY"
fi
chmod 600 "$SSH_KEY"

# --- 4. cloud-init seed --------------------------------------------------------
TZ_NAME="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
TZ_NAME="${TZ_NAME:-UTC}"
SEED_DIR="$(mktemp -d)"
trap 'rm -rf "$SEED_DIR"' EXIT

# write_files entry: <guest source file> <destination> <mode> [append]
wf() {
    local src="$GUEST/$1" dest="$2" mode="$3" append="${4:-false}"
    [[ -f "$src" ]] || die "missing $src"
    cat <<EOF
  - path: $dest
    permissions: '$mode'
    owner: root:root
    encoding: b64
    append: $append
    content: $(base64 -w0 "$src")
EOF
}

cat > "$SEED_DIR/meta-data" <<EOF
instance-id: lavender-vm-$(date +%s)
local-hostname: lavender-vm
EOF

{
cat <<EOF
#cloud-config
hostname: lavender-vm
fqdn: lavender-vm
preserve_hostname: false
timezone: $TZ_NAME
ssh_pwauth: true
users:
  - name: lavender
    gecos: Lavender
    groups: [wheel]
    shell: /bin/bash
    sudo: "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd: false
    ssh_authorized_keys:
      - $(cat "$SSH_KEY.pub")
chpasswd:
  expire: false
  users:
    - name: lavender
      password: lavender
      type: text
write_files:
EOF
wf lavender-session          /usr/local/bin/lavender-session                      '0755'
wf lavender-provision        /usr/local/sbin/lavender-provision                   '0755'
wf lavender-hwsim-ap         /usr/local/sbin/lavender-hwsim-ap                    '0755'
wf lavender-btvirt           /usr/local/sbin/lavender-btvirt                      '0755'
wf lavender-host-env         /usr/local/sbin/lavender-host-env                    '0755'
wf hostapd.conf.in           /etc/lavender/hostapd.conf.in                        '0644'
wf lavender-hwsim-ap.service /etc/systemd/system/lavender-hwsim-ap.service        '0644'
wf lavender-btvirt.service   /etc/systemd/system/lavender-btvirt.service          '0644'
wf lavender-host-env.service /etc/systemd/system/lavender-host-env.service        '0644'
wf getty-autologin.conf      /etc/systemd/system/getty@tty1.service.d/autologin.conf '0644'
wf modules-load.conf         /etc/modules-load.d/lavender.conf                    '0644'
wf modprobe.conf             /etc/modprobe.d/lavender.conf                        '0644'
wf nm-hwsim.conf             /etc/NetworkManager/conf.d/lavender-hwsim.conf       '0644'
wf fstab.append              /etc/fstab                                           '0644' true
cat <<'EOF'
runcmd:
  - [ /usr/local/sbin/lavender-provision ]
power_state:
  mode: poweroff
  message: "lavender provisioning finished; powering off"
  timeout: 30
  condition: true
EOF
} > "$SEED_DIR/user-data"

genisoimage -quiet -output "$SEED_ISO" -volid cidata -joliet -rock \
    "$SEED_DIR/user-data" "$SEED_DIR/meta-data"
cp "$SEED_DIR/user-data" "$IMG_DIR/user-data.generated"   # for debugging
log "seed ISO: $SEED_ISO"

# --- 5. provisioning boot ----------------------------------------------------
PROV_LOG="$IMG_DIR/provision-serial.log"
: > "$PROV_LOG"
disk_args "$DISK_IMG"; net_args
log "booting headless for provisioning (serial log: $PROV_LOG)"
log "this installs ~1.5 GB of packages and takes a few minutes"
qemu-system-x86_64 \
    -name lavender-provision \
    -machine q35,accel=kvm -cpu host -smp 4 -m 4G \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$OVMF_VARS" \
    "${DISK_ARGS[@]}" "${NET_ARGS[@]}" \
    -drive file="$SEED_ISO",media=cdrom,readonly=on \
    -device virtio-rng-pci \
    -display none -vga none \
    -serial file:"$PROV_LOG" \
    -no-reboot &
QPID=$!

TIMEOUT=$((45 * 60))
start=$SECONDS
seen=0
while kill -0 "$QPID" 2>/dev/null; do
    # Print new progress lines from the serial console.
    mapfile -t lines < <(grep -aoE '@@LAVENDER [^@]*@@' "$PROV_LOG" 2>/dev/null | sed -E 's/^@@LAVENDER (.*)@@$/\1/' | awk '!seen[$0]++' || true)
    for ((i = seen; i < ${#lines[@]}; i++)); do log "guest: ${lines[i]}"; done
    seen=${#lines[@]}
    if (( SECONDS - start > TIMEOUT )); then
        kill "$QPID" 2>/dev/null || true
        die "provisioning timed out after $((TIMEOUT / 60)) min; see $PROV_LOG"
    fi
    sleep 3
done
wait "$QPID" || true
mapfile -t lines < <(grep -aoE '@@LAVENDER [^@]*@@' "$PROV_LOG" 2>/dev/null | sed -E 's/^@@LAVENDER (.*)@@$/\1/' | awk '!seen[$0]++' || true)
for ((i = seen; i < ${#lines[@]}; i++)); do log "guest: ${lines[i]}"; done

if ! grep -aq '@@LAVENDER PROVISION-OK@@' "$PROV_LOG"; then
    grep -aq '@@LAVENDER PROVISION-FAILED' "$PROV_LOG" \
        && die "guest provisioning failed: $(grep -aoE '@@LAVENDER PROVISION-FAILED[^@]*' "$PROV_LOG" | tail -1); see $PROV_LOG" \
        || die "guest powered off without reporting success; see $PROV_LOG"
fi
log "provisioning finished in $(( (SECONDS - start) / 60 ))m$(( (SECONDS - start) % 60 ))s"

# --- 6. verification boot ----------------------------------------------------
VERIFY_PORT=$((SSH_PORT + 1))
VERIFY_LOG="$IMG_DIR/verify-serial.log"
log "verification boot (ssh on port $VERIFY_PORT)"
disk_args "$DISK_IMG"; net_args "hostfwd=tcp:127.0.0.1:$VERIFY_PORT-:22"
qemu-system-x86_64 \
    -name lavender-verify \
    -machine q35,accel=kvm -cpu host -smp 4 -m 4G \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$OVMF_VARS" \
    "${DISK_ARGS[@]}" "${NET_ARGS[@]}" \
    -device virtio-rng-pci \
    -virtfs local,path="$LAVENDER_REPO",mount_tag=lavender,security_model=none,readonly=on \
    -display none -vga none \
    -serial file:"$VERIFY_LOG" &
QPID=$!
ssh_args "$VERIFY_PORT"
if ! wait_for_ssh "$VERIFY_PORT" 240; then
    kill "$QPID" 2>/dev/null || true
    die "guest did not come up on ssh during verification; see $VERIFY_LOG"
fi
ok=1
ssh "${SSH_ARGS[@]}" lavender@127.0.0.1 '
    set -e
    cat /var/lib/lavender/provisioned
    pacman -Q wlroots0.20 foot seatd networkmanager >/dev/null
    test -x /usr/local/bin/lavender-session
    id -nG
    ls /mnt/lavender >/dev/null && echo "9p share: ok"
    systemctl is-active NetworkManager
' </dev/null || ok=0
ssh "${SSH_ARGS[@]}" lavender@127.0.0.1 'sudo systemctl poweroff' </dev/null 2>/dev/null || true
for _ in $(seq 1 60); do kill -0 "$QPID" 2>/dev/null || break; sleep 1; done
kill "$QPID" 2>/dev/null || true
wait "$QPID" 2>/dev/null || true
[[ $ok -eq 1 ]] || die "verification failed"

date -Is > "$PROVISIONED_MARKER"
log "VM ready: $DISK_IMG"
log "start it with ./run-vm.sh (or ./run-vm.sh --headless)"
