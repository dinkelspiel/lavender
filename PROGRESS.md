# Progress log

Each session appends an entry: date, what was done, what's next, and failed approaches, so they aren't repeated.

## 2026-12-01: session 1 (bootstrap)
- Researched Anthropic's guidance on structuring AI-first projects. Wrote CLAUDE.md, SPEC.md, features.json, the skills (motion, shadcn-design, jai, visual-test), a reviewer agent, path rules, and a Stop hook.
- Vendored wlroots 0.20.2, libliftoff, xcb-util-errors, foot, fcft and grim into vendor/sysroot. There's no sudo on the host.
- Vendored Clay 0.14 (vendor/clay/clay.h), Geist fonts and the Lucide icon font (assets/fonts).
- Compositor (src/compositor) on generated wlroots bindings, built from:
  - tools/gen_bindings.jai: the Jai Bindings_Generator over bindings/c/wlr_all.h
  - tools/fix_bindings.py: post-processing for keyword clashes, opaque types and the library name
  - a pure layout model (layout.jai), plus animations, gestures, IPC and config
- lilac UI library (src/lilac):
  - Vulkan SDF renderer and FreeType atlas
  - Clay 0.14 via src/c/clay_shim.c (pointer-only FFI)
  - shadcn components and motion
- lavender-shell (src/shell): sidebar, popovers, tooltips, and poller/action worker threads for the system state.
- VM (vm/, run-vm.sh): built by a delegated agent. It's cloud-init Arch with mac80211_hwsim APs, btvirt and test_power, and vendored QEMU UI modules (no sudo).
- Verified in the VM:
  - WPA2 connect through the popover, with the password typed via wtype
  - BT scan/pair, volume slider, media keys, keybinds, wlr-randr scale 2
  - the GL (virgl) path
  - idle cost: shell ≈0.15 % CPU, compositor 0 %
- features.json: 45/45 passing.

### Failed approaches and gotchas (don't repeat)
- `cast(u64) x << n` shifts before casting. This broke the glyph cache key (wrong glyphs and spaces). Parenthesize.
- read_entire_file on /proc gives an empty string (size 0). Use common/read_small_file.
- SIGCHLD=SIG_IGN is inherited across exec and broke run_command/waitpid in the shell. Children reset it.
- Creating a surface mid-layout switched the current Clay context and segfaulted in CloseElement. ui_init restores the context.
- Clay doesn't fit-size a clipped axis to its children, so scroll lists collapse to 0. Give them explicit heights.
- An xdg_popup keyboard grab ignores later focus changes. The shell requests exclusive layer keyboard focus *before* creating the grabbed popover.
- xdg_popup.grab needs the serial of a button that is still held, so popovers open on press, not release.
- Motion: after a spring finished, the tween fallback snapped the value back to the old tween target. Fixed in motion_tick.

### Next ideas (post-1.0)
- Native PipeWire/NetworkManager (D-Bus) instead of polling CLIs.
- XWayland, a lock screen, notifications.
- Close animations (needs a buffer snapshot).
- A per-output workspace model for multi-monitor setups.
- Fractional scaling in the shell (wp_fractional_scale + viewporter).

## 2026-12-01: session 1, review pass
Two fresh-context reviewers (compositor; shell+lilac) found 22 issues. All high and medium ones are fixed:
- **compositor:**
  - decoration use-after-free on client crash
  - unmapped view trees destroyed by workspace prune (now parked outside workspace trees)
  - dangling `Ws_State.output` on unplug
  - outputs disabled via wlr-output-management now release their workspaces
  - fullscreen and off-page views no longer bleed onto other outputs or workspaces (on-screen test)
  - popups are no longer clipped to their parent (separate popup tree)
  - non-blocking IPC with per-client buffers (a slow reader is disconnected at 1 MB)
  - clean shutdown (`quit` exits 0)
  - SUPER-drag swap limited to the same workspace
  - the gesture's workspace is kept alive during a swipe
  - workspace and page caps (50)
- **shell:**
  - worker leaks: per-category pools, temp command output, owned error and busy strings
  - a failed present no longer freezes the bar (callback dropped, 50 ms retry)
  - the caret blink uses timed redraws instead of a frame-rate loop
  - BT polling is skipped without a controller, and command timeouts are 3 s
  - fast and slow action queues
  - optimistic UI is held until the action's effect is re-polled, and slider actions are coalesced
  - the Wi-Fi PSK goes through a 0600 passwd-file, never argv (verified: never in /proc cmdline)
  - CPU% clamped (iowait can go backwards)
  - frame callback proxies are owned and destroyed with their surface
  - atlas 2048² with a deferred reset
  - BT pair→trust→connect runs as one action

## 2026-12-01: session 2 (overview, app search, bento, motion pass)
- **Compositor:**
  - SUPER-tap overview event
  - `focus-window`, `close-window`, `thumbnail` (texture readback)
  - launch placement by process session (`launch_here`); verified in the VM: Calculator launched from page 2 opened on page 2
- **lilac:** images, batched texture draws, motion groups, `leaf()`, press scale everywhere, popover origin at the trigger.
- **Shell:**
  - overview (screencopy blur, masonry, hover/close, click-to-focus, wheel/swipe ws)
  - fuzzy app picker (desktop files, PNG/SVG icons)
  - bento dashboard on empty pages
- Tests: `tests/e2e/overview.sh` and `overview2.sh` (the latter in check.sh); fuzzy unit tests.

### Gotchas found this session
- The floating close button sits above its card, so Clay reports the pointer over the button, not the card. Treat either as hovering the window (otherwise clicks fall through to "close overview" and the button flickers).
- A floating element with default z 0 renders after the root content (the dim layer covered the heading). Give backdrop layers `float_z = -1`.
- `box()` for a leaf swallowed every following sibling. That's why `leaf()` exists.
- wlroots' scene-node image-capture source only renders enabled nodes, which is useless for windows on other pages. Thumbnails use `wlr_texture_read_pixels` on the surface texture instead.
- `wtype -M logo` sends only a modifiers event. To simulate a Super *tap* use `wtype -P Super_L -p Super_L`.
- **Review pass (session 2):**
  - IPC use-after-free (no reap inside a broadcast)
  - a launched window no longer takes focus when it lands off-screen; launch records are consumed by the first window
  - `focus-window` brings an off-output workspace in first
  - thumbnails are read as ARGB8888 (no overflow on 16-bit formats), and failures are reported per window
  - overview keys are applied immediately (Enter/Esc see what was typed)
  - tiered fuzzy ranking (word-start substrings are never cut)
  - per-card motion groups (the close button follows its card; the slide fade applies per card)
  - the masonry fit includes labels
  - capture cancel (double tap) and 300 ms timeout
  - the overview follows its own output's workspace
  - wl_output removal; the layer `closed` event only quits the shell for the sidebar
  - shell-quoted rsvg-convert; any gesture disarms the SUPER tap

## 2026-12-01: session 3 (lock screen, login screen, startup speed)
- ext-session-lock in the compositor; the shell is the locker (PAM worker thread); SUPER+L. greetd greeter mode (`lavender --greeter`, `lavender-shell --greeter`).
- **Shared hero design:** `hero_field` in lilac (the overview search, lock and login all use it), avatar, ambient backdrop.
- **Startup:**
  - parallel compositor/shell init and a Vulkan pipeline cache
  - pollers start after the first frame
  - VM: cloud-init, time-wait-sync and boot-update off; slimmer initramfs; GRUB timeout 0
  - **Numbers (VM, lavapipe):** greeter first frame 142 ms after its compositor starts; Enter → desktop first frame 280 ms; graphical.target 3.9 s (was 73 s).
- **Verified in the VM:** boot → greeter (2 accounts) → wrong/right password → session; SUPER+L lock, real PAM; locker killed while locked → stays locked → relocks → unlocks.

### Gotchas (don't repeat)
- The early shell spawn exported our socket as `WAYLAND_DISPLAY` before `wlr_backend_autocreate` and deadlocked (nested backend). Restore the parent value around backend creation.
- greetd + seatd: the greeter user needs the `seat` group, or libseat waits forever.
- The relock path must load accounts itself (it crashed indexing an empty list).
- The supervisor's "give up after 5 crashes" never recovered. It's now exponential backoff that never gives up (the shell is the locker).
- Under `set -o pipefail`, `ctl … | grep` fails when lavenderctl exits 1 for `ok:false`. Capture the output instead.
- **Review pass (session 3):**
  - `send_locked` waits until every output has rendered a lock frame
  - lock grabs keyboard and pointer, ends active grabs and gestures, and restores focus on unlock
  - monitor hotplug while locked gets a lock surface (`debug-output add|remove`, headless only; the headless backend is a child of the multi backend, so use `headless_backend()`)
  - the lock surface destroy also destroys its scene tree
  - the locker builds its account from `getpwuid(getuid())`
  - greetd login fails closed and only answers `secret` prompts with the password; password buffers are zeroed
  - the IPC whitelist while locked or in greeter mode
  - unlock deferred until LOCKED arrives
- Re-verified in the VM after the review fixes: greeter → login → SUPER+L → wrong password → `pkill -9 lavender-shell` (stays locked, relocks) → right password → desktop.

### Next
- Fingerprint/U2F via PAM conversation messages (show info prompts in the status line).
- Per-user avatars from AccountsService (`/var/lib/AccountsService/icons/<user>`).
- Suspend → lock (logind `PrepareForSleep`) and idle lock timeout.

## 2026-12-02: session 4 (window design, equal gaps, settings dialog)
- **Windows follow the DE design** (`src/compositor/deco.jai`): rounded-lg corners, 1 px border token, accent ring when focused. wlroots has no rounded clipping, so each window has a bezel ≥ r·(1−1/√2) (3 px at r = 10) plus four anti-aliased corner images (our own `wlr_buffer` impl, rendered at 2×) above the surface. Bezel colour = themed foot background, so terminals read as seamless rounded cards. GTK/libadwaita follow via gsettings (dark, Geist, accent) inside a lavender session only.
- **Equal gaps**: 12 px between windows and at the edges (`gaps = N` sets both). Unit test + default.sh updated.
- **Settings dialog** (`src/shell/settings.jai`): sidebar gear, SUPER+comma or `lavenderctl settings [page]`. Overview-style blurred stage; T3 Code layout (brighter 240 px sidebar with search + grouped pages; section cards with title/description/control rows). 12 pages: Appearance, Desktop & Workspaces, Displays, Sound, Keyboard (incl. every shortcut), Mouse & Touchpad, Power, Wi-Fi, Bluetooth, Privacy & Lock, Date & Time, About.
- **Plumbing**: `prefs.jai` (shell reads/writes the shared config via `config.jai`; batched writes + `reload`; compositor broadcasts `config`), `wallpaper.jai` + `imgload.jai` (off-thread stb decode, cover crop, crossfade), runtime accent (`accent`/`set_accent` in lilac), 12-hour clock everywhere, idle lock, per-output scale, pointer speed, `pointer-scroll` test command, pointer focus refresh after overlays map/unmap (stale cursor).
- **Verified**: check.sh (new tests/e2e/settings.sh: gear opens, wallpaper/accent/radius/24h written, nav, search + Enter, Escape, `settings <page>`); VM: greeter → session, rounded themed foot windows, SUPER+comma, search "wifi", click accent + wallpaper → live + persisted + gsettings accent-color 'blue'; idle_lock = 1 → locked after 68 s; cursor correct after the dialog closes.

### Gotchas (don't repeat)
- A clipped GROW column is still content-sized when its parent isn't fixed → the settings content pushed the dialog off-screen. Fixed heights for the dialog columns and scroll area.
- Hit-testing/`element_box` use the previous frame: after a page switch or scroll, request one more frame, or the next click (and the test dump) uses stale positions and lands outside the dialog (which closes it).
- Slider thumbs were at 0 on the first frame (no previous box): use the fixed width, or request another frame.
- Running gsettings from headless tests would change the developer's GNOME settings: guarded by `LAVENDER_NO_APP_THEME` and the headless backend check.

### Next
- Display resolution/refresh and arrangement (output management already exposes them to wlr-randr).
- Per-app default apps (browser, file manager) and notification settings once notifications exist.
- Wallpaper "add from file" picker (today: drop images in ~/Pictures/Wallpapers).

## 2026-12-02: session 5 (GNOME app stack, default apps)
- **GNOME integration**: children get GTK_USE_PORTAL=1 / GDK_DEBUG=portals; xdg-foreign v1/v2 (portal dialogs parent to their app → float); real sessions export the activation env, start `lavender-session.target` (binds graphical-session.target), add drop-ins so the portal backends don't inherit the portal-forcing variables, and write `lavender-portals.conf` (gnome;gtk, wlr for screencast).
- **Default apps**: `src/shell/defaults.jai` (categories, candidates from .desktop MimeType incl. NoDisplay handlers, mimeapps.list via `src/common/ini.jai`, GNOME defaults at session start with upgrade of our own auto picks), Settings → Default Apps page (shadcn select per category, terminal, Nautilus / portal warnings with install commands, integration status).
- **Floating dialogs size themselves** (0×0 first configure, follow geometry, centred until the user moves/resizes).
- **Verified in the VM** (after `vm/guest/enable-gnome-apps.sh`): warnings while Nautilus/portal-gnome were missing; then xdg-open ~ → Nautilus; FileManager1.ShowItems → Nautilus with the file selected; Text Editor Ctrl+O → Nautilus "Pick Files" chooser, floating 896×556, 0.7 s; Text Editor starts in 0.3 s.

### Gotchas (don't repeat)
- xdg-desktop-portal-gnome is `Requisite=graphical-session.target`: without a session target binding it, it never starts ("dependency failed").
- With GDK_DEBUG=portals in the activation env, portal-gnome's own GTK waits on the Settings portal it is about to provide → 25 s stall at every first GTK app launch. Fixed with `UnsetEnvironment=` drop-ins.
- Floating windows were forced to the size known at map time (often 0 → 400×300 fallback), clipping file choosers.
- Never run session-wide setup (systemctl, dbus env, gsettings, mimeapps) from headless tests: guarded by the headless backend + LAVENDER_NO_* variables; tests write mimeapps to $LAVENDER_MIMEAPPS.

## 2026-12-02: session 6 (SUPER keys, window dragging, shortcuts editor)
- **Defaults**: SUPER+R → overview; tapping SUPER no longer opens it (`overview_on_tap` off, optional in Settings); SUPER+←/→ → page prev/next (swipe replacement); focus left/right moved to SUPER+CTRL+←/→.
- **SUPER + left-drag**: tiled windows now follow the pointer above their neighbours and glide into the swapped slot on drop (was: nothing moved until release). `drag-window x1 y1 x2 y2 [hold]` / `drag-end` test commands.
- **Settings → Shortcuts** (new page; Keyboard links to it): grouped list of every bind, click-to-record (compositor `set binds off`, ≤ 20 s), conflict Replace/Cancel, per-row reset/remove, Add shortcut (built-in actions or custom command), Reset all. Persisted as a complete list (`default_binds = false` + bind lines, `config_set_binds`, unit-tested) → reload → live.
- Shell keyboard now tracks modifiers + level-0 keysym names (same convention as the compositor's binds). Dashboard key hints come from the live binds.
- **Verified**: check.sh (new tests/e2e/keys.sh; shortcut editor in settings.sh incl. conflict, add, reset); VM: real Super tap = nothing, SUPER+R overview, SUPER+→ page 2, QMP SUPER+left-drag swaps with the tile following the cursor.

### Gotchas (don't repeat)
- A page switched by IPC (not a click) drew one frame with the previous page's hit boxes → the next click missed. The dialog redraws once more after any page change or recorded combo.
- QMP allows one client at a time: don't run vm/screenshot.sh while a script holds the QMP socket (it waits for the socket).

## 2026-12-02: session 7 (back to the SUPER tap)
- Reverted per request: tapping SUPER opens the overview / app search again (`overview_on_tap = true`), SUPER+R unbound, SUPER+left-drag removed (left clicks always reach the app; tiled-drag code and the drag-window test commands deleted; SUPER+right-drag resize and title-bar moves of floating dialogs stay).
- Window moves by keyboard: SUPER+SHIFT+←/→ = move-to-page prev/next (follows), SUPER+SHIFT+1..0 = move-to-workspace N, swap-with-neighbour on SUPER+ALT+←/→ (and SUPER+SHIFT+↑/↓). SUPER+←/→ still change page.
- Fix: a window sent to a hidden workspace started a glide nobody ticks → `animating` stayed true forever; hidden workspaces now place windows instantly.
- tests/e2e/keys.sh rewritten (tap via `wtype -P Super_L -p Super_L`, page/workspace moves); unit tests for the binds.

## 2026-12-02: session 8 (area screenshots)
- **Fixed `install-local.sh`**: `scripts/vendor.sh` ignored the `file://` URLs that `pacman -Sp` prints once the packages are installed.
- **Screenshots** (`src/shell/screenshot.jai`):
  - **Trigger:** `screenshot [area|screen]` IPC. Default binds are Print and SUPER+SHIFT+S for an area, SHIFT+Print for the screen; both actions can be bound in Settings → Shortcuts → System. The compositor names the focused output in the event.
  - **Selecting:** the shell freezes the output at full resolution (`capture_output_rgba`) and shows the frame on an overlay layer surface with a crosshair cursor (`Surface.cursor_shape`). It dims the rest and draws the selection with an accent outline and a size pill. A hint pill offers Enter for full screen and Esc to cancel.
  - **Saving:** a worker thread writes the PNG with stb_image_write to `<XDG_PICTURES_DIR>/Screenshots/Screenshot From … .png` and runs `wl-copy --type image/png`. A toast with a thumbnail shows the result.
  - **Test commands:** `pointer-drag x0 y0 x1 y1 [hold]` and `pointer-release`. `LAVENDER_SCREENSHOT_DIR` keeps test runs out of ~/Pictures.
- **Verified:** `tests/e2e/screenshot.sh` (in check.sh) covers Esc, right-click and overview cancel, a plain click doing nothing, a 400×250 crop, the clipboard holding image/png, the full screen at 1920×1080, and the toast screenshots. A fresh-context review passed; its findings are fixed:
  - the stale focused output;
  - overview or settings opened mid-selection now cancel the shot;
  - the busy capture slot is retried, and a timeout aborts and shows a toast;
  - a request during saving is queued;
  - the overlay closed by the compositor is reaped;
  - fds are closed with close_range;
  - thumbnails are subsampled.

### Gotchas (don't repeat)
- There is a single screencopy slot (`capture`). A screenshot that is cancelled or times out must call `capture_abort_rgba()`, or the overview and lock blur captures fail until the late frame arrives.
- The wl-copy daemon outlives us, so don't use `run_command` for it: it would keep a captured stdout pipe open. fork/exec it with stdin from the file and fds ≥ 3 closed.

### Next
- Multi-monitor selection (today only the focused output is frozen).
- Click the toast to open the image or its folder.
