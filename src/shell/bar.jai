// The sidebar: top (cpu, memory, bluetooth, wifi) · center (workspaces) · bottom (brightness, volume, clock, battery).

bar_surface: *Surface;

bar_create :: () {
    bar_surface = surface_new(.BAR, build_bar);
    bar_surface.clear = premul(theme.sidebar);
    // anchor top | bottom | left
    make_layer_surface(bar_surface, "lavender-sidebar", SIDEBAR_W, 1 | 2 | 4, SIDEBAR_W, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
}

bar_set_keyboard :: (exclusive: bool) {
    zwlr_layer_surface_v1_set_keyboard_interactivity(bar_surface.layer, ifx exclusive then ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE else ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
    wl_surface_commit(bar_surface.wl);
}

bar_signature :: () -> string {
    if !bar_surface return "";
    t := local_time();
    return tprint("%|%|%|%|%|%|%|%|%|%|%|%|%|%|%", cast(int) sys.cpu, cast(int) mem_pct(), sys.bt_ok, sys.bt_powered,
        bt_connected_count(), sys.nm_ok, sys.wifi_enabled, sys.wifi_ssid, signal_bucket(sys.wifi_signal), sys.wired,
        cast(int) (sys.volume * 100), sys.muted, sys.bl_present, cast(int) (sys.brightness * 100), sys.bat_pct * 10 + cast(int) sys.ac_online);
}

mem_pct :: () -> float { return ifx sys.mem_total then 100.0 * cast(float) sys.mem_used / cast(float) sys.mem_total else 0; }
bt_connected_count :: () -> int { n := 0; for sys.bt_devices if it.connected n += 1; return n; }
signal_bucket :: (s: int) -> int { if s >= 67 return 3; if s >= 34 return 2; if s > 0 return 1; return 0; }

wifi_icon :: () -> Icon {
    if !sys.nm_ok return .WIFI_OFF;
    if sys.wifi_ssid {
        b := signal_bucket(sys.wifi_signal);
        return ifx b == 3 then Icon.WIFI else ifx b == 2 then Icon.WIFI_HIGH else Icon.WIFI_LOW;
    }
    if sys.wired return .ETHERNET;
    if !sys.wifi_enabled return .WIFI_OFF;
    return .WIFI_ZERO;
}

bt_icon :: () -> Icon {
    if !sys.bt_ok || !sys.bt_powered return .BLUETOOTH_OFF;
    if bt_connected_count() > 0 return .BLUETOOTH_CONNECTED;
    return .BLUETOOTH;
}

volume_icon :: () -> Icon {
    if !sys.audio_ok || sys.muted return .VOLUME_X;
    if sys.volume <= 0.001 return .VOLUME;
    if sys.volume < 0.34 return .VOLUME_1;
    return .VOLUME_2;
}

battery_icon :: () -> Icon {
    if sys.bat_status == "Charging" || (sys.ac_online && sys.bat_status != "Discharging") return .BATTERY_CHARGING;
    if sys.bat_pct <= 15 return .BATTERY_WARNING;
    if sys.bat_pct <= 35 return .BATTERY_LOW;
    if sys.bat_pct <= 75 return .BATTERY_MEDIUM;
    return .BATTERY_FULL;
}

// ---------------------------------------------------------------- tooltip state

tooltip: struct {
    surface: *Surface;
    text:    string;
    item:    string;
};
tooltip_hover_item: string;
tooltip_hover_since: float64;
tooltip_last_hidden: float64;
tooltip_deadline: float64;

TOOLTIP_DELAY :: 500.0;
TOOLTIP_SKIP_WINDOW :: 300.0;

// ---------------------------------------------------------------- build

Bar_Item :: struct { name: string; kind: Popover_Kind; tip: string; }

build_bar :: (s: *Surface) {
    hovered_item := "";
    hovered_tip := "";
    root := box("bar", .{col = true, w = GROW, h = GROW, bg = theme.sidebar, pad = .[0, 1, 10, 10], ax = .CENTER});
    {
        // right border line (sidebar-border)
        box("bar-line", .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_RIGHT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_RIGHT_TOP,
                          w = fixed(1), h = pct(1), bg = theme.sidebar_border});
    }

    // ---- top
    {
        box("bar-top", .{col = true, gap = 4, ax = .CENTER});
        item := bar_item("cpu", .CPU, tprint("CPU %\%", cast(int) sys.cpu), *hovered_item, *hovered_tip);
        if item { icon(.CPU, ICON_MD, theme.foreground); text(tprint("%", cast(int) sys.cpu), 10, theme.muted_foreground, .MONO); }
        bar_item_end(item);
        item = bar_item("mem", .MEMORY, tprint("Memory %\%", cast(int) mem_pct()), *hovered_item, *hovered_tip);
        if item { icon(.MEMORY_STICK, ICON_MD, theme.foreground); text(tprint("%", cast(int) mem_pct()), 10, theme.muted_foreground, .MONO); }
        bar_item_end(item);
        bt_tip := ifx !sys.bt_ok then "Bluetooth: no adapter" else ifx !sys.bt_powered then "Bluetooth off" else ifx bt_connected_count() then tprint("Bluetooth: % connected", bt_connected_count()) else "Bluetooth on";
        item = bar_item("bt", .BLUETOOTH, bt_tip, *hovered_item, *hovered_tip);
        if item icon(bt_icon(), ICON_MD, ifx sys.bt_ok && sys.bt_powered then theme.foreground else theme.muted_foreground);
        bar_item_end(item);
        net_tip := ifx sys.wifi_ssid then tprint("Wi-Fi: %", sys.wifi_ssid) else ifx sys.wired then tprint("Wired: %", sys.wired_name) else ifx !sys.wifi_enabled then "Wi-Fi off" else "Not connected";
        item = bar_item("wifi", .WIFI, net_tip, *hovered_item, *hovered_tip);
        if item icon(wifi_icon(), ICON_MD, ifx sys.wifi_ssid || sys.wired then theme.foreground else theme.muted_foreground);
        bar_item_end(item);
    }

    spacer(0);
    build_workspaces(s);
    spacer(1);

    // ---- bottom
    {
        box("bar-bottom", .{col = true, gap = 4, ax = .CENTER});
        if sys.bl_present {
            item := bar_item("bright", .BRIGHTNESS, tprint("Brightness %\%", cast(int) (sys.brightness * 100 + 0.5)), *hovered_item, *hovered_tip);
            if item icon(.SUN, ICON_MD);
            bar_item_end(item);
        }
        vol_tip := ifx !sys.audio_ok then "No audio" else ifx sys.muted then "Muted" else tprint("Volume %\%", cast(int) (sys.volume * 100 + 0.5));
        item := bar_item("vol", .VOLUME, vol_tip, *hovered_item, *hovered_tip);
        if item icon(volume_icon(), ICON_MD, ifx sys.audio_ok && !sys.muted then theme.foreground else theme.muted_foreground);
        bar_item_end(item);

        t := local_time();
        MON :: string.["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
        WD  :: string.["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
        date_tip := tprint("%, % % %", WD[t.day_of_week_starting_at_0], t.day_of_month_starting_at_0 + 1, MONTH_NAMES[t.month_starting_at_0], t.year);
        item = bar_item("clock", .DATE, date_tip, *hovered_item, *hovered_tip, tall = true);
        if item {
            text(clock_hour(t), TEXT_SM, theme.foreground, .SANS_SEMIBOLD);
            text(tprint("%", formatInt(t.minute, minimum_digits = 2)), TEXT_SM, theme.foreground, .SANS_SEMIBOLD);
            vspace(2);
            if !prefs.clock_24h text(ifx t.hour < 12 then "AM" else "PM", 10, theme.muted_foreground, .SANS_MEDIUM);
            text(tprint("% %", t.day_of_month_starting_at_0 + 1, MON[t.month_starting_at_0]), 10, theme.muted_foreground);
        }
        bar_item_end(item);

        if sys.bat_present {
            bat_tip := tprint("Battery %\% · %", sys.bat_pct, sys.bat_status);
            item = bar_item("bat", .BATTERY, bat_tip, *hovered_item, *hovered_tip);
            if item {
                col := ifx sys.bat_pct <= 15 && sys.bat_status == "Discharging" then theme.destructive else theme.foreground;
                icon(battery_icon(), ICON_MD, col);
                text(tprint("%", sys.bat_pct), 10, theme.muted_foreground, .MONO);
            }
            bar_item_end(item);
        }

        // settings (opens the settings dialog; not a popover)
        leaf("bar-sep", .{w = fixed(20), h = fixed(1), bg = theme.sidebar_border});
        {
            e := make_id("settings");
            hov, held, clicked := interact(e);
            if hov { hovered_item = "settings"; hovered_tip = "Settings"; }
            open := settings.surface && !settings.closing;
            bg := ifx open then theme.sidebar_accent else ifx hov then with_alpha(theme.sidebar_accent, ifx held then 1.0 else 0.7) else Color.{};
            boxe(e, .{w = fixed(40), h = fixed(36), ax = .CENTER, ay = .CENTER, radius = rad_all(RADIUS_MD), bg = bg, scale = press_scale(e, held)});
            icon(.SETTINGS, ICON_MD, ifx open then accent else theme.foreground);
            if clicked settings_toggle();
        }
    }

    update_tooltip(hovered_item, hovered_tip);
    dump_layout();
}

// Tests: LAVENDER_SHELL_LAYOUT_DUMP=path writes {"item": [x, y, w, h], …} (sidebar coordinates) after each bar frame,
// so scenarios can click items by name instead of guessing pixels.
dump_layout :: () {
    path := env("LAVENDER_SHELL_LAYOUT_DUMP");
    if !path return;
    b: String_Builder; b.allocator = temp;
    append(*b, "{");
    first := true;
    add :: (name: string, e: Clay_ElementId) #expand {
        x, y, w, h, found := element_box(e);
        if !found return;
        if !first append(*b, ",");
        first = false;
        print_to_builder(*b, "\"%\":[%,%,%,%]", name, x, y, w, h);
    }
    for string.["cpu", "mem", "bt", "wifi", "bright", "vol", "clock", "bat", "settings"] add(it, make_id(it));
    for comp.workspaces add(tprint("ws%", it.id), make_id("ws", it.id));
    append(*b, "}");
    write_entire_file(path, builder_to_string(*b,, temp));
}

// A clickable sidebar item (36 wide). Returns true when its children should be emitted; always call bar_item_end.
bar_item :: (name: string, kind: Popover_Kind, tip: string, hovered_item: *string, hovered_tip: *string, tall := false) -> bool {
    e := make_id(name);
    hov, held, clicked := interact(e);
    open := popover.kind == kind && !popover.closing;
    if hov { hovered_item.* = name; hovered_tip.* = tip; }
    // hover colour changes instantly (seen hundreds of times a day → no animation)
    bg := ifx open then theme.sidebar_accent else ifx hov then with_alpha(theme.sidebar_accent, ifx held then 1.0 else 0.7) else Color.{};
    ui_open(e, .{col = true, w = fixed(40), h = FIT, pad = .[0, 0, 8, 8], gap = 3, ax = .CENTER, ay = .CENTER, radius = rad_all(RADIUS_MD), bg = bg,
                 scale = press_scale(e, held)});
    // open on press: xdg_popup.grab needs the serial of a button that is still held
    if hov && ui.pressed {
        x, y, w, h := element_box(e);
        popover_toggle(kind, x, y, w, h);
    }
    return true;
}
bar_item_end :: (opened: bool) { if opened ui_close(); }

build_workspaces :: (s: *Surface) {
    PILL :: 28.0;
    GAP :: 6.0;
    wss := comp.workspaces;
    active_index := 0;
    for wss if it.id == comp.active_ws active_index = it_index;
    // the active indicator glides between pills with a spring (drawn by the column's custom draw, under the pills)
    ind_y := spring(anim_key("ws-indicator"), active_index * (PILL + GAP), 700);
    pages := 1; page := 1;
    if active_index < wss.count { pages = wss[active_index].pages; page = wss[active_index].page; }
    ind := New(Ws_Indicator,, temp);
    ind.y = ind_y;
    ind.size = PILL;
    c := New(Custom,, temp);
    c.data = ind;
    c.draw = draw_ws_indicator;
    box("ws-col", .{col = true, gap = GAP, ax = .CENTER, custom = c});
    for w, i: wss {
        e := make_id("ws", w.id);
        hov, held, clicked := interact(e);
        if clicked ipc_send(tprint("workspace %", w.id));
        is_active := w.id == comp.active_ws;
        fg := ifx is_active then accent_fg else ifx w.windows > 0 then with_alpha(theme.foreground, 0.85) else with_alpha(theme.muted_foreground, 0.5);
        bg := ifx !is_active && hov then with_alpha(theme.sidebar_accent, 0.8) else Color.{};
        {
            boxe(e, .{w = fixed(PILL), h = fixed(PILL), ax = .CENTER, ay = .CENTER, radius = rad_all(RADIUS_FULL), bg = bg, scale = press_scale(e, held)});
            text(tprint("%", w.id), TEXT_XS, fg, ifx is_active then Font_Id.SANS_SEMIBOLD else .SANS_MEDIUM);
        }
        // page dots directly under the active pill (only when it has more than one page).
        // Pills before the active one keep their stride, so the indicator spring stays aligned.
        if is_active && pages > 1 {
            box("ws-pages", .{gap = 3});
            for p: 1..pages {
                cur := p == page;
                d := tween(anim_key("page-dot", p), ifx cur then 1.0 else 0.0, 180);
                box("pdot", .{w = fixed(4 + 6 * d), h = fixed(4), radius = rad_all(2), bg = mix(with_alpha(theme.muted_foreground, 0.5), accent, d)}, index = p);
            }
        }
    }
}

Ws_Indicator :: struct { y: float; size: float; }
draw_ws_indicator :: (out: *[..] Instance, x: float, y: float, w: float, h: float, clip: [4] float, data: *void) {
    d := cast(*Ws_Indicator) data;
    inst: Instance;
    inst.rect = .[x + (w - d.size) / 2, y + d.y, d.size, d.size];
    inst.color = premul(accent);
    inst.radius = .[d.size / 2, d.size / 2, d.size / 2, d.size / 2];
    inst.clip = clip;
    array_add(out, inst);
}

// ---------------------------------------------------------------- tooltips

update_tooltip :: (item_in: string, tip: string) {
    now := now_ms();
    item := item_in;
    if popover.surface && !popover.closing item = "";
    if item != tooltip_hover_item {
        free(tooltip_hover_item);
        tooltip_hover_item = copy_string(item);
        tooltip_hover_since = now;
        if tooltip.surface tooltip_hide();
        if item {
            // skip the delay when moving between items quickly
            if now - tooltip_last_hidden < TOOLTIP_SKIP_WINDOW tooltip_deadline = now;
            else tooltip_deadline = now + TOOLTIP_DELAY;
        } else tooltip_deadline = 0;
    }
    if item && !tooltip.surface && tooltip_deadline > 0 && now >= tooltip_deadline {
        tooltip_show(item, tip, instant = now - tooltip_last_hidden < TOOLTIP_SKIP_WINDOW);
    } else if item && tooltip.surface && tooltip.text != tip {
        free(tooltip.text);
        tooltip.text = copy_string(tip);
        surface_mark_dirty(tooltip.surface);
    }
}

tooltip_instant: bool;

tooltip_show :: (item: string, tip: string, instant: bool) {
    x, y, w, h, found := element_box(make_id(item));
    log_debug("tooltip_show % found % (% % % %)", item, found, x, y, w, h);
    if !found return;
    free(tooltip.text); tooltip.text = copy_string(tip);
    free(tooltip.item); tooltip.item = copy_string(item);
    tooltip_instant = instant;
    tooltip_deadline = 0;
    tw, th := measure_text(tip, .SANS, TEXT_XS, xx bar_surface.scale);
    W := cast(s32) (tw + 24 + 2);
    H := cast(s32) 28;
    s := surface_new(.TOOLTIP, build_tooltip);
    s.clear = .[0, 0, 0, 0];
    tooltip.surface = s;
    make_popup(s, bar_surface, xx x, xx y, xx w, xx h, W, H, grab = false, offset_x = 6);
    set_input_region(s, 0, 0, 0, 0);   // tooltips never take input
}

tooltip_hide :: () {
    if !tooltip.surface return;
    surface_destroy(tooltip.surface);
    tooltip.surface = null;
    tooltip_last_hidden = now_ms();
}

build_tooltip :: (s: *Surface) {
    // 125ms ease-out from scale 0.97 (instant when skipping the delay)
    t := ifx tooltip_instant then 1.0 else tween(anim_key("tooltip"), 1, 125, EASE_OUT, initial = 0);
    s.opacity = t;
    s.zoom = 0.97 + 0.03 * t;
    s.origin_x, s.origin_y = 0, xx (s.height / 2);
    box("tip", .{w = GROW, h = GROW, pad = .[12, 12, 6, 6], radius = rad_all(RADIUS_MD), bg = theme.foreground, ay = .CENTER});
    text(tooltip.text, TEXT_XS, theme.background, .SANS_MEDIUM);
}
