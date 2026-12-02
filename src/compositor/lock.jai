// ext-session-lock-v1: while locked, nothing but lock surfaces is drawn or receives input.
// If the locker dies without unlocking, the session stays locked (solid background) until a new locker unlocks it.

Lock_Surface :: struct {
    using owner: Owner;           // kind = .LOCK
    wlr:       *wlr_session_lock_surface_v1;
    tree:      *wlr_scene_tree;
    output:    *Output;
    listeners: [..] *Listener;
}

Session_Lock :: struct {
    lock:      *wlr_session_lock_v1;   // active locker (null if none / abandoned)
    locked:    bool;                   // content hidden
    surfaces:  [..] *Lock_Surface;
    covers:    [..] *wlr_scene_rect;   // per-output background under lock surfaces
    listeners: [..] *Listener;         // listeners on the current lock object
    awaiting_frames: [..] *Output;     // `locked` is sent once every output has presented a blanked frame
}

session_lock: Session_Lock;

lock_init :: () {
    mgr := wlr_session_lock_manager_v1_create(server.display);
    listen(*mgr.events.new_lock, *server, on_new_lock, *server.listeners);
}

is_locked :: () -> bool { return session_lock.locked; }

on_new_lock :: (s: *Server, data: *void) {
    lk := cast(*wlr_session_lock_v1) data;
    if session_lock.lock {
        // only one locker at a time
        wlr_session_lock_v1_destroy(lk);
        return;
    }
    session_lock.lock = lk;
    session_lock.locked = true;
    listen(*lk.events.new_surface, *server, on_new_lock_surface, *session_lock.listeners);
    listen(*lk.events.unlock, *server, (s: *Server, _: *void) {
        session_lock.locked = false;
        lock_forget_client();
        lock_apply_visibility();
        log_info("session unlocked");
        // give the keyboard back to whatever had it: an exclusive layer (launcher), else the focused window
        if server.focused_layer && server.focused_layer.mapped keyboard_enter(server.focused_layer.wlr.surface);
        else if server.focused { v := server.focused; server.focused = null; focus_view(v); }
        else refocus(null);
        ipc_broadcast_state();
    }, *session_lock.listeners);
    listen(*lk.events.destroy, *server, (s: *Server, _: *void) {
        if session_lock.locked log_warn("locker exited without unlocking: session stays locked");
        lock_forget_client();
        ipc_broadcast_state();
    }, *session_lock.listeners);
    lock_apply_visibility();
    // popup menus hold keyboard/pointer grabs that would swallow focus changes to the lock surface
    wlr_seat_keyboard_end_grab(server.seat);
    wlr_seat_pointer_end_grab(server.seat);
    wlr_seat_pointer_clear_focus(server.seat);
    wlr_seat_keyboard_clear_focus(server.seat);
    server.grab_mode = .NONE; server.grab_view = null;
    server.gesture.active = false;
    // protocol: `locked` only after a locked (blank) frame was presented on every output (see lock_on_output_frame)
    array_reset(*session_lock.awaiting_frames);
    for server.outputs if !it.disabled array_add(*session_lock.awaiting_frames, it);
    if !session_lock.awaiting_frames.count wlr_session_lock_v1_send_locked(lk);
    schedule_all_frames();
    log_info("session locked");
    ipc_broadcast_state();
}

lock_forget_client :: () {
    unlisten_all(*session_lock.listeners);
    session_lock.lock = null;
    array_reset(*session_lock.awaiting_frames);
}

// Called after an output committed a frame.
lock_on_output_frame :: (out: *Output) {
    if !session_lock.lock || !session_lock.awaiting_frames.count return;
    for session_lock.awaiting_frames if it == out { remove it; }
    if !session_lock.awaiting_frames.count wlr_session_lock_v1_send_locked(session_lock.lock);
}

lock_output_removed :: (out: *Output) {
    for session_lock.awaiting_frames if it == out { remove it; }
    if session_lock.lock && !session_lock.awaiting_frames.count && session_lock.locked lock_on_output_frame(out);
}

on_new_lock_surface :: (s: *Server, data: *void) {
    wls := cast(*wlr_session_lock_surface_v1) data;
    ls := New(Lock_Surface);
    ls.kind = .LOCK;
    ls.wlr = wls;
    ls.output = ifx wls.output && wls.output.data then cast(*Output) wls.output.data else null;
    ls.tree = wlr_scene_subsurface_tree_create(server.layers[Layer_Index.LOCK], wls.surface);
    ls.tree.node.data = ls;
    array_add(*session_lock.surfaces, ls);
    if ls.output {
        wlr_scene_node_set_position(*ls.tree.node, ls.output.lx, ls.output.ly);
        wlr_session_lock_surface_v1_configure_(wls, xx ls.output.w, xx ls.output.h);
    }
    listen(*wls.surface.events.map, ls, (ls: *Lock_Surface, _: *void) {
        // keyboard goes to the lock surface on the output under the cursor (or the first one mapped)
        out := output_at_cursor();
        if !out || ls.output == out || !server.seat.keyboard_state.focused_surface lock_focus(ls);
    }, *ls.listeners);
    listen(*wls.events.destroy, ls, (ls: *Lock_Surface, _: *void) {
        unlisten_all(*ls.listeners);
        wlr_scene_node_destroy(*ls.tree.node);
        for session_lock.surfaces if it == ls { remove it; }
        free(ls);
        // move keyboard focus to another lock surface if any
        if session_lock.locked && session_lock.surfaces.count lock_focus(session_lock.surfaces[0]);
    }, *ls.listeners);
}

lock_focus :: (ls: *Lock_Surface) {
    kb := wlr_seat_get_keyboard(server.seat);
    if kb wlr_seat_keyboard_notify_enter(server.seat, ls.wlr.surface, kb.keycodes.data, kb.num_keycodes, *kb.modifiers);
    else  wlr_seat_keyboard_notify_enter(server.seat, ls.wlr.surface, null, 0, null);
}

// Hide every layer except LOCK while locked; a solid cover per output sits under the lock surfaces.
lock_apply_visibility :: () {
    locked := session_lock.locked;
    for tree, i: server.layers {
        if i == cast(int) Layer_Index.LOCK continue;
        wlr_scene_node_set_enabled(*tree.node, !locked);
    }
    wlr_scene_node_set_enabled(*server.layers[Layer_Index.LOCK].node, locked);
    for session_lock.covers wlr_scene_node_destroy(*it.node);
    array_reset(*session_lock.covers);
    if locked {
        c := color4(server.config.background);
        for o: server.outputs {
            r := wlr_scene_rect_create(server.layers[Layer_Index.LOCK], o.w, o.h, *c);
            wlr_scene_node_set_position(*r.node, o.lx, o.ly);
            wlr_scene_node_lower_to_bottom(*r.node);
            array_add(*session_lock.covers, r);
        }
    }
    schedule_all_frames();
}

// Re-configure lock surfaces after output geometry changes.
lock_arrange :: () {
    if !session_lock.locked return;
    for session_lock.surfaces {
        if !it.output continue;
        wlr_scene_node_set_position(*it.tree.node, it.output.lx, it.output.ly);
        wlr_session_lock_surface_v1_configure_(it.wlr, xx it.output.w, xx it.output.h);
    }
    lock_apply_visibility();
}
