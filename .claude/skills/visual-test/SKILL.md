---
name: visual-test
description: How to see and drive lavender without a physical seat — headless compositor + grim screenshots + lavenderctl, or the QEMU VM. Load before verifying any visual/interactive behaviour or before marking a UI feature as passing.
---

# Seeing what you built

A green build doesn't tell you whether a UI feature works. Look at pixels before setting `passes: true`.

## Headless on the host (fast, ~2 s)
```sh
./scripts/headless.sh                 # default scenario: shell + 3 foot windows + page scroll; PNGs → build/shots/
./scripts/headless.sh tests/e2e/wifi_popover.sh   # run a specific scenario script
```
- How it works: `WLR_BACKENDS=headless WLR_RENDERER=pixman` (or gles2) starts one 1920×1080 output. `scripts/lib.sh` provides:
  - `start_compositor` (exports `WAYLAND_DISPLAY`)
  - `ctl <cmd>`: lavenderctl against that instance
  - `shot <name>`: grim through wlr-screencopy, saving `build/shots/<name>.png`
  - `wait_for <jq-expr>`: polls `ctl get-state` until the jq expression is true
- Open each PNG with the Read tool and check the layout, colours and text, compared against the shadcn-design skill.
- There are no real input devices. Use:
  - `ctl gesture-sim -400 0 120` (touchpad units over ms)
  - `ctl workspace 2`
  - `ctl pointer-click X Y`: a synthetic click at layout coordinates, routed like a real one
  - `ctl key SUPER+Return`
- **Click sidebar items by name**: `click_item wifi`. The names are cpu, mem, bt, wifi, bright, vol, clock, bat, settings and ws1..N. The shell writes the item geometry to `$LAVENDER_SHELL_LAYOUT_DUMP` (set by `scripts/lib.sh`).
- **Settings dialog**: `ctl settings <page>` opens it; `set_xy NAME` gives element centres from `$LAVENDER_SHELL_LAYOUT_DUMP.settings` (nav-<page>, wall<N>, accent-<name>, radius<N>, set-24h, set-close …) and `set_page` the current page. Scroll with `ctl pointer-scroll x y dy`. Run with a throwaway `LAVENDER_CONFIG`, because the dialog writes the file.
- The scenarios are in `tests/e2e/`:
  - `default.sh` (run by check.sh)
  - `popovers.sh`: every popover
  - `tooltip.sh`
  - `motion.sh`: 10× slowmo mid-animation frames
  - `gallery.sh`: every lilac component, via `lavender-shell --gallery`
  - `brightness.sh`
- The tests use a fake backlight (`LAVENDER_BACKLIGHT_DIR`), so they never touch the host's screen.
- The foot and grim binaries come from `vendor/sysroot/usr/bin`. The scripts set `PATH` and `LD_LIBRARY_PATH`.

## In the VM (slow, real session, for final validation)
```sh
./run-vm.sh --headless &   # boots the Arch VM with no window; VNC on :5, QMP socket for screenshots
vm/ssh.sh 'journalctl --user -b | tail'      # logs; the session log is ~/.local/state/lavender/session.log
vm/screenshot.sh build/shots/vm.png           # whole guest screen
vm/lavender-ctl.sh workspace 2                # lavenderctl inside the VM session
vm/lavender-ctl.sh --raw 'wtype hello; wtype -M logo -k Return -m logo'   # type / press keys (virtual keyboard)
```
- The VM mounts the repo read-only at `/mnt/lavender`. After a rebuild, run `vm/ssh.sh 'pkill -x lavender'`. The session script restarts a killed compositor, and the compositor restarts a killed `lavender-shell` (so `pkill -x lavender-shell` reloads only the shell).
- `./run-vm.sh --headless --gl` exercises the same virgl/GLES path as the GUI window. Screenshots then fall back to grim inside the guest.
- The VM has fake Wi-Fi (mac80211_hwsim with the APs `Lavender-Guest` and `Lavender-5G`, password `lavender123`) for the Wi-Fi popover. Vulkan is lavapipe.

## Checklist before `passes: true`
1. The scenario runs with no errors in `build/shots/*.log` (compositor and shell stderr).
2. You opened the screenshots and they match the spec, including at 2× scale for sidebar UI (`LAVENDER_HEADLESS_SCALE=2`).
3. If it animates, take a mid-animation shot too. `ctl set slowmo 10` slows all animations 10×.
