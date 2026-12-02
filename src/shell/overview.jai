// Overview (tap SUPER): blurred screen, the current workspace's windows as a masonry grid (aspect-correct, no overlap),
// and a search field that is focused instantly — typing switches the grid to a fuzzy app picker.
//
// Motion (see the motion skill): open 160 ms ease-out (backdrop fade, content 0.98 → 1), close 120 ms; thumbnail hover
// lifts to 1.03 in 150 ms; the close button appears from 0.9 scale; a workspace change slides the grid 32 px in the
// direction of travel. Keyboard selection changes are instant (keyboard actions are never animated).

Ov_Window :: struct {
    id:      int;
    title:   string;
    app_id:  string;
    ws:      int;
    page:    int;
    w, h:    float;     // size in the window manager (aspect source)
    thumb:   *Image;
    thumb_failed: bool;
    closing: bool;
}

overview: struct {
    surface:     *Surface;
    closing:     bool;
    closed_at:   float64;
    pending:     bool;          // waiting for the backdrop capture before mapping
    backdrop:    *Image;
    output:      *Output_Info;
    ws:          int;           // workspace being shown
    slide_dir:   float;         // +1 down / -1 up, for the switch animation
    slide_start: float64;
    windows:     [..] Ov_Window;
    query:       Text_Buffer;
    last_query:  string;
    selected:    int;
    results:     [..] App_Match;
    wheel:       float;
    cols:        int;           // app grid columns (for ↑/↓)
    cancelled:   bool;          // toggled off while the capture was still pending
    pending_since: float64;
    output_name: string;        // the overview follows *its* output's workspace, not global focus
};

OV_CAPTURE_TIMEOUT :: 300.0;   // map without a blurred backdrop if screencopy hasn't answered by then

overview_toggle :: () {
    if overview.pending { overview.cancelled = !overview.cancelled; return; }   // double tap while capturing → cancel
    if overview.surface && !overview.closing overview_close();
    else overview_open();
}

overview_open :: () {
    if overview.pending { overview.cancelled = false; return; }
    if overview.surface && !overview.closing return;
    if overview.surface overview_reap(force = true);   // reopen during the close motion
    if popover.surface popover_close(immediate = true);
    tooltip_hide();
    apps_load();
    // which output? the focused one (by name from compositor state)
    o: *Output_Info;
    for comp.outputs if it.focused o = output_by_name(it.name);
    if !o && wl.outputs.count o = wl.outputs[0];
    overview.output = o;
    free(overview.output_name);
    overview.output_name = copy_string(ifx o then o.name else "");
    overview.ws = overview_output_ws();
    overview.pending = true;
    overview.cancelled = false;
    overview.pending_since = now_ms();
    overview.query.data.count = 0;
    overview.selected = 0;
    overview.slide_dir = 0;
    ipc_send("get-windows");
    // grab the screen *before* our overlay exists, then map the overlay with the blurred copy behind it
    capture_output_blurred(ifx o then o.wl else null, (img: *Image) {
        if !overview.pending { image_destroy(img); return; }   // already mapped by the timeout
        overview.pending = false;
        if overview.cancelled { image_destroy(img); overview.cancelled = false; return; }
        overview.backdrop = img;
        overview_map();
    });
}

// Called from the main loop: screencopy may never answer (output off) — don't leave SUPER dead.
overview_tick :: () {
    if overview.pending && now_ms() - overview.pending_since > OV_CAPTURE_TIMEOUT {
        overview.pending = false;
        if overview.cancelled { overview.cancelled = false; return; }
        overview_map();   // late capture result is dropped in the callback
    }
}

overview_output_ws :: () -> int {
    o := comp_output(overview.output_name);
    return ifx o then o.ws else comp.active_ws;
}

overview_map :: () {
    s := surface_new(.BAR, build_overview);
    s.clear = .[0, 0, 0, 0];
    overview.surface = s;
    overview.closing = false;
    make_layer_surface(s, "lavender-overview", 0, 1 | 2 | 4 | 8, -1, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE,
                       layer = ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, output = ifx overview.output then overview.output.wl else null);
    desktop_update();   // dashboards hide while the overview is up
}

overview_close :: () {
    if !overview.surface || overview.closing return;
    overview.closing = true;
    overview.closed_at = now_ms();
    set_input_region(overview.surface, 0, 0, 0, 0);
    zwlr_layer_surface_v1_set_keyboard_interactivity(overview.surface.layer, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
    surface_mark_dirty(overview.surface);
}

overview_reap :: (force := false) {
    if !overview.surface || !overview.closing return;
    if !force && now_ms() - overview.closed_at < 120 * motion_slowmo + 20 return;
    surface_destroy(overview.surface);
    overview.surface = null;
    overview.closing = false;
    image_destroy(overview.backdrop); overview.backdrop = null;
    overview_clear_windows();
    desktop_update();
}

overview_clear_windows :: () {
    for * overview.windows { image_destroy(it.thumb); free(it.title); free(it.app_id); }
    array_reset(*overview.windows);
}

// ---------------------------------------------------------------- IPC replies

overview_on_windows :: (j: *Json) {
    if !overview.surface && !overview.pending return;
    // keep thumbnails of windows we already have
    old := overview.windows;
    fresh: [..] Ov_Window;
    overview.windows = fresh;
    for w: json_field(j, "windows").items {
        if !json_bool(json_field(w, "mapped")) continue;
        if json_int(json_field(w, "ws")) != overview.ws continue;
        b := json_field(w, "box");
        ov: Ov_Window;
        ov.id = json_int(json_field(w, "id"));
        ov.title = copy_string(json_text(json_field(w, "title")));
        ov.app_id = copy_string(json_text(json_field(w, "app_id")));
        ov.ws = json_int(json_field(w, "ws"));
        ov.page = json_int(json_field(w, "page"));
        if b.items.count == 4 { ov.w = cast(float) b.items[2].n; ov.h = cast(float) b.items[3].n; }
        if ov.w < 1 || ov.h < 1 { ov.w, ov.h = 16, 10; }
        for * old if it.id == ov.id { ov.thumb = it.thumb; it.thumb = null; }
        array_add(*overview.windows, ov);
        if !ov.thumb ipc_send(tprint("thumbnail % 640 480", ov.id));
    }
    for * old { image_destroy(it.thumb); free(it.title); free(it.app_id); }
    array_free(old);
    // windows of a page in order, left → right
    quick_sort(overview.windows, (a: Ov_Window, b: Ov_Window) -> s64 { return ifx a.page != b.page then a.page - b.page else a.id - b.id; });
    if overview.surface surface_mark_dirty(overview.surface);
}

overview_on_thumb_error :: (j: *Json) {
    id := json_int(json_field(json_field(j, "thumb_error"), "id"));
    for * overview.windows if it.id == id it.thumb_failed = true;   // stop the spinner, show a placeholder
    if overview.surface surface_mark_dirty(overview.surface);
}

overview_on_thumb :: (j: *Json) {
    t := json_field(j, "thumb");
    id := json_int(json_field(t, "id"));
    path := json_text(json_field(t, "path"));
    w := json_int(json_field(t, "w")); h := json_int(json_field(t, "h"));
    data, ok := read_entire_file(path, log_errors = false);
    unlink(temp_c_string(path));
    if !ok || data.count < w * h * 4 return;
    defer free(data);
    for * overview.windows if it.id == id {
        image_destroy(it.thumb);
        it.thumb = image_create(xx w, xx h, data.data);
    }
    if overview.surface surface_mark_dirty(overview.surface);
}

// Compositor state changed (workspace swipe, windows opened/closed) while the overview is up.
overview_on_state :: () {
    if !overview.surface || overview.closing return;
    ws := overview_output_ws();
    if ws != overview.ws {
        overview.slide_dir = ifx ws > overview.ws then 1.0 else -1.0;
        overview.slide_start = now_ms();
        overview.ws = ws;
        overview_clear_windows();
    }
    ipc_send("get-windows");
}

// ---------------------------------------------------------------- keys

overview_key :: (sym: u32, utf8: string) {
    s := overview.surface;
    if !s || overview.closing return;
    // text edits are applied right away, so Enter / Esc / arrows always see what was typed (even before a redraw)
    if sym == XKB_BackSpace {
        while overview.query.data.count > 0 {
            c := overview.query.data[overview.query.data.count - 1];
            overview.query.data.count -= 1;
            if (c & 0xc0) != 0x80 break;
        }
        overview_refresh_results(); s.dirty = true; return;
    }
    if utf8.count && utf8[0] >= 0x20 && utf8[0] != 0x7f {
        for i: 0..utf8.count-1 array_add(*overview.query.data, utf8[i]);
        overview_refresh_results(); s.dirty = true; return;
    }
    q := text_buffer_string(*overview.query);
    if sym == XKB_Escape {
        if q.count { overview.query.data.count = 0; s.dirty = true; } else overview_close();
        return;
    }
    if q.count && overview.results.count {
        n := overview.results.count;
        cols := max(1, overview.cols);
        if sym == {
            case XKB_Left;  overview.selected = max(0, overview.selected - 1); s.dirty = true; return;
            case XKB_Right; overview.selected = min(n - 1, overview.selected + 1); s.dirty = true; return;
            case XKB_Up;    if overview.selected - cols >= 0 overview.selected -= cols; s.dirty = true; return;
            case XKB_Down;  if overview.selected + cols < n overview.selected += cols; s.dirty = true; return;
            case XKB_Return; #through;
            case XKB_KP_Enter;
                overview_launch(overview.results[clamp(overview.selected, 0, n - 1)].index);
                return;
        }
    }
    s.dirty = true;
}

overview_refresh_results :: () {
    q := text_buffer_string(*overview.query);
    if q == overview.last_query return;
    free(overview.last_query);
    overview.last_query = copy_string(q);
    overview.selected = 0;
    array_reset(*overview.results);
    if q.count for apps_search(q) array_add(*overview.results, it);
}

overview_launch :: (app_index: int) {
    a := *apps[app_index];
    // launched through the compositor so the window opens on this workspace + page, wherever we are when it maps
    ipc_send(tprint("exec %", app_command(a)));
    overview_close();
}

XKB_Left  :: 0xff51;
XKB_Up    :: 0xff52;
XKB_Right :: 0xff53;
XKB_Down  :: 0xff54;

// ---------------------------------------------------------------- build

build_overview :: (s: *Surface) {
    t: float;
    if overview.closing t = tween(anim_key("ov-open"), 0, 120, EASE_OUT);
    else                t = tween(anim_key("ov-open"), 1, 160, EASE_OUT, initial = 0);
    W := cast(float) s.width;
    H := cast(float) s.height;

    // workspace switch slide (180 ms ease-out, from 32 px in the direction of travel)
    slide := 0.0;
    if overview.slide_dir != 0 {
        k := tween(anim_key("ov-slide", cast(int) overview.slide_start), 0, 180, EASE_OUT, initial = 1);
        slide = overview.slide_dir * 32 * k;
    }

    any_hit := false;
    root := box("ov-root", .{w = GROW, h = GROW});
    // backdrop: blurred screen + dim, fades with the open motion
    {
        box("ov-back", .{floating = true, float_to_root = true, w = fixed(W), h = fixed(H), opacity = t, float_z = -1});
        if overview.backdrop leaf("ov-blur", .{w = fixed(W), h = fixed(H), image = overview.backdrop});
        else                 leaf("ov-solid", .{w = fixed(W), h = fixed(H), bg = theme.background});
        leaf("ov-dim", .{floating = true, float_z = -1, float_attach_self = .CLAY_ATTACH_POINT_LEFT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_LEFT_TOP,
                        w = fixed(W), h = fixed(H), bg = rgb(0x000000, 0.58)});
    }

    content_scale := 0.98 + 0.02 * t;
    box("ov-content", .{col = true, w = fixed(W), h = fixed(H), ax = .CENTER, pad = .[48, 48, 56, 32], gap = 22, scale = content_scale, opacity = t});

    // ---- search field (focused immediately; text is edited in overview_key)
    {
        box("ov-search-wrap", .{col = true});
        q := text_buffer_string(*overview.query);
        hero_field("ov-search", q, "Search apps…", .SEARCH, min(W - 96, 600.0), trailing = ifx q.count then "esc" else "type");
    }

    overview_refresh_results();
    q := text_buffer_string(*overview.query);

    if !q.count {
        overview_windows_grid(W - 96, H - 56 - 32 - 48 - 22 - 44, slide, *any_hit);
    } else {
        overview_app_grid(W - 96, *any_hit);
    }

    // wheel over the overview = change workspace (3-finger swipes are handled by the compositor directly)
    overview.wheel += ui.scroll_y;
    if abs(overview.wheel) >= 40 {
        ipc_send(ifx overview.wheel < 0 then "workspace next" else "workspace prev");
        overview.wheel = 0;
    }
    // click on the empty backdrop closes
    if ui.released && !any_hit && !overview.closing overview_close();
    overview_dump_layout();
}

// Tests: with LAVENDER_SHELL_LAYOUT_DUMP set, write card / close-button geometry to <path>.overview
overview_dump_layout :: () {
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
    for overview.windows { add(tprint("win%", it.id), make_id("ov-win", it.id)); add(tprint("close%", it.id), make_id("ov-close", it.id)); }
    append(*b, "}");
    write_entire_file(tprint("%.overview", path), builder_to_string(*b,, temp));
}

LABEL_H :: 26.0;
GRID_GAP :: 22.0;

overview_windows_grid :: (W: float, H: float, slide: float, any_hit: *bool) {
    n := overview.windows.count;
    {
        box("ov-ws-h", .{gap = 10, ay = .CENTER});
        text(tprint("Workspace %", overview.ws), TEXT_LG, theme.foreground, .SANS_SEMIBOLD);
        text(ifx n == 0 then "no windows" else ifx n == 1 then "1 window" else tprint("% windows", n), TEXT_SM, theme.muted_foreground);
    }
    if n == 0 {
        box("ov-empty", .{col = true, w = GROW, h = GROW, ax = .CENTER, ay = .CENTER, gap = 8});
        icon(.MONITOR, 32, theme.muted_foreground);
        text("This workspace is empty", TEXT_SM, theme.muted_foreground);
        text("Type to launch an app here", TEXT_XS, theme.muted_foreground);
        return;
    }

    // masonry: pick the column count that gives the largest thumbnails that still fit the area
    best_cw, best_cols := 0.0, 1;
    for cols: 1..n {
        // thumbnails stay small (≤ 24% of the width, and the tallest ≤ 46% of the height) so the grid reads as an overview
        tallest := 0.0;
        for w: overview.windows tallest = max(tallest, w.h / w.w);
        cw := min((W - GRID_GAP * (cols - 1)) / cols, W * 0.24, H * 0.46 / max(tallest, 0.01));
        heights: [64] float;
        for w: overview.windows {
            c := 0;
            for i: 1..cols-1 if heights[i] < heights[c] c = i;
            heights[c] += cw * (w.h / w.w) + LABEL_H + GRID_GAP;
        }
        total := 0.0;
        for i: 0..cols-1 total = max(total, heights[i] - GRID_GAP);
        eff := cw * min(1.0, H / max(total, 1.0));
        if eff >= best_cw - 0.5 { best_cw = eff; best_cols = cols; }   // ties → more columns (wider, calmer layout)
        if cols >= 64 break;
    }
    cw := best_cw;
    cols := best_cols;
    // place
    xs: [64] float;
    heights: [64] float;
    pos := NewArray(n, [2] float,, temp);
    for w, i: overview.windows {
        c := 0;
        for k: 1..cols-1 if heights[k] < heights[c] c = k;
        pos[i] = .[c * (cw + GRID_GAP), heights[c]];
        heights[c] += cw * (w.h / w.w) + LABEL_H + GRID_GAP;
    }
    // labels/gaps don't scale with the thumbnails: shrink cw until every column (incl. labels) fits H
    {
        sum_ar: [64] float; cnt: [64] int;
        hs: [64] float;
        for w: overview.windows {
            c := 0;
            for k: 1..cols-1 if hs[k] < hs[c] c = k;
            hs[c] += cw * (w.h / w.w) + LABEL_H + GRID_GAP;
            sum_ar[c] += w.h / w.w; cnt[c] += 1;
        }
        for c: 0..cols-1 if sum_ar[c] > 0 cw = min(cw, (H + GRID_GAP - cnt[c] * (LABEL_H + GRID_GAP)) / sum_ar[c]);
        cw = max(cw, 60.0);
        for i: 0..cols-1 heights[i] = 0;
        for w, i: overview.windows {
            c := 0;
            for k: 1..cols-1 if heights[k] < heights[c] c = k;
            pos[i] = .[c * (cw + GRID_GAP), heights[c]];
            heights[c] += cw * (w.h / w.w) + LABEL_H + GRID_GAP;
        }
    }
    gw := cols * cw + (cols - 1) * GRID_GAP;
    gh := 0.0;
    for i: 0..cols-1 gh = max(gh, heights[i] - GRID_GAP);

    box("ov-grid-area", .{w = GROW, h = GROW, ax = .CENTER, ay = .CENTER});
    box("ov-grid", .{w = fixed(gw), h = fixed(gh)});
    slide_alpha := 1 - abs(slide) / 32 * 0.8;
    for * w, i: overview.windows {
        th := cw * (w.h / w.w);
        card := make_id("ov-win", w.id);
        close := make_id("ov-close", w.id);
        // the floating close button sits above the card, so Clay reports the pointer as over the button, not the card:
        // treat either as hovering this window (keeps the button visible while you reach for it)
        chov := hovered(close);
        hov, held, clicked := interact(card);
        hov = hov || chov;
        if hov any_hit.* = true;
        lift := tween(anim_key("ov-lift", w.id), ifx hov then 1.0 else 0.0, 150, EASE_OUT);
        gone := tween(anim_key("ov-gone", w.id), ifx w.closing then 1.0 else 0.0, 150, EASE_OUT);
        sc := (1 + 0.03 * lift) * (1 - 0.06 * gone) * press_scale(card, held && !chov);
        boxe(card, .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_LEFT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_LEFT_TOP,
                     float_x = pos[i][0], float_y = pos[i][1] + slide, col = true, gap = 8, w = fixed(cw), scale = sc, opacity = (1 - gone) * slide_alpha});
        {
            img_e := make_id("ov-img", w.id);
            ring := with_alpha(accent, lift);
            boxe(img_e, .{w = fixed(cw), h = fixed(th), radius = rad_all(RADIUS_LG), image = w.thumb,
                          bg = ifx w.thumb then Color.{} else theme.card, border = mix(theme.border, ring, lift), border_w = ifx lift > 0.05 then 2.0 else 1.0,
                          shadow = .LG, ax = .CENTER, ay = .CENTER});
            if !w.thumb && !w.thumb_failed spinner("ov-spin", 18);
            if !w.thumb && w.thumb_failed icon(.MONITOR, 28, theme.muted_foreground);
            // close button: appears on hover (opacity + scale from 0.9), top-right
            ct := tween(anim_key("ov-close-t", w.id), ifx hov then 1.0 else 0.0, 120, EASE_OUT);
            if ct > 0.01 {
                _, cheld, cclicked := interact(close);
                boxe(close, .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_RIGHT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_RIGHT_TOP,
                              float_x = -8, float_y = 8, w = fixed(30), h = fixed(30), radius = rad_all(15),
                              bg = ifx chov then theme.destructive else with_alpha(theme.background, 0.85), border = theme.border, border_w = 1,
                              ax = .CENTER, ay = .CENTER, opacity = ct, scale = (0.9 + 0.1 * ct) * press_scale(close, cheld), shadow = .MD});
                icon(.X, 14, theme.foreground);
                if cclicked && !w.closing {
                    w.closing = true;
                    ipc_send(tprint("close-window %", w.id));
                    clicked = false;
                }
            }
        }
        {
            box("ov-label", .{w = fixed(cw), h = fixed(18), gap = 6, ay = .CENTER, ax = .CENTER}, index = w.id);
            label := ifx w.title then w.title else w.app_id;
            text(truncate_to(label, TEXT_XS, cw - 40), TEXT_XS, ifx hov then theme.foreground else theme.muted_foreground, .SANS_MEDIUM);
            if w.page > 1 badge(tprint("p%", w.page), .OUTLINE, w.id);
        }
        if clicked && !chov && !w.closing {
            ipc_send(tprint("focus-window %", w.id));
            overview_close();
        }
    }
}

TILE_W :: 116.0;
TILE_H :: 112.0;

overview_app_grid :: (W: float, any_hit: *bool) {
    res := overview.results;
    {
        box("ov-apps-h", .{gap = 10, ay = .CENTER});
        text("Applications", TEXT_LG, theme.foreground, .SANS_SEMIBOLD);
        text(ifx res.count then tprint("% matches · ↵ to open", res.count) else "no matches", TEXT_SM, theme.muted_foreground);
    }
    if !res.count return;
    cols := clamp(cast(int) ((min(W, 960.0) + 8) / (TILE_W + 8)), 1, 8);
    overview.cols = cols;
    shown := min(res.count, cols * 4);
    overview.selected = clamp(overview.selected, 0, shown - 1);
    box("ov-apps", .{col = true, gap = 8});
    row := -1;
    for i: 0..shown-1 {
        if i % cols == 0 {
            if row >= 0 ui_close();
            row += 1;
            ui_open(make_id("ov-app-row", row), .{gap = 8});
        }
        a := *apps[res[i].index];
        e := make_id("ov-app", res[i].index);
        hov, held, clicked := interact(e);
        if hov any_hit.* = true;
        sel := i == overview.selected;
        // selection follows the keyboard instantly; hover is a lighter tint
        bg := ifx sel then with_alpha(theme.accent, 0.95) else ifx hov then with_alpha(theme.accent, 0.55) else Color.{};
        boxe(e, .{col = true, w = fixed(TILE_W), h = fixed(TILE_H), ax = .CENTER, ay = .CENTER, gap = 10, radius = rad_all(RADIUS_XL),
                  bg = bg, border = ifx sel then with_alpha(accent, 0.7) else Color.{}, border_w = ifx sel then 1.0 else 0,
                  scale = press_scale(e, held)});
        img := app_icon(a);
        if img {
            leaf("ov-app-icon", .{w = fixed(52), h = fixed(52), image = img}, index = res[i].index);
        } else {
            box("ov-app-letter", .{w = fixed(52), h = fixed(52), radius = rad_all(RADIUS_XL), bg = with_alpha(accent, 0.18),
                                   border = with_alpha(accent, 0.4), border_w = 1, ax = .CENTER, ay = .CENTER}, index = res[i].index);
            text(initials(a.name), TEXT_LG, accent, .SANS_SEMIBOLD);
        }
        text(truncate_to(a.name, TEXT_XS, TILE_W - 12), TEXT_XS, theme.foreground, .SANS_MEDIUM);
        if clicked { overview_launch(res[i].index); }
    }
    if row >= 0 ui_close();
}

#scope_file
#import "Sort";
