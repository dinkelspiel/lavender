# lavender

A Wayland desktop written in [Jai](https://jai.community). It has two parts:

- **The compositor** (`lavender`, built on wlroots 0.20). Every workspace is a horizontal strip of full-screen **pages**, and each page is tiled Hyprland-style with dwindle.
  - Swipe left or right with three fingers to move between pages, and up or down to move between workspaces.
  - Each workspace remembers which page you were on.
- **The shell** (`lavender-shell`). It draws a slim left sidebar and GNOME-style quick-settings popovers.
  - It renders through **Vulkan** with its own tiny UI library, **lilac**: SDF quads, a FreeType atlas, **Clay** for layout, and **shadcn/ui** for the look.

```
 ┌──┬──────────────────────────────┐      page 1      page 2      page 3
 │▣ │ ┌──────────┐ ┌─────────────┐ │   ws 1 [▣ ▣ ▣ ] [ ▣       ] [        ]  ← 3-finger swipe ⇆
 │▤ │ │          │ │             │ │   ws 2 [ ▣▣   ] [        ]
 │ᛒ │ │          │ ├─────────────┤ │   ws 3 [        ]                       ← 3-finger swipe ⇅
 │◠ │ │          │ │             │ │
 │①│ └──────────┘ └─────────────┘ │   SUPER+1..0 jumps to a numbered workspace
 └──┴──────────────────────────────┘
```

## Try it in a VM (recommended)

```sh
./run-vm.sh
```

The first run takes about 5 minutes. It downloads Arch Linux, provisions a VM with fake Wi-Fi, Bluetooth and a battery, builds lavender, and boots straight into the desktop. Nothing needs root on the host.

To get the Super key inside the QEMU window, press **Ctrl+Alt+G** and accept GNOME's "inhibit shortcuts" prompt. See `vm/README.md` for headless mode, ssh, screenshots and credentials (`lavender`/`lavender`).

## Install on your own computer (Arch)

```sh
scripts/install-local.sh --dry-run   # show every step, change nothing
scripts/install-local.sh             # packages, release build, install, lavender login screen, reboot
scripts/install-local.sh --revert    # back to the previous display manager (e.g. GDM)
```

Run it as your normal user (it uses sudo), with the Jai compiler in `~/jai` (or `JAI=/path/to/jai-linux`). It replaces
the active display manager (GDM) with greetd running lavender's login screen; GDM, Hyprland and their configs stay
installed. lavender also appears in GDM's session menu. If the login screen fails three times in a row, greetd falls
back to a text login that starts Hyprland. From a TTY (Ctrl+Alt+F2), `--revert` always gets you back.

## Build

```sh
./build.sh            # debug build → build/lavender, build/lavender-shell, build/lavenderctl
./build.sh release    # optimized
./scripts/check.sh    # build + unit tests + headless end-to-end scenario
```

Requirements:

- The Jai compiler at `~/jai` (beta 0.2.009).
- clang, glslc, wayland-scanner and python3.
- The dev libraries for wayland, xkbcommon, pixman, libinput and vulkan.

`scripts/vendor.sh` downloads wlroots 0.20 into `vendor/sysroot` if your system doesn't have it.

To run on real hardware from a TTY, run `build/lavender`. It starts `lavender-shell` itself.

## Keys (defaults; change them in `~/.config/lavender/lavender.conf`)

| Keys | Action |
|---|---|
| `SUPER+Return` / `SUPER+D` | terminal (foot) / launcher (fuzzel) |
| `SUPER+Q` · `SUPER+F` · `SUPER+V` · `SUPER+J` | close · fullscreen · float · toggle split |
| `SUPER+←→↑↓` | focus (crosses page edges) |
| `SUPER+SHIFT+←→↑↓` | swap / move window (to the next page at the edge) |
| `SUPER+CTRL+←/→` · 3-finger swipe ⇆ | previous / next page |
| `SUPER+CTRL+↑/↓` · 3-finger swipe ⇅ · `SUPER+wheel` | previous / next workspace |
| `SUPER+1..0` · `SUPER+SHIFT+1..0` | go to / move window to workspace N |
| `SUPER+ALT+←/→` | move window to the previous / next page |
| `SUPER+LMB/RMB drag` | move / resize (tiled: swap / change split ratio) |
| `SUPER+SHIFT+R` · `SUPER+SHIFT+E` | reload config · quit |

Example config:

```ini
mod = SUPER
gaps_in = 5
gaps_out = 20
terminal = foot
animations = true
gesture_invert = false
kb_layout = us
exec_once = swaybg -i ~/wallpaper.jpg
bind = SUPER, B, exec, firefox
bind = SUPER SHIFT, S, exec, grim -g "$(slurp)"
```

## Scripting

`lavenderctl` talks to the compositor over `$XDG_RUNTIME_DIR/lavender/<display>.sock`:

```sh
lavenderctl workspace 3
lavenderctl page next
lavenderctl get-state | jq
lavenderctl subscribe            # stream of state events, one JSON object per line
```

## Layout of this repo

- `CLAUDE.md`: how to work on the project (for humans and AI agents).
- `SPEC.md`: the product spec.
- `features.json`: the acceptance checklist.
- `PROGRESS.md`: the session log.
- `src/compositor`, `src/shell`, `src/lilac`, `src/ctl`, `src/common`: the code.
- `tests/`: unit tests and headless end-to-end scenarios.
- `vm/`: the QEMU test VM.

## Licenses

Geist fonts are under the SIL OFL and Lucide icons under ISC (see `assets/fonts/*LICENSE*`). Clay is under zlib, and wlroots under MIT.
