// Command dispatcher shared by keybindings and IPC. Every command returns a one-line JSON reply.

MAX_WORKSPACES :: 50;
MAX_PAGES :: 50;

run_command :: (line_in: string) -> string {
    line := trim_all(line_in);
    sp := find_index_from_left(line, #char " ");
    cmd := ifx sp < 0 then line else slice(line, 0, sp);
    arg := ifx sp < 0 then "" else trim_all(slice(line, sp + 1, line.count - sp - 1));
    log_debug("command: %", line);

    out := focused_output();
    now := now_ms();
    OK :: "{\"ok\":true}";
    // While locked (or on the login screen) only harmless commands run: nothing may launch programs, act on windows,
    // trigger binds or read window contents (thumbnail).
    if is_locked() || greeter_mode {
        allowed := string.["get-state", "version", "set", "lock", "quit", "pointer-move", "pointer-click"];
        ok := false;
        for allowed if cmd == it ok = true;
        if cmd == "debug-output" && headless_backend() ok = true;   // tests: hotplug while locked
        if !ok return tprint("{\"ok\":false,\"error\":%}", json_str(ifx greeter_mode then "not available on the login screen" else "session is locked"));
    }
    err :: (msg: string) -> string { return tprint("{\"ok\":false,\"error\":%}", json_str(msg)); }

    if cmd == {
        case "exec";          if greeter_mode || is_locked() return err("not allowed now"); launch_here(arg); return OK;
        case "exec-terminal"; launch_here(themed_command(server.config.terminal, "foot", "foot/foot.ini", "foot.ini")); return OK;
        case "exec-launcher"; launch_here(themed_command(server.config.launcher, "fuzzel", "fuzzel/fuzzel.ini", "fuzzel.ini")); return OK;

        case "debug-output";
            // tests only (headless backend): simulate monitor hotplug — `debug-output add` / `debug-output remove`
            hb := headless_backend();
            if !hb return err("headless backend only");
            if arg == "add" { wlr_headless_add_output(hb, 1280, 720); return OK; }
            if arg == "remove" && server.outputs.count > 1 { wlr_output_destroy(server.outputs[server.outputs.count - 1].wlr); return OK; }
            return err("debug-output add|remove");

        case "lock";
            // the shell is the locker (ext-session-lock); we just ask it to lock
            if greeter_mode return err("not available on the login screen");
            ipc_broadcast_event("{\"event\":\"lock\"}");
            return OK;

        case "settings";
            // the shell draws the settings dialog; `settings [page]` opens it (on a page), `settings close` closes it
            ipc_broadcast_event(tprint("{\"event\":\"settings\",\"page\":%}", json_str(arg)));
            return OK;

        case "overview";
            // the shell draws the overview; we only broadcast the request (toggle | open | close)
            a := ifx arg then arg else "toggle";
            ipc_broadcast_event(tprint("{\"event\":\"overview\",\"action\":%}", json_str(a)));
            return OK;

        case "screenshot";
            // the shell freezes the screen, draws the selection and saves/copies the result: `screenshot [area|screen]`
            m := ifx arg then arg else "area";
            if m != "area" && m != "screen" return err("usage: screenshot [area|screen]");
            if greeter_mode return err("not available on the login screen");
            // name the output: the shell's cached focus goes stale when only the cursor moved to another monitor
            fo := focused_output();
            ipc_broadcast_event(tprint("{\"event\":\"screenshot\",\"mode\":%,\"output\":%}", json_str(m),
                                       json_str(ifx fo then to_string(fo.wlr.name) else "")));
            return OK;

        case "focus-window";
            v := view_by_id(cast(u32) parse_int(arg));
            if !v || !v.win return err("no such window");
            // its workspace may not be on any output: bring it to the focused one first
            if !output_for_ws(v.win.ws.id) && out goto_workspace(out, v.win.ws.id, animate = true);
            reveal_view(v);
            focus_view(v);
            return OK;

        case "close-window";
            v := view_by_id(cast(u32) parse_int(arg));
            if !v return err("no such window");
            wlr_xdg_toplevel_send_close(v.toplevel);
            return OK;

        case "thumbnail";
            parts := split(arg, " ",, temp);
            if parts.count < 1 return err("thumbnail <id> [max_w] [max_h]");
            v := view_by_id(cast(u32) parse_int(parts[0]));
            if !v return err("no such window");
            mw := ifx parts.count > 1 then parse_int(parts[1], 480) else 480;
            mh := ifx parts.count > 2 then parse_int(parts[2], 480) else 480;
            return window_thumbnail(v, mw, mh);

        case "close";
            if server.focused wlr_xdg_toplevel_send_close(server.focused.toplevel);
            return OK;

        case "fullscreen";
            if server.focused && server.focused.win cmd_fullscreen_view(server.focused, !server.focused.win.fullscreen);
            return OK;

        case "float";
            v := server.focused;
            if !v || !v.win || !out return OK;
            w := v.win;
            ws, p := w.ws, w.page;
            win_detach(w);
            w.floating = !w.floating;
            if w.floating && w.float_box.w <= 0 {
                fw := min(out.usable.w * 0.5, 900.0); fh := min(out.usable.h * 0.6, 640.0);
                w.float_box = .{(out.usable.w - fw) / 2, (out.usable.h - fh) / 2, fw, fh};
            }
            win_attach(w, ws, p, page_last_focused(ws, p), .{0, 0, out.usable.w, out.usable.h}, server.model.cfg);
            ws_touch_focus(ws, w);
            arrange_all();
            ipc_broadcast_state();
            return OK;

        case "togglesplit";
            if server.focused && server.focused.win { node_toggle_split(server.focused.win); arrange_all(); }
            return OK;

        case "focus";
            d, ok := parse_dir(arg);
            if !ok return err("focus left|right|up|down");
            cmd_focus_dir(d);
            return OK;

        case "move";
            d, ok := parse_dir(arg);
            if !ok return err("move left|right|up|down");
            cmd_move_dir(d);
            return OK;

        case "workspace";
            if !out return err("no output");
            target := out.ws_id;
            if arg == "next" target = min(MAX_WORKSPACES, model_clamp_ws_target(*server.model, out.ws_id + 1));
            else if arg == "prev" target = max(1, out.ws_id - 1);
            else {
                n, ok := string_to_int(arg);
                if !ok || n < 1 || n > MAX_WORKSPACES return err(tprint("workspace <1..%|next|prev>", MAX_WORKSPACES));
                target = n;
            }
            goto_workspace(out, target, animate = true);
            return OK;

        case "page";
            if !out return err("no output");
            ws := model_ws(*server.model, out.ws_id);
            target := ws.cur_page;
            if arg == "next" target += 1;
            else if arg == "prev" target -= 1;
            else {
                n, ok := string_to_int(arg);
                if !ok || n < 1 return err("page <n|next|prev>");
                target = n - 1;
            }
            goto_page(out, ws, target, animate = true);
            return OK;

        case "move-to-workspace";
            n, ok := string_to_int(arg);
            if !ok || n < 1 || n > MAX_WORKSPACES return err(tprint("move-to-workspace <1..%>", MAX_WORKSPACES));
            v := server.focused;
            if !v || !v.win || !out return OK;
            if v.win.ws.id == n return OK;
            w := v.win;
            if w.fullscreen cmd_fullscreen_view(v, false);
            src_ws := w.ws;
            win_detach(w);
            dst := model_ws(*server.model, n);
            st := ws_state(dst);
            if !st.output st.output = out;
            dst_out := st.output;
            win_attach(w, dst, current_page(dst), page_last_focused(dst, current_page(dst)), .{0, 0, dst_out.usable.w, dst_out.usable.h}, server.model.cfg);
            ws_touch_focus(dst, w);
            tween_set(*v.pos_x, v.target_x); // no glide across workspaces
            server.focused = null;
            view_update_border_color(v);
            wlr_xdg_toplevel_set_activated(v.toplevel, false);
            refocus(src_ws);
            arrange_all();
            ipc_broadcast_state();
            return OK;

        case "move-to-page";
            if !out return err("no output");
            delta := 0;
            if arg == "next" delta = 1; else if arg == "prev" delta = -1; else return err("move-to-page next|prev");
            cmd_move_to_page(out, delta, follow = true);
            return OK;

        case "get-state";   return state_json();
        case "get-windows"; return windows_json();
        case "version";     return tprint("{\"ok\":true,\"version\":%}", json_str(VERSION));

        case "gesture-sim";
            parts := split(arg, " ",, temp);
            if parts.count < 2 return err("gesture-sim <dx> <dy> [ms]");
            dx := parse_float(parts[0]);
            dy := parse_float(parts[1]);
            ms := ifx parts.count > 2 then parse_float(parts[2], 150) else 150.0;
            gesture_simulate(dx, dy, ms);
            return OK;

        case "key";
            // "SUPER+SHIFT+Return"
            parts := split(arg, "+",, temp);
            if !parts.count return err("key MODS+KEY");
            mods: u32 = 0;
            for i: 0..parts.count-2 {
                m, ok := parse_mods(parts[i]);
                if !ok return err(tprint("bad modifier %", parts[i]));
                if m & MOD_PLACEHOLDER m = server.config.mod;
                mods |= m;
            }
            key := to_lower_copy(trim(parts[parts.count - 1]),, temp);
            if !handle_keybinding(mods, key) return err("no binding");
            return OK;

        case "pointer-move";
            parts := split(arg, " ",, temp);
            if parts.count < 2 return err("pointer-move <x> <y>");
            wlr_cursor_warp_closest(server.cursor, null, parse_float(parts[0]), parse_float(parts[1]));
            process_cursor_motion(cast(u32) now);
            return OK;

        case "pointer-scroll";
            // tests: wheel at x y by dy (positive = down), e.g. `pointer-scroll 960 600 300`
            parts := split(arg, " ",, temp);
            if parts.count < 3 return err("pointer-scroll <x> <y> <dy>");
            wlr_cursor_warp_closest(server.cursor, null, parse_float(parts[0]), parse_float(parts[1]));
            process_cursor_motion(cast(u32) now);
            dy := parse_float(parts[2]);
            wlr_seat_pointer_notify_axis(server.seat, cast(u32) now, .WL_POINTER_AXIS_VERTICAL_SCROLL, dy, cast(s32) (dy / 15 * 120),
                                         .WL_POINTER_AXIS_SOURCE_WHEEL, .WL_POINTER_AXIS_RELATIVE_DIRECTION_IDENTICAL);
            wlr_seat_pointer_notify_frame(server.seat);
            return OK;

        case "pointer-click";
            parts := split(arg, " ",, temp);
            if parts.count < 2 return err("pointer-click <x> <y> [left|right]");
            wlr_cursor_warp_closest(server.cursor, null, parse_float(parts[0]), parse_float(parts[1]));
            process_cursor_motion(cast(u32) now);
            btn: u32 = ifx parts.count > 2 && parts[2] == "right" then BTN_RIGHT else BTN_LEFT;
            process_button(cast(u32) now, btn, true);
            wlr_seat_pointer_notify_frame(server.seat);
            process_button(cast(u32) now + 1, btn, false);
            wlr_seat_pointer_notify_frame(server.seat);
            return OK;

        case "pointer-drag";
            // tests: left-button drag from (x0, y0) to (x1, y1) in 8 motion steps; `hold` keeps the button down
            // (finish with `pointer-release`)
            parts := split(arg, " ",, temp);
            if parts.count < 4 return err("pointer-drag <x0> <y0> <x1> <y1> [hold]");
            x0, y0 := parse_float(parts[0]), parse_float(parts[1]);
            x1, y1 := parse_float(parts[2]), parse_float(parts[3]);
            t := cast(u32) now;
            wlr_cursor_warp_closest(server.cursor, null, x0, y0);
            process_cursor_motion(t);
            wlr_seat_pointer_notify_frame(server.seat);
            process_button(t, BTN_LEFT, true);
            wlr_seat_pointer_notify_frame(server.seat);
            for i: 1..8 {
                k := i / 8.0;
                wlr_cursor_warp_closest(server.cursor, null, x0 + (x1 - x0) * k, y0 + (y1 - y0) * k);
                process_cursor_motion(t + xx i);
                wlr_seat_pointer_notify_frame(server.seat);
            }
            if parts.count > 4 && parts[4] == "hold" return OK;
            process_button(t + 9, BTN_LEFT, false);
            wlr_seat_pointer_notify_frame(server.seat);
            return OK;

        case "pointer-release";
            process_button(cast(u32) now, BTN_LEFT, false);
            wlr_seat_pointer_notify_frame(server.seat);
            return OK;

        case "set";
            parts := split(arg, " ",, temp);
            if parts.count < 2 return err("set <slowmo|animations> <value>");
            if parts[0] == "slowmo" { server.slowmo = max(0.1, parse_float(parts[1], 1)); ipc_broadcast_state(); return OK; }
            if parts[0] == "animations" { server.config.animations = parts[1] == "on" || parts[1] == "true" || parts[1] == "1"; return OK; }
            if parts[0] == "binds" {
                // Settings → Shortcuts records a combo: let every key reach the shell. Times out on its own (20 s) so a
                // crashed shell can't leave the desktop without shortcuts.
                server.binds_off_until = ifx parts[1] == "off" then now_ms() + 20_000.0 else 0;
                return OK;
            }
            return err("unknown setting");

        case "reload";
            load_config();
            reload_keymaps();
            reconfigure_pointers();
            for server.outputs { c := color4(server.config.background); wlr_scene_rect_set_color(it.bg, *c); output_apply_config(it); }
            arrange_all();
            for server.views view_update_border_color(it);
            ipc_broadcast_event("{\"event\":\"config\"}");   // the shell re-reads its settings (wallpaper, accent, …)
            return OK;

        case "quit";
            server.quit = true;
            wl_display_terminate(server.display);
            return OK;
    }
    return err(tprint("unknown command '%'", cmd));
}

// If the user runs the stock terminal/launcher without their own config, use lavender's matching theme.
themed_command :: (cmd: string, prog: string, user_cfg: string, ours: string) -> string {
    if cmd != prog return cmd;
    home := env("XDG_CONFIG_HOME");
    if !home home = tprint("%/.config", env("HOME"));
    if file_exists(tprint("%/%", home, user_cfg)) return cmd;
    theme_file := tprint("%/config/%", asset_dir(), ours);
    if !file_exists(theme_file) return cmd;
    return tprint("% --config=%", prog, theme_file);
}

// The headless backend (directly, or as a child of the multi backend that WLR_BACKENDS=headless creates).
headless_backend :: () -> *wlr_backend {
    if wlr_backend_is_headless(server.backend) return server.backend;
    if !wlr_backend_is_multi(server.backend) return null;
    found: *wlr_backend;
    cb :: (b: *wlr_backend, data: *void) #c_call {
        if wlr_backend_is_headless(b) { out := cast(**wlr_backend) data; out.* = b; }
    }
    wlr_multi_for_each_backend(server.backend, cb, *found);
    return found;
}

view_by_id :: (id: u32) -> *View {
    for server.views if it.win && it.win.id == id return it;
    return null;
}

// ---------------------------------------------------------------- launch placement

Launch :: struct { sid: s32; ws_id: int; page: int; time: float64; }
launches: [..] Launch;

// Spawn `cmd`; the first windows from its process session open on the workspace/page that is current *now*,
// even if the user moves elsewhere before the app maps.
launch_here :: (cmd: string) {
    sid := spawn_shell(cmd);
    out := focused_output();
    if sid <= 0 || !out return;
    ws := model_ws(*server.model, out.ws_id);
    now := now_ms();
    for launches if now - it.time > 60_000 remove it;
    array_add(*launches, .{sid = sid, ws_id = ws.id, page = ws.cur_page, time = now});
}

// Where should a new toplevel from this client go? Returns ws id 0 when there is no recorded launch.
// The record is consumed: only the launch's first window is placed (later windows of that app open where you are).
launch_target :: (client: *wl_client) -> ws_id: int, page: int {
    if !client || !launches.count return 0, 0;
    pid: pid_t; uid: uid_t; gid: gid_t;
    wl_client_get_credentials(client, *pid, *uid, *gid);
    sid := getsid(pid);
    now := now_ms();
    for launches {
        if now - it.time > 60_000 { remove it; continue; }
        if it.sid == sid || it.sid == pid {
            ws_id, page := it.ws_id, it.page;
            remove it;
            return ws_id, page;
        }
    }
    return 0, 0;
}

// ---------------------------------------------------------------- thumbnails (for the shell's overview)

// Reads the window's main surface texture, box-downscales it to fit max_w×max_h and writes RGBA (premultiplied)
// to $XDG_RUNTIME_DIR/lavender/thumb-<id>.rgba. Works for windows on other pages/workspaces (not rendered now).
window_thumbnail :: (v: *View, max_w: int, max_h: int) -> string {
    fail :: (why: string) -> string #expand { return tprint("{\"ok\":false,\"thumb_error\":{\"id\":%,\"error\":%}}", v.win.id, json_str(why)); }
    surf := v.toplevel.base.surface;
    tex := wlr_surface_get_texture(surf);
    if !tex return fail("no buffer");
    geo := v.toplevel.base.geometry;
    sx, sy := max(geo.x, 0), max(geo.y, 0);
    sw := ifx geo.width > 0 then min(geo.width, cast(s32) tex.width - sx) else cast(s32) tex.width;
    sh := ifx geo.height > 0 then min(geo.height, cast(s32) tex.height - sy) else cast(s32) tex.height;
    // geometry is in surface-local logical coords; the buffer may be scaled
    bscale := cast(float) tex.width / max(1.0, cast(float) surf.current.width);
    sx = cast(s32) (sx * bscale); sy = cast(s32) (sy * bscale);
    sw = cast(s32) (sw * bscale); sh = cast(s32) (sh * bscale);
    sw = min(sw, cast(s32) tex.width - sx); sh = min(sh, cast(s32) tex.height - sy);
    if sw <= 0 || sh <= 0 return fail("empty");

    // Always read as ARGB8888 (wlroots converts): the preferred format may be 10/16-bit and would overflow our buffer.
    fmt :u32: 0x34325241;
    src := NewArray(sw * sh * 4, u8,, temp);
    opts: wlr_texture_read_pixels_options;
    opts.data = src.data;
    opts.format = fmt;
    opts.stride = cast(u32) (sw * 4);
    opts.src_box = .{sx, sy, sw, sh};
    if !wlr_texture_read_pixels(tex, *opts) return fail("read failed");

    // DRM fourccs (little-endian): ARGB8888/XRGB8888 → bytes B,G,R,A ; ABGR8888/XBGR8888 → R,G,B,A
    ARGB :: 0x34325241; XRGB :: 0x34325258; ABGR :: 0x34324241; XBGR :: 0x34324258;
    bgr := fmt == ARGB || fmt == XRGB;
    opaque := fmt == XRGB || fmt == XBGR;

    s := min(1.0, min(cast(float) max_w / sw, cast(float) max_h / sh));
    dw := max(1, cast(s32) (sw * s));
    dh := max(1, cast(s32) (sh * s));
    dst := NewArray(dw * dh * 4, u8,, temp);
    for y: 0..dh-1 {
        y0 := y * sh / dh; y1 := max(y0 + 1, (y + 1) * sh / dh);
        for x: 0..dw-1 {
            x0 := x * sw / dw; x1 := max(x0 + 1, (x + 1) * sw / dw);
            r, g, b, a, n: u32;
            // sample at most 4×4 per output pixel (fast, plenty for a thumbnail)
            stepy := max(1, (y1 - y0) / 4); stepx := max(1, (x1 - x0) / 4);
            sy_ := y0;
            while sy_ < y1 {
                sx_ := x0;
                while sx_ < x1 {
                    p := src.data + (sy_ * sw + sx_) * 4;
                    if bgr { r += p[2]; g += p[1]; b += p[0]; } else { r += p[0]; g += p[1]; b += p[2]; }
                    a += ifx opaque then 255 else p[3];
                    n += 1;
                    sx_ += stepx;
                }
                sy_ += stepy;
            }
            o := dst.data + (y * dw + x) * 4;
            o[0] = xx (r / n); o[1] = xx (g / n); o[2] = xx (b / n); o[3] = xx (a / n);
        }
    }
    path := tprint("%/lavender/thumb-%.rgba", runtime_dir(), v.win.id);
    if !write_entire_file(path, dst.data, dst.count) return fail("write failed");
    return tprint("{\"ok\":true,\"thumb\":{\"id\":%,\"path\":%,\"w\":%,\"h\":%}}", v.win.id, json_str(path), dw, dh);
}

parse_dir :: (s: string) -> Dir, bool {
    if s == {
        case "left";  return .LEFT, true;
        case "right"; return .RIGHT, true;
        case "up";    return .UP, true;
        case "down";  return .DOWN, true;
    }
    return .LEFT, false;
}

// ---------------------------------------------------------------- navigation

goto_workspace :: (out: *Output, id: int, animate: bool) {
    if id < 1 return;
    other := output_for_ws(id);
    if other && other != out {
        // visible elsewhere → move focus there
        wlr_cursor_warp_closest(server.cursor, null, cast(float64) (other.lx + other.w / 2), cast(float64) (other.ly + other.h / 2));
        refocus(model_ws(*server.model, id));
        return;
    }
    ws := model_ws(*server.model, id);
    st := ws_state(ws);
    st.output = out;
    // land exactly on its remembered page
    if !st.scroll.tw.active && !st.scroll.use_spring motion_set(*st.scroll, cast(float) (ws.cur_page * out.w));
    if out.ws_id != id {
        out.ws_id = id;
        target := cast(float) ((id - 1) * out.h);
        if animate motion_tween_to(*out.cam, target, now_ms(), DUR_PAGE);
        else motion_set(*out.cam, target);
    }
    prune_workspaces();
    refocus(ws);
    arrange_all();
    ipc_broadcast_state();
}

goto_page :: (out: *Output, ws: *Workspace, index: int, animate: bool) {
    target := min(ws_clamp_page_target(ws, index), MAX_PAGES - 1);
    ws_page(ws, target);
    st := ws_state(ws);
    if ws.cur_page != target || abs(motion_target(*st.scroll) - cast(float) (target * out.w)) > 0.5 {
        ws.cur_page = target;
        to := cast(float) (target * out.w);
        if animate motion_tween_to(*st.scroll, to, now_ms(), DUR_PAGE);
        else motion_set(*st.scroll, to);
    }
    ws_prune_pages(ws);
    refocus(ws);
    arrange_all();
    ipc_broadcast_state();
}

prune_workspaces :: () {
    keep: [..] int;
    keep.allocator = temp;
    for server.outputs array_add(*keep, it.ws_id);
    if server.focused && server.focused.win && server.focused.win.ws array_add(*keep, server.focused.win.ws.id);
    if server.gesture.active && server.gesture.ws array_add(*keep, server.gesture.ws.id);   // a swipe holds a pointer to it
    // drop scene trees of pruned workspaces
    before := server.model.workspaces.count;
    removed: [..] *Ws_State;
    removed.allocator = temp;
    for server.model.workspaces if it.user && ws_is_empty(it) array_add(*removed, cast(*Ws_State) it.user);
    model_prune_workspaces(*server.model, keep);
    if server.model.workspaces.count != before {
        for st: removed {
            alive := false;
            for server.model.workspaces if it.user == st alive = true;
            if !alive { wlr_scene_node_destroy(*st.tree.node); free(st); }
        }
    }
}

cmd_focus_dir :: (d: Dir) {
    out := focused_output();
    if !out return;
    ws := model_ws(*server.model, out.ws_id);
    p := current_page(ws);
    v := server.focused;
    if v && v.win && v.win.page == p {
        nb := page_neighbor(p, v.win.box, d);
        if nb && nb.user { focus_view(cast(*View) nb.user); return; }
        cy := v.win.box.y + v.win.box.h / 2;
        if d == .LEFT || d == .RIGHT {
            cross_page_focus(out, ws, d, cy);
        }
        return;
    }
    // nothing focused on this page: focus first window, or cross page
    w := page_last_focused(ws, p);
    if w && w.user { focus_view(cast(*View) w.user); return; }
    if d == .LEFT || d == .RIGHT cross_page_focus(out, ws, d, out.usable.h / 2);
}

cross_page_focus :: (out: *Output, ws: *Workspace, d: Dir, y: float) {
    delta := ifx d == .RIGHT then 1 else -1;
    target := ws.cur_page + delta;
    // focus only crosses into pages that exist (use `page next` / gestures to create new ones)
    if target < 0 || target >= ws.pages.count return;
    goto_page(out, ws, target, animate = true);
    p := current_page(ws);
    w := page_edge_window(p, ifx d == .RIGHT then Dir.LEFT else .RIGHT, y);
    if w && w.user focus_view(cast(*View) w.user);
}

cmd_move_dir :: (d: Dir) {
    v := server.focused;
    out := focused_output();
    if !v || !v.win || !out return;
    w := v.win;
    if w.floating {
        step := 40.0;
        if d == .LEFT  w.float_box.x -= step;
        if d == .RIGHT w.float_box.x += step;
        if d == .UP    w.float_box.y -= step;
        if d == .DOWN  w.float_box.y += step;
        arrange_all();
        return;
    }
    nb := page_neighbor(w.page, w.box, d);
    if nb && !nb.floating {
        swap_wins(w, nb);
        arrange_all();
        ipc_broadcast_state();
        return;
    }
    if d == .LEFT  cmd_move_to_page(out, -1, follow = true);
    if d == .RIGHT cmd_move_to_page(out, 1, follow = true);
}

cmd_move_to_page :: (out: *Output, delta: int, follow: bool) {
    v := server.focused;
    if !v || !v.win return;
    w := v.win;
    ws := w.ws;
    src := page_index(ws, w.page);
    target := src + delta;
    if target < 0 return;
    // moving right off the last page creates a page (the source page is non-empty: it has w)
    target = ws_clamp_page_target(ws, target);
    if target == src return;
    dst := ws_page(ws, target);
    win_detach(w);
    edge := page_edge_window(dst, ifx delta > 0 then Dir.LEFT else .RIGHT, w.box.y + w.box.h / 2);
    win_attach(w, ws, dst, edge, .{0, 0, out.usable.w, out.usable.h}, server.model.cfg);
    ws_touch_focus(ws, w);
    if follow goto_page(out, ws, target, animate = true);
    else { arrange_all(); ipc_broadcast_state(); }
}

cmd_fullscreen_view :: (v: *View, on: bool) {
    if !v.win return;
    v.win.fullscreen = on;
    wlr_xdg_toplevel_set_fullscreen(v.toplevel, on);
    arrange_all();
    if on wlr_scene_node_raise_to_top(*v.tree.node);
    ipc_broadcast_state();
}

// ---------------------------------------------------------------- JSON state

state_json :: () -> string {
    b: String_Builder;
    b.allocator = temp;
    out := focused_output();
    active := ifx out then out.ws_id else 1;
    print_to_builder(*b, "{\"event\":\"state\",\"active_ws\":%,\"outputs\":[", active);
    for o, oi: server.outputs {
        if oi append(*b, ",");
        print_to_builder(*b, "{\"name\":%,\"ws\":%,\"x\":%,\"y\":%,\"w\":%,\"h\":%,\"scale\":%,\"usable\":[%,%,%,%],\"focused\":%}",
            json_str(to_string(o.wlr.name)), o.ws_id, o.lx, o.ly, o.w, o.h, o.wlr.scale,
            o.usable.x, o.usable.y, o.usable.w, o.usable.h, o == out);
    }
    append(*b, "],\"workspaces\":[");
    for ws, wi: server.model.workspaces {
        if wi append(*b, ",");
        visible := output_for_ws(ws.id) != null;
        print_to_builder(*b, "{\"id\":%,\"windows\":%,\"pages\":%,\"page\":%,\"visible\":%,\"page_windows\":[",
            ws.id, ws_window_count(ws), ws.pages.count, ws.cur_page + 1, visible);
        for p, pi: ws.pages { if pi append(*b, ","); print_to_builder(*b, "%", page_window_count(p)); }
        append(*b, "]}");
    }
    append(*b, "],\"focused\":");
    if server.focused && server.focused.win {
        v := server.focused;
        print_to_builder(*b, "{\"id\":%,\"title\":%,\"app_id\":%}", v.win.id,
            json_str(ifx v.toplevel.title then to_string(v.toplevel.title) else ""),
            json_str(ifx v.toplevel.app_id then to_string(v.toplevel.app_id) else ""));
    } else append(*b, "null");
    mapped := 0;
    for server.views if it.mapped mapped += 1;
    print_to_builder(*b, ",\"windows\":%,\"animating\":%,\"slowmo\":%,\"locked\":%,\"greeter\":%}", mapped, any_animating(), server.slowmo, is_locked(), greeter_mode);
    return builder_to_string(*b,, temp);
}

any_animating :: () -> bool {
    for server.outputs {
        if it.cam.tw.active || it.cam.use_spring return true;
    }
    for server.model.workspaces {
        st := cast(*Ws_State) it.user;
        if st && (st.scroll.tw.active || st.scroll.use_spring) return true;
    }
    for server.views if it.pos_x.active || it.pos_y.active || it.open.active return true;
    return false;
}

windows_json :: () -> string {
    b: String_Builder;
    b.allocator = temp;
    append(*b, "{\"ok\":true,\"windows\":[");
    first := true;
    for v: server.views {
        if !v.win continue;
        if !first append(*b, ",");
        first = false;
        w := v.win;
        print_to_builder(*b, "{\"id\":%,\"title\":%,\"app_id\":%,\"ws\":%,\"page\":%,\"floating\":%,\"fullscreen\":%,\"mapped\":%,\"focused\":%,\"box\":[%,%,%,%],\"pos\":[%,%]}",
            w.id, json_str(ifx v.toplevel.title then to_string(v.toplevel.title) else ""),
            json_str(ifx v.toplevel.app_id then to_string(v.toplevel.app_id) else ""),
            w.ws.id, page_index(w.ws, w.page) + 1, w.floating, w.fullscreen, v.mapped, v == server.focused,
            w.box.x, w.box.y, w.box.w, w.box.h, v.tree.node.x, v.tree.node.y);
    }
    append(*b, "]}");
    return builder_to_string(*b,, temp);
}
