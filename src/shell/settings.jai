// Settings dialog (sidebar gear, SUPER+comma, `lavenderctl settings [page]`).
//
// Same stage as the overview: the screen is captured and blurred behind a dim layer. On top sits one dialog laid out
// like T3 Code's settings: a 240 px sidebar (a step brighter than the content, search first, grouped pages) and a
// scrolling content column of titled sections. Each section is a rounded group card whose rows read
// "title + description … control". Every change is applied at once through prefs_set() (shell) + `reload` (compositor).
//
// Motion (motion skill): open 160 ms ease-out (backdrop fade, dialog opacity + scale 0.96 → 1), close 120 ms.
// Page switches, search filtering and keyboard navigation are instant: they are frequent, keyboard-driven actions.

Settings_Page :: enum u8 { APPEARANCE; DESKTOP; DISPLAYS; SOUND; KEYBOARD; SHORTCUTS; MOUSE; POWER; WIFI; BLUETOOTH; APPS; PRIVACY; DATETIME; ABOUT; }

Page_Info :: struct { id: string; title: string; desc: string; icon: Icon; group: string; keywords: string; }

PAGES :: Page_Info.[
    .{"appearance", "Appearance", "Wallpaper, accent colour and how windows look", .PALETTE, "Personalisation", "wallpaper background image theme colour accent corners radius rounding gaps animations motion"},
    .{"desktop", "Desktop & Workspaces", "Overview, gestures, dashboard and default apps", .LAYOUT_DASHBOARD, "Personalisation", "workspace pages overview super gesture swipe fingers dashboard bento terminal launcher apps"},
    .{"displays", "Displays", "Scale and brightness", .MONITOR, "Devices", "monitor screen resolution scale scaling hidpi brightness"},
    .{"sound", "Sound", "Volume and output device", .VOLUME_2, "Devices", "audio volume mute speaker headphones output"},
    .{"keyboard", "Keyboard", "Layout and key repeat", .KEYBOARD, "Devices", "layout language xkb repeat delay rate typing"},
    .{"shortcuts", "Shortcuts", "Change, add or remove any keyboard shortcut", .COMMAND, "Devices", "shortcuts keybindings keyboard binds hotkeys keys super combination overview drag"},
    .{"mouse", "Mouse & Touchpad", "Pointer speed, scrolling and tapping", .MOUSE, "Devices", "pointer cursor speed acceleration natural scroll tap click touchpad size"},
    .{"power", "Power", "Battery and power mode", .BATTERY_FULL, "Devices", "battery power profile saver performance balanced charging"},
    .{"wifi", "Wi-Fi", "Wireless networks", .WIFI, "Connections", "network wireless internet nmcli ssid password"},
    .{"bluetooth", "Bluetooth", "Devices and pairing", .BLUETOOTH, "Connections", "pair devices headphones speaker mouse keyboard"},
    .{"apps", "Default Apps", "Which apps open folders, links and files", .APP_WINDOW, "Apps", "default apps applications open with files folder file manager nautilus explorer browser web mail text editor images photos video music pdf documents archives zip terminal file chooser dialogs portal gnome"},
    .{"privacy", "Privacy & Lock", "Screen lock", .LOCK_KEYHOLE, "System", "lock screen idle password security privacy"},
    .{"datetime", "Date & Time", "Clock format and time zone", .CALENDAR_CLOCK, "System", "time date clock 24 hour 12 hour am pm timezone"},
    .{"about", "About", "This system", .INFO, "System", "system info version hardware os kernel cpu gpu memory disk hostname"},
];

settings: struct {
    surface:       *Surface;
    closing:       bool;
    closed_at:     float64;
    pending:       bool;
    cancelled:     bool;
    pending_since: float64;
    backdrop:      *Image;
    output:        *Output_Info;
    page:          Settings_Page;
    search:        Text_Buffer;
    walls:         [..] Wall_Item;
    walls_scanned: bool;
    term_buf:      Text_Buffer;
    select_open:   int = -1;     // which app picker (Default Apps) is open
    // Shortcuts page
    drawn_page:    Settings_Page;
    redraw_twice:  bool;         // something changed outside a click/key frame (recorded combo): draw once more
    sc_rec:        int = -1;     // bind index being recorded, -2 = a new shortcut (sc_new_cmd), -1 = none
    sc_new_cmd:    string;
    sc_conflict:   int = -1;     // bind that already has the recorded combo (asks Replace / Cancel)
    sc_conflict_for: int;
    sc_pending_mods: u32;
    sc_pending_key: string;
    sc_add_open:   bool;
    sc_custom_open: bool;
    sc_custom_buf: Text_Buffer;
    sc_message:    string;
    sc_message_at: float64;
    select_hit:    bool;         // the pointer is over an open picker (so a click there doesn't close the dialog)
    kb_buf:        Text_Buffer;
    // per-build counters for element ids
    row_i, group_i, rows_in_group: int;
};

Wall_Item :: struct { value: string; path: string; name: string; thumb: *Image; requested: bool; failed: bool; }

SET_SIDEBAR_W :: 240.0;
SET_HEADER_H  :: 96.0;

settings_open :: (page_id := "") {
    for PAGES if it.id == page_id settings.page = xx it_index;
    if settings.surface && !settings.closing { surface_mark_dirty(settings.surface); return; }
    if settings.pending { settings.cancelled = false; return; }
    if settings.surface settings_reap(force = true);
    if overview.surface overview_close();
    if popover.surface popover_close(immediate = true);
    tooltip_hide();
    prefs_load();
    o: *Output_Info;
    for comp.outputs if it.focused o = output_by_name(it.name);
    if !o && wl.outputs.count o = wl.outputs[0];
    settings.output = o;
    settings.pending = true;
    settings.cancelled = false;
    settings.pending_since = now_ms();
    settings.search.data.count = 0;
    text_set(*settings.term_buf, prefs.terminal);
    text_set(*settings.kb_buf, prefs.kb_layout);
    capture_output_blurred(ifx o then o.wl else null, (img: *Image) {
        if !settings.pending { image_destroy(img); return; }
        settings.pending = false;
        if settings.cancelled { image_destroy(img); settings.cancelled = false; return; }
        settings.backdrop = img;
        settings_map();
    });
}

settings_toggle :: () {
    if settings.surface && !settings.closing settings_close();
    else settings_open();
}

settings_tick :: () {
    if settings.pending && now_ms() - settings.pending_since > OV_CAPTURE_TIMEOUT {
        settings.pending = false;
        if settings.cancelled { settings.cancelled = false; return; }
        settings_map();
    }
}

settings_close :: () {
    if !settings.surface || settings.closing return;
    sc_finish_recording();
    settings.sc_add_open = false; settings.sc_custom_open = false; settings.sc_conflict = -1;
    settings.closing = true;
    settings.closed_at = now_ms();
    set_input_region(settings.surface, 0, 0, 0, 0);
    zwlr_layer_surface_v1_set_keyboard_interactivity(settings.surface.layer, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
    surface_mark_dirty(settings.surface);
    surface_mark_dirty(bar_surface);
}

settings_reap :: (force := false) {
    if !settings.surface || !settings.closing return;
    if !force && now_ms() - settings.closed_at < 120 * motion_slowmo + 20 return;
    surface_destroy(settings.surface);
    settings.surface = null;
    settings.closing = false;
    image_destroy(settings.backdrop); settings.backdrop = null;
    for * settings.walls { image_destroy(it.thumb); free(it.value); free(it.path); free(it.name); }
    array_reset(*settings.walls);
    settings.walls_scanned = false;
}

settings_key :: (sym: u32, utf8: string) {
    s := settings.surface;
    if !s || settings.closing return;
    if settings.sc_rec != -1 { shortcut_key(sym); s.dirty = true; settings.redraw_twice = true; return; }
    if sym == XKB_Escape {
        if s.ui.focus_id != 0 { s.ui.focus_id = 0; s.dirty = true; return; }
        if settings.search.data.count { settings.search.data.count = 0; s.dirty = true; return; }
        settings_close();
        return;
    }
    array_add(*s.ui.keys, .{sym = sym, utf8 = copy_string(utf8)});
    s.dirty = true;
}

settings_next_deadline :: () -> float64 {
    if settings.pending return settings.pending_since + OV_CAPTURE_TIMEOUT + 1;
    if settings.surface && settings.closing return settings.closed_at + 140 * motion_slowmo;
    return 0;
}

// ---------------------------------------------------------------- build

#scope_file

settings_map :: () {
    s := surface_new(.BAR, build_settings);
    s.clear = .[0, 0, 0, 0];
    settings.surface = s;
    settings.closing = false;
    make_layer_surface(s, "lavender-settings", 0, 1 | 2 | 4 | 8, -1, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE,
                       layer = ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, output = ifx settings.output then settings.output.wl else null);
    surface_mark_dirty(bar_surface);   // the gear shows the dialog is open
}

text_set :: (b: *Text_Buffer, s: string) {
    b.data.count = 0;
    for i: 0..s.count-1 array_add(*b.data, s[i]);
}

// Settings palette: the sidebar is a step brighter than the content (T3 Code look), groups are faint cards.
SET_CONTENT_BG :: #run rgb(0x0c0c0c, 0.97);
SET_SIDEBAR_BG :: #run rgb(0x1a1a1a, 0.98);
SET_GROUP_BG   :: #run rgb(0xffffff, 0.025);
SET_GROUP_BORDER :: #run rgb(0xffffff, 0.07);
SET_DIVIDER    :: #run rgb(0xffffff, 0.05);

build_settings :: (s: *Surface) {
    t: float;
    if settings.closing t = tween(anim_key("set-open"), 0, 120, EASE_OUT);
    else                t = tween(anim_key("set-open"), 1, 160, EASE_OUT, initial = 0);
    W := cast(float) s.width;
    H := cast(float) s.height;
    settings.row_i = 0; settings.group_i = 0;
    // Hit-testing uses the previous frame's layout: after a scroll, click or key, draw once more so the next
    // interaction (and the test layout dump) sees the new page / positions.
    if ui.scroll_y != 0 || ui.released || ui.keys.count || settings.page != settings.drawn_page || settings.redraw_twice ui.animating = true;
    settings.redraw_twice = false;
    settings.drawn_page = settings.page;

    handle_keys();

    root := box("set-root", .{w = GROW, h = GROW});
    {
        box("set-back", .{floating = true, float_to_root = true, w = fixed(W), h = fixed(H), opacity = t, float_z = -1});
        if settings.backdrop leaf("set-blur", .{w = fixed(W), h = fixed(H), image = settings.backdrop});
        else                 leaf("set-solid", .{w = fixed(W), h = fixed(H), bg = theme.background});
        leaf("set-dim", .{floating = true, float_z = -1, float_attach_self = .CLAY_ATTACH_POINT_LEFT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_LEFT_TOP,
                         w = fixed(W), h = fixed(H), bg = rgb(0x000000, 0.58)});
    }

    dw := min(W - 96, 1120.0);
    dh := min(H - 96, 780.0);
    box("set-stage", .{w = fixed(W), h = fixed(H), ax = .CENTER, ay = .CENTER});
    dialog := make_id("set-dialog");
    boxe(dialog, .{w = fixed(dw), h = fixed(dh), radius = rad_all(RADIUS_XL), bg = SET_CONTENT_BG, border = theme.border, border_w = 1,
                   shadow = .LG, clip_x = true, clip_y = true, scale = 0.96 + 0.04 * t, opacity = t});
    on_dialog := hovered(dialog);

    build_sidebar(dh);
    {
        // fixed heights: a clipped GROW column would otherwise still be sized by its content (Clay) and push the
        // dialog taller than the screen
        box("set-main", .{col = true, w = GROW, h = fixed(dh)});
        build_page_header();
        page := settings.page;
        box("set-scroll", .{col = true, w = GROW, h = fixed(dh - SET_HEADER_H), clip_y = true, pad = .[32, 32, 4, 40], gap = 28}, index = cast(int) page);
        inner_w := dw - SET_SIDEBAR_W - 64;
        if page == {
            case .APPEARANCE; page_appearance(inner_w);
            case .DESKTOP;    page_desktop();
            case .DISPLAYS;   page_displays();
            case .SOUND;      page_sound();
            case .KEYBOARD;   page_keyboard();
            case .SHORTCUTS;  page_shortcuts();
            case .MOUSE;      page_mouse();
            case .POWER;      page_power();
            case .WIFI;       page_embed("set-wifi", pop_wifi);
            case .BLUETOOTH;  page_embed("set-bt", pop_bluetooth);
            case .APPS;       page_apps();
            case .PRIVACY;    page_privacy();
            case .DATETIME;   page_datetime();
            case .ABOUT;      page_about();
        }
    }
    if ui.released && !settings.select_hit && settings.sc_add_open && !hovered(make_id("sc-add")) settings.sc_add_open = false;
    if ui.released && !settings.select_hit && settings.select_open >= 0 && !hovered(make_id("set-sel", settings.select_open)) settings.select_open = -1;
    if ui.released && !on_dialog && !settings.select_hit && !settings.closing settings_close();
    settings.select_hit = false;
    dump_layout_settings();
}

// Tests: with LAVENDER_SHELL_LAYOUT_DUMP set, write element boxes to <path>.settings (surface coordinates).
dump_layout_settings :: () {
    path := env("LAVENDER_SHELL_LAYOUT_DUMP");
    if !path return;
    b: String_Builder; b.allocator = temp;
    print_to_builder(*b, "{\"page\":\"%\",\"search\":%", PAGES[cast(int) settings.page].id, json_str(text_buffer_string(*settings.search)));
    first := false;
    add :: (name: string, e: Clay_ElementId) #expand {
        x, y, w, h, found := element_box(e);
        if !found return;
        if !first append(*b, ",");
        first = false;
        print_to_builder(*b, "\"%\":[%,%,%,%]", name, x, y, w, h);
    }
    for string.["set-dialog", "set-side", "set-nav", "set-user", "set-main", "set-close", "set-search", "set-24h", "set-anim", "set-dash", "set-gaps"]
        add(it, make_id(it));
    for PAGES add(tprint("nav-%", it.id), make_id("set-nav-item", it_index));
    for 0..settings.walls.count add(tprint("wall%", it), make_id("set-wall", it));
    for ACCENTS add(tprint("accent-%", to_lower_copy(it.name,, temp)), make_id("set-acc", it_index));
    for 0..3 add(tprint("radius%", it), make_id("set-radius-opt", it));
    for 0..DEFAULT_CATEGORIES.count-1 add(tprint("sel%", it), make_id("set-sel", it));
    add("sel99", make_id("set-sel", 99));
    seen: [..] string; seen.allocator = temp;
    for b, i: prefs.binds {
        dup := false; for seen if it == b.command dup = true;
        if dup continue;
        array_add(*seen, b.command);
        add(tprint("sc:%", b.command), make_id("sc-combo", i + 1000));
    }
    add("sc-new", make_id("sc-combo", -2 + 1000));
    for string.["sc-add", "sc-reset", "sc-replace", "sc-cancel"] add(it, make_id(it));
    add("sc-act-custom", make_id("sc-act", 999));
    for SC_ACTIONS add(tprint("sc-act:%", it.command), make_id("sc-act", it_index));
    print_to_builder(*b, ",\"recording\":%,\"conflict\":%", settings.sc_rec, settings.sc_conflict);
    if settings.select_open >= 0 for 0..30 add(tprint("item%", it), make_id("set-sel-item", settings.select_open * 100 + it));
    append(*b, "}");
    write_entire_file(tprint("%.settings", path), builder_to_string(*b,, temp));
}

handle_keys :: () {
    if ui.focus_id != 0 return;   // a text input owns the keys
    for k: ui.keys {
        q := text_buffer_string(*settings.search);
        if k.sym == XKB_BackSpace {
            while settings.search.data.count > 0 {
                c := settings.search.data[settings.search.data.count - 1];
                settings.search.data.count -= 1;
                if (c & 0xc0) != 0x80 break;
            }
        } else if k.sym == XKB_Return || k.sym == XKB_KP_Enter {
            m := matches(q);
            if m.count { settings.page = m[0]; settings.search.data.count = 0; }
        } else if k.sym == XKB_Up || k.sym == XKB_Down {
            m := matches(q);
            cur := -1;
            for m if it == settings.page cur = it_index;
            n := ifx k.sym == XKB_Down then cur + 1 else cur - 1;
            if m.count settings.page = m[clamp(n, 0, m.count - 1)];
        } else if k.utf8.count && k.utf8[0] >= 0x20 && k.utf8[0] != 0x7f {
            if k.utf8 == "/" && !q.count continue;   // "/" focuses search (it is always focused while no input is)
            for i: 0..k.utf8.count-1 array_add(*settings.search.data, k.utf8[i]);
        }
    }
    array_reset_keeping_memory(*ui.keys);   // consumed here; inputs get keys only while focused
}

// Pages matching the search (all pages when it is empty), in sidebar order.
matches :: (q: string) -> [..] Settings_Page {
    out: [..] Settings_Page;
    out.allocator = temp;
    lq := to_lower_copy(q,, temp);
    for PAGES {
        if !q.count || contains(to_lower_copy(it.title,, temp), lq) || contains(it.keywords, lq) || fuzzy_score(to_lower_copy(it.title,, temp), lq) > 0
            array_add(*out, xx it_index);
    }
    return out;
}

build_sidebar :: (dh: float) {
    box("set-side", .{col = true, w = fixed(SET_SIDEBAR_W), h = fixed(dh), bg = SET_SIDEBAR_BG, pad = .[12, 12, 16, 12], gap = 12});
    {
        // right border (sidebar-border)
        leaf("set-side-line", .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_RIGHT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_RIGHT_TOP,
                                w = fixed(1), h = pct(1), bg = theme.sidebar_border});
    }
    {
        box("set-brand", .{gap = 10, ay = .CENTER, pad = .[6, 6, 0, 4]});
        {
            box("set-logo", .{w = fixed(28), h = fixed(28), radius = rad_all(RADIUS_MD), bg = with_alpha(accent, 0.16),
                              border = with_alpha(accent, 0.35), border_w = 1, ax = .CENTER, ay = .CENTER});
            icon(.SETTINGS_2, ICON_SM, accent);
        }
        {
            box("set-brand-t", .{col = true, gap = 0});
            text("Settings", TEXT_SM, theme.foreground, .SANS_SEMIBOLD);
            text("lavender", TEXT_XS, theme.muted_foreground);
        }
    }
    // search (typing anywhere goes here unless a text field has focus)
    q := text_buffer_string(*settings.search);
    {
        searching := ui.focus_id == 0;
        box("set-search", .{w = GROW, h = fixed(32), pad = .[8, 8, 0, 0], gap = 8, ay = .CENTER, radius = rad_all(RADIUS_MD),
                            bg = rgb(0xffffff, 0.04), border = ifx q.count then with_alpha(theme.ring, 0.6) else rgb(0xffffff, 0.06), border_w = 1});
        icon(.SEARCH, ICON_SM, with_alpha(theme.muted_foreground, 0.8));
        if q.count text(q, TEXT_SM, theme.foreground); else text("Search", TEXT_SM, theme.muted_foreground);
        if q.count && searching leaf("set-caret", .{w = fixed(1.5), h = fixed(16), bg = theme.foreground});
        leaf("set-search-fill", .{w = GROW, h = fixed(1)});
        if q.count { if icon_button("set-search-x", .X, size = .ICON_SM, color = theme.muted_foreground) settings.search.data.count = 0; }
        else kbd("/", 7);
    }
    {
        box("set-nav", .{col = true, w = GROW, h = GROW, gap = 2, clip_y = true});
        m := matches(q);
        if q.count && !m.count {
            box("set-nores", .{w = GROW, pad = .[8, 8, 24, 24], ax = .CENTER});
            text("No settings found", TEXT_XS, theme.muted_foreground);
        }
        last_group := "";
        for p: m {
            info_ := PAGES[cast(int) p];
            if !q.count && info_.group != last_group {
                last_group = info_.group;
                box("set-grp", .{pad = .[8, 8, ifx p == .APPEARANCE then 4.0 else 14.0, 6]}, index = cast(int) p);
                text(info_.group, TEXT_XS, theme.muted_foreground, .SANS_MEDIUM);
            }
            e := make_id("set-nav-item", cast(int) p);
            hov, held, clicked := interact(e);
            active := p == settings.page;
            if clicked { settings.page = p; ui.focus_id = 0; }
            bg := ifx active then theme.sidebar_accent else ifx hov then with_alpha(theme.sidebar_accent, 0.55) else Color.{};
            boxe(e, .{w = GROW, h = fixed(32), pad = .[8, 8, 0, 0], gap = 10, ay = .CENTER, radius = rad_all(RADIUS_MD), bg = bg, scale = press_scale(e, held)});
            icon(info_.icon, ICON_SM, ifx active then accent else theme.muted_foreground);
            text(info_.title, TEXT_SM, ifx active || hov then theme.foreground else with_alpha(theme.foreground, 0.82), .SANS_MEDIUM);
            if p == .APPS && !nautilus_installed() {
                leaf("set-nav-fill", .{w = GROW, h = fixed(1)});
                icon(.TRIANGLE_ALERT, 14, theme.warning);   // Nautilus missing: see the page
            }
        }
    }
    // signed-in user (left out on short screens so every page stays visible in the nav)
    if dh >= 860 {
        box("set-user", .{w = GROW, gap = 10, ay = .CENTER, pad = .[6, 6, 10, 2]});
        {
            box("set-av", .{w = fixed(30), h = fixed(30), radius = rad_all(15), bg = with_alpha(accent, 0.18), border = with_alpha(accent, 0.4), border_w = 1, ax = .CENTER, ay = .CENTER});
            text(initials(info.real_name), TEXT_XS, accent, .SANS_SEMIBOLD);
        }
        {
            box("set-user-t", .{col = true, w = GROW});
            text(info.real_name, TEXT_SM, theme.foreground, .SANS_MEDIUM);
            text(tprint("%@%", info.user, info.host), TEXT_XS, theme.muted_foreground);
        }
    }
}

build_page_header :: () {
    p := PAGES[cast(int) settings.page];
    box("set-head", .{w = GROW, h = fixed(SET_HEADER_H), pad = .[32, 20, 24, 20], gap = 12, ay = .START});
    {
        box("set-head-t", .{col = true, w = GROW, gap = 4});
        text(p.title, TEXT_LG + 2, theme.foreground, .SANS_SEMIBOLD);
        text(p.desc, TEXT_SM, theme.muted_foreground);
    }
    if icon_button("set-close", .X, color = theme.muted_foreground) settings_close();
}

// ---------------------------------------------------------------- building blocks

section :: (title: string, action_label := "") -> action_clicked: bool {
    settings.group_i += 1;
    box("set-sec-h", .{w = GROW, pad = .[4, 4, 0, 0], ay = .CENTER}, index = settings.group_i);
    text(title, TEXT_BASE, theme.foreground, .SANS_SEMIBOLD);
    leaf("set-sec-fill", .{w = GROW, h = fixed(1)}, index = settings.group_i);
    if action_label return button("set-sec-act", action_label, .GHOST, .SM, index = settings.group_i);
    return false;
}

// A group card; rows inside it are separated by hairlines. Closes at the end of the caller's scope.
group :: () #expand {
    settings.group_i += 1;
    settings.rows_in_group = 0;
    ui_open(make_id("set-group", settings.group_i), .{col = true, w = GROW, radius = rad_all(RADIUS_XL), bg = SET_GROUP_BG, border = SET_GROUP_BORDER, border_w = 1});
    `defer ui_close();
}

// title + description on the left; whatever the caller emits next goes on the right. Closes at the caller's scope end.
row :: (title: string, desc := "") #expand {
    if settings.rows_in_group > 0 leaf("set-div", .{w = GROW, h = fixed(1), bg = SET_DIVIDER}, index = settings.row_i);
    settings.rows_in_group += 1;
    settings.row_i += 1;
    ui_open(make_id("set-row", settings.row_i), .{w = GROW, pad = .[16, 16, 12, 12], gap = 24, ay = .CENTER});
    `defer ui_close();
    {
        box("set-row-t", .{col = true, w = GROW, gap = 3}, index = settings.row_i);
        text(title, TEXT_SM, theme.foreground, .SANS_MEDIUM);
        if desc text(desc, TEXT_XS, theme.muted_foreground);
    }
}

value_text :: (s: string) { text(s, TEXT_SM, theme.muted_foreground); }

seg_fixed :: (name: string, options: [] string, selected: int, w := 280.0) -> int {
    box("set-seg-w", .{w = fixed(w)}, index = settings.row_i);
    return segmented(name, options, selected);
}

slider_fixed :: (name: string, v: float, w := 220.0) -> float, bool {
    nv, changed := slider(name, v, fixed(w), brand = true);
    return nv, changed;
}

// ---------------------------------------------------------------- Appearance

page_appearance :: (inner_w: float) {
    scan_wallpapers();
    // wallpaper grid
    {
        box("set-ap-wall", .{col = true, w = GROW, gap = 10});
        section("Wallpaper");
        {
            group();
            box("set-wall-pad", .{col = true, w = GROW, pad = pad_all(16), gap = 12});
            cols := 4;
            gap := 12.0;
            tw := floor((inner_w - 32 - gap * (cols - 1)) / cols);
            th := floor(tw * 9 / 16);
            n := settings.walls.count + 1;   // + "None"
            r := 0;
            while r * cols < n {
                box("set-wall-row", .{gap = gap}, index = r);
                for c: 0..cols-1 {
                    i := r * cols + c;
                    if i >= n break;
                    wall_tile(i, tw, th);
                }
                r += 1;
            }
            text(tprint("Pictures in ~/Pictures, ~/Pictures/Wallpapers and /usr/share/backgrounds appear here too."), TEXT_XS, theme.muted_foreground);
        }
    }
    // solid colour (shown under/instead of the wallpaper)
    {
        box("set-ap-bg", .{col = true, w = GROW, gap = 10});
        section("Background colour");
        group();
        row("Solid colour", "Used when no wallpaper is selected, and while one loads");
        BGS :: u32.[0x0e0d12, 0x0a0a0a, 0x18181b, 0x1c1917, 0x1e1b4b, 0x172554, 0x052e16, 0x3b0764, 0x450a0a];
        box("set-bgs", .{gap = 8, ay = .CENTER});
        for BGS {
            sel := (prefs.background >> 8) == it;
            if swatch("set-bg", it_index, rgb(it), sel, 22) { prefs_set_color("background", it); prefs_set("wallpaper", ""); }
        }
    }
    // accent
    {
        box("set-ap-acc", .{col = true, w = GROW, gap = 10});
        section("Accent colour");
        group();
        row("Accent", "Highlights, the active workspace and the focused window's ring");
        box("set-accs", .{gap = 8, ay = .CENTER});
        for ACCENTS {
            sel := (prefs.accent >> 8) == it.hex;
            if swatch("set-acc", it_index, rgb(it.hex), sel, 24) prefs_set_color("accent", it.hex);
        }
    }
    // windows
    {
        box("set-ap-win", .{col = true, w = GROW, gap = 10});
        section("Windows");
        group();
        {
            row("Corner radius", "Rounded corners on windows (bezel included)");
            RADII :: float.[0, 6, 10, 14];
            sel := 0;
            for RADII if abs(prefs.rounding - it) < abs(prefs.rounding - RADII[sel]) sel = it_index;
            ns := seg_fixed("set-radius", .["Square", "Small", "Medium", "Large"], sel, 300);
            if ns != sel prefs_set_int("rounding", cast(int) RADII[ns]);
        }
        {
            row("Gaps", "Space between windows and around the screen edge (always equal)");
            g := prefs.layout.gaps_out;
            v, changed := slider_fixed("set-gaps", g / 32.0);
            { box("set-gaps-v", .{w = fixed(44), ax = .END}); text(tprint("% px", cast(int) g), TEXT_XS, theme.muted_foreground, .MONO); }
            if changed prefs_set_int("gaps", cast(int) (v * 32 + 0.5));
        }
        {
            row("Animations", "Turn off to make motion instant (window, page and workspace transitions)");
            if switch_("set-anim", prefs.animations) prefs_set_bool("animations", !prefs.animations);
        }
    }
}

swatch :: (name: string, index: int, c: Color, selected: bool, size: float) -> bool {
    e := make_id(name, index);
    hov, held, clicked := interact(e);
    ring := ifx selected then theme.foreground else ifx hov then with_alpha(theme.foreground, 0.4) else Color.{};
    boxe(e, .{w = fixed(size + 6), h = fixed(size + 6), radius = rad_all(RADIUS_FULL), border = ring, border_w = ifx ring.a > 0 then 2.0 else 0,
              ax = .CENTER, ay = .CENTER, scale = press_scale(e, held)});
    {
        box("sw-in", .{w = fixed(size), h = fixed(size), radius = rad_all(RADIUS_FULL), bg = c, border = rgb(0xffffff, 0.12), border_w = 1, ax = .CENTER, ay = .CENTER}, index = index + cast(int) (anim_key(name) & 0xffff));
        if selected icon(.CHECK, 12, ifx c.r + c.g + c.b > 1.6 then rgb(0x111111) else theme.foreground);
    }
    return clicked;
}

wall_tile :: (i: int, tw: float, th: float) {
    e := make_id("set-wall", i);
    hov, held, clicked := interact(e);
    is_none := i == 0;
    item: *Wall_Item;
    if !is_none item = *settings.walls[i - 1];
    selected := ifx is_none then prefs.wallpaper == "" else prefs.wallpaper == item.value;
    if item && !item.requested {
        item.requested = true;
        img_request(item.path, cast(int) (tw * 2), cast(int) (th * 2), tprint("thumb:%", item.path), on_thumb);
    }
    border := ifx selected then accent else ifx hov then with_alpha(theme.foreground, 0.35) else theme.border;
    boxe(e, .{col = true, gap = 6, scale = press_scale(e, held)});
    {
        img_e := make_id("set-wall-img", i);
        boxe(img_e, .{w = fixed(tw), h = fixed(th), radius = rad_all(RADIUS_LG), border = border, border_w = ifx selected then 2.0 else 1.0,
                      bg = ifx is_none then rgb(prefs.background >> 8) else theme.card, image = ifx item then item.thumb else null, ax = .CENTER, ay = .CENTER});
        if is_none icon(.SQUARE, ICON_MD, theme.muted_foreground);
        else if !item.thumb && !item.failed spinner("set-wall-spin", 16);
        else if item.failed icon(.IMAGE, ICON_MD, theme.muted_foreground);
        if selected {
            box("set-wall-check", .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_RIGHT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_RIGHT_TOP,
                                    float_x = -8, float_y = 8, w = fixed(20), h = fixed(20), radius = rad_all(10), bg = accent, ax = .CENTER, ay = .CENTER}, index = i);
            icon(.CHECK, 12, accent_fg);
        }
    }
    label := ifx is_none then "None" else item.name;
    text(truncate_to(label, TEXT_XS, tw), TEXT_XS, ifx selected then theme.foreground else theme.muted_foreground, .SANS_MEDIUM);
    if clicked prefs_set("wallpaper", ifx is_none then "" else item.value);
}

on_thumb :: (tag: string, w: s32, h: s32, rgba: *u8) {
    for * settings.walls if tag == tprint("thumb:%", it.path) {
        if rgba { image_destroy(it.thumb); it.thumb = image_create(w, h, rgba); }
        else it.failed = true;
        if settings.surface surface_mark_dirty(settings.surface);
        return;
    }
}

scan_wallpapers :: () {
    if settings.walls_scanned return;
    settings.walls_scanned = true;
    add :: (value: string, path: string, name: string) {
        for settings.walls if it.path == path return;
        if settings.walls.count >= 48 return;
        array_add(*settings.walls, .{value = copy_string(value), path = copy_string(path), name = copy_string(name)});
    }
    is_image :: (p: string) -> bool {
        l := to_lower_copy(p,, temp);
        return ends_with(l, ".jpg") || ends_with(l, ".jpeg") || ends_with(l, ".png");
    }
    pretty :: (file: string) -> string {
        base := path_strip_extension(path_filename(file));
        if !base.count return base;
        out := copy_string(base,, temp);
        for i: 0..out.count-1 if out[i] == #char "-" || out[i] == #char "_" out[i] = #char " ";
        if out[0] >= #char "a" && out[0] <= #char "z" out[0] -= 32;
        return out;
    }
    // bundled first, in a fixed order
    for string.["lavender", "nightfall", "ember", "moss", "graphite", "haze"] {
        p := tprint("%/wallpapers/%.jpg", asset_dir(), it);
        if file_exists(p) add(tprint("builtin:%", it), p, pretty(it));
    }
    home := env("HOME");
    dirs := string.[tprint("%/Pictures/Wallpapers", home), tprint("%/Pictures", home), tprint("%/.local/share/backgrounds", home), "/usr/share/backgrounds"];
    for d: dirs {
        if !file_exists(d) continue;
        files := file_list(d, recursive = d == "/usr/share/backgrounds",, temp);
        quick_sort(files, compare);
        for f: files if is_image(f) add(f, f, pretty(f));
    }
    // a custom path set by hand that isn't in any of these folders
    if prefs.wallpaper && !begins_with(prefs.wallpaper, "builtin:") && file_exists(prefs.wallpaper) add(prefs.wallpaper, prefs.wallpaper, pretty(prefs.wallpaper));
}

// ---------------------------------------------------------------- Desktop & workspaces

page_desktop :: () {
    {
        box("set-dk-ov", .{col = true, w = GROW, gap = 10});
        section("Overview");
        group();
        {
            row("Open with Super", "Tap Super alone to search apps and see this workspace's windows");
            if switch_("set-ovtap", prefs.overview_on_tap) prefs_set_bool("overview_on_tap", !prefs.overview_on_tap);
        }
        {
            row("Dashboard on empty pages", "Show the clock, system info and resources when a page has no windows");
            if switch_("set-dash", prefs.dashboard) prefs_set_bool("dashboard", !prefs.dashboard);
        }
    }
    {
        box("set-dk-ges", .{col = true, w = GROW, gap = 10});
        section("Gestures");
        group();
        {
            row("Swipe fingers", "Swipe sideways for pages, up and down for workspaces");
            sel := ifx prefs.gesture_fingers == 4 then 1 else 0;
            ns := seg_fixed("set-fingers", .["3 fingers", "4 fingers"], sel, 220);
            if ns != sel prefs_set_int("gesture_fingers", ifx ns == 1 then 4 else 3);
        }
        {
            row("Invert direction", "Content follows your fingers by default (natural)");
            if switch_("set-ginv", prefs.gesture_invert) prefs_set_bool("gesture_invert", !prefs.gesture_invert);
        }
    }
    {
        box("set-dk-apps", .{col = true, w = GROW, gap = 10});
        section("Default apps");
        group();
        {
            row("Terminal", "Opened with Super + Enter (press Enter to save)");
            box("set-term-w", .{w = fixed(260)});
            if input("set-term", *settings.term_buf, "foot") {
                v := text_buffer_string(*settings.term_buf);
                if v.count prefs_set("terminal", v);
                ui.focus_id = 0;
            }
        }
    }
}

// ---------------------------------------------------------------- Displays

page_displays :: () {
    SCALES :: float.[1, 1.25, 1.5, 1.75, 2];
    for o, oi: comp.outputs {
        box("set-disp", .{col = true, w = GROW, gap = 10}, index = oi);
        section(tprint("Display %", oi + 1));
        group();
        {
            row(o.name, tprint("% × % pixels", cast(int) (o.w * o.scale + 0.5), cast(int) (o.h * o.scale + 0.5)));
            if o.focused badge("Focused", .OUTLINE, oi);
        }
        {
            row("Scale", "Makes text and controls larger on high-resolution screens");
            sel := 0;
            for SCALES if abs(o.scale - it) < abs(o.scale - SCALES[sel]) sel = it_index;
            ns := seg_fixed(tprint("set-scale-%", oi), .["100%", "125%", "150%", "175%", "200%"], sel, 340);
            if ns != sel prefs_set(tprint("output_scale.%", o.name), fmt_fixed(SCALES[ns], 2));
        }
    }
    if sys.bl_present {
        box("set-disp-bl", .{col = true, w = GROW, gap = 10});
        section("Brightness");
        group();
        row("Built-in display", tprint("%\%", cast(int) (sys.brightness * 100 + 0.5)));
        v, changed := slider_fixed("set-bl", sys.brightness, 260);
        if changed set_brightness(v);
    }
}

set_brightness :: (v: float) {
    sys.brightness = max(v, 0.01);
    pct := cast(int) (max(v, 0.01) * 100 + 0.5);
    o := env("LAVENDER_BACKLIGHT_DIR");
    if o sys_action(.BRIGHTNESS, "sh", "-c", tprint("echo $(( $(cat %1/max_brightness) * % / 100 )) > %1/brightness", o, pct), coalesce_key = "brightness");
    else sys_action(.BRIGHTNESS, "brightnessctl", "-q", "set", tprint("%\%", pct), coalesce_key = "brightness");
    surface_mark_dirty(bar_surface);
}

// ---------------------------------------------------------------- Sound

page_sound :: () {
    if !sys.audio_ok {
        empty_state(.VOLUME_X, "No audio server", "PipeWire (wpctl) was not found.");
        return;
    }
    {
        box("set-snd", .{col = true, w = GROW, gap = 10});
        section("Output");
        group();
        {
            row("Volume", ifx sys.muted then "Muted" else tprint("%\%", cast(int) (sys.volume * 100 + 0.5)));
            v, changed := slider_fixed("set-vol", clamp(sys.volume, 0, 1), 260);
            if changed {
                sys.volume = v;
                sys_action(.AUDIO, "wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", fmt_fixed(v, 2), coalesce_key = "volume");
                surface_mark_dirty(bar_surface);
            }
        }
        {
            row("Mute", "Silence all output");
            if switch_("set-mute", sys.muted) {
                sys_action(.AUDIO, "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle");
                sys.muted = !sys.muted;
                surface_mark_dirty(bar_surface);
            }
        }
    }
    if sys.sinks.count {
        box("set-sinks", .{col = true, w = GROW, gap = 10});
        section("Output device");
        group();
        for k, i: sys.sinks {
            row(k.name, ifx k.is_default then "In use" else "");
            if k.is_default icon(.CHECK, ICON_SM, accent);
            else if button("set-sink", "Use", .OUTLINE, .SM, index = i) sys_action(.AUDIO, "wpctl", "set-default", tprint("%", k.id));
        }
    }
}

// ---------------------------------------------------------------- Keyboard

page_keyboard :: () {
    {
        box("set-kb", .{col = true, w = GROW, gap = 10});
        section("Typing");
        group();
        {
            row("Layout", "XKB layout code, e.g. us, se, de, gb (press Enter to apply)");
            box("set-kb-w", .{w = fixed(160)});
            if input("set-kblayout", *settings.kb_buf, "us") {
                prefs_set("kb_layout", text_buffer_string(*settings.kb_buf));
                ui.focus_id = 0;
            }
        }
        {
            row("Repeat rate", tprint("% characters per second", prefs.repeat_rate));
            v, changed := slider_fixed("set-rate", (prefs.repeat_rate - 10) / 50.0);
            if changed prefs_set_int("repeat_rate", 10 + cast(int) (v * 50 + 0.5));
        }
        {
            row("Repeat delay", tprint("% ms before a held key repeats", prefs.repeat_delay));
            v, changed := slider_fixed("set-delay", (prefs.repeat_delay - 150) / 850.0);
            if changed prefs_set_int("repeat_delay", 150 + cast(int) (v * 85 + 0.5) * 10);
        }
    }
    {
        box("set-keys", .{col = true, w = GROW, gap = 10});
        section("Shortcuts");
        group();
        row("Keyboard shortcuts", tprint("% shortcuts · change, add or remove any of them", prefs.binds.count));
        if button("set-keys-edit", "Edit shortcuts", .OUTLINE, .SM, lead = .COMMAND) { settings.page = .SHORTCUTS; settings.sc_rec = -1; }
    }
}

// ---------------------------------------------------------------- Shortcuts (fully editable)
//
// Click a shortcut to record a new combination: the compositor pauses its own shortcuts (`set binds off`, ≤ 20 s)
// so every key reaches us; Esc cancels, Backspace removes. A combination already in use asks before replacing it.
// Every change writes the complete list to the config (`default_binds = false`) and reloads at once.

Sc_Action :: struct { command: string; label: string; }

SC_ACTIONS :: Sc_Action.[
    .{"overview", "Overview and app search"}, .{"settings", "Settings"}, .{"exec-terminal", "Open terminal"},
    .{"exec-launcher", "App launcher"}, .{"lock", "Lock screen"},
    .{"screenshot", "Screenshot of an area"}, .{"screenshot screen", "Screenshot of the screen"},
    .{"close", "Close window"}, .{"fullscreen", "Fullscreen"}, .{"float", "Float / tile window"}, .{"togglesplit", "Toggle split direction"},
    .{"focus left", "Focus window left"}, .{"focus right", "Focus window right"}, .{"focus up", "Focus window above"}, .{"focus down", "Focus window below"},
    .{"move left", "Move window left"}, .{"move right", "Move window right"}, .{"move up", "Move window up"}, .{"move down", "Move window down"},
    .{"page prev", "Previous page"}, .{"page next", "Next page"}, .{"workspace prev", "Previous workspace"}, .{"workspace next", "Next workspace"},
    .{"move-to-page prev", "Move window to previous page"}, .{"move-to-page next", "Move window to next page"},
    .{"workspace 1", "Go to workspace 1"}, .{"workspace 2", "Go to workspace 2"}, .{"workspace 3", "Go to workspace 3"},
    .{"workspace 4", "Go to workspace 4"}, .{"workspace 5", "Go to workspace 5"},
    .{"move-to-workspace 1", "Move window to workspace 1"}, .{"move-to-workspace 2", "Move window to workspace 2"},
    .{"move-to-workspace 3", "Move window to workspace 3"}, .{"reload", "Reload configuration"}, .{"quit", "Log out"},
];

command_label :: (c: string) -> string {
    for SC_ACTIONS if it.command == c return it.label;
    if begins_with(c, "workspace ") return tprint("Go to workspace %", slice(c, 10, c.count - 10));
    if begins_with(c, "move-to-workspace ") return tprint("Move window to workspace %", slice(c, 18, c.count - 18));
    if begins_with(c, "exec ") {
        cmd := slice(c, 5, c.count - 5);
        if contains(cmd, "set-volume") && contains(cmd, "+") return "Volume up";
        if contains(cmd, "set-volume") return "Volume down";
        if contains(cmd, "set-mute") return "Mute";
        if contains(cmd, "brightnessctl") && contains(cmd, "+") return "Brightness up";
        if contains(cmd, "brightnessctl") return "Brightness down";
        return tprint("Run %", first_word(cmd));
    }
    return c;
}

command_group :: (b: Bind) -> int {
    c := b.command;
    if begins_with(b.key, "xf86") return 4;   // media keys
    if begins_with(c, "exec ") return 3;      // custom commands
    if begins_with(c, "page") || begins_with(c, "workspace") || begins_with(c, "move-to-") return 2;
    if c == "close" || c == "fullscreen" || c == "float" || c == "togglesplit" || begins_with(c, "focus ") || begins_with(c, "move ") return 1;
    return 0;
}
SC_GROUPS :: string.["System", "Windows", "Pages & workspaces", "Custom commands", "Media keys"];

// The default list (for "reset" and the changed-from-default marker).
default_bind_list :: () -> [..] Bind {
    d: Config;
    {
        push_allocator(temp);
        config_defaults(*d);
        d.mod = prefs.mod;
        default_binds(*d);
    }
    return d.binds;
}

binds_copy :: () -> [..] Bind {
    out: [..] Bind;
    out.allocator = temp;
    for prefs.binds array_add(*out, it);
    return out;
}

sc_finish_recording :: () {
    if settings.sc_rec != -1 ipc_send("set binds on");
    settings.sc_rec = -1;
}

// A key arrived while recording (settings_key routes it here).
shortcut_key :: (sym: u32) {
    if sym == XKB_Escape { sc_finish_recording(); return; }
    if sym >= 0xffe1 && sym <= 0xffee return;   // a modifier alone: keep waiting for the key
    if sym == 0xfe03 return;                    // ISO_Level3_Shift
    mods, key := wl.last_mods, wl.last_key;
    if !key return;
    i := settings.sc_rec;
    if sym == XKB_BackSpace && mods == 0 {
        if i >= 0 && i < prefs.binds.count {
            list := binds_copy();
            array_ordered_remove_by_index(*list, i);
            set_message(tprint("Removed “%”", command_label(prefs.binds[i].command)));
            prefs_set_binds(list);
        }
        sc_finish_recording();
        return;
    }
    // plain typing keys need a modifier (F-keys, media keys, Print… don't)
    special := key.count > 1 && (key[0] == #char "f" || begins_with(key, "xf86") || key == "print" || key == "pause" || key == "insert");
    if mods == 0 && !special { set_message("Add a modifier (Super, Ctrl or Alt) so typing still works"); return; }
    sc_finish_recording();
    for b, j: prefs.binds if j != i && b.mods == mods && b.key == key {
        settings.sc_conflict = j;
        settings.sc_conflict_for = i;
        settings.sc_pending_mods = mods;
        free(settings.sc_pending_key); settings.sc_pending_key = copy_string(key);
        return;
    }
    apply_combo(i, mods, key, -1);
}

// Give bind `i` (or, for i == -2, a new bind running settings.sc_new_cmd) the combo; `drop` = a conflicting bind to remove.
apply_combo :: (i: int, mods: u32, key: string, drop: int) {
    list := binds_copy();
    label: string;
    if i >= 0 && i < list.count {
        list[i].mods = mods; list[i].key = key;
        label = command_label(list[i].command);
    } else if i == -2 && settings.sc_new_cmd {
        array_add(*list, .{mods, key, settings.sc_new_cmd});
        label = command_label(settings.sc_new_cmd);
    } else return;
    if drop >= 0 && drop < list.count array_ordered_remove_by_index(*list, drop);
    set_message(tprint("% → %", combo_text(mods, key), label));
    prefs_set_binds(list);
}

set_message :: (s: string) {
    free(settings.sc_message);
    settings.sc_message = copy_string(s);
    settings.sc_message_at = now_ms();
}

page_shortcuts :: () {
    defaults := default_bind_list();

    // toolbar
    {
        box("sc-bar", .{w = GROW, gap = 8, ay = .CENTER});
        {
            box("sc-bar-t", .{col = true, w = GROW, gap = 2});
            text("Click a shortcut to change it", TEXT_SM, theme.foreground, .SANS_MEDIUM);
            text("Press the new keys · Esc cancels · Backspace removes it", TEXT_XS, theme.muted_foreground);
        }
        add_e := make_id("sc-add");
        if button("sc-add", "Add shortcut", .OUTLINE, .SM, lead = .COMMAND) { settings.sc_add_open = !settings.sc_add_open; sc_finish_recording(); }
        if hovered(add_e) settings.select_hit = true;
        if settings.sc_add_open action_menu();
        if button("sc-reset", "Reset all", .GHOST, .SM, lead = .REFRESH_CW) {
            sc_finish_recording();
            set_message("All shortcuts reset to the defaults");
            prefs_set_binds(.[], reset = true);
        }
    }
    // status line (last change / hint), fades out after 4 s
    if settings.sc_message && now_ms() - settings.sc_message_at < 4000 {
        box("sc-msg", .{w = GROW, pad = .[12, 12, 8, 8], gap = 8, ay = .CENTER, radius = rad_all(RADIUS_MD), bg = with_alpha(accent, 0.10), border = with_alpha(accent, 0.3), border_w = 1});
        icon(.INFO, 14, accent);
        text(settings.sc_message, TEXT_XS, theme.foreground);
        ui_redraw_at(settings.sc_message_at + 4000);
    }
    // conflict: ask before taking the combo away from another shortcut
    if settings.sc_conflict >= 0 && settings.sc_conflict < prefs.binds.count {
        other := prefs.binds[settings.sc_conflict];
        box("sc-conf", .{w = GROW, pad = .[12, 12, 10, 10], gap = 10, ay = .CENTER, radius = rad_all(RADIUS_MD),
                         bg = with_alpha(theme.warning, 0.08), border = with_alpha(theme.warning, 0.35), border_w = 1});
        icon(.TRIANGLE_ALERT, 14, theme.warning);
        { box("sc-conf-t", .{w = GROW}); text(tprint("% is already used by “%”", combo_text(settings.sc_pending_mods, settings.sc_pending_key), command_label(other.command)), TEXT_SM, theme.foreground); }
        if button("sc-replace", "Replace", .DEFAULT, .SM) {
            apply_combo(settings.sc_conflict_for, settings.sc_pending_mods, settings.sc_pending_key, settings.sc_conflict);
            settings.sc_conflict = -1;
        }
        if button("sc-cancel", "Cancel", .GHOST, .SM) settings.sc_conflict = -1;
    }
    // a new shortcut waiting for its keys
    if settings.sc_rec == -2 {
        box("sc-new", .{col = true, w = GROW, gap = 10});
        section("New shortcut");
        group();
        row(command_label(settings.sc_new_cmd), ifx begins_with(settings.sc_new_cmd, "exec ") then slice(settings.sc_new_cmd, 5, settings.sc_new_cmd.count - 5) else "");
        combo_button(-2, 0, "");
    }
    // a custom command being typed
    if settings.sc_custom_open {
        box("sc-cust", .{col = true, w = GROW, gap = 10});
        section("Custom command");
        group();
        row("Command", "Runs on the current page, e.g. nautilus, firefox, grim -g \"$(slurp)\"");
        box("sc-cust-w", .{w = fixed(300)});
        if input("sc-cust-in", *settings.sc_custom_buf, "command", autofocus = true) {
            c := trim(text_buffer_string(*settings.sc_custom_buf));
            if c {
                free(settings.sc_new_cmd);
                settings.sc_new_cmd = sprint("exec %", c);
                settings.sc_custom_open = false;
                ui.focus_id = 0;
                settings.sc_rec = -2;
                ipc_send("set binds off");
            }
        }
    }

    for gname, g: SC_GROUPS {
        any := false;
        for prefs.binds if command_group(it) == g any = true;
        if !any continue;
        box("sc-grp", .{col = true, w = GROW, gap = 10}, index = g);
        section(gname);
        group();
        for b, i: prefs.binds {
            if command_group(b) != g continue;
            desc := "";
            if begins_with(b.command, "exec ") && g == 3 desc = slice(b.command, 5, b.command.count - 5);
            if begins_with(b.key, "mouse_") desc = "Mouse wheel";
            row(command_label(b.command), desc);
            row_hov := hovered(make_id("set-row", settings.row_i));
            combo_button(i, b.mods, b.key);
            // reset (when changed from the default) and remove: shown while the row is hovered, space kept so nothing jumps
            d := default_for(defaults, b.command);
            changed := d && !is_default_combo(defaults, b);
            {
                box("sc-tools", .{w = fixed(68), gap = 4, ax = .END, ay = .CENTER, opacity = ifx row_hov || changed then 1.0 else 0.0}, index = i);
                if changed && icon_button("sc-undo", .REFRESH_CW, index = i, color = ifx row_hov then theme.foreground else accent) apply_combo(i, d.mods, d.key, -1);
                if row_hov && icon_button("sc-del", .X, index = i, color = theme.muted_foreground) {
                    list := binds_copy();
                    array_ordered_remove_by_index(*list, i);
                    set_message(tprint("Removed “%” (%)", command_label(b.command), combo_text(b.mods, b.key)));
                    sc_finish_recording();
                    prefs_set_binds(list);
                }
            }
        }
    }
}

is_default_combo :: (defaults: [] Bind, b: Bind) -> bool {
    for defaults if it.command == b.command && it.mods == b.mods && it.key == b.key return true;
    return false;
}
default_for :: (defaults: [] Bind, cmd: string) -> *Bind {
    for * defaults if it.command == cmd return it;
    return null;
}

// The clickable key chips of one shortcut; shows "Press keys…" while recording it.
combo_button :: (i: int, mods: u32, key: string) {
    e := make_id("sc-combo", i + 1000);
    hov, held, clicked := interact(e);
    recording := settings.sc_rec == i;
    if clicked {
        if recording sc_finish_recording();
        else {
            if settings.sc_rec == -1 ipc_send("set binds off");
            settings.sc_rec = i;
            settings.sc_conflict = -1;
            settings.sc_add_open = false;
        }
    }
    boxe(e, .{w = Size.{kind = .FIT, min = 120}, h = fixed(32), pad = .[8, 8, 0, 0], gap = 4, ax = .END, ay = .CENTER, radius = rad_all(RADIUS_MD),
              bg = ifx recording then with_alpha(accent, 0.12) else ifx hov then with_alpha(theme.input, 0.4) else Color.{},
              border = ifx recording then accent else ifx hov then theme.input else Color.{}, border_w = ifx recording || hov then 1.0 else 0,
              scale = press_scale(e, held)});
    if recording {
        text("Press keys…", TEXT_SM, accent, .SANS_MEDIUM);
        return;
    }
    for k, ki: combo_keys(mods, key) {
        if ki text("+", TEXT_XS, theme.muted_foreground);
        kbd(k, i * 8 + ki + 5000);
    }
}

// "Add shortcut" menu: built-in actions + a custom command.
action_menu :: () {
    W :: 280.0;
    m := make_id("sc-menu");
    boxe(m, .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_RIGHT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_RIGHT_BOTTOM,
              float_y = 6, float_z = 50, col = true, w = fixed(W), h = fixed(340), pad = pad_all(4), gap = 2, clip_y = true,
              radius = rad_all(RADIUS_MD), bg = theme.popover, border = theme.border, border_w = 1, shadow = .LG});
    if hovered(m) settings.select_hit = true;
    if sc_menu_item(999, "Custom command…", .TERMINAL) {
        settings.sc_add_open = false;
        settings.sc_custom_open = true;
        settings.sc_custom_buf.data.count = 0;
        ui.focus_id = 0;
    }
    for a, ai: SC_ACTIONS {
        if sc_menu_item(ai, a.label, .COMMAND) {
            settings.sc_add_open = false;
            free(settings.sc_new_cmd);
            settings.sc_new_cmd = copy_string(a.command);
            if settings.sc_rec == -1 ipc_send("set binds off");
            settings.sc_rec = -2;
        }
    }
}

sc_menu_item :: (idx: int, label: string, ic: Icon) -> bool {
    ie := make_id("sc-act", idx);
    ihov, iheld, iclicked := interact(ie);
    if ihov settings.select_hit = true;
    boxe(ie, .{w = GROW, h = fixed(30), pad = .[8, 8, 0, 0], gap = 8, ay = .CENTER, radius = rad_all(RADIUS_SM), bg = ifx ihov then theme.accent else Color.{}});
    icon(ic, 14, theme.muted_foreground);
    text(label, TEXT_SM, theme.foreground);
    return iclicked;
}

// ---------------------------------------------------------------- Mouse & touchpad

page_mouse :: () {
    {
        box("set-ms", .{col = true, w = GROW, gap = 10});
        section("Pointer");
        group();
        {
            row("Pointer speed", ifx abs(prefs.pointer_speed) < 0.01 then "Default" else ifx prefs.pointer_speed > 0 then "Faster" else "Slower");
            v, changed := slider_fixed("set-ptr", (prefs.pointer_speed + 1) / 2);
            if changed prefs_set("pointer_speed", fmt_fixed(v * 2 - 1, 2));
        }
        {
            row("Cursor size", "Applies to newly started apps");
            SIZES :: int.[24, 32, 48];
            sel := 0;
            for SIZES if prefs.cursor_size == it sel = it_index;
            ns := seg_fixed("set-cursor", .["Default", "Large", "Larger"], sel, 260);
            if ns != sel prefs_set_int("cursor_size", SIZES[ns]);
        }
    }
    {
        box("set-tp", .{col = true, w = GROW, gap = 10});
        section("Touchpad");
        group();
        {
            row("Natural scrolling", "Content moves with your fingers");
            if switch_("set-nat", prefs.natural_scroll) prefs_set_bool("natural_scroll", !prefs.natural_scroll);
        }
        {
            row("Tap to click", "Tap the touchpad instead of pressing it");
            if switch_("set-tap", prefs.tap_to_click) prefs_set_bool("tap_to_click", !prefs.tap_to_click);
        }
    }
}

// ---------------------------------------------------------------- Power

page_power :: () {
    if sys.bat_present {
        box("set-bat", .{col = true, w = GROW, gap = 10});
        section("Battery");
        group();
        {
            row(tprint("%\%", sys.bat_pct), ifx sys.bat_minutes > 0 then tprint("%h %m %", sys.bat_minutes / 60, sys.bat_minutes % 60, ifx sys.bat_status == "Charging" then "until full" else "remaining") else sys.bat_status);
            box("set-bat-p", .{w = fixed(220)});
            progress(sys.bat_pct / 100.0, 0, ifx sys.bat_pct <= 15 then theme.destructive else accent);
        }
        {
            row("Power source", ifx sys.ac_online then "Plugged in" else "On battery");
            icon(ifx sys.ac_online then Icon.PLUG_ZAP else Icon.BATTERY_MEDIUM, ICON_SM, theme.muted_foreground);
        }
    }
    {
        box("set-ppd", .{col = true, w = GROW, gap = 10});
        section("Power mode");
        group();
        row("Mode", ifx sys.has_ppd then "Balance performance against battery life" else "power-profiles-daemon is not running");
        if sys.has_ppd {
            modes := string.["power-saver", "balanced", "performance"];
            sel := 1;
            for modes if it == sys.power_profile sel = it_index;
            ns := seg_fixed("set-ppd-seg", .["Saver", "Balanced", "Performance"], sel, 320);
            if ns != sel {
                free(optimistic_profile);
                optimistic_profile = copy_string(modes[ns]);
                sys.power_profile = optimistic_profile;
                sys_action(.POWER, "powerprofilesctl", "set", modes[ns]);
            }
        }
    }
}

// ---------------------------------------------------------------- Wi-Fi / Bluetooth (the quick-settings content in a card)

page_embed :: (name: string, body: #type () -> ()) {
    group();
    box(name, .{col = true, w = GROW, pad = pad_all(16), gap = 12});
    body();
}

// ---------------------------------------------------------------- Default apps

page_apps :: () {
    if !nautilus_installed() {
        notice(.TRIANGLE_ALERT, theme.warning, "Nautilus isn't installed",
               "lavender uses GNOME Files (Nautilus) for folders, “Show in folder” in browsers and the file manager. Install it with:",
               "sudo pacman -S nautilus");
    }
    if !portal_backend_installed("gnome") {
        notice(.CIRCLE_ALERT, theme.warning, "GNOME file dialogs aren't available",
               "Open and save dialogs use the GTK4/libadwaita GNOME file chooser through xdg-desktop-portal-gnome. Install it with:",
               "sudo pacman -S xdg-desktop-portal-gnome");
    }
    mt := read_mimeapps();
    {
        box("set-apps", .{col = true, w = GROW, gap = 10});
        section("Default apps");
        group();
        for c, ci: DEFAULT_CATEGORIES {
            row(c.title, c.desc);
            cands := category_candidates(c);
            cur := category_default(mt, c);
            sel := -1;
            for cands if it.id == cur sel = it_index;
            if sel < 0 && !cur && cands.count sel = 0;   // nothing chosen anywhere: what xdg-open would pick first
            label := ifx sel >= 0 then cands[sel].name else ifx cur then tprint("% (not installed)", path_strip_extension(cur)) else "No app installed";
            picked := app_select(ci, cands, sel, label);
            if picked >= 0 set_category_default(c, cands[picked].id);
        }
        {
            row("Terminal", "Super + Enter");
            cands := terminal_candidates();
            sel := -1;
            for cands if first_word(it.exec) == first_word(prefs.terminal) sel = it_index;
            picked := app_select(99, cands, sel, ifx sel >= 0 then cands[sel].name else prefs.terminal);
            if picked >= 0 { prefs_set("terminal", first_word(cands[picked].exec)); text_set(*settings.term_buf, prefs.terminal); }
        }
    }
    {
        box("set-gnome", .{col = true, w = GROW, gap = 10});
        section("GNOME integration");
        group();
        {
            row("Open and save dialogs", "Every app uses the GNOME file chooser (xdg-desktop-portal)");
            status_badge(portal_backend_installed("gnome"), "GNOME", "Missing");
        }
        {
            row("Show in folder", "Browsers and apps reveal files in the file manager (org.freedesktop.FileManager1)");
            status_badge(nautilus_installed(), "Nautilus", "Missing");
        }
        {
            row("App style", "GTK and libadwaita apps follow the dark style and your accent colour");
            status_badge(true, "Dark · accent", "");
        }
    }
}

status_badge :: (ok: bool, yes: string, no: string) {
    box("set-status", .{gap = 6, ay = .CENTER}, index = settings.row_i);
    icon(ifx ok then Icon.CIRCLE_CHECK else Icon.CIRCLE_ALERT, 14, ifx ok then theme.success else theme.warning);
    text(ifx ok then yes else no, TEXT_SM, ifx ok then theme.muted_foreground else theme.warning);
}

// A warning card with a copyable command.
notice :: (i: Icon, c: Color, title: string, body: string, command: string) {
    settings.group_i += 1;
    gi := settings.group_i;
    box("set-notice", .{w = GROW, pad = pad_all(16), gap = 12, radius = rad_all(RADIUS_XL), bg = with_alpha(c, 0.08), border = with_alpha(c, 0.35), border_w = 1}, index = gi);
    icon(i, ICON_MD, c);
    {
        box("set-notice-t", .{col = true, w = GROW, gap = 6}, index = gi);
        text(title, TEXT_SM, theme.foreground, .SANS_SEMIBOLD);
        text(body, TEXT_XS, theme.muted_foreground, wrap = true);
        {
            box("set-notice-cmd", .{pad = .[8, 8, 4, 4], radius = rad_all(RADIUS_SM), bg = rgb(0x000000, 0.35), border = theme.border, border_w = 1}, index = gi);
            text(command, TEXT_XS, theme.foreground, .MONO);
        }
    }
}

// shadcn Select: a trigger showing the current app; the menu floats under it. Returns the picked index or -1.
app_select :: (key: int, options: [] *App, selected: int, label: string) -> int {
    W :: 260.0;
    e := make_id("set-sel", key);
    hov, held, clicked := interact(e);
    open := settings.select_open == key;
    if clicked settings.select_open = ifx open then -1 else key;
    open = settings.select_open == key;
    if hov settings.select_hit = true;
    picked := -1;
    boxe(e, .{w = fixed(W), h = fixed(36), pad = .[10, 10, 0, 0], gap = 8, ay = .CENTER, radius = rad_all(RADIUS_MD),
              bg = with_alpha(theme.input, ifx hov || open then 0.5 else 0.3), border = ifx open then theme.ring else theme.input, border_w = 1,
              scale = press_scale(e, held)});
    if selected >= 0 app_glyph(options[selected], 18, key * 100 + 99);
    text(truncate_to(label, TEXT_SM, W - 70), TEXT_SM, ifx selected >= 0 then theme.foreground else theme.muted_foreground);
    leaf("set-sel-fill", .{w = GROW, h = fixed(1)}, index = key);
    icon(.CHEVRONS_UP_DOWN, 14, theme.muted_foreground);
    if open {
        n := options.count;
        mh := min(cast(float) max(n, 1) * 34 + 8, 300.0);
        m := make_id("set-sel-menu", key);
        boxe(m, .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_RIGHT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_RIGHT_BOTTOM,
                  float_y = 6, float_z = 50, col = true, w = fixed(W + 40), h = fixed(mh), pad = pad_all(4), gap = 2, clip_y = true,
                  radius = rad_all(RADIUS_MD), bg = theme.popover, border = theme.border, border_w = 1, shadow = .LG});
        if hovered(m) settings.select_hit = true;
        if !n {
            box("set-sel-none", .{w = GROW, h = fixed(32), pad = .[8, 8, 0, 0], ay = .CENTER}, index = key);
            text("No installed app handles this", TEXT_SM, theme.muted_foreground);
        }
        for a, i: options {
            ie := make_id("set-sel-item", key * 100 + i);
            ihov, iheld, iclicked := interact(ie);
            if ihov settings.select_hit = true;
            boxe(ie, .{w = GROW, h = fixed(32), pad = .[8, 8, 0, 0], gap = 8, ay = .CENTER, radius = rad_all(RADIUS_SM),
                       bg = ifx ihov then theme.accent else Color.{}});
            app_glyph(a, 16, key * 100 + i);
            text(truncate_to(a.name, TEXT_SM, W - 40), TEXT_SM, theme.foreground);
            leaf("set-sel-ifill", .{w = GROW, h = fixed(1)}, index = key * 100 + i);
            if i == selected icon(.CHECK, 14, accent);
            if iclicked { picked = i; settings.select_open = -1; }
        }
    }
    return picked;
}

// An app's icon, or its initial on a tinted tile.
app_glyph :: (a: *App, size: float, index: int) {
    img := app_icon(a);
    if img { leaf("set-glyph", .{w = fixed(size), h = fixed(size), image = img}, index = index); return; }
    box("set-glyph-l", .{w = fixed(size), h = fixed(size), radius = rad_all(RADIUS_SM), bg = with_alpha(accent, 0.18), ax = .CENTER, ay = .CENTER}, index = index);
    text(initials(a.name), size * 0.55, accent, .SANS_SEMIBOLD);
}

first_word :: (s: string) -> string {
    t := trim(s);
    i := find_index_from_left(t, #char " ");
    return ifx i < 0 then t else slice(t, 0, i);
}

// ---------------------------------------------------------------- Privacy

page_privacy :: () {
    box("set-lock", .{col = true, w = GROW, gap = 10});
    section("Screen lock");
    group();
    {
        row("Lock automatically", "After this long without keyboard or pointer input (not while a video inhibits idle)");
        MINS :: int.[0, 1, 5, 10, 15];
        sel := 0;
        for MINS if prefs.idle_lock == it sel = it_index;
        ns := seg_fixed("set-idle", .["Never", "1 min", "5 min", "10 min", "15 min"], sel, 360);
        if ns != sel prefs_set_int("idle_lock", MINS[ns]);
    }
    {
        row("Lock now", "Super + L");
        if button("set-locknow", "Lock", .OUTLINE, .SM, lead = .LOCK) { settings_close(); ipc_send("lock"); }
    }
}

// ---------------------------------------------------------------- Date & time

page_datetime :: () {
    box("set-dt", .{col = true, w = GROW, gap = 10});
    section("Clock");
    group();
    tm := local_time();
    {
        row("Now", tprint("%, % % %", WEEKDAYS[tm.day_of_week_starting_at_0], tm.day_of_month_starting_at_0 + 1, MONTH_NAMES[tm.month_starting_at_0], tm.year));
        text(clock_text(tm), TEXT_BASE, theme.foreground, .SANS_SEMIBOLD);
    }
    {
        row("24-hour clock", "Otherwise 1:00 PM");
        if switch_("set-24h", prefs.clock_24h) prefs_set_bool("clock_24h", !prefs.clock_24h);
    }
    {
        row("Time zone", "Set by the system (timedatectl)");
        value_text(time_zone());
    }
}

time_zone :: () -> string {
    buf: [512] u8;
    n := readlink("/etc/localtime", buf.data, buf.count);
    if n <= 0 return "UTC";
    p := to_string(buf.data, n);
    i := find_index_from_left(p, "zoneinfo/");
    if i >= 0 return copy_string(slice(p, i + 9, p.count - i - 9),, temp);
    return copy_string(p,, temp);
}

// ---------------------------------------------------------------- About

page_about :: () {
    {
        group();
        box("set-hero", .{w = GROW, pad = pad_all(20), gap = 18, ay = .CENTER});
        {
            box("set-hero-logo", .{w = fixed(56), h = fixed(56), radius = rad_all(RADIUS_XL), bg = with_alpha(accent, 0.16),
                                   border = with_alpha(accent, 0.4), border_w = 1, ax = .CENTER, ay = .CENTER});
            icon(.SPARKLES, 26, accent);
        }
        {
            box("set-hero-t", .{col = true, w = GROW, gap = 3});
            text("lavender", TEXT_LG + 2, theme.foreground, .SANS_SEMIBOLD);
            text("Version 1.0 · Wayland · wlroots 0.20", TEXT_SM, theme.muted_foreground);
        }
        badge(info.host, .OUTLINE);
    }
    {
        box("set-ab-hw", .{col = true, w = GROW, gap = 10});
        section("Hardware");
        group();
        { row("Processor"); value_text(tprint("% (% threads)", info.cpu_model, info.cores)); }
        { row("Graphics"); value_text(info.gpu); }
        { row("Memory"); value_text(tprint("% GiB", gib(sys.mem_total))); }
        { row("Disk"); value_text(tprint("% of % GiB used", gib(sys.disk_used), gib(sys.disk_total))); }
    }
    {
        box("set-ab-sw", .{col = true, w = GROW, gap = 10});
        section("Software");
        group();
        { row("Operating system"); value_text(info.os); }
        { row("Kernel"); value_text(info.kernel); }
        { row("Shell"); value_text(info.shell); }
        { row("Uptime"); value_text(fmt_uptime(sys.uptime_s)); }
        { row("Packages"); value_text(tprint("%", info.packages)); }
    }
}

fmt_uptime :: (s: float64) -> string {
    m := cast(int) (s / 60);
    if m < 60 return tprint("% min", m);
    h := m / 60;
    if h < 24 return tprint("% h % min", h, m % 60);
    return tprint("% days % h", h / 24, h % 24);
}

empty_state :: (i: Icon, title: string, desc: string) {
    box("set-empty", .{col = true, w = GROW, pad = .[0, 0, 48, 48], ax = .CENTER, gap = 8});
    icon(i, 28, theme.muted_foreground);
    text(title, TEXT_SM, theme.foreground, .SANS_MEDIUM);
    text(desc, TEXT_XS, theme.muted_foreground);
}

WEEKDAYS :: string.["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

#import "Sort";
