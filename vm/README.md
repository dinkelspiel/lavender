# lavender test VM

An Arch Linux VM (KVM + QEMU, UEFI) for running lavender on its own seat with
virtio-gpu, fake Wi-Fi/Bluetooth/battery, and the host repo shared in.
Nothing here needs root on the host.

## GNOME apps

`vm/ssh.sh 'sudo bash /mnt/lavender/vm/guest/enable-gnome-apps.sh'` installs Nautilus, the GNOME file chooser portal and the GNOME default apps (new VMs get them from `lavender-provision`).

## Quick start

```sh
./run-vm.sh              # first run provisions the VM (~5-10 min), then opens a window
./run-vm.sh --headless   # background VM: VNC :5, QMP socket, serial log
vm/ssh.sh 'journalctl -b -p warning'
vm/screenshot.sh out.png
./run-vm.sh --stop
```

The guest auto-logs in on tty1 and runs `lavender-session`, which starts
`/mnt/lavender/build/lavender` (the host's `build/` over 9p, read-only), falling
back to `/usr/local/bin/lavender`. If there is no binary, or the compositor exits,
you get a shell with a message; rebuild on the host and run `lavender-session`
again. Session log: `~/.local/state/lavender/session.log` in the guest.

## Scripts

| Script | What it does |
|---|---|
| `run-vm.sh` | Boots the VM. Provisions on first use, vendors QEMU modules, tries `./build.sh` if `build/lavender` is missing. GUI: `virtio-vga-gl` + `gtk,gl=on` → `sdl,gl=on` → `virtio-vga` (no GL) → `VGA`. Flags: `--headless [--gl]`, `--fresh` (throwaway overlay), `--display gtk\|sdl\|gtk-nogl\|vga`, `--env K=V` (guest session env), `--ssh [cmd]`, `--stop`, `--status`, `-- <extra qemu args>`. |
| `vm/create.sh` | One-time provisioning: downloads and verifies the Arch cloud image, creates `vm/images/lavender.qcow2` (20G), builds a cloud-init seed from `vm/guest/*`, boots headless so the guest can install packages and power off, then boots once more and checks it over ssh. `--force` rebuilds it from scratch. |
| `vm/fetch-qemu-modules.sh` | The host's `qemu-base` has no GTK/SDL/GL UI and no virtio-gpu. This downloads the matching Arch packages (`pacman -Sp`, no root), extracts them to `vendor/qemu/` (+ `vendor/qemu/lib` for virglrenderer/vte3), and they are used through `QEMU_MODULE_DIR`/`LD_LIBRARY_PATH` (set in `vm/common.sh`). |
| `vm/ssh.sh [cmd]` | ssh as `lavender@127.0.0.1:2222` with the generated key. |
| `vm/screenshot.sh [out.png]` | Grabs the guest display through QMP `screendump`. Works in GUI and headless mode. |
| `vm/qmp.py SOCK CMD [JSON]` | Tiny QMP client, e.g. `python3 vm/qmp.py vm/images/qmp.sock query-status`. |
| `vm/guest/` | Files installed into the guest by cloud-init: the session script, provisioning script, systemd units and configs. |

Headless mode uses plain `virtio-vga` (no virgl) and passes `WLR_RENDERER=pixman`
to the session. (`/dev/dri/renderD128` exists even then, so the session can't
detect this by itself.) `--headless --gl` uses `virtio-vga-gl` + `egl-headless`,
so the guest gets virgl on the host GPU. With a GL display (GUI or `--headless --gl`),
QMP `screendump` reports "no surface", and `vm/screenshot.sh` falls back to
running `grim` in the guest. That needs a running compositor with screencopy.

## Credentials

- user `lavender`, password `lavender`, passwordless `sudo`, groups wheel/video/input/seat/audio/render
- ssh key: `vm/images/id_ed25519` (generated, gitignored); port 2222 on 127.0.0.1
- hostname `lavender-vm`

## Fake hardware for the quick-settings panels

- **Wi-Fi**: `mac80211_hwsim radios=2`. `lavender-hwsim-ap.service` runs hostapd on
  radio 0 with an open AP `Lavender-Guest` and a WPA2 AP `Lavender-5G`
  (password `lavender123`), plus dnsmasq for DHCP (10.77.1.0/24 and 10.77.2.0/24,
  no gateway, so eth0 stays the uplink). Both are on 2.4 GHz channel 6; "5G" is only
  the name. NetworkManager manages radio 1 (`wlan1`): `nmcli dev wifi list`,
  `nmcli dev wifi connect Lavender-5G password lavender123`.
- **Bluetooth**: Arch doesn't ship bluez's `btvirt` emulator, so provisioning
  builds it from the bluez source. `lavender-btvirt.service` (runs before
  bluetoothd) creates 5 virtual controllers on a shared emulated radio. bluetoothd
  only sees hci0 (`/org/bluez/hci0`, "lavender-vm"). The other four are held through
  the HCI user channel by a small daemon that drives them as discoverable devices:
  **Lavender Buds** (headset), **Lavender Mouse**, **Lavender Keyboard** and
  **Lavender Phone**. Scanning lists all four. Just Works pairing succeeds, and the
  link then drops because there are no real profiles (A2DP/HID) behind the peers.
- **Battery/AC**: the `test_power` module, if the kernel has it.
- **Brightness**: there is no backlight device in a VM, so `brightnessctl` has nothing to control.
- **Audio**: intel-hda + hda-duplex → host PipeWire (GUI mode); PipeWire + WirePlumber in the guest.

## Keybinding caveats

lavender's bindings use **Super**, and GNOME on the host grabs Super (and several
Super/Alt shortcuts) before QEMU sees them. In the QEMU GTK window, press
**Ctrl+Alt+G** to grab input. QEMU then asks the compositor to inhibit shortcuts.
The first time, GNOME shows an "allow QEMU to inhibit shortcuts?" prompt: accept it.
After that, Super goes to the guest. Press Ctrl+Alt+G again to release it. SDL uses
the same grab key. If Super still doesn't reach the guest, you can test bindings
over ssh with `lavenderctl`, or use `--headless` and VNC.

## Files (all gitignored)

`vm/images/`: base cloud image, `lavender.qcow2`, `OVMF_VARS.4m.fd`, `seed.iso`,
`id_ed25519`, `qmp.sock`, `serial.log`, `provision-serial.log`, `qemu.pid`.
`vendor/qemu/`, `vendor/pkgs/qemu/`: vendored QEMU modules and their packages.
Delete `vm/images/lavender.qcow2` (or run `vm/create.sh --force`) to start over.
