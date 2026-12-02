// wlr-layer-shell surfaces (sidebar, launcher, wallpaper, ...).

Layer_Surface :: struct {
    using owner: Owner;           // kind = .LAYER
    wlr:         *wlr_layer_surface_v1;
    scene:       *wlr_scene_layer_surface_v1;
    popup_tree:  *wlr_scene_tree;
    output:      *Output;
    mapped:      bool;
    exclusive:   bool;            // has exclusive keyboard focus right now
    listeners:   [..] *Listener;
}

layer_tree_for :: (layer: zwlr_layer_shell_v1_layer) -> *wlr_scene_tree {
    if layer == {
        case .ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND; return server.layers[Layer_Index.BACKGROUND];
        case .ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM;     return server.layers[Layer_Index.BOTTOM];
        case .ZWLR_LAYER_SHELL_V1_LAYER_TOP;        return server.layers[Layer_Index.TOP];
        case;                                       return server.layers[Layer_Index.OVERLAY];
    }
}

on_new_layer_surface :: (s: *Server, data: *void) {
    wls := cast(*wlr_layer_surface_v1) data;
    out: *Output;
    if wls.output && wls.output.data out = cast(*Output) wls.output.data;
    if !out out = focused_output();
    if !out { wlr_layer_surface_v1_destroy(wls); return; }
    wls.output = out.wlr;

    ls := New(Layer_Surface);
    ls.kind = .LAYER;
    ls.wlr = wls;
    ls.output = out;
    ls.scene = wlr_scene_layer_surface_v1_create(layer_tree_for(wls.pending.layer), wls);
    ls.scene.tree.node.data = ls;
    // popups of layer surfaces render above everything in the same layer
    ls.popup_tree = wlr_scene_tree_create(ls.scene.tree);
    wls.data = ls;
    array_add(*server.layer_surfaces, ls);

    listen(*wls.surface.events.commit, ls, on_layer_commit, *ls.listeners);
    listen(*wls.surface.events.map, ls, (ls: *Layer_Surface, _: *void) {
        ls.mapped = true;
        arrange_layers(ls.output);
        ki := ls.wlr.current.keyboard_interactive;
        if ki == .ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE && cast(int) ls.wlr.current.layer >= 2
            focus_layer(ls, exclusive = true);
        pointer_refresh_later();   // a full-screen overlay mapped under a still pointer gets pointer focus (and its cursor)
        ipc_broadcast_state();
    }, *ls.listeners);
    listen(*wls.surface.events.unmap, ls, (ls: *Layer_Surface, _: *void) {
        ls.mapped = false;
        if server.focused_layer == ls {
            server.focused_layer = null;
            refocus_after_layer();
        }
        if ls.output arrange_layers(ls.output);
    }, *ls.listeners);
    listen(*wls.events.destroy, ls, (ls: *Layer_Surface, _: *void) {
        if server.focused_layer == ls { server.focused_layer = null; refocus_after_layer(); }
        unlisten_all(*ls.listeners);
        for server.layer_surfaces if it == ls { remove it; }
        out := ls.output;
        free(ls);
        if out arrange_layers(out);
        pointer_refresh_later();   // e.g. the overview/settings closed under a still pointer: give the window below its cursor
    }, *ls.listeners);
    listen(*wls.events.new_popup, ls, (ls: *Layer_Surface, data: *void) {
        create_popup(cast(*wlr_xdg_popup) data, ls.popup_tree);
    }, *ls.listeners);
}

on_layer_commit :: (ls: *Layer_Surface, data: *void) {
    wls := ls.wlr;
    // layer may change → move to right tree
    want := layer_tree_for(wls.current.layer);
    if ls.scene.tree.node.parent != want wlr_scene_node_reparent(*ls.scene.tree.node, want);
    if wls.initial_commit || wls.current.committed != 0 {
        if ls.output arrange_layers(ls.output);
    }
    // keyboard interactivity changes while mapped
    if ls.mapped {
        ki := wls.current.keyboard_interactive;
        if ki == .ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE && server.focused_layer != ls && cast(int) wls.current.layer >= 2
            focus_layer(ls, exclusive = true);
        else if ki == .ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE && server.focused_layer == ls {
            server.focused_layer = null;
            refocus_after_layer();
        }
    }
}

focus_layer :: (ls: *Layer_Surface, exclusive: bool) {
    server.focused_layer = ls;
    ls.exclusive = exclusive;
    keyboard_enter(ls.wlr.surface);
}

refocus_after_layer :: () {
    if server.focused && server.focused.mapped {
        v := server.focused;
        server.focused = null;
        focus_view(v);
    } else {
        out := focused_output();
        if out refocus(model_ws(*server.model, out.ws_id));
    }
}

// Re-run pointer focus once the current dispatch is done (the destroyed surface's scene node is gone by then),
// without counting it as user activity for the idle lock.
pointer_refresh_later :: () {
    if pointer_refresh_pending return;
    pointer_refresh_pending = true;
    wl_event_loop_add_idle(server.loop, (data: *void) #c_call {
        push_context g_ctx {
            pointer_refresh_pending = false;
            if is_locked() || server.grab_mode != .NONE return;
            last := server.last_activity;
            process_cursor_motion(cast(u32) now_ms());
            server.last_activity = last;
        }
    }, null);
}
pointer_refresh_pending: bool;
