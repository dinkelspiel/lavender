// Empty-workspace dashboard: when the page you are looking at has no windows, a bento grid with a user card,
// clock, neofetch-style system facts and live resources fades in underneath (BOTTOM layer, below windows).
// Motion: 220 ms ease-out in (opacity + scale 0.985 → 1), 140 ms out. See the motion skill.

desktop_update :: () {
    for o: wl.outputs {
        want := desktop_wanted(o);
        if want && !o.desktop desktop_create(o);
        if o.desktop surface_mark_dirty(o.desktop);
    }
}

desktop_wanted :: (o: *Output_Info) -> bool {
    if !comp.connected || overview.surface || !prefs.dashboard return false;
    out := comp_output(o.name);
    if !out return false;
    ws := comp_ws(out.ws);
    if !ws return true;   // workspace not in state yet → it's empty
    if ws.page < 1 || ws.page > ws.page_windows.count return ws.windows == 0;
    return ws.page_windows[ws.page - 1] == 0;
}

desktop_create :: (o: *Output_Info) {
    s := surface_new(.BAR, build_desktop);
    s.owner = o;
    s.clear = .[0, 0, 0, 0];
    o.desktop = s;
    make_layer_surface(s, "lavender-desktop", 0, 1 | 2 | 4 | 8, 0, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE,
                       layer = ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM, output = o.wl);
    set_input_region(s, 0, 0, 0, 0);   // purely decorative: clicks go to the desktop/compositor
}

// Destroy dashboards whose fade-out finished.
desktop_reap :: () {
    for o: wl.outputs {
        s := o.desktop;
        if s && s.reap { surface_destroy(s); o.desktop = null; }
    }
    if overview.surface && overview.surface.reap && !overview.closing {
        overview.closing = true;
        overview_reap(force = true);
    }
}

build_desktop :: (s: *Surface) {
    o := cast(*Output_Info) s.owner;
    want := desktop_wanted(o);
    t := tween(anim_key("desktop-in"), ifx want then 1.0 else 0.0, ifx want then 220.0 else 140.0, EASE_OUT, initial = 0);
    s.opacity = t;
    s.zoom = 0.985 + 0.015 * t;
    s.origin_x, s.origin_y = s.width / 2.0, s.height / 2.0;
    if !want && t <= 0.001 { s.reap = true; return; }

    out := comp_output(o.name);
    ws := ifx out then comp_ws(out.ws) else null;
    ws_id := ifx out then out.ws else 1;

    W := cast(float) s.width;
    max_w := min(W - 96, 1180.0);
    box("dt-root", .{w = GROW, h = GROW, ax = .CENTER, ay = .CENTER, pad = pad_all(32)});
    box("dt-grid", .{col = true, w = fixed(max_w), gap = 14});

    // ---- row 1: user · clock · workspace
    {
        box("dt-r1", .{w = GROW, gap = 14, h = fixed(176)});
        {
            bento_card("dt-user", 1.25);
            {
                box("dt-user-row", .{gap = 18, ay = .CENTER, w = GROW, h = GROW});
                {
                    box("dt-avatar", .{w = fixed(76), h = fixed(76), radius = rad_all(38), bg = with_alpha(accent, 0.18),
                                       border = with_alpha(accent, 0.45), border_w = 1, ax = .CENTER, ay = .CENTER});
                    text(initials(info.real_name), TEXT_2XL, accent, .SANS_SEMIBOLD);
                }
                {
                    box("dt-user-t", .{col = true, gap = 4, w = GROW});
                    text(tprint("Welcome back, %", first_name(info.real_name)), TEXT_LG + 2, theme.foreground, .SANS_SEMIBOLD);
                    text(tprint("%@%", info.user, info.host), TEXT_SM, theme.muted_foreground, .MONO);
                    vspace(6);
                    {
                        box("dt-user-badges", .{gap = 6});
                        badge(tprint("up %", fmt_uptime(sys.uptime_s)), .SECONDARY, 1);
                        badge("lavender 1.0", .BRAND, 2);
                    }
                }
            }
            bento_end();
        }
        {
            bento_card("dt-clock", 1);
            t := local_time();
            WD :: string.["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
            box("dt-clock-c", .{col = true, gap = 2, w = GROW, h = GROW, ay = .CENTER});
            text(clock_text(t, with_suffix = false), 56, theme.foreground, .SANS_SEMIBOLD);
            text(tprint("%, % %", WD[t.day_of_week_starting_at_0], t.day_of_month_starting_at_0 + 1, MONTH_NAMES[t.month_starting_at_0]), TEXT_SM, theme.muted_foreground);
            bento_end();
        }
        {
            bento_card("dt-ws", 1);
            box("dt-ws-c", .{col = true, gap = 6, w = GROW, h = GROW});
            {
                box("dt-ws-h", .{gap = 8, ay = .CENTER});
                text(tprint("Workspace %", ws_id), TEXT_LG, theme.foreground, .SANS_SEMIBOLD);
                if ws && ws.pages > 1 badge(tprint("page % of %", ws.page, ws.pages), .OUTLINE, 3);
            }
            text("Nothing open here yet.", TEXT_SM, theme.muted_foreground);
            spacer(4);
            // from the live shortcut list (Settings → Shortcuts can change them)
            ov := bind_keys_for("overview");
            if !ov.count && prefs.overview_on_tap array_add(*ov, "Super");   // tap Super alone
            keys_hint("dt-k1", ov, "Search apps & windows");
            keys_hint("dt-k2", bind_keys_for("exec-terminal"), "Terminal");
            keys_hint("dt-k3", bind_keys_for("page next"), "Next page · or swipe with 3 fingers");
            bento_end();
        }
    }

    // ---- row 2: system (neofetch) · resources
    {
        box("dt-r2", .{w = GROW, gap = 14, h = fixed(262)});
        {
            bento_card("dt-sys", 1.6);
            {
                box("dt-sys-h", .{gap = 8, ay = .CENTER});
                icon(.MONITOR, ICON_SM, accent);
                text(tprint("%@%", info.user, info.host), TEXT_SM, accent, .MONO);
            }
            leaf("dt-sys-sep", .{w = GROW, h = fixed(1), bg = theme.border});
            res := tprint("%×%", ifx out then out.w else 0, ifx out then out.h else 0);
            mem := tprint("% / %", fmt_bytes(sys.mem_used), fmt_bytes(sys.mem_total));
            rows := [2]string.[
                .["OS", info.os], .["Kernel", info.kernel], .["Uptime", fmt_uptime(sys.uptime_s)],
                .["Packages", tprint("% (pacman)", info.packages)], .["Shell", info.shell], .["WM", "lavender (Wayland)"],
                .["Resolution", res], .["CPU", tprint("% (%)", info.cpu_model, info.cores)], .["GPU", info.gpu], .["Memory", mem],
            ];
            {
                box("dt-sys-cols", .{gap = 24, w = GROW});
                for col: 0..1 {
                    box("dt-sys-col", .{col = true, gap = 7, w = GROW}, index = col);
                    for i: 0..4 {
                        r := rows[col * 5 + i];
                        box("dt-kv", .{gap = 10, w = GROW}, index = col * 5 + i);
                        { box("dt-k", .{w = fixed(84)}, index = col * 5 + i); text(r[0], TEXT_SM, accent, .SANS_MEDIUM); }
                        text(truncate_to(r[1], TEXT_SM, (max_w * 1.6 / 2.6 - 64) / 2 - 100), TEXT_SM, theme.foreground);
                    }
                }
            }
            spacer(9);
            // neofetch colour blocks
            {
                box("dt-palette", .{gap = 6});
                cols := Color.[accent, rgb(0x60a5fa), rgb(0x4ade80), theme.warning, rgb(0xf472b6), theme.destructive, theme.muted_foreground, theme.foreground];
                for c, i: cols box("dt-sw", .{w = fixed(26), h = fixed(14), radius = rad_all(4), bg = c}, index = i);
            }
            bento_end();
        }
        {
            bento_card("dt-res", 1);
            res_row :: (name: string, label: string, value: string, frac: float, index: int) #expand {
                box("dt-res-row", .{col = true, gap = 6, w = GROW}, index = index);
                {
                    box("dt-res-h", .{w = GROW}, index = index);
                    { box("dt-res-l", .{w = GROW}, index = index); text(label, TEXT_SM, theme.foreground, .SANS_MEDIUM); }
                    text(value, TEXT_XS, theme.muted_foreground, .MONO);
                }
                progress(frac, 20 + index, accent);
            }
            {
                box("dt-cpu-h", .{w = GROW});
                { box("dt-cpu-l", .{w = GROW}); text("CPU", TEXT_SM, theme.foreground, .SANS_MEDIUM); }
                text(tprint("%\%", cast(int) sys.cpu), TEXT_XS, theme.muted_foreground, .MONO);
            }
            sparkline("dt-spark", sys.cpu_hist, GROW, 44, accent, 100);
            res_row("mem", "Memory", tprint("% / %", fmt_bytes(sys.mem_used), fmt_bytes(sys.mem_total)), mem_pct() / 100.0, 1);
            if sys.disk_total res_row("disk", "Disk /", tprint("% / %", fmt_bytes(sys.disk_used), fmt_bytes(sys.disk_total)), cast(float) sys.disk_used / cast(float) sys.disk_total, 2);
            if sys.swap_total res_row("swap", "Swap", tprint("% / %", fmt_bytes(sys.swap_used), fmt_bytes(sys.swap_total)), cast(float) sys.swap_used / cast(float) sys.swap_total, 3);
            bento_end();
        }
    }

    // ---- row 3: network · power · audio
    {
        box("dt-r3", .{w = GROW, gap = 14, h = fixed(92)});
        {
            bento_card("dt-net", 1);
            box("dt-net-c", .{gap = 14, ay = .CENTER, w = GROW, h = GROW});
            tile_icon("dt-net-i", wifi_icon());
            {
                box("dt-net-t", .{col = true, gap = 3, w = GROW});
                if sys.wifi_ssid { text(sys.wifi_ssid, TEXT_SM, theme.foreground, .SANS_MEDIUM); text(ifx sys.wifi_ip then sys.wifi_ip else tprint("Signal %\%", sys.wifi_signal), TEXT_XS, theme.muted_foreground, .MONO); }
                else if sys.wired { text("Wired", TEXT_SM, theme.foreground, .SANS_MEDIUM); text(sys.wired_name, TEXT_XS, theme.muted_foreground); }
                else { text("Offline", TEXT_SM, theme.foreground, .SANS_MEDIUM); text(ifx sys.wifi_enabled then "Not connected" else "Wi-Fi off", TEXT_XS, theme.muted_foreground); }
            }
            bento_end();
        }
        {
            bento_card("dt-pow", 1);
            box("dt-pow-c", .{gap = 14, ay = .CENTER, w = GROW, h = GROW});
            tile_icon("dt-pow-i", ifx sys.bat_present then battery_icon() else Icon.PLUG);
            {
                box("dt-pow-t", .{col = true, gap = 3, w = GROW});
                if sys.bat_present { text(tprint("%\% battery", sys.bat_pct), TEXT_SM, theme.foreground, .SANS_MEDIUM); text(sys.bat_status, TEXT_XS, theme.muted_foreground); }
                else { text("AC power", TEXT_SM, theme.foreground, .SANS_MEDIUM); text("No battery", TEXT_XS, theme.muted_foreground); }
            }
            bento_end();
        }
        {
            bento_card("dt-aud", 1);
            box("dt-aud-c", .{gap = 14, ay = .CENTER, w = GROW, h = GROW});
            tile_icon("dt-aud-i", volume_icon());
            {
                box("dt-aud-t", .{col = true, gap = 3, w = GROW});
                text(ifx !sys.audio_ok then "No audio" else ifx sys.muted then "Muted" else tprint("Volume %\%", cast(int) (sys.volume * 100 + 0.5)), TEXT_SM, theme.foreground, .SANS_MEDIUM);
                name := "";
                for sys.sinks if it.is_default name = it.name;
                text(ifx name then name else "Default output", TEXT_XS, theme.muted_foreground);
            }
            bento_end();
        }
    }
}

bento_card :: (name: string, weight: float) {
    // GROW children share space equally in Clay; weight is expressed as a min width so wide cards get more room
    ui_open(make_id(name), .{col = true, w = grow_min(weight * 200), h = GROW, pad = pad_all(20), gap = 10,
                             radius = rad_all(RADIUS_XL), bg = with_alpha(theme.card, 0.92), border = theme.border, border_w = 1, shadow = .SM});
}
bento_end :: () { ui_close(); }

tile_icon :: (name: string, i: Icon) {
    box(name, .{w = fixed(44), h = fixed(44), radius = rad_all(RADIUS_LG), bg = theme.muted, ax = .CENTER, ay = .CENTER});
    icon(i, ICON_MD, theme.foreground);
}

keys_hint :: (name: string, keys: [] string, label: string) {
    if !keys.count return;
    box(name, .{gap = 6, ay = .CENTER});
    for k, i: keys {
        if i text("+", TEXT_XS, theme.muted_foreground);
        kbd(k, i + cast(int) (anim_key(name) & 0xff) * 16);   // unique ids across hint rows
    }
    text(label, TEXT_XS, theme.muted_foreground);
}

first_name :: (n: string) -> string {
    i := find_index_from_left(n, #char " ");
    return ifx i > 0 then slice(n, 0, i) else n;
}

// Cut `s` with an ellipsis so it fits `max_w` logical px at `size`.
truncate_to :: (s: string, size: float, max_w: float, font := Font_Id.SANS) -> string {
    w, _ := measure_text(s, font, size, ui.scale);
    if w <= max_w return s;
    lo, hi := 0, s.count;
    while lo < hi {
        mid := (lo + hi + 1) / 2;
        // keep utf8 boundaries
        m := mid;
        while m > 0 && m < s.count && (s[m] & 0xc0) == 0x80 m -= 1;
        cw, _ := measure_text(tprint("%…", slice(s, 0, m)), font, size, ui.scale);
        if cw <= max_w lo = mid; else hi = mid - 1;
    }
    m := lo;
    while m > 0 && m < s.count && (s[m] & 0xc0) == 0x80 m -= 1;
    return tprint("%…", slice(s, 0, m));
}
