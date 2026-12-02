# lavender

Wayland desktop written in **Jai**. It has three programs:

- `lavender`: a compositor built on wlroots 0.20. Each workspace is a horizontal strip of full-screen *pages*, and each page is tiled with Hyprland-style dwindle. You scroll left and right between pages and up and down between workspaces.
- `lavender-shell`: a left sidebar plus quick-settings popovers. It draws through Vulkan using our own UI library `lilac`, with Clay doing layout and a shadcn look.
- `lavenderctl`: a CLI client for the compositor's IPC socket. Tests use it, and so can user scripts.

`SPEC.md` describes the product, and `features.json` is the acceptance list. Read both before starting work.

## Commands

```sh
./build.sh                 # debug build of all three binaries into build/ (≈10-30 s)
./build.sh release         # optimized build
./build.sh gen             # regenerate bindings/ (wlroots, clay, wayland-client); only after header/protocol changes
./scripts/check.sh         # build + unit tests + headless smoke test. Run this before claiming anything works.
./scripts/headless.sh      # run the compositor headless with the shell and a foot window, then take screenshots into build/shots/
./run-vm.sh                # boot the Arch VM straight into lavender (the user-facing demo)
vm/ssh.sh '<cmd>'          # run a command inside the running VM; vm/screenshot.sh out.png captures its screen
vm/lavender-ctl.sh <cmd>   # lavenderctl inside the VM session (--raw '<shell cmd>' for wtype etc.)
build/lavender-shell --gallery   # every lilac component on one surface (design review)
```

The Jai compiler is `~/jai/bin/jai-linux` (beta 0.2.009). The language reference lives in `~/jai/how_to/*.jai`, and the stdlib is `~/jai/modules/`. Load the `jai` skill before writing Jai.

## Layout

```
build.jai          metaprogram: compiles C deps (clay, protocol glue), SPIR-V shaders, the 3 executables
bindings/          generated + hand-written FFI (wlroots.jai is GENERATED: never hand-edit; fix tools/gen_bindings.jai)
src/common/        shared code: ipc wire format, logging, small utils
src/compositor/    lavender: server.jai (wlroots setup), layout.jai (workspaces/pages/dwindle; pure, unit-tested),
                   input.jai, gestures.jai, anim.jai, ipc_server.jai, config.jai
src/lilac/         UI library: vulkan renderer, text atlas, clay glue, theme tokens, motion, components
src/shell/         lavender-shell: wayland client, bar, popovers, system/ backends (cpu, mem, net, bt, audio, …)
src/ctl/           lavenderctl
tests/             unit tests (tests/run.jai) + headless e2e scripts
vendor/            sysroot (wlroots .so + headers extracted from Arch pkgs; no sudo on host), clay.h
assets/            fonts (Geist, Lucide icon font), default config
vm/                QEMU/Arch test VM scripts (images gitignored)
```

## Validation loop (the "check")

1. Run `./scripts/check.sh`. It builds, runs `tests/run.jai` (pure logic such as layout and dwindle), and runs a headless e2e pass. That pass starts `lavender` with `WLR_BACKENDS=headless`, connects the shell, opens foot windows through `lavenderctl exec`, then asserts on `lavenderctl get-state` JSON.
2. For anything visual, run `./scripts/headless.sh` and **look at the PNGs** in `build/shots/` with the Read tool. A passing build doesn't show you what the screen looks like.
3. When a feature works, set `"passes": true` in `features.json`. Only flip `passes`. Never delete features or rewrite their steps.
4. At the end of a session, append to `PROGRESS.md` what you did, what's next, and any failed approaches. Then commit.

## Things you can't learn by reading the code

- **No sudo on the dev host.** Missing system libraries go into `vendor/sysroot` (download with `pacman -Sp <pkg>` to get the URLs, then extract). `LD_LIBRARY_PATH=vendor/sysroot/usr/lib` is set by the scripts. The VM installs the real packages.
- The host desktop is GNOME, which supports neither wlr-screencopy nor layer-shell. So never test against the host compositor; test headless or in the VM.
- **Callbacks from C**: every wlroots or wayland listener is a `#c_call` trampoline that does `push_context g_ctx {}`. Use `listen(*signal, owner, proc)` from `src/common/listener.jai` and never write raw `wl_listener`s. Remove the listeners in destroy handlers, or you'll get a use-after-free.
- For **`wl_container_of`**, use `listener.owner`. Don't do pointer arithmetic.
- Variadic C APIs (`wl_proxy_marshal_flags`, `wlr_log`) can't be called from Jai. Use `wl_proxy_marshal_array_flags`, and the `log_*` helpers in common.
- **`box()` stays open until the end of the caller's scope.** Use `leaf()` for elements without children, or the elements that follow become their children.
- **Clay floating elements default to zIndex 0**, which sorts them after the root. Backdrops need `float_z = -1` on every layer.
- **Clay**: its C macros (`CLAY(...)`) don't exist in Jai. Use `src/lilac/clay_glue.jai` (`ui_open`/`ui_close`/`ui_text`). Clay keeps pointers to strings until EndLayout, so text must live in temp storage for the whole frame.
- **Vulkan in the VM is lavapipe (CPU)**, and WSI presents through `wl_shm`. Keep the shell cheap: redraw only on state change or while an animation is running, never in a continuous loop.
- **Never export our own `WAYLAND_DISPLAY` before `wlr_backend_autocreate`**: wlroots would pick the Wayland (nested) backend and roundtrip into our not-yet-running loop, which deadlocks. Headless tests can't catch it because `WLR_BACKENDS` overrides the choice; only the VM/greeter path shows it.
- In the VM, `seatd` runs: compositors need their user in the `seat` group, and the greeter user is added by `vm/guest/enable-greetd.sh`.
- Lock and greeter tests use `LAVENDER_INSECURE_TEST_PASSWORD` (set by `scripts/lib.sh`) instead of PAM/greetd. The VM uses the real ones: `lavender`/`lavender` and `guest`/`guest`.
- The headless backend has no input devices. Drive input through `lavenderctl` (`key`, `pointer-click`, `gesture-sim`) and click sidebar items with `click_item <name>` (scripts/lib.sh). In the VM, wtype works because the compositor implements virtual-keyboard.
- Read /proc and /sys with `read_small_file` (common). `read_entire_file` returns nothing there because the files report size 0.
- The shell's worker threads must not leak: command output goes to temp storage, and category strings go in the category's Pool (system.jai).
- **Clay sizing**: a clipped `GROW` column is still sized by its content when its parent is not fixed, so a scroll area can push its dialog taller than the screen. Give scroll areas (and their columns) fixed heights (see settings.jai).
- **Hit-testing uses the previous frame's layout** (`element_box`, `hovered`). After a scroll, click or key that changes what's on screen, request one more frame (`ui.animating = true`) or the next click lands on stale positions.
- **Settings write the user's config.** Tests that touch the settings dialog must run with a throwaway `LAVENDER_CONFIG` (check.sh does). The shell never runs `gsettings` on test runs (`LAVENDER_NO_APP_THEME`, headless backend), because those runs share the developer's own desktop session.
- **Window corners**: wlroots can't clip a client to rounded corners. The frame is a bezel ≥ r·(1−1/√2) thick plus corner images drawn *above* the surface (`deco.jai`); keep `frame_color` equal to the themed terminal background.
- **GNOME portals**: xdg-desktop-portal-gnome is `Requisite=graphical-session.target` (the compositor starts `lavender-session.target`), and must not inherit `GDK_DEBUG=portals`/`GTK_USE_PORTAL` (systemd drop-ins), or it waits 25 s on itself and every libadwaita app stalls at launch. Session-wide side effects (activation env, systemd units, gsettings, mimeapps) only happen in real sessions, never in headless tests: they would hit the developer's own desktop.
- **Shortcuts are a managed list** once edited in Settings: `default_binds = false` plus every `bind =` line (`config_set_binds`). New default binds then don't appear for that user until "Reset all". While recording, the shell sends `set binds off` (auto-expires after 20 s) so SUPER combos reach it.
- Gestures use natural direction: fingers moving left scroll to the page on the right. `gesture_invert` in the config flips it.

## Design rules

- Visuals follow the `shadcn-design` skill (tokens in `src/lilac/theme.jai`), and motion follows the `motion` skill (Emil Kowalski's rules). Load them before any UI or animation work.
- Keep it lightweight. The shell must sit at about 0 % CPU when idle (no frame callbacks unless something animates). Poll the system with timers on a worker thread, and never block the Wayland loop on a subprocess.
- Commands for the layout model live in `layout.jai`, which has no wlroots dependency so `tests/run.jai` can test it. Keep it that way.
