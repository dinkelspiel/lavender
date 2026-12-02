// Server state and wlroots setup.

Layer_Index :: enum u8 { BACKGROUND; BOTTOM; WORKSPACES; TOP; FULLSCREEN; OVERLAY; DRAG; LOCK; }

// Every scene tree we create gets node.data pointing to one of these (first field) so hit-testing can tell
// what it found.
Owner_Kind :: enum u8 { NONE; VIEW; LAYER; POPUP; LOCK; }
Owner :: struct { kind: Owner_Kind; }

Grab_Mode :: enum u8 { NONE; MOVE; RESIZE; }

Server :: struct {
    display:        *wl_display;
    loop:           *wl_event_loop;
    backend:        *wlr_backend;
    session:        *wlr_session;
    renderer:       *wlr_renderer;
    allocator:      *wlr_allocator;
    compositor:     *wlr_compositor;
    scene:          *wlr_scene;
    scene_layout:   *wlr_scene_output_layout;
    output_layout:  *wlr_output_layout;
    xdg_shell:      *wlr_xdg_shell;
    layer_shell:    *wlr_layer_shell_v1;
    seat:           *wlr_seat;
    cursor:         *wlr_cursor;
    xcursor_mgr:    *wlr_xcursor_manager;
    gestures:       *wlr_pointer_gestures_v1;
    relative_ptr:   *wlr_relative_pointer_manager_v1;
    cursor_shape:   *wlr_cursor_shape_manager_v1;
    activation:     *wlr_xdg_activation_v1;
    deco_mgr:       *wlr_xdg_decoration_manager_v1;
    output_mgr:     *wlr_output_manager_v1;
    idle_notifier:  *wlr_idle_notifier_v1;
    idle_inhibit:   *wlr_idle_inhibit_manager_v1;
    last_activity:  float64;              // now_ms() of the last input event (idle lock)
    idle_locked:    bool;                 // idle lock already requested since the last input
    binds_off_until: float64;             // Settings → Shortcuts is recording a combo: keys go to the shell (≤ 20 s)
    socket_name:    string;

    layers:         [#run type_info(Layer_Index).values.count] *wlr_scene_tree;

    outputs:        [..] *Output;
    views:          [..] *View;
    keyboards:      [..] *Keyboard;
    layer_surfaces: [..] *Layer_Surface;

    model:          Model;
    config:         Config;

    focused:        *View;
    focused_layer:  *Layer_Surface;     // layer surface with keyboard focus (exclusive or on-demand click)

    grab_mode:      Grab_Mode;
    grab_view:      *View;
    grab_x, grab_y: float64;            // cursor at grab start
    grab_box:       Rect;               // view float box at grab start
    grab_last_x, grab_last_y: float64;

    cursor_image_default: bool;
    pointer_buttons_down: int;
    axis_accum:     [2] float64;

    gesture:        Gesture_State;
    slowmo:         float = 1;
    quit:           bool;

    listeners:      [..] *Listener;
}

server: Server;

server_init :: () -> bool {
    using server;
    // display + loop are created early in main() (the socket exists before we initialise, see startup order)

    startup_mark("backend autocreate…");
    backend = wlr_backend_autocreate(loop, *session);
    if !backend { log_err("failed to create wlr_backend"); return false; }
    startup_mark("backend created");
    renderer = wlr_renderer_autocreate(backend);
    startup_mark("renderer created");
    if !renderer { log_err("failed to create renderer"); return false; }
    wlr_renderer_init_wl_display(renderer, display);
    allocator = wlr_allocator_autocreate(backend, renderer);
    if !allocator { log_err("failed to create allocator"); return false; }

    compositor = wlr_compositor_create(display, 6, renderer);
    wlr_subcompositor_create(display);
    wlr_data_device_manager_create(display);
    wlr_primary_selection_v1_device_manager_create(display);
    wlr_data_control_manager_v1_create(display);

    output_layout = wlr_output_layout_create(display);
    wlr_xdg_output_manager_v1_create(display, output_layout);

    scene = wlr_scene_create();
    scene_layout = wlr_scene_attach_output_layout(scene, output_layout);
    for * layers it.* = wlr_scene_tree_create(*scene.tree);
    wlr_scene_node_set_enabled(*layers[Layer_Index.LOCK].node, false);

    dmabuf := wlr_linux_dmabuf_v1_create_with_renderer(display, 4, renderer);
    if dmabuf wlr_scene_set_linux_dmabuf_v1(scene, dmabuf);

    wlr_screencopy_manager_v1_create(display);
    wlr_export_dmabuf_manager_v1_create(display);
    wlr_viewporter_create(display);
    wlr_presentation_create(display, backend, 2);
    wlr_single_pixel_buffer_manager_v1_create(display);
    wlr_fractional_scale_manager_v1_create(display, 1);
    wlr_gamma_control_manager_v1_create(display);
    wlr_alpha_modifier_v1_create(display);
    idle_inhibit = wlr_idle_inhibit_v1_create(display);
    // xdg-foreign: portal dialogs (GNOME file chooser, …) attach to the app window that opened them (→ they float)
    foreign := wlr_xdg_foreign_registry_create(display);
    wlr_xdg_foreign_v1_create(display, foreign);
    wlr_xdg_foreign_v2_create(display, foreign);
    idle_notifier = wlr_idle_notifier_v1_create(display);
    wlr_pointer_constraints_v1_create(display);
    relative_ptr = wlr_relative_pointer_manager_v1_create(display);
    gestures = wlr_pointer_gestures_v1_create(display);

    sdm := wlr_server_decoration_manager_create(display);
    wlr_server_decoration_manager_set_default_mode(sdm, 2 /* SERVER */);
    deco_mgr = wlr_xdg_decoration_manager_v1_create(display);
    listen(*deco_mgr.events.new_toplevel_decoration, *server, on_new_decoration, *listeners);

    activation = wlr_xdg_activation_v1_create(display);
    listen(*activation.events.request_activate, *server, on_request_activate, *listeners);

    listen(*backend.events.new_output, *server, on_new_output, *listeners);

    // wlr-output-management: lets wlr-randr / kanshi / way-displays read and change outputs
    output_mgr = wlr_output_manager_v1_create(display);
    listen(*output_mgr.events.apply, *server, (s: *Server, d: *void) { output_mgr_apply(cast(*wlr_output_configuration_v1) d, test_only = false); }, *listeners);
    listen(*output_mgr.events.test, *server, (s: *Server, d: *void) { output_mgr_apply(cast(*wlr_output_configuration_v1) d, test_only = true); }, *listeners);
    listen(*output_layout.events.change, *server, on_layout_change, *listeners);

    xdg_shell = wlr_xdg_shell_create(display, 6);
    listen(*xdg_shell.events.new_toplevel, *server, on_new_toplevel, *listeners);
    listen(*xdg_shell.events.new_popup, *server, on_new_popup, *listeners);

    layer_shell = wlr_layer_shell_v1_create(display, 4);
    listen(*layer_shell.events.new_surface, *server, on_new_layer_surface, *listeners);

    input_init();
    lock_init();
    return true;
}

// ---------------------------------------------------------------- helpers

owner_from_node :: (node: *wlr_scene_node) -> *Owner {
    n := node;
    while n {
        if n.data return cast(*Owner) n.data;
        if !n.parent break;
        n = *n.parent.node;
    }
    return null;
}

// What is under layout coords (lx, ly)? Returns the surface + surface-local coords + owner.
surface_at :: (lx: float64, ly: float64) -> *wlr_surface, float64, float64, *Owner {
    sx, sy: float64;
    node := wlr_scene_node_at(*server.scene.tree.node, lx, ly, *sx, *sy);
    if !node || node.type != .WLR_SCENE_NODE_BUFFER return null, 0, 0, null;
    buf := wlr_scene_buffer_from_node(node);
    ss := wlr_scene_surface_try_from_buffer(buf);
    owner := owner_from_node(node);
    // while locked only lock surfaces exist for input
    if is_locked() && (!owner || owner.kind != .LOCK) return null, 0, 0, null;
    if !ss return null, 0, 0, owner;
    return ss.surface, sx, sy, owner;
}

color4 :: (rgba: u32) -> [4] float {
    c: [4] float;
    a := cast(float) (rgba & 0xff) / 255.0;
    // scene rects take premultiplied colors
    c[0] = cast(float) ((rgba >> 24) & 0xff) / 255.0 * a;
    c[1] = cast(float) ((rgba >> 16) & 0xff) / 255.0 * a;
    c[2] = cast(float) ((rgba >> 8) & 0xff) / 255.0 * a;
    c[3] = a;
    return c;
}

schedule_all_frames :: () {
    for server.outputs if it.wlr.enabled wlr_output_schedule_frame(it.wlr);
}

on_new_decoration :: (s: *Server, data: *void) {
    deco := cast(*wlr_xdg_toplevel_decoration_v1) data;
    d := New(Decoration);
    d.deco = deco;
    listen(*deco.events.request_mode, d, (d: *Decoration, _: *void) { decoration_apply(d); }, *d.listeners);
    listen(*deco.events.destroy, d, (d: *Decoration, _: *void) {
        // the View may already be gone (toplevel destroyed first); it clears d.view in that case
        if d.view && d.view.decoration == d d.view.decoration = null;
        unlisten_all(*d.listeners);
        free(d);
    }, *d.listeners);
    v := ifx deco.toplevel && deco.toplevel.base then cast(*View) deco.toplevel.base.data else null;
    if v { v.decoration = d; d.view = v; }
    decoration_apply(d);
}

Decoration :: struct {
    deco: *wlr_xdg_toplevel_decoration_v1;
    view: *View;
    listeners: [..] *Listener;
}

decoration_apply :: (d: *Decoration) {
    tl := d.deco.toplevel;
    if tl && tl.base && tl.base.initialized
        wlr_xdg_toplevel_decoration_v1_set_mode(d.deco, .WLR_XDG_TOPLEVEL_DECORATION_V1_MODE_SERVER_SIDE);
}

on_request_activate :: (s: *Server, data: *void) {
    ev := cast(*wlr_xdg_activation_v1_request_activate_event) data;
    tl := wlr_xdg_toplevel_try_from_wlr_surface(ev.surface);
    if !tl || !tl.base.data return;
    v := cast(*View) tl.base.data;
    if v.mapped && v.win {
        reveal_view(v);
        focus_view(v);
    }
}

// ---------------------------------------------------------------- wlr-output-management

offset_of_member :: ($T: Type, $name: string) -> s64 {
    ti := type_info(T);
    for ti.members if it.name == name return it.offset_in_bytes;
    return -1;
}

output_mgr_update :: () {
    if !server.output_mgr return;
    cfg := wlr_output_configuration_v1_create();
    for server.outputs {
        head := wlr_output_configuration_head_v1_create(cfg, it.wlr);
        box: wlr_box;
        wlr_output_layout_get_box(server.output_layout, it.wlr, *box);
        head.state.enabled = it.wlr.enabled;
        head.state.x, head.state.y = box.x, box.y;
    }
    wlr_output_manager_v1_set_configuration(server.output_mgr, cfg);
}

output_mgr_apply :: (cfg: *wlr_output_configuration_v1, test_only: bool) {
    n: u64;
    states := wlr_output_configuration_v1_build_state(cfg, *n);
    ok := states != null;
    if ok {
        ok = ifx test_only then wlr_backend_test(server.backend, states, n) else wlr_backend_commit(server.backend, states, n);
        for i: 0..cast(s64) n - 1 wlr_output_state_finish(*states[i].base);
        c_free(states);
    }
    if ok && !test_only {
        // positions / enable state into the layout
        off :: #run offset_of_member(wlr_output_configuration_head_v1, "link");
        link := cfg.heads.next;
        while link != *cfg.heads {
            head := cast(*wlr_output_configuration_head_v1) (cast(*u8) link - off);
            o := cast(*Output) head.state.output.data;
            if head.state.enabled {
                wlr_output_layout_add(server.output_layout, head.state.output, head.state.x, head.state.y);
                if o && o.disabled { o.disabled = false; output_update_geometry(o); output_claim_workspace(o); }
            } else {
                wlr_output_layout_remove(server.output_layout, head.state.output);
                if o && !o.disabled { o.disabled = true; output_release_workspaces(o); if server.gesture.out == o server.gesture.active = false; }
            }
            link = link.next;
        }
        for server.outputs output_update_geometry(it);
        arrange_all();
    }
    if ok wlr_output_configuration_v1_send_succeeded(cfg);
    else  wlr_output_configuration_v1_send_failed(cfg);
    wlr_output_configuration_v1_destroy(cfg);
    output_mgr_update();
}

c_free :: (p: *void) #foreign libc_srv "free";
libc_srv :: #system_library "libc";
