// Three-finger swipe: horizontal → pages, vertical → workspaces. See SPEC §3 and the motion skill.

GESTURE_LOCK_PX       :: 16.0;   // finger travel (touchpad units) before the axis locks
GESTURE_DISTANCE      :: 600.0;  // touchpad units for one full screen of travel
COMMIT_FRACTION       :: 0.25;
COMMIT_VELOCITY       :: 0.4;    // screen px / ms

Gesture_State :: struct {
    active:      bool;
    ours:        bool;           // false → forwarded to clients
    axis:        int;            // 0 undecided, 1 horizontal, 2 vertical
    acc_x, acc_y: float;
    out:         *Output;
    ws:          *Workspace;
    base:        float;          // motion value at start
    lo, hi:      float;          // allowed range without rubber band
    vt:          Velocity_Tracker;
    last_t:      float64;
}


gesture_begin :: (t: float64) {
    mod_tap_armed = false;
    g := *server.gesture;
    g.* = .{};
    g.active = true;
    g.ours = true;
    g.out = output_at_cursor();
    g.last_t = t;
}

gesture_update :: (dx: float, dy: float, t: float64) {
    g := *server.gesture;
    if !g.active || !g.out return;
    g.acc_x += dx;
    g.acc_y += dy;
    g.last_t = t;
    out := g.out;
    if g.axis == 0 {
        if abs(g.acc_x) < GESTURE_LOCK_PX && abs(g.acc_y) < GESTURE_LOCK_PX return;
        g.axis = ifx abs(g.acc_x) >= abs(g.acc_y) then 1 else 2;
        ws := model_ws(*server.model, out.ws_id);
        g.ws = ws;
        if g.axis == 1 {
            st := ws_state(ws);
            g.base = st.scroll.value;
            cur := ws.cur_page;
            // allow one page each way (subject to growth rules); beyond that rubber-band
            g.lo = cast(float) (max(cur - 1, 0) * out.w);
            g.hi = cast(float) (ws_clamp_page_target(ws, cur + 1) * out.w);
            g.lo = min(g.lo, g.base); g.hi = max(g.hi, g.base);
        } else {
            g.base = out.cam.value;
            cur := out.ws_id;
            g.lo = cast(float) ((max(cur - 1, 1) - 1) * out.h);
            g.hi = cast(float) ((model_clamp_ws_target(*server.model, cur + 1) - 1) * out.h);
            g.lo = min(g.lo, g.base); g.hi = max(g.hi, g.base);
        }
        vt_reset(*g.vt);
        log_debug("gesture lock: axis % base % lo % hi %", g.axis, g.base, g.lo, g.hi);
    }
    sign := ifx server.config.gesture_invert then 1.0 else -1.0;   // natural: fingers left → content moves left → next page
    dim := cast(float) ifx g.axis == 1 then out.w else out.h;
    travel := ifx g.axis == 1 then g.acc_x else g.acc_y;
    raw := g.base + sign * travel * dim / GESTURE_DISTANCE;
    v := raw;
    if raw < g.lo v = g.lo + rubber_band(raw - g.lo, dim);
    if raw > g.hi v = g.hi + rubber_band(raw - g.hi, dim);
    vt_add(*g.vt, t, raw);
    if g.axis == 1 {
        // make sure the page we're revealing exists in the scene (empty pages render nothing anyway)
        motion_drive(*ws_state(g.ws).scroll, v);
    } else {
        motion_drive(*out.cam, v);
        // the workspace we are revealing must be positioned/enabled
        next_id := cast(int) (v / dim) + 1 + (ifx v > g.base then 1 else 0);
        if next_id >= 1 && next_id <= server.model.workspaces.count + 1 {
            nws := model_ws(*server.model, max(1, min(next_id, model_clamp_ws_target(*server.model, next_id))));
            st := ws_state(nws);
            if !st.output st.output = out;
            if st.output == out && !st.scroll.direct && !st.scroll.tw.active && !st.scroll.use_spring
                motion_set(*st.scroll, cast(float) (nws.cur_page * out.w));
        }
    }
    schedule_all_frames();
}

gesture_end :: (cancelled: bool, t: float64) {
    g := *server.gesture;
    if !g.active return;
    g.active = false;
    out := g.out;
    if !out || g.axis == 0 return;
    dim := cast(float) ifx g.axis == 1 then out.w else out.h;
    v := vt_velocity(*g.vt, t);
    m := ifx g.axis == 1 then *ws_state(g.ws).scroll else *out.cam;
    offset := m.value - g.base;
    log_debug("gesture end: axis % offset % v % dim %", g.axis, offset, v, dim);
    step := 0;
    if !cancelled {
        if abs(offset) > COMMIT_FRACTION * dim || abs(v) > COMMIT_VELOCITY {
            dirv := ifx abs(v) > COMMIT_VELOCITY then v else offset;
            step = ifx dirv > 0 then 1 else -1;
        }
    }
    if g.axis == 1 {
        ws := g.ws;
        start_page := cast(int) round(g.base / dim);
        target := ws_clamp_page_target(ws, start_page + step);
        ws_page(ws, target);
        ws.cur_page = target;
        motion_spring_to(m, cast(float) (target * out.w), v);
        ws_prune_pages(ws);
        refocus(ws);
    } else {
        start_ws := cast(int) round(g.base / dim) + 1;
        target := min(MAX_WORKSPACES, model_clamp_ws_target(*server.model, start_ws + step));
        other := output_for_ws(target);
        if other && other != out target = start_ws;
        ws := model_ws(*server.model, target);
        st := ws_state(ws);
        st.output = out;
        out.ws_id = target;
        motion_spring_to(m, cast(float) ((target - 1) * out.h), v);
        prune_workspaces();
        refocus(ws);
    }
    arrange_all();
    ipc_broadcast_state();
}

on_swipe_begin :: (s: *Server, data: *void) {
    ev := cast(*wlr_pointer_swipe_begin_event) data;
    mod_tap_armed = false;
    if is_locked() return;
    if cast(int) ev.fingers == server.config.gesture_fingers {
        gesture_begin(cast(float64) ev.time_msec);
    } else {
        server.gesture.ours = false;
        wlr_pointer_gestures_v1_send_swipe_begin(server.gestures, server.seat, ev.time_msec, ev.fingers);
    }
}

on_swipe_update :: (s: *Server, data: *void) {
    ev := cast(*wlr_pointer_swipe_update_event) data;
    if is_locked() return;
    if server.gesture.active gesture_update(cast(float) ev.dx, cast(float) ev.dy, cast(float64) ev.time_msec);
    else wlr_pointer_gestures_v1_send_swipe_update(server.gestures, server.seat, ev.time_msec, ev.dx, ev.dy);
}

on_swipe_end :: (s: *Server, data: *void) {
    ev := cast(*wlr_pointer_swipe_end_event) data;
    if is_locked() { server.gesture.active = false; return; }
    if server.gesture.active gesture_end(ev.cancelled, cast(float64) ev.time_msec);
    else wlr_pointer_gestures_v1_send_swipe_end(server.gestures, server.seat, ev.time_msec, ev.cancelled);
}

// Synthetic swipe for tests: total (dx, dy) in touchpad units over `ms` milliseconds, 8ms per event.
gesture_simulate :: (dx: float, dy: float, ms: float) {
    t0 := now_ms();
    gesture_begin(t0);
    steps := max(2, cast(int) (ms / 8));
    for i: 1..steps {
        gesture_update(dx / steps, dy / steps, t0 + ms * i / steps);
    }
    gesture_end(false, t0 + ms);
}
