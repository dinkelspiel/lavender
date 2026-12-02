// shadcn-style components. Specs: .claude/skills/shadcn-design. Motion: .claude/skills/motion.

// Press feedback (motion skill): scale 0.97 while held, 150 ms ease-out back. Rendered as a motion group.
press_scale :: (e: Clay_ElementId, held: bool) -> float {
    t := tween(0x9e55_0000_0000 ^ cast(u64) e.id, ifx held then 1.0 else 0.0, 150, EASE_OUT);
    return 1 - 0.03 * t;
}

Button_Variant :: enum u8 { DEFAULT; SECONDARY; OUTLINE; GHOST; DESTRUCTIVE; BRAND; }
Button_Size :: enum u8 { SM; DEFAULT; ICON; ICON_SM; }

button :: (name: string, label: string, variant := Button_Variant.DEFAULT, size := Button_Size.DEFAULT,
           lead: Icon = 0, disabled := false, index := 0, grow := false) -> clicked: bool {
    e := make_id(name, index);
    hov, held, clicked := interact(e);
    if disabled { hov, held, clicked = false, false, false; }
    bg, fg, border: Color;
    if variant == {
        case .DEFAULT;     bg = ifx hov then with_alpha(theme.primary, 0.9) else theme.primary; fg = theme.primary_foreground;
        case .BRAND;       bg = ifx hov then with_alpha(accent, 0.9) else accent; fg = accent_fg;
        case .SECONDARY;   bg = ifx hov then with_alpha(theme.secondary, 0.8) else theme.secondary; fg = theme.foreground;
        case .OUTLINE;     bg = with_alpha(theme.input, ifx hov then 0.5 else 0.3); fg = theme.foreground; border = theme.input;
        case .GHOST;       bg = ifx hov then with_alpha(theme.accent, 0.5) else .{}; fg = theme.foreground;
        case .DESTRUCTIVE; bg = with_alpha(theme.destructive, ifx hov then 0.5 else 0.6); fg = theme.foreground;
    }
    if disabled { bg = with_alpha(bg, 0.5); fg = with_alpha(fg, 0.5); }
    h := 36.0; px := 16.0; gap := 8.0; w := FIT;
    if size == {
        case .SM;      h = 32; px = 12; gap = 6;
        case .ICON;    h = 36; px = 0; w = fixed(36);
        case .ICON_SM; h = 32; px = 0; w = fixed(32);
    }
    if grow w = GROW;
    boxe(e, .{w = w, h = fixed(h), ax = .CENTER, ay = .CENTER, gap = gap, pad = pad_xy(px, 0), radius = rad_all(RADIUS_MD),
              bg = bg, border = border, border_w = ifx border.a > 0 then 1.0 else 0, shadow = ifx variant == .OUTLINE then Shadow.XS else .NONE,
              scale = press_scale(e, held)});
    if lead icon(lead, ICON_SM, fg);
    if label text(label, TEXT_SM, fg, .SANS_MEDIUM);
    return clicked;
}

icon_button :: (name: string, i: Icon, variant := Button_Variant.GHOST, size := Button_Size.ICON_SM, index := 0, color := theme.foreground) -> bool {
    e := make_id(name, index);
    hov, held, clicked := interact(e);
    bg: Color;
    if variant == .GHOST bg = ifx hov then with_alpha(theme.accent, ifx held then 0.8 else 0.6) else .{};
    else if variant == .OUTLINE bg = with_alpha(theme.input, ifx hov then 0.5 else 0.3);
    else bg = ifx hov then with_alpha(theme.secondary, 0.8) else theme.secondary;
    s := ifx size == .ICON then 36.0 else 32.0;
    boxe(e, .{w = fixed(s), h = fixed(s), ax = .CENTER, ay = .CENTER, radius = rad_all(RADIUS_MD), bg = bg,
              border = ifx variant == .OUTLINE then theme.input else .{}, border_w = ifx variant == .OUTLINE then 1.0 else 0,
              scale = press_scale(e, held)});
    icon(i, ICON_SM, color);
    return clicked;
}

// shadcn Switch: track 32×18.4, thumb 16, translate 14px. Thumb glides 150ms ease-out.
switch_ :: (name: string, on: bool, index := 0, disabled := false) -> toggled: bool {
    e := make_id(name, index);
    hov, held, clicked := interact(e);
    if disabled clicked = false;
    t := tween(anim_key(name, index), ifx on then 1.0 else 0.0, 150);
    track := mix(with_alpha(theme.input, 0.8), theme.primary, t);
    if disabled track = with_alpha(track, 0.5);
    boxe(e, .{w = fixed(32), h = fixed(18), radius = rad_all(9), bg = track, pad = .[1, 1, 1, 1], ay = .CENTER});
    {
        box("sw-spacer", .{w = fixed(14 * t), h = fixed(16)}, index = cast(int) e.id);
    }
    thumb_col := mix(theme.foreground, theme.primary_foreground, t);
    box("sw-thumb", .{w = fixed(16), h = fixed(16), radius = rad_all(8), bg = thumb_col, shadow = .XS}, index = cast(int) e.id);
    return clicked;
}

// shadcn Slider: track h-1.5 (6px) muted, range primary, thumb 16 white with primary border; hover ring 4px ring/50.
// Returns new value (0..1) and whether it changed. Value follows the pointer 1:1 while dragging (no animation).
slider :: (name: string, value: float, width: Size = GROW, index := 0, brand := false) -> float, bool {
    e := make_id(name, index);
    hov, held, clicked := interact(e);
    x, y, w, h, found := element_box(e);
    v := value;
    changed := false;
    dragging := ui.active_id == e.id && ui.down;
    if dragging && found && w > 16 {
        nv := clamp((ui.mx - x - 8) / (w - 16), 0, 1);
        if abs(nv - v) > 0.0001 { v = nv; changed = true; }
    }
    if clicked && found && w > 16 {
        nv := clamp((ui.mx - x - 8) / (w - 16), 0, 1);
        if abs(nv - v) > 0.0001 { v = nv; changed = true; }
    }
    fill := ifx brand then accent else theme.primary;
    boxe(e, .{w = width, h = fixed(20), ay = .CENTER, pad = .[8, 8, 0, 0]});
    {
        box("sl-track", .{w = GROW, h = fixed(6), radius = rad_all(3), bg = theme.muted}, index = cast(int) e.id);
        box("sl-range", .{w = pct(clamp(v, 0, 1)), h = fixed(6), radius = rad_all(3), bg = fill}, index = cast(int) e.id);
    }
    // thumb floats over the track at the value position
    tw := 0.0;
    if found tw = (w - 16) * clamp(v, 0, 1);
    else if width.kind == .FIXED tw = (width.v - 16) * clamp(v, 0, 1);
    else ui.animating = true;   // first frame of a GROW slider: place the thumb once the layout is known
    ring := tween(anim_key(name, index) ^ 0x51, ifx hov || dragging then 1.0 else 0.0, 150);
    {
        box("sl-thumb", .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_LEFT_CENTER, float_attach_parent = .CLAY_ATTACH_POINT_LEFT_CENTER,
                          float_x = tw - 4 * ring, float_y = 0, w = fixed(16 + 8 * ring), h = fixed(16 + 8 * ring),
                          radius = rad_all(RADIUS_FULL), bg = with_alpha(theme.ring, 0.5 * ring), ax = .CENTER, ay = .CENTER}, index = cast(int) e.id);
        box("sl-knob", .{w = fixed(16), h = fixed(16), radius = rad_all(8), bg = rgb(0xffffff), border = fill, border_w = 1, shadow = .SM}, index = cast(int) e.id);
    }
    return v, changed;
}

badge :: (label: string, variant := Button_Variant.SECONDARY, index := 0) {
    bg, fg, border: Color;
    if variant == {
        case .DEFAULT;     bg = theme.primary; fg = theme.primary_foreground;
        case .BRAND;       bg = with_alpha(accent, 0.18); fg = accent;
        case .OUTLINE;     border = theme.border; fg = theme.foreground;
        case .DESTRUCTIVE; bg = with_alpha(theme.destructive, 0.6); fg = theme.foreground;
        case;              bg = theme.secondary; fg = theme.foreground;
    }
    box("badge", .{pad = .[8, 8, 2, 2], radius = rad_all(RADIUS_FULL), bg = bg, border = border, border_w = ifx border.a > 0 then 1.0 else 0, ay = .CENTER}, index = index + cast(int) (anim_key(label) & 0xffff));
    text(label, TEXT_XS, fg, .SANS_MEDIUM);
}

separator :: (index := 0, vertical := false) {
    if vertical box("sep", .{w = fixed(1), h = GROW, bg = theme.border}, index = index);
    else        box("sep", .{w = GROW, h = fixed(1), bg = theme.border}, index = index);
}

progress :: (value: float, index := 0, color := theme.primary) {
    box("progress", .{w = GROW, h = fixed(8), radius = rad_all(4), bg = with_alpha(color, 0.2)}, index = index);
    box("progress-fill", .{w = pct(clamp(value, 0, 1)), h = GROW, radius = rad_all(4), bg = color}, index = index);
}

// List row (GNOME quick-settings style): [icon] title / subtitle ........ [trailing]
list_item_begin :: (name: string, index := 0, selected := false) -> hov: bool, clicked: bool, Clay_ElementId {
    e := make_id(name, index);
    hov, held, clicked := interact(e);
    bg: Color;
    if selected bg = with_alpha(theme.accent, 0.8);
    if hov bg = with_alpha(theme.accent, ifx held then 1.0 else 0.6);
    ui_open(e, .{w = GROW, h = FIT, pad = .[10, 10, 8, 8], gap = 10, radius = rad_all(RADIUS_MD), bg = bg, ay = .CENTER, scale = press_scale(e, held)});
    return hov, clicked, e;
}
list_item_end :: () { ui_close(); }

spacer :: (index := 0) { box("spacer", .{w = GROW, h = GROW}, index = index); }
vspace :: (h: float, index := 0) { box("vspace", .{w = fixed(1), h = fixed(h)}, index = index); }

// Text input (single line). `buf` is edited in place. Returns true on Enter.
Text_Buffer :: struct { data: [..] u8; }
text_buffer_string :: (b: *Text_Buffer) -> string { return to_string(b.data.data, b.data.count); }

XKB_BackSpace :: 0xff08;
XKB_Return    :: 0xff0d;
XKB_KP_Enter  :: 0xff8d;
XKB_Escape    :: 0xff1b;
XKB_Tab       :: 0xff09;

input :: (name: string, buf: *Text_Buffer, placeholder := "", password := false, index := 0, autofocus := false) -> submitted: bool {
    e := make_id(name, index);
    hov, held, clicked := interact(e);
    if clicked || (autofocus && ui.focus_id == 0) { ui.focus_id = e.id; ui.caret_blink_start = ui.now; }
    focused := ui.focus_id == e.id;
    submitted := false;
    if focused {
        for k: ui.keys {
            if k.sym == XKB_BackSpace {
                // delete one utf8 codepoint
                while buf.data.count > 0 {
                    c := buf.data[buf.data.count - 1];
                    buf.data.count -= 1;
                    if (c & 0xc0) != 0x80 break;
                }
            } else if k.sym == XKB_Return || k.sym == XKB_KP_Enter {
                submitted = true;
            } else if k.utf8.count > 0 && k.utf8[0] >= 0x20 && k.utf8[0] != 0x7f {
                for i: 0..k.utf8.count-1 array_add(*buf.data, k.utf8[i]);
            }
            ui.caret_blink_start = ui.now;
        }
    }
    border := ifx focused then theme.ring else theme.input;
    boxe(e, .{w = GROW, h = fixed(36), pad = .[12, 12, 4, 4], radius = rad_all(RADIUS_MD), bg = with_alpha(theme.input, 0.3),
              border = border, border_w = 1, ay = .CENTER, shadow = .XS});
    s := text_buffer_string(buf);
    if s.count == 0 && !focused {
        text(placeholder, TEXT_SM, theme.muted_foreground);
    } else {
        shown := s;
        if password {
            n := 0;
            i := 0;
            while i < s.count { _, adv := utf8_next(s, i); i += adv; n += 1; }
            b: String_Builder; b.allocator = temp;
            for 1..n append(*b, "•");
            shown = builder_to_string(*b,, temp);
        }
        if shown.count text(shown, TEXT_SM, theme.foreground);
        else if placeholder && !focused text(placeholder, TEXT_SM, theme.muted_foreground);
        if focused {
            // caret blinks 530ms on/off: one timed redraw per phase change, not a frame-rate loop
            phase := cast(int) ((ui.now - ui.caret_blink_start) / 530.0);
            visible := phase % 2 == 0;
            box("caret", .{w = fixed(1.5), h = fixed(18), bg = ifx visible then theme.foreground else .{}}, index = cast(int) (e.id & 0xffff));
            ui_redraw_at(ui.caret_blink_start + (phase + 1) * 530.0);
        }
    }
    if focused {
        // focus ring (ring/50, 3px) drawn as an outer border
        box("ring", .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_CENTER_CENTER, float_attach_parent = .CLAY_ATTACH_POINT_CENTER_CENTER,
                      w = pct(1), h = fixed(42), radius = rad_all(RADIUS_MD + 3), border = with_alpha(theme.ring, 0.5), border_w = 3}, index = cast(int) e.id);
    }
    return submitted;
}

// Segmented control (power profiles etc.)
segmented :: (name: string, options: [] string, selected: int) -> int {
    result := selected;
    box(name, .{w = GROW, h = fixed(36), pad = pad_all(3), radius = rad_all(RADIUS_LG), bg = theme.muted, gap = 2});
    for opt, i: options {
        e := make_id(tprint("%-opt", name), i);
        hov, held, clicked := interact(e);
        if clicked result = i;
        sel := i == selected;
        boxe(e, .{w = GROW, h = GROW, ax = .CENTER, ay = .CENTER, radius = rad_all(RADIUS_MD), scale = press_scale(e, held),
                  bg = ifx sel then theme.background else ifx hov then with_alpha(theme.background, 0.4) else .{},
                  border = ifx sel then theme.input else .{}, border_w = ifx sel then 1.0 else 0, shadow = ifx sel then Shadow.SM else .NONE});
        text(opt, TEXT_SM, ifx sel then theme.foreground else theme.muted_foreground, .SANS_MEDIUM);
    }
    return result;
}

// ---------------------------------------------------------------- custom-drawn components

Sparkline_Data :: struct { values: [] float; color: Color; max_v: float; }

sparkline :: (name: string, values: [] float, w: Size, h: float, color := Color.{}, max_v := 100.0) {
    d := New(Sparkline_Data,, temp);
    d.values = array_copy(values,, temp);
    d.color = ifx color.a > 0 then color else accent;
    d.max_v = max_v;
    c := New(Custom,, temp);
    c.data = d;
    c.draw = draw_sparkline;
    box(name, .{w = w, h = fixed(h), custom = c});
}

draw_sparkline :: (out: *[..] Instance, x: float, y: float, w: float, h: float, clip: [4] float, data: *void) {
    d := cast(*Sparkline_Data) data;
    n := d.values.count;
    if n == 0 return;
    bw := w / n;
    for v, i: d.values {
        frac := clamp(v / max(d.max_v, 0.001), 0, 1);
        bh := max(1.0, frac * h);
        inst: Instance;
        inst.rect = .[x + i * bw, y + h - bh, max(1.0, bw - 1), bh];
        // newest bar brightest
        alpha := 0.35 + 0.65 * cast(float) (i + 1) / n;
        inst.color = premul(with_alpha(d.color, alpha));
        inst.radius = .[1, 1, 0, 0];
        inst.clip = clip;
        array_add(out, inst);
    }
}

Spinner_Data :: struct { phase: float; color: Color; }

spinner :: (name: string, size := 16.0, color := theme.muted_foreground) {
    d := New(Spinner_Data,, temp);
    d.phase = cast(float) (ui.now / 1000.0);
    d.color = color;
    c := New(Custom,, temp);
    c.data = d;
    c.draw = draw_spinner;
    box(name, .{w = fixed(size), h = fixed(size), custom = c});
    ui.animating = true;
}

draw_spinner :: (out: *[..] Instance, x: float, y: float, w: float, h: float, clip: [4] float, data: *void) {
    d := cast(*Spinner_Data) data;
    cx, cy := x + w / 2, y + h / 2;
    r := w / 2 - 2;
    N :: 8;
    head := cast(int) (d.phase * N * 1.2) % N;
    for i: 0..N-1 {
        ang := cast(float) i / N * TAU - TAU / 4;
        age := (head - i + N) % N;
        alpha := 1.0 - cast(float) age / N;
        dot := 2.4;
        inst: Instance;
        inst.rect = .[cx + cos(ang) * r - dot / 2, cy + sin(ang) * r - dot / 2, dot, dot];
        inst.color = premul(with_alpha(d.color, alpha));
        inst.radius = .[dot, dot, dot, dot];
        inst.clip = clip;
        array_add(out, inst);
    }
}

// ---------------------------------------------------------------- calendar

MONTH_NAMES :: string.["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
DAY_NAMES   :: string.["Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"];

days_in_month :: (y: int, m: int) -> int {   // m 1..12
    if m == 2 return ifx (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 then 29 else 28;
    if m == 4 || m == 6 || m == 9 || m == 11 return 30;
    return 31;
}

// 0 = Monday
weekday :: (y: int, m: int, d: int) -> int {
    // Sakamoto
    t :: int.[0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4];
    yy := ifx m < 3 then y - 1 else y;
    w := (yy + yy / 4 - yy / 100 + yy / 400 + t[m - 1] + d) % 7;   // 0 = Sunday
    return (w + 6) % 7;
}

// Shows month (year, month). Returns month delta requested (-1, 0, +1).
calendar :: (name: string, year: int, month: int, today_y: int, today_m: int, today_d: int) -> int {
    delta := 0;
    box(name, .{col = true, gap = 8, w = FIT});
    {
        box("cal-head", .{w = GROW, ay = .CENTER});
        if icon_button("cal-prev", .CHEVRON_LEFT, .OUTLINE, .ICON_SM) delta = -1;
        {
            box("cal-title", .{w = GROW, ax = .CENTER});
            text(tprint("% %", MONTH_NAMES[month - 1], year), TEXT_SM, theme.foreground, .SANS_MEDIUM);
        }
        if icon_button("cal-next", .CHEVRON_RIGHT, .OUTLINE, .ICON_SM) delta = 1;
    }
    {
        box("cal-days", .{gap = 0});
        for DAY_NAMES {
            box("cal-dn", .{w = fixed(36), h = fixed(24), ax = .CENTER, ay = .CENTER}, index = it_index);
            text(it, TEXT_XS, theme.muted_foreground);
        }
    }
    first := weekday(year, month, 1);
    n := days_in_month(year, month);
    pm := ifx month == 1 then 12 else month - 1;
    py := ifx month == 1 then year - 1 else year;
    pn := days_in_month(py, pm);
    cell := 0;
    for row: 0..5 {
        box("cal-row", .{gap = 0}, index = row);
        for col: 0..6 {
            day := cell - first + 1;
            outside := day < 1 || day > n;
            shown := day;
            if day < 1 shown = pn + day;
            if day > n shown = day - n;
            is_today := !outside && year == today_y && month == today_m && day == today_d;
            box("cal-cell", .{w = fixed(36), h = fixed(32), ax = .CENTER, ay = .CENTER, radius = rad_all(RADIUS_MD),
                              bg = ifx is_today then theme.primary else .{}}, index = cell);
            fg := ifx is_today then theme.primary_foreground else ifx outside then with_alpha(theme.muted_foreground, 0.5) else theme.foreground;
            text(tprint("%", shown), TEXT_SM, fg, ifx is_today then Font_Id.SANS_MEDIUM else .SANS);
            cell += 1;
        }
    }
    return delta;
}

// Keyboard key chip ("SUPER", "↵", "esc").
kbd :: (k: string, index: int) {
    box("kbd", .{pad = .[6, 6, 2, 2], radius = rad_all(RADIUS_SM), bg = theme.muted, border = theme.border, border_w = 1}, index = index + cast(int) (anim_key(k) & 0xfff));
    text(k, 11, theme.foreground, .MONO);
}


// The hero text field shared by the overview search, the lock screen and the login screen (48 px, rounded-xl,
// glassy popover background). Text editing is done by the caller; this draws text/placeholder, caret and state.
hero_field :: (name: string, value: string, placeholder: string, lead: Icon, width: float, focused := true,
               error_t := 0.0, trailing := "", busy := false, blink := true) {
    e := make_id(name);
    border := mix(theme.input, theme.destructive, error_t);
    boxe(e, .{w = fixed(width), h = fixed(48), pad = .[16, 16, 0, 0], gap = 12, ay = .CENTER, radius = rad_all(RADIUS_XL),
              bg = with_alpha(theme.popover, 0.88), border = border, border_w = 1, shadow = .LG});
    if busy spinner(tprint("%-spin", name), 18, theme.muted_foreground);
    else icon(lead, ICON_MD, mix(theme.muted_foreground, theme.destructive, error_t));
    if value.count text(value, TEXT_BASE, theme.foreground); else text(placeholder, TEXT_BASE, theme.muted_foreground);
    if focused {
        // caret blinks 530 ms via timed redraws; screens that stay up for long (lock/login) use a steady caret
        phase := ifx blink then cast(int) (ui.now / 530.0) else 0;
        leaf(tprint("%-caret", name), .{w = fixed(1.5), h = fixed(20), bg = ifx phase % 2 == 0 then theme.foreground else Color.{}});
        if blink ui_redraw_at((phase + 1) * 530.0);
    }
    leaf(tprint("%-fill", name), .{w = GROW, h = fixed(1)});
    if trailing kbd(trailing, 41);
}
