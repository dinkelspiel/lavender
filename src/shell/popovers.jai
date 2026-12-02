// Quick-settings popovers (GNOME-like, shadcn look). One open at a time, anchored right of its sidebar item.

Popover_Kind :: enum u8 { NONE; WIFI; BLUETOOTH; VOLUME; BRIGHTNESS; BATTERY; DATE; CPU; MEMORY; }

POP_W :: 320;
POP_MARGIN :: 16;      // transparent margin around the card for its shadow

popover: struct {
    kind:      Popover_Kind;
    surface:   *Surface;
    ax, ay, aw, ah: float;     // anchor (sidebar coords)
    closing:   bool;
    closed_at: float64;
    content_h: float;
    // per-popover UI state
    pw_ssid:   string;         // network awaiting a password
    pw_buf:    Text_Buffer;
    cal_y, cal_m: int;
    reveal_pw: bool;
};

popover_toggle :: (kind: Popover_Kind, x: float, y: float, w: float, h: float) {
    if popover.kind == kind && popover.surface && !popover.closing { popover_close(); return; }
    if popover.surface popover_destroy();
    tooltip_hide();
    popover.kind = kind;
    popover.closing = false;
    popover.ax, popover.ay, popover.aw, popover.ah = x, y, w, h;
    popover.pw_ssid = "";
    popover.pw_buf.data.count = 0;
    t := local_time();
    popover.cal_y, popover.cal_m = t.year, t.month_starting_at_0 + 1;
    est := estimate_height(kind);
    popover.content_h = est;
    // Ask for keyboard focus BEFORE the grabbed popup exists: wlroots' popup keyboard grab ignores focus changes.
    bar_set_keyboard(true);
    wl_display_roundtrip(wl.display);
    s := surface_new(.POPOVER, build_popover);
    s.clear = .[0, 0, 0, 0];
    popover.surface = s;
    make_popup(s, bar_surface, xx x, xx y, xx w, xx h, POP_W + 2 * POP_MARGIN, xx (est + 2 * POP_MARGIN), grab = true, offset_x = 8 - POP_MARGIN);
    set_input_region(s, POP_MARGIN, POP_MARGIN, POP_W, xx est);
    // refresh what this popover shows right away
    if kind == {
        case .WIFI;      sys_poke(.NET);
        case .BLUETOOTH; sys_poke(.BT);
        case .VOLUME;    sys_poke(.AUDIO);
        case .BRIGHTNESS; sys_poke(.BRIGHTNESS);
        case .BATTERY;   sys_poke(.POWER);
    }
    surface_mark_dirty(bar_surface);
}

popover_close :: (immediate := false) {
    if !popover.surface return;
    if immediate { popover_destroy(); return; }
    if popover.closing return;
    popover.closing = true;
    popover.closed_at = now_ms();
    set_input_region(popover.surface, 0, 0, 0, 0);
    bar_set_keyboard(false);
    surface_mark_dirty(popover.surface);
    surface_mark_dirty(bar_surface);
}

popover_destroy :: () {
    if popover.surface surface_destroy(popover.surface);
    popover.surface = null;
    popover.kind = .NONE;
    popover.closing = false;
    bar_set_keyboard(false);
    surface_mark_dirty(bar_surface);
}

// Destroy a closing popover once its exit motion finished.
popover_reap :: () {
    if popover.surface && popover.closing && now_ms() - popover.closed_at > 100 * motion_slowmo + 20 popover_destroy();
}

estimate_height :: (k: Popover_Kind) -> float {
    if k == {
        case .WIFI;      return 380;
        case .BLUETOOTH; return 300;
        case .VOLUME;    return 220;
        case .BRIGHTNESS; return 120;
        case .BATTERY;   return 220;
        case .DATE;      return 340;
        case .CPU;       return 220;
        case .MEMORY;    return 220;
    }
    return 200;
}

build_popover :: (s: *Surface) {
    // open: 150ms ease-out, opacity 0→1, scale 0.96→1 from the anchor side. close: 100ms.
    t: float;
    if popover.closing t = tween(anim_key("pop"), 0, 100, EASE_OUT);
    else               t = tween(anim_key("pop"), 1, 150, EASE_OUT, initial = 0);
    s.opacity = t;
    s.zoom = 0.96 + 0.04 * t;
    // scale from the trigger: left edge of the card, at the sidebar item's centre (the popup may have slid on-screen)
    s.origin_x = POP_MARGIN;
    s.origin_y = clamp(popover.ay + popover.ah / 2 - cast(float) s.popup_y, POP_MARGIN, POP_MARGIN + popover.content_h);

    box("pop-root", .{w = GROW, h = GROW, pad = pad_all(POP_MARGIN), ay = .START});
    card := box("pop-card", .{col = true, w = fixed(POP_W), h = FIT, pad = pad_all(16), gap = 14, radius = rad_all(RADIUS_LG),
                              bg = theme.popover, border = theme.border, border_w = 1, shadow = .LG});
    if popover.kind == {
        case .WIFI;       pop_wifi();
        case .BLUETOOTH;  pop_bluetooth();
        case .VOLUME;     pop_volume();
        case .BRIGHTNESS; pop_brightness();
        case .BATTERY;    pop_battery();
        case .DATE;       pop_date();
        case .CPU;        pop_cpu();
        case .MEMORY;     pop_memory();
    }
    // fit the surface to the card (measured from the previous layout)
    _, _, _, ch, found := element_box(card);
    if found && abs(ch - popover.content_h) > 1 && !popover.closing {
        popover.content_h = ch;
        popup_reposition(s, xx popover.ax, xx popover.ay, xx popover.aw, xx popover.ah, POP_W + 2 * POP_MARGIN, xx (ch + 2 * POP_MARGIN), 8 - POP_MARGIN);
        set_input_region(s, POP_MARGIN, POP_MARGIN, POP_W, xx ch);
        ui.animating = true;
    }
}

header :: (title: string, subtitle := "", toggle_name := "", toggle_on := false, toggle_enabled := true) -> toggled: bool {
    toggled := false;
    box("pop-head", .{w = GROW, ay = .CENTER, gap = 12});
    {
        box("pop-head-text", .{col = true, w = GROW, gap = 2});
        text(title, TEXT_BASE, theme.foreground, .SANS_SEMIBOLD);
        if subtitle text(subtitle, TEXT_XS, theme.muted_foreground);
    }
    if toggle_name toggled = switch_(toggle_name, toggle_on, disabled = !toggle_enabled);
    return toggled;
}

section_label :: (s: string, index := 0) -> Clay_ElementId {
    e := make_id("sec", index);
    return e;
}

error_line :: () {
    if !sys.last_error return;
    box("pop-err", .{w = GROW, pad = .[10, 10, 8, 8], radius = rad_all(RADIUS_MD), bg = with_alpha(theme.destructive, 0.12), gap = 8, ay = .CENTER});
    icon(.CIRCLE_X, ICON_SM, theme.destructive);
    text(sys.last_error, TEXT_XS, theme.destructive, wrap = true);
}

signal_icon :: (s: int) -> Icon {
    b := signal_bucket(s);
    return ifx b == 3 then Icon.WIFI else ifx b == 2 then Icon.WIFI_HIGH else ifx b == 1 then Icon.WIFI_LOW else Icon.WIFI_ZERO;
}

// ---------------------------------------------------------------- Wi-Fi

pop_wifi :: () {
    sub := ifx !sys.nm_ok then "NetworkManager unavailable" else ifx !sys.wifi_dev then "No Wi-Fi adapter" else ifx !sys.wifi_enabled then "Off" else ifx sys.wifi_ssid then "Connected" else "Not connected";
    if header("Wi-Fi", sub, "wifi-toggle", sys.wifi_enabled, sys.nm_ok && sys.wifi_dev != "") {
        sys_action(.NET, "nmcli", "radio", "wifi", ifx sys.wifi_enabled then "off" else "on");
        sys.wifi_enabled = !sys.wifi_enabled;   // optimistic
    }
    if sys.wired {
        box("wired", .{w = GROW, pad = .[10, 10, 8, 8], gap = 10, radius = rad_all(RADIUS_MD), bg = theme.muted, ay = .CENTER});
        icon(.ETHERNET, ICON_SM);
        { box("wired-t", .{col = true, w = GROW}); text("Wired", TEXT_SM, theme.foreground, .SANS_MEDIUM); text(sys.wired_name, TEXT_XS, theme.muted_foreground); }
        badge("Connected", .BRAND);
    }
    if !sys.wifi_enabled || !sys.wifi_dev { error_line(); return; }

    // current network
    if sys.wifi_ssid {
        box("wifi-cur", .{w = GROW, pad = .[10, 10, 10, 10], gap = 10, radius = rad_all(RADIUS_MD), bg = theme.muted, ay = .CENTER});
        icon(signal_icon(sys.wifi_signal), ICON_SM, accent);
        {
            box("wifi-cur-t", .{col = true, w = GROW, gap = 2});
            text(sys.wifi_ssid, TEXT_SM, theme.foreground, .SANS_MEDIUM);
            text(ifx sys.wifi_ip then tprint("% · %\%", sys.wifi_ip, sys.wifi_signal) else tprint("Signal %\%", sys.wifi_signal), TEXT_XS, theme.muted_foreground);
        }
        if button("wifi-disc", "Disconnect", .OUTLINE, .SM) sys_action(.NET, "nmcli", "device", "disconnect", sys.wifi_dev);
    }

    // list header
    {
        box("wifi-lh", .{w = GROW, ay = .CENTER});
        { box("wifi-lht", .{w = GROW}); text("Networks", TEXT_XS, theme.muted_foreground, .SANS_MEDIUM); }
        if sys.wifi_scanning spinner("wifi-spin");
        else if icon_button("wifi-rescan", .REFRESH_CW, .GHOST, .ICON_SM, color = theme.muted_foreground) {
            sys_set_busy(wifi_scanning = true);
            sys_action(.NET, "nmcli", "device", "wifi", "rescan");
        }
    }

    {
        // Clay does not fit-size a clipped axis to its children → size scroll lists explicitly.
        rows := 0;
        for sys.networks if !it.in_use rows += 1;
        est := rows * 38.0 + ifx popover.pw_ssid then 96.0 else 0.0;
        scroll := est > 260;
        box("wifi-list", .{col = true, w = GROW, h = ifx scroll then fixed(260) else FIT, gap = 2, clip_y = scroll});
        shown := 0;
        for n, i: sys.networks {
            if n.in_use continue;
            shown += 1;
            hov, clicked := list_item_begin("net", i, selected = popover.pw_ssid == n.ssid);
            icon(signal_icon(n.signal), ICON_SM, theme.foreground);
            { box("net-t", .{w = GROW}, index = i); text(n.ssid, TEXT_SM); }
            if sys.wifi_connecting == n.ssid spinner("net-spin", 14);
            else if n.secure icon(.LOCK, 14, theme.muted_foreground);
            list_item_end();
            if clicked {
                if n.secure && !n.known {
                    popover.pw_ssid = copy_string(n.ssid);
                    popover.pw_buf.data.count = 0;
                    ui.focus_id = 0;
                } else {
                    popover.pw_ssid = "";
                    sys_set_busy(wifi_connecting = n.ssid);
                    if n.known sys_action(.NET, "nmcli", "connection", "up", "id", n.ssid);
                    else sys_action(.NET, "nmcli", "device", "wifi", "connect", n.ssid);
                }
            }
            if popover.pw_ssid == n.ssid {
                // inline password row
                box("pw-row", .{col = true, w = GROW, gap = 8, pad = .[10, 10, 4, 8]}, index = i);
                submit := input("pw", *popover.pw_buf, "Password", password = !popover.reveal_pw, autofocus = true);
                {
                    box("pw-actions", .{w = GROW, gap = 8, ay = .CENTER}, index = i);
                    if icon_button("pw-eye", ifx popover.reveal_pw then Icon.EYE_OFF else Icon.EYE, .GHOST, .ICON_SM, color = theme.muted_foreground) popover.reveal_pw = !popover.reveal_pw;
                    spacer(7);
                    if button("pw-cancel", "Cancel", .GHOST, .SM) popover.pw_ssid = "";
                    if button("pw-ok", "Connect", .DEFAULT, .SM, disabled = popover.pw_buf.data.count < 8) || (submit && popover.pw_buf.data.count >= 8) {
                        pw := text_buffer_string(*popover.pw_buf);
                        sys_set_busy(wifi_connecting = n.ssid);
                        wifi_connect_with_password(n.ssid, pw);
                        popover.pw_ssid = "";
                        popover.pw_buf.data.count = 0;
                    }
                }
            }
        }
        if shown == 0 {
            box("wifi-none", .{w = GROW, pad = .[10, 10, 10, 10], ax = .CENTER});
            text(ifx sys.wifi_scanning then "Scanning…" else "No networks found", TEXT_SM, theme.muted_foreground);
        }
    }
    error_line();
}

// ---------------------------------------------------------------- Bluetooth

pop_bluetooth :: () {
    sub := ifx !sys.bt_ok then "No Bluetooth adapter" else ifx !sys.bt_powered then "Off" else tprint("% connected", bt_connected_count());
    if header("Bluetooth", sub, "bt-toggle", sys.bt_powered, sys.bt_ok) {
        sys_action(.BT, "bluetoothctl", "power", ifx sys.bt_powered then "off" else "on");
        sys.bt_powered = !sys.bt_powered;
    }
    if !sys.bt_ok || !sys.bt_powered { error_line(); return; }
    {
        box("bt-lh", .{w = GROW, ay = .CENTER});
        { box("bt-lht", .{w = GROW}); text("Devices", TEXT_XS, theme.muted_foreground, .SANS_MEDIUM); }
        if sys.bt_scanning spinner("bt-spin");
        else if button("bt-scan", "Scan", .GHOST, .SM, lead = .SEARCH) {
            sys_set_busy(bt_scanning = true);
            sys_action(.BT, "bluetoothctl", "--timeout", "10", "scan", "on");
        }
    }
    {
        est := sys.bt_devices.count * 42.0;
        scroll := est > 260;
        box("bt-list", .{col = true, w = GROW, h = ifx scroll then fixed(260) else FIT, gap = 2, clip_y = scroll});
        if sys.bt_devices.count == 0 {
            box("bt-none", .{w = GROW, pad = .[10, 10, 10, 10], ax = .CENTER});
            text(ifx sys.bt_scanning then "Searching for devices…" else "No devices. Press Scan to discover.", TEXT_SM, theme.muted_foreground);
        }
        for d, i: sys.bt_devices {
            hov, clicked := list_item_begin("btdev", i, selected = d.connected);
            ic := Icon.BLUETOOTH;
            if contains(d.icon, "audio") || contains(d.icon, "head") ic = .HEADPHONES;
            else if contains(d.icon, "phone") ic = .SMARTPHONE;
            else if contains(d.icon, "keyboard") ic = .KEYBOARD;
            else if contains(d.icon, "mouse") ic = .MOUSE;
            else if contains(d.icon, "computer") ic = .LAPTOP;
            icon(ic, ICON_SM, ifx d.connected then accent else theme.foreground);
            { box("btd-t", .{col = true, w = GROW, gap = 1}, index = i); text(d.name, TEXT_SM); if !d.paired text(d.mac, TEXT_XS, theme.muted_foreground, .MONO); }
            if sys.bt_busy == d.mac spinner("bt-dspin", 14);
            else if d.connected badge("Connected", .BRAND, i);
            else if d.paired badge("Paired", .OUTLINE, i);
            list_item_end();
            if clicked && sys.bt_busy == "" {
                sys_set_busy(bt_busy = d.mac);
                if d.connected sys_action(.BT, "bluetoothctl", "disconnect", d.mac);
                else if d.paired sys_action(.BT, "bluetoothctl", "connect", d.mac);
                else {
                    // one action: stop at the first failing step so its error is the one shown
                    mac := d.mac;   // bluetoothctl MACs are [0-9A-F:] only, safe to interpolate
                    sys_action(.BT, "sh", "-c", tprint("bluetoothctl pair % && bluetoothctl trust % && bluetoothctl connect %", mac, mac, mac));
                }
            }
        }
    }
    error_line();
}

// ---------------------------------------------------------------- volume / brightness

pop_volume :: () {
    if !sys.audio_ok { header("Sound", "No audio server (PipeWire) found"); return; }
    if header("Sound", ifx sys.muted then "Muted" else tprint("%\%", cast(int) (sys.volume * 100 + 0.5)), "vol-mute", !sys.muted) {
        sys_action(.AUDIO, "wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle");
        sys.muted = !sys.muted;
    }
    {
        box("vol-row", .{w = GROW, gap = 10, ay = .CENTER});
        icon(volume_icon(), ICON_SM, theme.muted_foreground);
        v, changed := slider("vol-slider", clamp(sys.volume, 0, 1), brand = true);
        if changed {
            sys.volume = v;
            sys_action(.AUDIO, "wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", fmt_fixed(v, 2), coalesce_key = "volume");
            surface_mark_dirty(bar_surface);
        }
        { box("vol-pct", .{w = fixed(36), ax = .END}); text(tprint("%\%", cast(int) (sys.volume * 100 + 0.5)), TEXT_XS, theme.muted_foreground, .MONO); }
    }
    if sys.sinks.count > 0 {
        separator(1);
        text("Output", TEXT_XS, theme.muted_foreground, .SANS_MEDIUM);
        box("sinks", .{col = true, w = GROW, gap = 2});
        for k, i: sys.sinks {
            hov, clicked := list_item_begin("sink", i, selected = k.is_default);
            icon(ifx contains(to_lower_copy(k.name,, temp), "head") then Icon.HEADPHONES else Icon.SPEAKER, ICON_SM);
            { box("sink-t", .{w = GROW}, index = i); text(k.name, TEXT_SM); }
            if k.is_default icon(.CHECK, ICON_SM, accent);
            list_item_end();
            if clicked && !k.is_default sys_action(.AUDIO, "wpctl", "set-default", tprint("%", k.id));
        }
    }
    error_line();
}

pop_brightness :: () {
    header("Brightness", tprint("%\%", cast(int) (sys.brightness * 100 + 0.5)));
    box("bl-row", .{w = GROW, gap = 10, ay = .CENTER});
    icon(.SUN_DIM, ICON_SM, theme.muted_foreground);
    v, changed := slider("bl-slider", sys.brightness, brand = true);
    icon(.SUN, ICON_SM, theme.muted_foreground);
    if changed {
        sys.brightness = max(v, 0.01);
        pct := cast(int) (max(v, 0.01) * 100 + 0.5);
        o := env("LAVENDER_BACKLIGHT_DIR");
        if o sys_action(.BRIGHTNESS, "sh", "-c", tprint("echo $(( $(cat %1/max_brightness) * % / 100 )) > %1/brightness", o, pct), coalesce_key = "brightness");
        else sys_action(.BRIGHTNESS, "brightnessctl", "-q", "set", tprint("%\%", pct), coalesce_key = "brightness");
        surface_mark_dirty(bar_surface);
    }
}

// ---------------------------------------------------------------- battery

pop_battery :: () {
    header("Battery", sys.bat_status);
    {
        box("bat-big", .{w = GROW, gap = 12, ay = .END});
        text(tprint("%\%", sys.bat_pct), TEXT_4XL, theme.foreground, .SANS_SEMIBOLD);
        {
            box("bat-time", .{col = true, pad = .[0, 0, 0, 6]});
            if sys.bat_minutes > 0 {
                h, m := sys.bat_minutes / 60, sys.bat_minutes % 60;
                text(tprint("%h %m %", h, m, ifx sys.bat_status == "Charging" then "until full" else "remaining"), TEXT_SM, theme.muted_foreground);
            } else text(ifx sys.ac_online then "Plugged in" else "On battery", TEXT_SM, theme.muted_foreground);
        }
    }
    progress(sys.bat_pct / 100.0, 0, ifx sys.bat_pct <= 15 then theme.destructive else accent);
    if sys.has_ppd {
        separator(1);
        text("Power mode", TEXT_XS, theme.muted_foreground, .SANS_MEDIUM);
        modes := string.["power-saver", "balanced", "performance"];
        labels := string.["Saver", "Balanced", "Performance"];
        sel := 1;
        for modes if it == sys.power_profile sel = it_index;
        nsel := segmented("ppd", labels, sel);
        if nsel != sel {
            free(optimistic_profile);
            optimistic_profile = copy_string(modes[nsel]);
            sys.power_profile = optimistic_profile;
            sys_action(.POWER, "powerprofilesctl", "set", modes[nsel]);
        }
    }
}

// ---------------------------------------------------------------- date

pop_date :: () {
    t := local_time();
    WD :: string.["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
    {
        box("date-head", .{col = true, gap = 2});
        text(WD[t.day_of_week_starting_at_0], TEXT_SM, theme.muted_foreground);
        text(tprint("% %, %", MONTH_NAMES[t.month_starting_at_0], t.day_of_month_starting_at_0 + 1, t.year), TEXT_2XL, theme.foreground, .SANS_SEMIBOLD);
    }
    separator(1);
    {
        box("cal-wrap", .{w = GROW, ax = .CENTER});
        d := calendar("cal", popover.cal_y, popover.cal_m, t.year, t.month_starting_at_0 + 1, t.day_of_month_starting_at_0 + 1);
        if d != 0 {
            popover.cal_m += d;
            if popover.cal_m < 1 { popover.cal_m = 12; popover.cal_y -= 1; }
            if popover.cal_m > 12 { popover.cal_m = 1; popover.cal_y += 1; }
        }
    }
}

// ---------------------------------------------------------------- cpu / memory

pop_cpu :: () {
    header("Processor", ifx sys.temp_c > 0 then tprint("Load % · %°C", fmt_fixed(sys.load1, 2), cast(int) sys.temp_c) else tprint("Load %", fmt_fixed(sys.load1, 2)));
    {
        box("cpu-big", .{w = GROW, gap = 8, ay = .END});
        text(tprint("%\%", cast(int) sys.cpu), TEXT_4XL, theme.foreground, .SANS_SEMIBOLD);
        { box("cpu-l", .{pad = .[0, 0, 0, 7]}); text("in use", TEXT_SM, theme.muted_foreground); }
    }
    sparkline("cpu-spark", sys.cpu_hist, GROW, 56, accent, 100);
    text("Last 60 seconds", TEXT_XS, theme.muted_foreground);
}

// nmcli reads the PSK from a private file (0600 in $XDG_RUNTIME_DIR) instead of argv, which /proc/*/cmdline exposes.
wifi_connect_with_password :: (ssid: string, pw: string) {
    dir := runtime_dir();
    path := tprint("%/lavender-psk-%", dir, getpid());
    fd := open(temp_c_string(path), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 384 /* 0600 */);
    if fd < 0 { log_err("cannot write %", path); return; }
    write_all(fd, tprint("802-11-wireless-security.psk:%\n", pw));
    close(fd);
    // SSID and path are passed as positional args ($1/$2), never interpolated into the script
    script :: #string END
n="$1"; f="$2"
nmcli connection delete id "$n" >/dev/null 2>&1
nmcli connection add type wifi con-name "$n" ifname '*' ssid "$n" wifi-sec.key-mgmt wpa-psk wifi-sec.psk-flags 0 >/dev/null || { rm -f "$f"; exit 1; }
nmcli connection up id "$n" passwd-file "$f"; r=$?
rm -f "$f"
[ $r -eq 0 ] || nmcli connection delete id "$n" >/dev/null 2>&1
exit $r
END
    sys_action(.NET, "sh", "-c", script, "lavender-wifi", ssid, path);
}

gib :: (b: u64) -> string { return tprint("%", fmt_fixed(cast(float64) b / (1024.0 * 1024.0 * 1024.0), 1)); }

pop_memory :: () {
    header("Memory", tprint("% / % GiB", gib(sys.mem_used), gib(sys.mem_total)));
    {
        box("mem-big", .{w = GROW, gap = 8, ay = .END});
        text(tprint("%\%", cast(int) mem_pct()), TEXT_4XL, theme.foreground, .SANS_SEMIBOLD);
        { box("mem-l", .{pad = .[0, 0, 0, 7]}); text("used", TEXT_SM, theme.muted_foreground); }
    }
    progress(mem_pct() / 100.0, 1, accent);
    sparkline("mem-spark", sys.mem_hist, GROW, 40, accent, 100);
    if sys.swap_total > 0 text(tprint("Swap % / % GiB", gib(sys.swap_used), gib(sys.swap_total)), TEXT_XS, theme.muted_foreground);
}
