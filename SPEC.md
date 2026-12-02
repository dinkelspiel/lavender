# lavender 1.0 — product spec

## 1. Spatial model

```
            page 1        page 2        page 3   ← horizontal: 3-finger swipe L/R, SUPER+←/→
ws 1   [ dwindle  ] [ dwindle  ] [          ]
ws 2   [ dwindle  ] [          ]                 ← vertical: 3-finger swipe U/D, SUPER+CTRL+↑/↓, SUPER+1..0
ws 3   [          ]
```

- **Workspace**: a numbered row (1, 2, 3, …), shown on one output at a time. Each one has a horizontal strip of **pages**. A page is exactly one usable-area wide (the output minus exclusive zones such as the sidebar).
- **Page**: holds one Hyprland-style **dwindle** tree of tiled windows, plus floating windows that belong to that page.
- Every workspace remembers its **own current page**. If you leave ws1 on page 3 and come back, you land on page 3 again, and the same holds for ws2 and every other workspace.
- **Growth rules** (no gaps in numbering):
  - Pages are `1..P`, where `P = max(last non-empty page, current page)`. Scrolling right from page P creates page P+1 only if page P has windows. Otherwise the motion rubber-bands. The same rule applies vertically: scrolling down from the last workspace creates a new one only if the last one is non-empty.
  - `SUPER+N` jumps to workspace N and creates the empty workspaces in between if needed.
  - Trailing empty pages and workspaces that are neither current nor visible get pruned. Empty ones in the middle are kept, so the numbers stay stable.
- Each output shows one workspace. `SUPER+N` for a workspace that's visible on another output moves focus to that output.

## 2. Tiling rules (dwindle, Hyprland defaults)

- A new tiled window splits the focused window's box. If the focused window isn't on the current page, it splits the last window on the page instead. The split direction is `w > h ? side-by-side : stacked`, and the new window goes right or bottom. The split ratio is 0.5.
- When a window closes, its sibling takes the parent's box.
- **Gaps are equal**: 12 px between windows and 12 px to the page edge (`gaps = 12`, i.e. `gaps_out = 12`, `gaps_in = 6` per side).
- **Window frames follow the DE design** (`deco.jai`): rounded-lg corners (`rounding = 10`), a 1 px border token (white 10 %) and the accent ring on the focused window. wlroots can't round a client surface, so each window gets a bezel at least `r·(1−1/√2)` thick (3 px at r = 10) in `frame_color` (`#0a0a0a`, the themed terminal background), plus four anti-aliased corner images above the surface. Fullscreen windows have no frame; the frame fades with the window-open animation.
- **Apps are themed to match**: foot uses `assets/config/foot.ini` (same background as the bezel), and the shell sets GTK/libadwaita to dark, Geist fonts and the matching accent (`gsettings`, only inside a lavender session, never on test runs).
- These windows float, centered on the page: dialogs (toplevels with a parent, or with min size equal to max size), and anything toggled with `SUPER+V`.
- `SUPER+F` toggles fullscreen, which covers the page's full output area including the sidebar. `SUPER+J` toggles the split direction of the focused window's parent.
- `SUPER+←/→` changes page like a 3-finger swipe (and creates the next page from a non-empty one). `SUPER+CTRL+←/→` and `SUPER+↑/↓` move focus spatially; moving focus past the edge of the page scrolls to the neighbouring page and focuses its nearest window.
- Windows move with the keyboard: `SUPER+SHIFT+←/→` sends the focused window to the previous/next page of its workspace (creating the next page if needed) and follows it; `SUPER+SHIFT+1..0` sends it to workspace N; `SUPER+SHIFT+↑/↓` and `SUPER+ALT+←/→` swap it with its neighbour. Left clicks always go to the app (floating dialogs move by their own title bar); `SUPER` + right-drag resizes: a floating window changes size, and a tiled one changes its split ratio.
- Focus follows the mouse for tiled windows. Clicking focuses too.

## 3. Input

- Three-finger touchpad swipe works in both axes. The direction locks after 16 px of travel.
  - While the fingers are down, the view tracks them 1:1, with rubber-band resistance at edges where no page can be created. Wherever the fingers are at that moment, they move the whole strip.
  - On release, the view moves to the next or previous page or workspace if the travel is more than 25 % of the screen, or the velocity is above 0.4 px/ms. Otherwise it springs back.
  - The settle animation is a critically damped spring that starts from the release velocity.
- Other swipes (2-finger and 4-finger) and pinch/hold gestures pass through to clients.
- `SUPER + scroll wheel` changes workspace. `SUPER+SHIFT + wheel`, or a horizontal wheel with SUPER, changes page.
- Keyboard: xkb with config `kb_layout`, `kb_variant` and `kb_options`, repeat 25/600.
- Media keys run `wpctl` and `brightnessctl` actions, and the shell shows the new level.

## 4. Animations (compositor)

These follow the motion skill. All of them can be turned off with `animations = false`.

- **Page or workspace change from a key** (keyboard is frequent and must feel instant): 180 ms, ease-out `cubic-bezier(0.32, 0.72, 0, 1)`.
- **Gesture settle**: the spring described above, with stiffness ≈ 900 and damping chosen for critical damping. It can be interrupted: a new gesture grabs the current offset and velocity.
- **Window open**: opacity 0→1 and an 8 px upward slide, 160 ms ease-out. Tiled windows that reflow to new boxes glide there in 180 ms ease-out (only position animates, and the client gets its new size right away).
- No close animation in 1.0.

## 5. Sidebar (`lavender-shell`)

- A layer-shell surface on the top layer, anchored left, top and bottom. It is 52 logical px wide with an exclusive zone, uses the `sidebar` background, and has a 1 px `sidebar-border` line on its right edge.
- **Top**: CPU (icon plus a short `%` label), memory (icon plus `%`), Bluetooth (on/off/connected icon), and Wi-Fi (signal-strength icon, or off/disconnected).
- **Center**: workspaces as a vertical stack of pills numbered 1..N.
  - The active pill uses `primary`, occupied pills use `foreground` at 60 %, and empty pills use `muted-foreground` at 40 %.
  - The active workspace shows page dots under its pill (the current page is highlighted).
  - The active indicator animates between pills with a spring. Clicking a pill switches to that workspace.
- **Bottom**: brightness (icon, hidden if there's no backlight), volume (icon by level or muted), date/time (`HH` over `MM`, then `dd` and `Mon` small; 12-hour mode adds AM/PM), battery (vertical battery icon with `%`, hidden if there's no battery), a hairline, and the **settings** gear.
- **Tooltips** appear to the right of an item on hover: a 500 ms delay the first time, instant after that while you move between items, and a 125 ms ease-out from scale 0.97.
- Clicking an item opens its **popover**. This is an xdg_popup anchored to the item on its right side, 8 px away. Clicking outside or pressing Escape closes it.
  - Opening takes 150 ms ease-out with opacity 0→1 and scale 0.96→1, from an origin at the anchor side. Closing takes 100 ms.
- **Updates**:

  | Data | Interval |
  |---|---|
  | CPU, memory | 1 s, 2 s |
  | Network, Bluetooth | event-driven (`nmcli monitor` / `bluetoothctl` events) with a 10 s fallback poll |
  | Volume, brightness | 2 s poll, and immediately after any change we make |
  | Battery | 10 s |
  | Clock | aligned to minute boundaries |

### Popovers (GNOME quick-settings style, shadcn look)

| Item | Popover |
|---|---|
| Wi-Fi | Switch for the radio; the current network with signal and IP plus a Disconnect button; a scrollable network list (signal, lock, SSID); click to connect; secured unknown networks open an inline password Input with a Connect button; a Rescan button with a spinner |
| Bluetooth | Switch for power; paired devices with a "Connected" badge (click toggles the connection); a Scan button that lists discovered devices for 10 s; clicking one pairs and connects |
| Volume | Slider (0–100 %, 150 % max with a config flag); mute Switch; output device list (radio items) |
| Brightness | Slider |
| Battery | Big %, status (charging, discharging, full), time remaining, power profile segmented control when `powerprofilesctl` exists |
| Date | Long date heading; month Calendar with today highlighted and prev/next buttons |
| CPU / Memory | Current value and a 60-sample sparkline; memory shows used / total GiB |

### Empty-workspace dashboard (bento)
- **When:** the page you are looking at has no windows. It's a BOTTOM-layer surface per output (below windows, so it disappears behind anything that opens) and is not interactive.
- **Row 1:**
  - user card: initials avatar, "Welcome back, <first name>", user@host, uptime badge
  - big clock and date
  - workspace card: number, page x of y, key hints rendered as kbd chips
- **Row 2:**
  - neofetch-style system card: OS, kernel, uptime, pacman packages, shell, WM, resolution, CPU (cores), GPU (Vulkan device), memory, plus a colour-block palette
  - resources: CPU sparkline, memory, disk `/` and swap progress
- **Row 3:** network, power and audio tiles.
- **Motion:** 220 ms ease-out in (opacity, scale 0.985 → 1); 140 ms out. The surface is destroyed once hidden.

### Overview / app launcher (tap SUPER)
- **Trigger:** pressing and releasing the mod key alone (< 600 ms, with no other key, button, scroll or gesture in between) broadcasts `{"event":"overview"}`. `lavenderctl overview` does the same, and `overview_on_tap = false` disables it (an `overview` bind can be added in Settings → Shortcuts).
- **Backdrop:** the screen (wlr-screencopy), downscaled 10× and box-blurred 3× on the CPU, stretched back bilinearly, with black at 58 % on top.
- **Search field:** at the top, focused immediately. Typing replaces the window grid with the app picker; Esc clears the query, then closes.
- **Window grid:** every window of the current workspace (all pages) as a masonry of thumbnails.
  - Aspect ratio is the window's tiled box; there's no overlap; it uses the column count that gives the largest thumbnails within 24 % of the width / 46 % of the height.
  - Thumbnails come from the compositor (`thumbnail <id>`: texture readback, downscaled RGBA), so windows on other pages show too.
  - Hover lifts the card to 1.03 with a lavender ring, and a close button fades in from 0.9 scale at the top right.
  - Clicking focuses the window and scrolls the compositor to its page; the close button closes it.
  - The wheel or a 3-finger swipe changes workspace, and the grid slides 32 px in the direction of travel.
- **App picker:**
  - `.desktop` entries from `XDG_DATA_DIRS`, fuzzy-ranked (fzf-style subsequence with word-start, consecutive and prefix bonuses; weak tail matches dropped). Best match first.
  - Grid of 116×112 tiles. PNG icons, SVG icons rasterised once via `rsvg-convert` into `~/.cache/lavender/icons`, otherwise lettered tiles.
  - Arrow keys move the selection instantly; Enter or click launches.
- **Launch placement:** `exec` records the process session of each launch. The first windows of that session open on the workspace and page where they were launched, even if you move elsewhere before they map.

### Screenshots (Print, SUPER+SHIFT+S)
- **Trigger:** `screenshot [area|screen]` broadcasts `{"event":"screenshot","mode":...}`. Print and SUPER+SHIFT+S select an area and SHIFT+Print takes the whole screen. All of them can be rebound in Settings → Shortcuts.
- **Selecting:** the shell freezes the focused output (wlr-screencopy, full resolution). It shows the frozen frame on an overlay layer surface with a crosshair cursor and a black 45 % dim.
  - A hint pill at the top centre says "Drag to select an area", with `enter` for full screen and `esc` to cancel.
  - Dragging cuts the selection out of the dim, draws a 2 px accent outline just outside it, and shows a mono size pill below it in physical px.
  - A click without a drag selects nothing. Esc or a right click cancels, and a lock request cancels too.
- **Result:** on release the area is cropped in physical pixels and the frozen frame is dropped. A worker thread writes the PNG to `<XDG_PICTURES_DIR>/Screenshots/Screenshot From YYYY-MM-DD HH-MM-SS.png`, falling back to `~/Pictures`, and adds a ` (n)` suffix on collision. It then runs `wl-copy --type image/png`. `$LAVENDER_SCREENSHOT_DIR` overrides the folder (tests).
- **Toast:** a bottom-centre card with a thumbnail, "Screenshot saved" and "Copied to clipboard · ~/Pictures/Screenshots", or a destructive "Screenshot failed" variant. The surface passes all input through.
- **Motion:** the dim fades in over 150 ms. The selection follows the pointer 1:1. After the capture the dim fades out over 120 ms around the kept area. The toast comes in over 150 ms (opacity, scale 0.96 → 1), holds 2.4 s and leaves over 120 ms. Cancelling is instant.
- **Limit:** only the focused output is captured.

### Lock screen (SUPER+L) and login screen
- **Same design as the overview:** blurred screen (lock) or a static ambient lavender glow (login, nothing to blur yet), 58 % dim, centred clock, avatar, a hero password field (the same `hero_field` component as the overview search) and a status line. Content fades in 160 ms from 0.98; the backdrop is opaque from the first frame. A wrong password shakes the field (decaying, 320 ms) and turns it destructive.
- **Lock (ext-session-lock-v1):**
  - SUPER+L → compositor `lock` command → shell event. The shell captures and blurs the screen, then locks.
  - While locked, the compositor draws only lock surfaces over a solid cover, routes input only to them, and disables binds, exec and the SUPER tap.
  - PAM (`/etc/pam.d/lavender` → `auth include login`, falling back to `login`) runs on a worker thread.
  - If the shell dies while locked, the session stays locked; the restarted shell sees `"locked":true` in state and locks again so you can unlock. Shell restarts back off exponentially and never give up.
- **Login (greetd):**
  - `/etc/greetd/config.toml` runs `lavender-greeter` → `lavender --greeter` → `lavender-shell --greeter`.
  - Accounts are uid 1000–59999 with a login shell. ←/→ or click switches accounts (instant); the password field is focused immediately.
  - On success the greeter calls `start_session` with `lavender-session` and exits; the compositor exits within 50 ms and greetd starts the session.
- **Startup priority** (measured with `LAVENDER_TRACE_STARTUP=1`):
  - The compositor creates its socket and spawns the shell before initialising wlroots, so both start in parallel. The parent `WAYLAND_DISPLAY` is restored around backend creation so we don't nest into ourselves.
  - The shell initialises Vulkan before its first roundtrip, uses a persistent pipeline cache, and starts system pollers only after its first frame.

### Settings (sidebar gear, SUPER+comma, `lavenderctl settings [page|close]`)
- **Stage**: same as the overview: blurred screen + 58 % dim, one centred dialog (≤ 1120 × 780, rounded-xl, border), open 160 ms ease-out (opacity + scale 0.96 → 1), close 120 ms. Escape (clears a focused field / the search first) or a click outside closes it.
- **Layout (after T3 Code's settings)**: a 240 px sidebar one step brighter than the content, with the title, a search field (typing anywhere searches; ↑/↓ and Enter pick a match) and grouped pages; the content column has the page title and description, then titled sections of rounded group cards whose rows read "title + description … control".
- **Pages**: Appearance (wallpaper grid, solid colour, accent, corner radius, gaps, animations) · Desktop & Workspaces (SUPER-tap overview, dashboard, swipe fingers, invert, terminal) · Displays (per-output scale, brightness) · Sound (volume, mute, output device) · Keyboard (layout, repeat rate/delay) · Shortcuts (every binding editable) · Mouse & Touchpad (speed, cursor size, natural scroll, tap) · Power (battery, power mode) · Wi-Fi · Bluetooth · Privacy & Lock (lock after N min idle, lock now) · Date & Time (24-hour clock, time zone) · About.
- **Applying**: a change updates the shell at once, is written to the config file (batched ≤ 1 write per 120 ms, comments kept) and followed by `reload`; the compositor re-applies gaps, frames, input, output scale and background, then broadcasts `{"event":"config"}` to every shell.
- **Wallpaper**: a per-output BACKGROUND layer surface showing `wallpaper = builtin:<name> | <path>` (default `builtin:lavender`), decoded and cover-cropped to the output's pixel size on a worker thread, crossfading 260 ms on change. `wallpaper =` (empty) shows the solid `background` colour instead. Six wallpapers ship in `assets/wallpapers` (generated by `tools/gen_wallpapers.py`); images in ~/Pictures, ~/Pictures/Wallpapers, ~/.local/share/backgrounds and /usr/share/backgrounds are listed too.
- **Shortcuts page**: every binding grouped (System, Windows, Pages & workspaces, Custom commands, Media keys). Click a shortcut, press the new keys: the compositor pauses its binds while recording (`set binds off`, at most 20 s), Esc cancels, Backspace removes it, a plain letter needs a modifier. A combination already in use asks Replace / Cancel. Changed shortcuts get a reset button; rows can be removed; "Add shortcut" offers built-in actions or a custom command; "Reset all" restores the defaults. Each change writes the complete list to the config (`default_binds = false`, `config_set_binds`) and reloads, so it is live at once and survives restarts. The dashboard's key hints follow the live bindings.
- **Idle lock**: the compositor locks after `idle_lock` minutes without input, unless a client inhibits idle.

### GNOME app stack and default apps
- **Same apps as GNOME**: Nautilus for folders (`xdg-open`, gio) and for "Show in folder" in browsers (it owns `org.freedesktop.FileManager1`); the modern GNOME (GTK4/libadwaita, Nautilus-based) file chooser for every open/save dialog via xdg-desktop-portal-gnome; Loupe, Papers, Text Editor, Showtime, Decibels and File Roller as defaults.
- **Session plumbing (compositor, real sessions only)**: children get `GTK_USE_PORTAL=1` and `GDK_DEBUG=portals` (GTK3/GTK4 use the portal file chooser); the activation environment is exported to D-Bus/systemd; `lavender-session.target` (created in `~/.config/systemd/user` if missing) binds `graphical-session.target`, which xdg-desktop-portal-gnome requires; drop-ins keep `GDK_DEBUG`/`GTK_USE_PORTAL` away from the portal backends (they would otherwise wait 25 s on themselves); portals running with a stale environment are restarted.
- **Portal preferences**: `~/.config/xdg-desktop-portal/lavender-portals.conf` (written once): gnome, then gtk; wlr for screenshots and screencasts.
- **Defaults** live in `~/.config/mimeapps.list`. At session start, categories without a choice get the most-preferred installed GNOME app; choices lavender made itself (`~/.local/state/lavender/auto-defaults`) are upgraded when a more-preferred app is installed later; the user's choices are never touched.
- **Settings → Default Apps**: a select per category (Files, Web, Mail, Text, Images, Video, Music, Documents, Archives, Terminal) listing installed apps that declare the MIME types (GNOME apps first); a warning card with the install command when Nautilus or xdg-desktop-portal-gnome is missing (and a warning icon on the nav item); a "GNOME integration" status section.
- **Floating dialogs size themselves**: dialogs get a 0×0 first configure, the compositor follows their geometry and keeps them centred until the user moves or resizes them.

## 6. lilac (UI library)

- **Renderer**: Vulkan 1.2 with one pipeline. It draws instanced quads through an SDF fragment shader: rounded rect, per-side border, drop shadow (analytic blur), and glyph or icon from an R8 atlas. Each instance carries its clip rect.
  - Rendering is premultiplied alpha in sRGB space, to match the web.
  - Each surface gets one swapchain. Surfaces render at the output's buffer scale.
- **Layout**: Clay 0.14, compiled as a static C lib and called through generated bindings plus `clay_glue.jai`.
- **Text**: FreeType rasterizes into a glyph atlas with shelf packing. The fonts are Geist (400/500/600) and the Lucide icon font for icons.
- **Theme**: shadcn neutral dark tokens. See the shadcn-design skill.
- **Images and motion groups**: RGBA textures (draws are batched per texture). A `Decl.scale`/`Decl.opacity` group scales and fades an element and its subtree at render time without a re-layout; it's used for press feedback (0.97), hover lifts and enter/exit transitions.
- **Components**: Button (default, secondary, outline, ghost, destructive; sizes sm/default/icon), Switch, Slider, Card, Separator, Badge, Tooltip, Popover frame, Input (single line, caret, selection, password mask), ListItem, Progress, Spinner, Calendar, Sparkline, ScrollArea, SegmentedControl, Icon and Label.
- **Motion**: tweens (cubic-bezier) and springs, keyed by element id, that can be retargeted. Redraws are only requested while something is animating.

## 7. IPC

- A Unix socket at `$XDG_RUNTIME_DIR/lavender/$WAYLAND_DISPLAY.sock`. Requests are newline-delimited commands, and replies are a single JSON line.
- `subscribe` turns the connection into an event stream. A `{"event":"state",...}` line goes out on every layout or focus change.
- Commands:
  - **Navigation**: `workspace <n|next|prev>`, `page <n|next|prev>`, `focus <dir>`, `move <dir>`, `move-to-workspace <n>`, `move-to-page <next|prev>`
  - **Windows and processes**: `exec <cmd>`, `close`, `fullscreen`, `float`, `togglesplit`
  - **Queries**: `get-state`, `get-windows` (boxes for tests)
  - **Testing**: `gesture-sim <dx> <dy> [ms]` (a synthetic swipe), `dispatch <bind-name>`
  - **Session**: `reload` (then broadcasts `{"event":"config"}`), `quit`, `lock`, `overview [open|close|toggle]`, `settings [page|close]`, `screenshot [area|screen]`
  - **Testing**: `pointer-move x y`, `pointer-click x y [right]`, `pointer-drag x0 y0 x1 y1 [hold]`, `pointer-release`, `pointer-scroll x y dy`, `debug-output add|remove` (headless)

## 8. Config

`~/.config/lavender/lavender.conf` uses `key = value` lines, `#` comments, and `bind = MODS, KEY, command args` lines whose commands are the IPC commands. The defaults ship in `assets/lavender.conf`. Settings: `mod`, `terminal`, `launcher`, `gaps` (or `gaps_in`/`gaps_out`), `border_size`, `rounding`, `frame_color`, `accent`, `active_border`, `inactive_border`, `background`, `wallpaper`, `animations`, `gesture_fingers`, `gesture_invert`, `overview_on_tap`, `default_binds`, `dashboard`, `clock_24h`, `idle_lock`, `kb_*`, `repeat_rate`, `repeat_delay`, `pointer_speed`, `natural_scroll`, `tap_to_click`, `cursor_size`, `output_scale.<name>`, `exec_once`, and `bind`. The settings dialog edits the same file (`config_set_line` replaces a key in place).

Default binds:

| Key | Action |
|---|---|
| SUPER+Return | terminal (`foot`) |
| SUPER+D | launcher (`fuzzel`) |
| SUPER+Q | close |
| SUPER+F | fullscreen |
| SUPER+V | float |
| SUPER+J | togglesplit |
| SUPER (tap) | overview and app search |
| SUPER+←/→ | page (like a swipe) |
| SUPER+↑/↓, SUPER+CTRL+←/→ | focus |
| SUPER+SHIFT+←/→ | move window to the previous/next page |
| SUPER+ALT+←/→ | swap window with its neighbour |
| SUPER+SHIFT+↑/↓ | move (swap) |
| SUPER+CTRL+↑/↓ | workspace |
| SUPER+1..0 | workspace |
| SUPER+SHIFT+1..0 | move-to-workspace |
| SUPER+SHIFT+E | quit |
| SUPER+SHIFT+R | reload |
| SUPER+L | lock |
| SUPER+comma | settings |
| Print, SUPER+SHIFT+S | screenshot of an area |
| SHIFT+Print | screenshot of the screen |

## 9. Supported protocols (compositor)

- **Core and shell**: wl_compositor, subcompositor, xdg-shell (including popups and grabs), wlr-layer-shell, xdg-decoration (forced server-side, so no titlebars)
- **Input and focus**: wl_seat, pointer-gestures, relative-pointer, pointer-constraints, cursor-shape, xdg-activation, idle-inhibit
- **Buffers and timing**: linux-dmabuf, viewporter, presentation-time, single-pixel-buffer, fractional-scale
- **Clipboard**: data-device and primary-selection
- **Screen capture**: wlr-screencopy and export-dmabuf (so grim works)
- **Outputs**: wlr-output-management (read-only is acceptable)
- XWayland is out of scope for 1.0.

## 10. Non-goals for 1.0

XWayland, a lock screen, notifications, a settings app, multi-GPU, and close animations.
