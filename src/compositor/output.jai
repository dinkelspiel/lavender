// Outputs: per-output workspace camera, layer arrangement, frame loop that drives all animations.

Output :: struct {
    wlr:        *wlr_output;
    disabled:   bool;                 // turned off via wlr-output-management (kept, but owns no workspace)
    bg:         *wlr_scene_rect;      // solid background under everything
    lx, ly:     s32;               // layout position
    w, h:       s32;               // effective (logical) size
    usable:     Rect;              // usable area relative to output origin (minus exclusive zones)
    ws_id:      int;               // visible workspace number
    cam:        Motion;            // vertical camera in px: (ws index) * h
    last_frame: float64;
    listeners:  [..] *Listener;
}

// Per-workspace compositor state (Workspace.user).
Ws_State :: struct {
    tree:       *wlr_scene_tree;   // positioned at (out.lx - scroll, out.ly + row_offset)
    tiled:      *wlr_scene_tree;
    floating:   *wlr_scene_tree;
    scroll:     Motion;            // horizontal scroll in px: page * out.w
    output:     *Output;
}

// Motion: either a tween (keyboard) or a spring (gesture release), interruptible in both directions.
Motion :: struct {
    tw:         Tween;
    sp:         Spring;
    use_spring: bool;
    direct:     bool;              // being driven by fingers
    value:      float;
}

motion_set :: (m: *Motion, v: float) {
    m.value = v; m.direct = false; m.use_spring = false;
    tween_set(*m.tw, v);
    spring_reset(*m.sp, v);
}

motion_drive :: (m: *Motion, v: float) {     // finger-driven
    m.direct = true; m.value = v; m.use_spring = false; m.tw.active = false; m.sp.active = false;
}

motion_tween_to :: (m: *Motion, to: float, now: float64, duration: float) {
    cur := m.value;
    m.direct = false;
    m.use_spring = false;
    m.tw.active = false;
    m.tw.to = cur;
    if !server.config.animations duration = 0;
    tween_start(*m.tw, to, now, duration * server.slowmo, EASE_DRAWER);
    if !m.tw.active m.value = to;
    schedule_all_frames();
}

motion_spring_to :: (m: *Motion, to: float, velocity: float) {
    m.direct = false;
    if !server.config.animations { motion_set(m, to); return; }
    m.use_spring = true;
    m.sp.x = m.value;
    m.sp.v = velocity / server.slowmo;
    m.sp.stiffness = 900 / (server.slowmo * server.slowmo);
    spring_retarget(*m.sp, to);
    m.tw.active = false;
    schedule_all_frames();
}

motion_tick :: (m: *Motion, now: float64, dt: float) -> active: bool {
    if m.direct return false;
    if m.use_spring {
        spring_step(*m.sp, dt);
        m.value = m.sp.x;
        if !m.sp.active m.use_spring = false;
        return m.sp.active;
    }
    if m.tw.active {
        m.value = tween_value(*m.tw, now);
        return m.tw.active;
    }
    // idle: keep the last value (it may come from a finished spring, not the old tween target)
    return false;
}

motion_target :: (m: *Motion) -> float {
    if m.use_spring return m.sp.target;
    if m.tw.active return m.tw.to;
    return m.value;
}

ws_state :: (ws: *Workspace) -> *Ws_State {
    if !ws.user {
        st := New(Ws_State);
        st.tree = wlr_scene_tree_create(server.layers[Layer_Index.WORKSPACES]);
        st.tiled = wlr_scene_tree_create(st.tree);
        st.floating = wlr_scene_tree_create(st.tree);
        wlr_scene_node_set_enabled(*st.tree.node, false);
        ws.user = st;
    }
    return cast(*Ws_State) ws.user;
}

// ---------------------------------------------------------------- output lifecycle

on_new_output :: (s: *Server, data: *void) {
    wo := cast(*wlr_output) data;
    wlr_output_init_render(wo, server.allocator, server.renderer);

    state: wlr_output_state;
    wlr_output_state_init(*state);
    wlr_output_state_set_enabled(*state, true);
    if wlr_backend_is_headless(wo.backend) {
        w, h := 1920, 1080;
        sz := env("LAVENDER_HEADLESS_SIZE");
        if sz {
            parts := split(sz, "x");
            if parts.count == 2 { w = parse_int(parts[0], 1920); h = parse_int(parts[1], 1080); }
        }
        wlr_output_state_set_custom_mode(*state, xx w, xx h, 60000);
        sc := env("LAVENDER_HEADLESS_SCALE");
        if sc wlr_output_state_set_scale(*state, parse_float(sc, 1));
    } else {
        mode := wlr_output_preferred_mode(wo);
        if mode wlr_output_state_set_mode(*state, mode);
    }
    cfg_scale := config_output_scale(*server.config, to_string(wo.name));
    if cfg_scale > 0 wlr_output_state_set_scale(*state, cfg_scale);
    wlr_output_commit_state(wo, *state);
    wlr_output_state_finish(*state);

    out := New(Output);
    out.wlr = wo;
    wo.data = out;
    bgc := color4(server.config.background);
    out.bg = wlr_scene_rect_create(server.layers[Layer_Index.BACKGROUND], 0, 0, *bgc);
    wlr_scene_node_lower_to_bottom(*out.bg.node);
    array_add(*server.outputs, out);

    listen(*wo.events.frame, out, on_output_frame, *out.listeners);
    listen(*wo.events.request_state, out, (out: *Output, data: *void) {
        ev := cast(*wlr_output_event_request_state) data;
        wlr_output_commit_state(out.wlr, ev.state);
        output_update_geometry(out);
    }, *out.listeners);
    listen(*wo.events.destroy, out, on_output_destroy, *out.listeners);

    lo := wlr_output_layout_add_auto(server.output_layout, wo);
    so := wlr_scene_output_create(server.scene, wo);
    wlr_scene_output_layout_add_output(server.scene_layout, lo, so);

    // pick first workspace not visible elsewhere
    id := 1;
    while true {
        used := false;
        for server.outputs if it != out && it.ws_id == id used = true;
        if !used break;
        id += 1;
    }
    out.ws_id = id;
    ws := model_ws(*server.model, id);
    ws_state(ws).output = out;

    output_update_geometry(out);
    if server.xcursor_mgr wlr_xcursor_manager_load(server.xcursor_mgr, wo.scale);
    log_info("output % %x% scale % → workspace %", to_string(wo.name), out.w, out.h, wo.scale, id);
    motion_set(*out.cam, cast(float) ((id - 1) * out.h));
    arrange_all();
}

on_output_destroy :: (out: *Output, data: *void) {
    unlisten_all(*out.listeners);
    if out.bg wlr_scene_node_destroy(*out.bg.node);
    for server.outputs if it == out { remove it; }
    for server.layer_surfaces if it.output == out it.output = null;
    output_release_workspaces(out);
    lock_output_removed(out);
    if server.gesture.out == out { server.gesture.active = false; server.gesture.out = null; }
    free(out);
    arrange_all();
}

// Hand an output's workspaces to another enabled output (or to nobody when none is left).
output_release_workspaces :: (out: *Output) {
    other: *Output;
    for server.outputs if it != out && !it.disabled { other = it; break; }
    for server.model.workspaces {
        st := cast(*Ws_State) it.user;
        if st && st.output == out st.output = other;
    }
    out.ws_id = 0;
}

// Re-enabled output: show the first workspace that no other output shows.
output_claim_workspace :: (out: *Output) {
    id := 1;
    while true {
        used := false;
        for server.outputs if it != out && it.ws_id == id used = true;
        if !used break;
        id += 1;
    }
    out.ws_id = id;
    ws := model_ws(*server.model, id);
    ws_state(ws).output = out;
    motion_set(*out.cam, cast(float) ((id - 1) * out.h));
}

// After `reload`: apply a changed `output_scale.<name>` (the layout-change handler then re-arranges).
output_apply_config :: (out: *Output) {
    want := config_output_scale(*server.config, to_string(out.wlr.name));
    if want <= 0 || abs(want - out.wlr.scale) < 0.001 return;
    state: wlr_output_state;
    wlr_output_state_init(*state);
    wlr_output_state_set_scale(*state, want);
    if !wlr_output_commit_state(out.wlr, *state) log_warn("output %: scale % rejected", to_string(out.wlr.name), want);
    wlr_output_state_finish(*state);
    output_update_geometry(out);
    output_mgr_update();
}

on_layout_change :: (s: *Server, data: *void) {
    for server.outputs output_update_geometry(it);
    lock_arrange();
    arrange_all();
    output_mgr_update();
}

output_update_geometry :: (out: *Output) {
    box: wlr_box;
    wlr_output_layout_get_box(server.output_layout, out.wlr, *box);
    out.lx, out.ly, out.w, out.h = box.x, box.y, box.width, box.height;
    if out.bg {
        wlr_scene_node_set_position(*out.bg.node, out.lx, out.ly);
        wlr_scene_rect_set_size(out.bg, out.w, out.h);
    }
    if out.usable.w == 0 out.usable = .{0, 0, xx out.w, xx out.h};
    arrange_layers(out);
}

output_at_cursor :: () -> *Output {
    wo := wlr_output_layout_output_at(server.output_layout, server.cursor.x, server.cursor.y);
    if wo && wo.data && !(cast(*Output) wo.data).disabled return cast(*Output) wo.data;
    if server.focused && server.focused.win && server.focused.win.ws {
        st := cast(*Ws_State) server.focused.win.ws.user;
        if st && st.output return st.output;
    }
    for server.outputs if !it.disabled return it;
    return null;
}

focused_output :: () -> *Output {
    if server.focused && server.focused.win && server.focused.win.ws {
        st := cast(*Ws_State) server.focused.win.ws.user;
        if st && st.output && st.output.ws_id == server.focused.win.ws.id return st.output;
    }
    return output_at_cursor();
}

output_for_ws :: (id: int) -> *Output {
    for server.outputs if it.ws_id == id return it;
    return null;
}

// ---------------------------------------------------------------- frame loop
first_frame_logged: bool;

on_output_frame :: (out: *Output, data: *void) {
    now := now_ms();
    dt := ifx out.last_frame > 0 then cast(float) min(now - out.last_frame, 50.0) else 16.0;
    out.last_frame = now;

    animating := animate_tick(out, now, dt);
    if !first_frame_logged { first_frame_logged = true; startup_mark("first output frame"); }
    apply_positions(out);

    so := wlr_scene_get_scene_output(server.scene, out.wlr);
    wlr_scene_output_commit(so, null);
    lock_on_output_frame(out);
    ts: timespec;
    clock_gettime(.MONOTONIC, *ts);
    wlr_scene_output_send_frame_done(so, *ts);

    if animating wlr_output_schedule_frame(out.wlr);
    else out.last_frame = 0;
}

// Advances camera, scroll and view animations relevant to this output. Returns true if anything still moves.
animate_tick :: (out: *Output, now: float64, dt: float) -> bool {
    if out.disabled return false;
    active := motion_tick(*out.cam, now, dt);
    for ws: server.model.workspaces {
        st := cast(*Ws_State) ws.user;
        if !st || st.output != out continue;
        if motion_tick(*st.scroll, now, dt) active = true;
    }
    for v: server.views {
        if !v.win || !v.win.ws continue;
        st := cast(*Ws_State) v.win.ws.user;
        if !st || st.output != out continue;
        if view_anim_tick(v, now) active = true;
    }
    if server.gesture.active active = true;
    return active;
}

// Positions workspace trees + view nodes from current animation values.
apply_positions :: (out: *Output) {
    if out.disabled return;
    for ws, wi: server.model.workspaces {
        st := ws_state(ws);
        if st.output != out continue;
        row := cast(float) (wi * out.h) - out.cam.value;
        visible := abs(row) < cast(float) out.h - 0.5;
        if ws.id == out.ws_id visible = true;
        wlr_scene_node_set_enabled(*st.tree.node, visible);
        if !visible {
            for v: server.views if v.win && v.win.ws == ws && v.in_fs_layer wlr_scene_node_set_enabled(*v.tree.node, false);
            continue;
        }
        x := out.lx - cast(s32) round(st.scroll.value);
        y := out.ly + cast(s32) round(row);
        wlr_scene_node_set_position(*st.tree.node, x, y);
        for v: server.views {
            if !v.win || v.win.ws != ws continue;
            view_apply_position(v, out, st, row);
        }
    }
}

// ---------------------------------------------------------------- arrange

arrange_all :: () {
    for server.outputs arrange_output(it);
    schedule_all_frames();
}

// Recompute layout for all workspaces shown on this output and push sizes to clients (positions animate).
arrange_output :: (out: *Output) {
    if out.disabled || out.w <= 0 || out.h <= 0 return;
    now := now_ms();
    for ws, wi: server.model.workspaces {
        st := ws_state(ws);
        if !st.output st.output = out;
        if st.output != out continue;
        area := Rect.{0, 0, out.usable.w, out.usable.h};
        for p, pi: ws.pages {
            page_layout(p, area, server.model.cfg);
        }
        for v: server.views {
            if !v.win || v.win.ws != ws continue;
            view_update_geometry(v, out, now);
        }
        // keep scroll target consistent (e.g. after output resize)
        target := cast(float) (ws.cur_page * out.w);
        if !st.scroll.direct && abs(motion_target(*st.scroll) - target) > 0.5 && !st.scroll.tw.active && !st.scroll.use_spring
            motion_set(*st.scroll, target);
    }
    cam_target := cast(float) ((out.ws_id - 1) * out.h);
    if !out.cam.direct && !out.cam.tw.active && !out.cam.use_spring && abs(out.cam.value - cam_target) > 0.5
        motion_set(*out.cam, cam_target);
    apply_positions(out);
}

// Layer shell arrangement: exclusive zones first (overlay → background), then non-exclusive.
arrange_layers :: (out: *Output) {
    full := wlr_box.{out.lx, out.ly, out.w, out.h};
    usable := full;
    for pass: 0..1 {
        for rev: 0..3 {
            li := 3 - rev;
            for ls: server.layer_surfaces {
                if ls.output != out || !ls.scene continue;
                st := *ls.wlr.current;
                if cast(int) st.layer != li continue;
                exclusive := st.exclusive_zone > 0;
                if (pass == 0) != exclusive continue;
                if !ls.wlr.initialized continue;
                wlr_scene_layer_surface_v1_configure(ls.scene, *full, *usable);
            }
        }
    }
    new_usable := Rect.{xx (usable.x - out.lx), xx (usable.y - out.ly), xx usable.width, xx usable.height};
    changed := new_usable.x != out.usable.x || new_usable.y != out.usable.y || new_usable.w != out.usable.w || new_usable.h != out.usable.h;
    out.usable = new_usable;
    if changed arrange_output(out);
}
