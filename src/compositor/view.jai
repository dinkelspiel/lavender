// Views (xdg toplevels) and popups.

View :: struct {
    using owner:  Owner;          // kind = .VIEW (must be first)
    toplevel:     *wlr_xdg_toplevel;
    tree:         *wlr_scene_tree;     // container: frame + surface tree
    surface_tree: *wlr_scene_tree;
    popup_tree:   *wlr_scene_tree;
    frame:        Frame;               // rounded bezel (deco.jai)
    win:          *Win;
    decoration:   *Decoration;
    mapped:       bool;
    in_fs_layer:  bool;

    // geometry
    cur_w, cur_h: s32;            // size last sent to the client (content, without border)
    pos_x, pos_y: Tween;          // animated position relative to workspace tree (for floating/tiled)
    target_x, target_y: float;
    open:         Tween;          // 0 → 1 on map
    opacity:      float = 1;
    client_sized: bool;           // floating dialog: the client picks its size, we follow (until the user resizes it)
    user_placed:  bool;           // moved by the user: stop re-centring on size changes

    listeners:    [..] *Listener;
}

Popup :: struct {
    using owner: Owner;           // kind = .POPUP
    popup:       *wlr_xdg_popup;
    tree:        *wlr_scene_tree;
    listeners:   [..] *Listener;
}

// ---------------------------------------------------------------- toplevels

on_new_toplevel :: (s: *Server, data: *void) {
    tl := cast(*wlr_xdg_toplevel) data;
    v := New(View);
    v.kind = .VIEW;
    v.toplevel = tl;
    v.tree = wlr_scene_tree_create(server.layers[Layer_Index.WORKSPACES]);
    v.tree.node.data = v;
    v.surface_tree = wlr_scene_xdg_surface_create(v.tree, tl.base);
    // popups live in a sibling tree at the same offset so the content clip doesn't cut menus off
    v.popup_tree = wlr_scene_tree_create(v.tree);
    frame_create(*v.frame, v.tree, *v.surface_tree.node);   // bands under the surface, corners above it (below popups)
    tl.base.data = v;
    wlr_scene_node_set_enabled(*v.tree.node, false);
    array_add(*server.views, v);

    surf := tl.base.surface;
    listen(*surf.events.map, v, on_view_map, *v.listeners);
    listen(*surf.events.unmap, v, on_view_unmap, *v.listeners);
    listen(*surf.events.commit, v, on_view_commit, *v.listeners);
    listen(*tl.events.destroy, v, on_view_destroy, *v.listeners);
    listen(*tl.events.request_fullscreen, v, (v: *View, _: *void) {
        want := v.toplevel.requested.fullscreen;
        if v.win && v.win.fullscreen != want { cmd_fullscreen_view(v, want); }
        else if v.toplevel.base.initialized wlr_xdg_surface_schedule_configure(v.toplevel.base);
    }, *v.listeners);
    listen(*tl.events.request_maximize, v, (v: *View, _: *void) {
        if v.toplevel.base.initialized wlr_xdg_surface_schedule_configure(v.toplevel.base);
    }, *v.listeners);
    listen(*tl.events.request_move, v, (v: *View, _: *void) {
        if v.win && v.win.floating begin_grab(v, .MOVE);
    }, *v.listeners);
    listen(*tl.events.request_resize, v, (v: *View, _: *void) {
        if v.win && v.win.floating begin_grab(v, .RESIZE);
    }, *v.listeners);
    listen(*tl.events.set_title, v, (v: *View, _: *void) { if v == server.focused ipc_broadcast_state(); }, *v.listeners);
}

view_wants_float :: (v: *View) -> bool {
    tl := v.toplevel;
    if tl.parent return true;
    st := *tl.current;
    if st.min_width > 0 && st.min_width == st.max_width && st.min_height > 0 && st.min_height == st.max_height return true;
    return false;
}

on_view_commit :: (v: *View, data: *void) {
    base := v.toplevel.base;
    if base.initial_commit {
        // Decide placement now so the very first configure has the final size (no resize flash).
        wlr_xdg_toplevel_set_wm_capabilities(v.toplevel, 4 /* FULLSCREEN */);
        wlr_xdg_toplevel_set_tiled(v.toplevel, 15);
        if v.decoration decoration_apply(v.decoration);
        view_insert(v);
        return;
    }
    // Floating dialogs (file choosers, portals, …) size themselves: follow their geometry and keep them centred.
    if v.win && v.win.floating && v.client_sized && !v.win.fullscreen && base.geometry.width > 0 && base.geometry.height > 0 {
        inset := frame_inset();
        fb := *v.win.float_box;
        nw := base.geometry.width + 2 * inset;
        nh := base.geometry.height + 2 * inset;
        out := ws_output(v.win.ws);
        if out && (abs(nw - fb.w) > 0.5 || abs(nh - fb.h) > 0.5) {
            if !v.user_placed { fb.x = (out.usable.w - nw) / 2; fb.y = (out.usable.h - nh) / 2; }
            fb.w, fb.h = nw, nh;
            v.cur_w, v.cur_h = base.geometry.width, base.geometry.height;
            arrange_output(out);
        }
    }
    // Enforce clip in case the client ignores our size.
    if v.win && v.mapped {
        clip := wlr_box.{base.geometry.x, base.geometry.y, v.cur_w, v.cur_h};
        if v.win.fullscreen || v.win.floating clip = .{base.geometry.x, base.geometry.y, base.geometry.width, base.geometry.height};
        if clip.width > 0 && clip.height > 0 wlr_scene_subsurface_tree_set_clip(*v.surface_tree.node, *clip);
    }
}

// Insert into the model on the focused output's current page.
view_insert :: (v: *View) {
    if v.win return;
    out := focused_output();
    if !out return;
    ws := model_ws(*server.model, out.ws_id);
    p := current_page(ws);
    // launched from lavender (exec / app search)? → open where it was launched, not where the user is now
    lws, lpage := launch_target(wl_resource_get_client(v.toplevel.resource));
    if lws > 0 && lws <= server.model.workspaces.count {
        ws = model_ws(*server.model, lws);
        p = ws_page(ws, min(lpage, ws.pages.count));
        st := ws_state(ws);
        if st.output out = st.output;
    }
    w := model_new_win(*server.model);
    w.user = v;
    w.floating = view_wants_float(v);
    v.win = w;
    target := ifx server.focused && server.focused.win && server.focused.win.page == p then server.focused.win else page_last_focused(ws, p);
    area := Rect.{0, 0, out.usable.w, out.usable.h};
    if w.floating {
        st := *v.toplevel.current;
        fw := cast(float) max(st.min_width, 400);
        fh := cast(float) max(st.min_height, 300);
        if v.toplevel.base.geometry.width > 0 { fw = xx v.toplevel.base.geometry.width; fh = xx v.toplevel.base.geometry.height; }
        fw += 2 * frame_inset(); fh += 2 * frame_inset();
        w.float_box = .{(area.w - fw) / 2, (area.h - fh) / 2, fw, fh};
        v.client_sized = true;   // the first configure is 0×0 (client's choice); on_view_commit adopts the real size
    }
    win_attach(w, ws, p, target, area, server.model.cfg);
    wlr_scene_node_reparent(*v.tree.node, ifx w.floating then ws_state(ws).floating else ws_state(ws).tiled);
    arrange_output(out);
}

on_view_map :: (v: *View, data: *void) {
    v.mapped = true;
    if !v.win view_insert(v);
    if !v.win return;
    wlr_scene_node_set_enabled(*v.tree.node, true);
    now := now_ms();
    if server.config.animations {
        v.open = .{from = 0, to = 0};
        tween_start(*v.open, 1, now, DUR_OPEN * server.slowmo, EASE_OUT);
    } else {
        tween_set(*v.open, 1);
    }
    // jump position (no glide from 0,0) on first map
    tween_set(*v.pos_x, v.target_x);
    tween_set(*v.pos_y, v.target_y);
    out := ws_output(v.win.ws);
    if out arrange_output(out);
    // focus only what the user can see: a launch placed on another page/workspace must not take the keyboard
    if out && out.ws_id == v.win.ws.id && v.win.page == current_page(v.win.ws) focus_view(v);
    else if v.win.ws ws_touch_focus(v.win.ws, v.win);   // it becomes that page's focus when you get there
    schedule_all_frames();
    ipc_broadcast_state();
}

on_view_unmap :: (v: *View, data: *void) {
    v.mapped = false;
    if server.grab_view == v { server.grab_mode = .NONE; server.grab_view = null; }
    was_focused := server.focused == v;
    ws: *Workspace;
    if v.win {
        ws = v.win.ws;
        if v.in_fs_layer { v.in_fs_layer = false; }
        win_detach(v.win);
        free(v.win);
        v.win = null;
    }
    wlr_scene_node_set_enabled(*v.tree.node, false);
    // park the tree outside any workspace tree: an empty workspace may be pruned (and its tree destroyed)
    wlr_scene_node_reparent(*v.tree.node, server.layers[Layer_Index.WORKSPACES]);
    if was_focused {
        server.focused = null;
        refocus(ws);
    }
    arrange_all();
    ipc_broadcast_state();
}

on_view_destroy :: (v: *View, data: *void) {
    if v.decoration { v.decoration.view = null; v.decoration = null; }
    v.toplevel.base.data = null;
    if v.win { win_detach(v.win); free(v.win); v.win = null; arrange_all(); }
    if server.focused == v server.focused = null;
    if server.grab_view == v { server.grab_mode = .NONE; server.grab_view = null; }
    unlisten_all(*v.listeners);
    wlr_scene_node_destroy(*v.tree.node);
    for server.views if it == v { remove it; }
    free(v);
    ipc_broadcast_state();
}

ws_output :: (ws: *Workspace) -> *Output {
    if !ws return null;
    st := ws_state(ws);
    if !st.output && server.outputs.count st.output = server.outputs[0];
    return st.output;
}

// After the model computed v.win.box: send size, set targets, update borders.
view_update_geometry :: (v: *View, out: *Output, now: float64) {
    w := v.win;
    if !w || !w.page return;
    ws := w.ws;
    pi := page_index(ws, w.page);
    bs := frame_inset();
    box := w.box;
    if w.fullscreen {
        box = .{-out.usable.x, -out.usable.y, xx out.w, xx out.h};
        bs = 0;
    }
    tx := cast(float) (pi * out.w) + out.usable.x + box.x;
    ty := out.usable.y + box.y;

    // glide only where someone can see it: a window sent to a hidden workspace jumps (nothing ticks hidden workspaces,
    // so a tween there would stay "active" forever)
    visible := out.ws_id == ws.id;
    if v.mapped && visible && server.config.animations && (abs(tx - v.target_x) > 0.5 || abs(ty - v.target_y) > 0.5) && v.open.to == 1 {
        tween_start(*v.pos_x, tx, now, DUR_REFLOW * server.slowmo, EASE_OUT);
        tween_start(*v.pos_y, ty, now, DUR_REFLOW * server.slowmo, EASE_OUT);
    } else if !v.pos_x.active || !visible {
        tween_set(*v.pos_x, tx);
        tween_set(*v.pos_y, ty);
    } else {
        v.pos_x.to = tx; v.pos_y.to = ty;
    }
    v.target_x, v.target_y = tx, ty;

    cw := cast(s32) max(1.0, box.w - 2 * bs);
    ch := cast(s32) max(1.0, box.h - 2 * bs);
    if w.floating && v.client_sized && !w.fullscreen {
        // don't dictate a size: 0×0 lets the dialog pick (its geometry is adopted in on_view_commit)
        if v.cur_w == 0 { wlr_xdg_toplevel_set_size(v.toplevel, 0, 0); v.cur_w, v.cur_h = -1, -1; }
        if v.cur_w > 0 { cw, ch = v.cur_w, v.cur_h; }
    } else if cw != v.cur_w || ch != v.cur_h {
        v.cur_w, v.cur_h = cw, ch;
        wlr_xdg_toplevel_set_size(v.toplevel, cw, ch);
    }
    if v.toplevel.base.initialized {
        clip := wlr_box.{v.toplevel.base.geometry.x, v.toplevel.base.geometry.y, cw, ch};
        wlr_scene_subsurface_tree_set_clip(*v.surface_tree.node, *clip);
    }
    // rounded bezel around the client (deco.jai)
    ibw := cast(s32) bs;
    frame_layout(*v.frame, cast(s32) box.w, cast(s32) box.h, !w.fullscreen);
    wlr_scene_node_set_position(*v.surface_tree.node, ibw, ibw);
    wlr_scene_node_set_position(*v.popup_tree.node, ibw, ibw);
    view_update_border_color(v);

    // fullscreen windows live above the top layer
    st := ws_state(ws);
    want_parent := ifx w.fullscreen then server.layers[Layer_Index.FULLSCREEN] else ifx w.floating then st.floating else st.tiled;
    if v.tree.node.parent != want_parent {
        wlr_scene_node_reparent(*v.tree.node, want_parent);
        v.in_fs_layer = w.fullscreen;
    }
}

view_update_border_color :: (v: *View) {
    frame_set_focus(*v.frame, v == server.focused, v.opacity);
}

view_anim_tick :: (v: *View, now: float64) -> bool {
    active := false;
    if v.pos_x.active || v.pos_y.active active = true;
    if v.open.active {
        active = true;
        t := tween_value(*v.open, now);
        view_set_opacity(v, t);
    } else if v.opacity != 1 {
        view_set_opacity(v, 1);
    }
    return active;
}

view_set_opacity :: (v: *View, o: float) {
    v.opacity = o;
    set_op :: (buffer: *wlr_scene_buffer, sx: s32, sy: s32, user: *void) #c_call {
        wlr_scene_buffer_set_opacity(buffer, (cast(*float) user).*);
    }
    op := o;
    wlr_scene_node_for_each_buffer(*v.surface_tree.node, set_op, *op);
    view_update_border_color(v);   // the frame fades with the window
}

view_apply_position :: (v: *View, out: *Output, st: *Ws_State, row: float) {
    now := now_ms();
    x := tween_value(*v.pos_x, now);
    y := tween_value(*v.pos_y, now);
    // window open: slide up 8px while fading in
    if v.open.active { t := tween_value(*v.open, now); y += (1 - t) * 8; }
    // On-screen test in output-local coordinates: views entirely outside their output are disabled so pages and
    // workspace rows never bleed onto a neighbouring monitor (partial overlap only happens mid-animation).
    sx := x - st.scroll.value;
    sy := y + row;
    w := ifx v.win then v.win.box.w else 0.0;
    h := ifx v.win then v.win.box.h else 0.0;
    if v.win && v.win.fullscreen { w, h = xx out.w, xx out.h; }
    onscreen := sx + w > 0.5 && sx < out.w - 0.5 && sy + h > 0.5 && sy < out.h - 0.5;
    if v.in_fs_layer {
        // absolute coordinates (fs layer is not inside the workspace tree)
        wlr_scene_node_set_position(*v.tree.node, out.lx + cast(s32) round(sx), out.ly + cast(s32) round(sy));
    } else {
        wlr_scene_node_set_position(*v.tree.node, cast(s32) round(x), cast(s32) round(y));
    }
    wlr_scene_node_set_enabled(*v.tree.node, v.mapped && onscreen);
}

// ---------------------------------------------------------------- focus

focus_view :: (v: *View) {
    if !v || !v.mapped return;
    if server.focused_layer && server.focused_layer.exclusive return;   // exclusive layer (e.g. launcher) keeps focus
    prev := server.focused;
    if prev != v {
        if prev && prev.mapped {
            wlr_xdg_toplevel_set_activated(prev.toplevel, false);
            server.focused = null;
            view_update_border_color(prev);
        }
        server.focused = v;
        wlr_xdg_toplevel_set_activated(v.toplevel, true);
        view_update_border_color(v);
    }
    server.focused_layer = null;
    if v.win && v.win.floating wlr_scene_node_raise_to_top(*v.tree.node);
    if v.win && v.win.ws ws_touch_focus(v.win.ws, v.win);
    keyboard_enter(v.toplevel.base.surface);
    if prev != v ipc_broadcast_state();
}

// Focus the most recently used window on the visible page of the given workspace's output.
refocus :: (ws: *Workspace) {
    out: *Output;
    if ws out = ws_output(ws);
    if !out out = focused_output();
    if !out return;
    vis := model_ws(*server.model, out.ws_id);
    w := page_last_focused(vis, current_page(vis));
    if w && w.user focus_view(cast(*View) w.user);
    else {
        if server.focused { wlr_xdg_toplevel_set_activated(server.focused.toplevel, false); view_update_border_color(server.focused); }
        server.focused = null;
        if !server.focused_layer wlr_seat_keyboard_clear_focus(server.seat);
        ipc_broadcast_state();
    }
}

// Make a view visible: switch its output to its workspace and scroll to its page.
reveal_view :: (v: *View) {
    if !v.win return;
    ws := v.win.ws;
    out := ws_output(ws);
    if !out return;
    pi := page_index(ws, v.win.page);
    goto_workspace(out, ws.id, animate = true);
    goto_page(out, ws, pi, animate = true);
}

// ---------------------------------------------------------------- popups

on_new_popup :: (s: *Server, data: *void) {
    xp := cast(*wlr_xdg_popup) data;
    parent_tree: *wlr_scene_tree;
    if xp.parent {
        pxs := wlr_xdg_surface_try_from_wlr_surface(xp.parent);
        if pxs && pxs.data {
            o := cast(*Owner) pxs.data;
            if o.kind == .VIEW parent_tree = (cast(*View) o).popup_tree;
            else if o.kind == .POPUP parent_tree = (cast(*Popup) o).tree;
        } else {
            ls := wlr_layer_surface_v1_try_from_wlr_surface(xp.parent);
            if ls && ls.data parent_tree = (cast(*Layer_Surface) ls.data).popup_tree;
        }
    }
    if !parent_tree return;   // layer-shell popups get their parent later → handled in layer new_popup
    create_popup(xp, parent_tree);
}

create_popup :: (xp: *wlr_xdg_popup, parent_tree: *wlr_scene_tree) {
    if xp.base.data return;
    p := New(Popup);
    p.kind = .POPUP;
    p.popup = xp;
    p.tree = wlr_scene_xdg_surface_create(parent_tree, xp.base);
    p.tree.node.data = p;
    xp.base.data = p;
    listen(*xp.base.surface.events.commit, p, (p: *Popup, _: *void) {
        if p.popup.base.initial_commit {
            popup_unconstrain(p);
            wlr_xdg_surface_schedule_configure(p.popup.base);
        }
    }, *p.listeners);
    listen(*xp.events.reposition, p, (p: *Popup, _: *void) { popup_unconstrain(p); }, *p.listeners);
    listen(*xp.events.destroy, p, (p: *Popup, _: *void) {
        unlisten_all(*p.listeners);
        free(p);
    }, *p.listeners);
}

// Keep popups on the output of their parent.
popup_unconstrain :: (p: *Popup) {
    // find root surface coords in layout space
    lx, ly: s32;
    parent_node := p.tree.node.parent;
    if !parent_node return;
    wlr_scene_node_coords(*parent_node.node, *lx, *ly);
    out := output_at_cursor();
    if !out return;
    box := wlr_box.{out.lx - lx, out.ly - ly, out.w, out.h};
    wlr_xdg_popup_unconstrain_from_box(p.popup, *box);
}
