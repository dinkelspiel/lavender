#!/usr/bin/env bash
# Switch the VM from tty autologin to the lavender login screen (greetd) and trim boot. Idempotent; runs as root.
set -e
pacman -S --noconfirm --needed greetd >/dev/null
install -Dm644 /mnt/lavender/vm/guest/greetd-config.toml /etc/greetd/config.toml
install -Dm755 /mnt/lavender/vm/guest/lavender-greeter /usr/local/bin/lavender-greeter
install -Dm755 /mnt/lavender/vm/guest/lavender-session /usr/local/bin/lavender-session
install -Dm644 /mnt/lavender/vm/guest/pam-lavender /etc/pam.d/lavender
# seat access for the greeter (seatd hands out devices to members of `seat`)
usermod -aG seat,video,input,render greeter 2>/dev/null || usermod -aG video,input greeter
# greetd owns VT1 now: no autologin getty there
rm -rf /etc/systemd/system/getty@tty1.service.d
systemctl disable getty@tty1.service >/dev/null 2>&1 || true
systemctl enable greetd.service >/dev/null
# the greeter reads the host env passed through fw_cfg
chmod 644 /run/lavender/host.env 2>/dev/null || true
# accounts: give the demo user a real name, add a second account to pick from
chfn -f "Lavender" lavender >/dev/null 2>&1 || true
if ! id guest >/dev/null 2>&1; then useradd -m -c "Guest" -G video,input,audio guest; echo guest:guest | chpasswd; fi
# boot speed: nothing on the login path waits for these
systemctl disable --now systemd-time-wait-sync.service >/dev/null 2>&1 || true
systemctl mask systemd-boot-update.service >/dev/null 2>&1 || true
systemctl disable cloud-init-local.service cloud-init-main.service cloud-init.service cloud-config.service cloud-final.service cloud-init-network.service >/dev/null 2>&1 || true
touch /etc/cloud/cloud-init.disabled 2>/dev/null || true
systemctl disable NetworkManager-wait-online.service >/dev/null 2>&1 || true
# no boot menu delay
if [[ -f /boot/loader/loader.conf ]]; then sed -i 's/^timeout.*/timeout 0/' /boot/loader/loader.conf; grep -q '^timeout' /boot/loader/loader.conf || echo 'timeout 0' >> /boot/loader/loader.conf; fi
grep -q '^GRUB_TIMEOUT=' /etc/default/grub 2>/dev/null && { sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=0/' /etc/default/grub; grub-mkconfig -o /boot/grub/grub.cfg >/dev/null 2>&1; }
# slimmer initramfs (VM: no microcode, no early KMS/console/fsck) → faster initrd stage
if grep -q '^HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block filesystems fsck)' /etc/mkinitcpio.conf; then
    sed -i 's/^HOOKS=.*/HOOKS=(base systemd autodetect modconf block filesystems)/' /etc/mkinitcpio.conf
    mkinitcpio -P >/dev/null 2>&1 || true
fi
sed -i 's/^GRUB_TIMEOUT_STYLE=.*/GRUB_TIMEOUT_STYLE=hidden/' /etc/default/grub 2>/dev/null && grub-mkconfig -o /boot/grub/grub.cfg >/dev/null 2>&1 || true
echo "greetd enabled"
