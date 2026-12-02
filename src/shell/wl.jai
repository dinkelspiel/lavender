// Wayland client plumbing for lavender-shell: globals, seat input, surfaces (layer surface + xdg popups).

Surface_Kind :: enum u8 { BAR; POPOVER; TOOLTIP; }

Surface :: struct {
    kind:          Surface_Kind;
    wl:            *wl_surface;
    layer:         *zwlr_layer_surface_v1;
    lock_surf:     *ext_session_lock_surface_v1;
    xdg:           *xdg_surface;
    popup:         *xdg_popup;
    target:        *Target;
    ui:            Ui;
    width, height: s32;          // logical
    popup_x, popup_y: s32;       // popup position relative to its parent (xdg_popup.configure)
    scale:         s32 = 1;
    configured:    bool;
    dirty:         bool = true;
    frame_pending: bool;
    frame_cb:      *wl_callback;
    retry_at:      float64;      // after a failed present, don't retry before this
    redraw_at:     float64;      // the UI asked for a redraw at this time (caret blink, …)
    closing:       bool;
    reap:          bool;         // owner asked for destruction after its exit motion
    owner:         *void;        // e.g. the Output_Info of a desktop dashboard
    cursor_shape:  u32;          // fixed cursor while over this surface (WP_CURSOR_SHAPE_*), 0 = default / pointer on clickables
    build:         (s: *Surface);
    // global transform for open/close motion
    opacity:       float = 1;
    zoom:          float = 1;
    origin_x, origin_y: float;
    clear:         [4] float;
}

Output_Info :: struct {
    global_name: u32;           // registry name (for global_remove)
    wl:    *wl_output;
    name:  string;
    scale: s32 = 1;
    desktop: *Surface;          // empty-workspace dashboard (bento), created on demand
    wall:    Wall_State;        // wallpaper surface + image (wallpaper.jai)
}

output_by_name :: (name: string) -> *Output_Info {
    for wl.outputs if it.name == name return it;
    return null;
}

Wl :: struct {
    display:    *wl_display;
    registry:   *wl_registry;
    compositor: *wl_compositor;
    layer_shell:*zwlr_layer_shell_v1;
    wm_base:    *xdg_wm_base;
    seat:       *wl_seat;
    pointer:    *wl_pointer;
    keyboard:   *wl_keyboard;
    cursor_shape_mgr: *wp_cursor_shape_manager_v1;
    cursor_shape_dev: *wp_cursor_shape_device_v1;
    output_scale: s32 = 1;
    shm:        *wl_shm;
    screencopy: *zwlr_screencopy_manager_v1;
    session_lock_mgr: *ext_session_lock_manager_v1;
    outputs:    [..] *Output_Info;

    surfaces:   [..] *Surface;
    pointer_surface: *Surface;
    pointer_serial: u32;
    last_button_serial: u32;
    keyboard_surface: *Surface;
    cursor_shape: u32;          // shape last sent to the compositor

    xkb_ctx:    *xkb_context;
    keymap:     *xkb_keymap;
    kstate:     *xkb_state;
    last_mods:  u32;            // MOD_* bits held for the last key (Settings → Shortcuts records combos)
    last_key:   string;         // its unshifted keysym name, lower-case ("t", "return", "1") — as the compositor matches it
    repeat_rate: s32 = 25;
    repeat_delay: s32 = 600;
    repeat_key: u32;
    repeat_next: float64;
}

wl: Wl;

// Connecting doesn't block; the first roundtrip does (it waits for the compositor's event loop). Startup order:
// wl_connect() → lilac_init() (Vulkan, slow) → wl_init() (roundtrips), so our init overlaps the compositor's.
wl_connect :: () -> bool {
    wl.display = wl_display_connect(null);
    if !wl.display { log_err("cannot connect to wayland display"); return false; }
    return true;
}

wl_init :: () -> bool {
    wl.registry = wl_display_get_registry(wl.display);
    wl_registry_add_listener(wl.registry, *registry_listener, null);
    wl_display_roundtrip(wl.display);
    if !wl.compositor || !wl.layer_shell || !wl.wm_base {
        log_err("compositor lacks wl_compositor / zwlr_layer_shell_v1 / xdg_wm_base");
        return false;
    }
    xdg_wm_base_add_listener(wl.wm_base, *wm_base_listener, null);
    wl.xkb_ctx = xkb_context_new(0);
    wl_display_roundtrip(wl.display);
    return true;
}

surface_new :: (kind: Surface_Kind, build: (*Surface)) -> *Surface {
    s := New(Surface);
    s.kind = kind;
    s.build = build;
    s.wl = wl_compositor_create_surface(wl.compositor);
    wl_surface_add_listener(s.wl, *surface_listener, s);
    s.scale = wl.output_scale;
    ui_init(*s.ui);
    array_add(*wl.surfaces, s);
    return s;
}

surface_destroy :: (s: *Surface) {
    if wl.pointer_surface == s wl.pointer_surface = null;
    if wl.keyboard_surface == s wl.keyboard_surface = null;
    if s.frame_cb wl_callback_destroy(s.frame_cb);   // no `done` will reach a freed Surface
    if s.target target_destroy(s.target);
    if s.popup xdg_popup_destroy(s.popup);
    if s.lock_surf ext_session_lock_surface_v1_destroy(s.lock_surf);
    if s.xdg xdg_surface_destroy(s.xdg);
    if s.layer zwlr_layer_surface_v1_destroy(s.layer);
    wl_surface_destroy(s.wl);
    for wl.surfaces if it == s { remove it; }
    // ui memory: Clay arena and tables
    free(s.ui.clay_mem);
    deinit(*s.ui.anims);
    array_free(s.ui.instances);
    array_free(s.ui.keys);
    free(s);
}

surface_mark_dirty :: (s: *Surface) { if s s.dirty = true; }
all_dirty :: () { for wl.surfaces it.dirty = true; }

// Builds UI and renders if dirty and not waiting for a frame callback.
surface_render :: (s: *Surface) {
    if !s.configured || !s.dirty || s.frame_pending return;
    if s.width <= 0 || s.height <= 0 return;
    now := now_ms();
    if now < s.retry_at return;
    s.dirty = false;
    s.ui.width = xx s.width;
    s.ui.height = xx s.height;
    s.ui.scale = xx s.scale;
    ui_begin(*s.ui, now);
    s.build(s);
    instances := ui_end(*s.ui);
    if !s.target s.target = target_create(wl.display, s.wl);
    if !s.target return;
    // frame callback paces the next redraw; requested before present (present commits the surface)
    cb := wl_surface_frame(s.wl);
    wl_callback_add_listener(cb, *frame_listener, s);
    s.frame_cb = cb;
    s.frame_pending = true;
    wl_surface_set_buffer_scale(s.wl, s.scale);
    pc: Push_Constants;
    pc.viewport = .[xx s.width, xx s.height];
    pc.scale = xx s.scale;
    pc.opacity = s.opacity;
    pc.origin = .[s.origin_x, s.origin_y];
    pc.zoom = s.zoom;
    if !target_draw(s.target, xx (s.width * s.scale), xx (s.height * s.scale), instances, pc, s.clear) {
        // nothing was presented → no commit → the frame callback would never fire. Drop it and retry shortly.
        wl_callback_destroy(cb);
        s.frame_cb = null;
        s.frame_pending = false;
        s.dirty = true;
        s.retry_at = now + 50;
    }
    if ui_needs_frame(*s.ui) s.dirty = true;
    s.redraw_at = s.ui.redraw_at;
    // pointer cursor feedback for clickable elements
    if wl.pointer_surface == s set_cursor(s.ui.cursor_pointer);
}

set_cursor :: (pointer_shape: bool) {
    shape := ifx pointer_shape then WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_POINTER else WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT;
    if wl.pointer_surface && wl.pointer_surface.cursor_shape shape = wl.pointer_surface.cursor_shape;
    if !wl.cursor_shape_dev || wl.cursor_shape == shape return;
    wl.cursor_shape = shape;
    wp_cursor_shape_device_v1_set_shape(wl.cursor_shape_dev, wl.pointer_serial, shape);
}

// ---------------------------------------------------------------- layer surface (sidebar)

make_layer_surface :: (s: *Surface, ns: string, width: u32, anchor: u32, exclusive: s32, kb: u32,
                       layer := ZWLR_LAYER_SHELL_V1_LAYER_TOP, output: *wl_output = null, height: u32 = 0) {
    s.layer = zwlr_layer_shell_v1_get_layer_surface(wl.layer_shell, s.wl, output, layer, temp_c_string(ns));
    zwlr_layer_surface_v1_add_listener(s.layer, *layer_listener, s);
    zwlr_layer_surface_v1_set_size(s.layer, width, height);
    zwlr_layer_surface_v1_set_anchor(s.layer, anchor);
    zwlr_layer_surface_v1_set_exclusive_zone(s.layer, exclusive);
    zwlr_layer_surface_v1_set_keyboard_interactivity(s.layer, kb);
    wl_surface_commit(s.wl);
}

// ---------------------------------------------------------------- popups (anchored to the sidebar)

// Anchor rect is in parent (sidebar) surface coordinates. The popup is placed to the right of it.
make_popup :: (s: *Surface, parent: *Surface, ax: s32, ay: s32, aw: s32, ah: s32, w: s32, h: s32, grab: bool, offset_x: s32 = 8) {
    pos := xdg_wm_base_create_positioner(wl.wm_base);
    xdg_positioner_set_size(pos, w, h);
    xdg_positioner_set_anchor_rect(pos, ax, ay, max(aw, 1), max(ah, 1));
    xdg_positioner_set_anchor(pos, XDG_POSITIONER_ANCHOR_RIGHT);
    xdg_positioner_set_gravity(pos, XDG_POSITIONER_GRAVITY_RIGHT);
    xdg_positioner_set_offset(pos, offset_x, 0);
    xdg_positioner_set_constraint_adjustment(pos, XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_Y | XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_RESIZE_Y);
    s.xdg = xdg_wm_base_get_xdg_surface(wl.wm_base, s.wl);
    xdg_surface_add_listener(s.xdg, *xdg_surf_listener, s);
    s.popup = xdg_surface_get_popup(s.xdg, null, pos);
    xdg_popup_add_listener(s.popup, *popup_listener, s);
    zwlr_layer_surface_v1_get_popup(parent.layer, s.popup);
    if grab && wl.seat xdg_popup_grab(s.popup, wl.seat, wl.last_button_serial);
    xdg_positioner_destroy(pos);
    s.width, s.height = w, h;
    wl_surface_commit(s.wl);
}

popup_reposition :: (s: *Surface, ax: s32, ay: s32, aw: s32, ah: s32, w: s32, h: s32, offset_x: s32 = 8) {
    if !s.popup || xdg_popup_get_version(s.popup) < 3 return;
    pos := xdg_wm_base_create_positioner(wl.wm_base);
    xdg_positioner_set_size(pos, w, h);
    xdg_positioner_set_anchor_rect(pos, ax, ay, max(aw, 1), max(ah, 1));
    xdg_positioner_set_anchor(pos, XDG_POSITIONER_ANCHOR_RIGHT);
    xdg_positioner_set_gravity(pos, XDG_POSITIONER_GRAVITY_RIGHT);
    xdg_positioner_set_offset(pos, offset_x, 0);
    xdg_positioner_set_constraint_adjustment(pos, XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_Y | XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_RESIZE_Y);
    popup_token += 1;
    xdg_popup_reposition(s.popup, pos, popup_token);
    xdg_positioner_destroy(pos);
}
popup_token: u32;

set_input_region :: (s: *Surface, x: s32, y: s32, w: s32, h: s32) {
    r := wl_compositor_create_region(wl.compositor);
    wl_region_add(r, x, y, w, h);
    wl_surface_set_input_region(s.wl, r);
    wl_region_destroy(r);
}

// Called by popover logic when the compositor dismisses a popup (outside click).
on_popup_done: (s: *Surface);

// ---------------------------------------------------------------- listeners

#scope_file

nop :: () #c_call {}

registry_listener := wl_registry_listener.{
    global = (data: *void, reg: *wl_registry, name: u32, iface: *u8, version: u32) #c_call {
        push_context shell_ctx {
            i := to_string(iface);
            if i == {
                case "wl_compositor";
                    wl.compositor = wl_registry_bind(reg, name, *wl_compositor_interface, min(version, 6));
                case "zwlr_layer_shell_v1";
                    wl.layer_shell = wl_registry_bind(reg, name, *zwlr_layer_shell_v1_interface, min(version, 4));
                case "xdg_wm_base";
                    wl.wm_base = wl_registry_bind(reg, name, *xdg_wm_base_interface, min(version, 5));
                case "wl_seat";
                    wl.seat = wl_registry_bind(reg, name, *wl_seat_interface, min(version, 7));
                    wl_seat_add_listener(wl.seat, *seat_listener, null);
                case "wp_cursor_shape_manager_v1";
                    wl.cursor_shape_mgr = wl_registry_bind(reg, name, *wp_cursor_shape_manager_v1_interface, 1);
                case "wl_output";
                    o := cast(*wl_output) wl_registry_bind(reg, name, *wl_output_interface, min(version, 4));
                    info := New(Output_Info);
                    info.wl = o;
                    info.global_name = name;
                    array_add(*wl.outputs, info);
                    wl_output_add_listener(o, *output_listener, info);
                    lock_output_added(info);
                case "wl_shm";
                    wl.shm = wl_registry_bind(reg, name, *wl_shm_interface, 1);
                case "ext_session_lock_manager_v1";
                    wl.session_lock_mgr = wl_registry_bind(reg, name, *ext_session_lock_manager_v1_interface, 1);
                case "zwlr_screencopy_manager_v1";
                    wl.screencopy = wl_registry_bind(reg, name, *zwlr_screencopy_manager_v1_interface, min(version, 3));
            }
        }
    },
    global_remove = (data: *void, reg: *wl_registry, name: u32) #c_call {
        push_context shell_ctx {
            for o: wl.outputs if o.global_name == name {
                lock_output_removed(o);
                if o.desktop { surface_destroy(o.desktop); o.desktop = null; }
                wallpaper_destroy(o);
                if settings.output == o settings.output = null;
                if overview.output == o overview.output = null;
                if shot.output == o shot_output_removed();
                wl_output_destroy(o.wl);
                free(o.name);
                free(o);
                remove o;
                break;
            }
        }
    },
};

output_listener := wl_output_listener.{
    geometry = (data: *void, o: *wl_output, x: s32, y: s32, pw: s32, ph: s32, sub: s32, make: *u8, model: *u8, tr: s32) #c_call {},
    mode = (data: *void, o: *wl_output, flags: u32, w: s32, h: s32, refresh: s32) #c_call {},
    done = (data: *void, o: *wl_output) #c_call {},
    scale = (data: *void, o: *wl_output, factor: s32) #c_call {
        if factor > wl.output_scale wl.output_scale = factor;
        (cast(*Output_Info) data).scale = factor;
    },
    name = (data: *void, o: *wl_output, name: *u8) #c_call {
        push_context shell_ctx { (cast(*Output_Info) data).name = copy_string(to_string(name)); }
    },
    description = (data: *void, o: *wl_output, d: *u8) #c_call {},
};

wm_base_listener := xdg_wm_base_listener.{
    ping = (data: *void, b: *xdg_wm_base, serial: u32) #c_call { push_context shell_ctx { xdg_wm_base_pong(b, serial); } },
};

surface_listener := wl_surface_listener.{
    enter = (data: *void, s: *wl_surface, o: *wl_output) #c_call {},
    leave = (data: *void, s: *wl_surface, o: *wl_output) #c_call {},
    preferred_buffer_scale = (data: *void, s: *wl_surface, factor: s32) #c_call {
        push_context shell_ctx {
            sf := cast(*Surface) data;
            if sf.scale != factor { sf.scale = factor; sf.dirty = true; }
        }
    },
    preferred_buffer_transform = (data: *void, s: *wl_surface, t: u32) #c_call {},
};

layer_listener := zwlr_layer_surface_v1_listener.{
    configure = (data: *void, l: *zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            zwlr_layer_surface_v1_ack_configure(l, serial);
            if w > 0 s.width = xx w;
            if h > 0 s.height = xx h;
            s.configured = true;
            s.dirty = true;
        }
    },
    closed = (data: *void, l: *zwlr_layer_surface_v1) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            if s == bar_surface { log_warn("sidebar closed by compositor"); shell_quit = true; }
            else s.reap = true;   // dashboards/overview: just drop the surface
        }
    },
};

xdg_surf_listener := xdg_surface_listener.{
    configure = (data: *void, x: *xdg_surface, serial: u32) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            xdg_surface_ack_configure(x, serial);
            s.configured = true;
            s.dirty = true;
        }
    },
};

popup_listener := xdg_popup_listener.{
    configure = (data: *void, p: *xdg_popup, x: s32, y: s32, w: s32, h: s32) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            if w > 0 s.width = w;
            if h > 0 s.height = h;
            s.popup_x, s.popup_y = x, y;
            s.dirty = true;
        }
    },
    popup_done = (data: *void, p: *xdg_popup) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            if on_popup_done on_popup_done(s);
        }
    },
    repositioned = (data: *void, p: *xdg_popup, token: u32) #c_call {},
};

frame_listener := wl_callback_listener.{
    done = (data: *void, cb: *wl_callback, t: u32) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            wl_callback_destroy(cb);
            s.frame_cb = null;
            s.frame_pending = false;
        }
    },
};

seat_listener := wl_seat_listener.{
    capabilities = (data: *void, seat: *wl_seat, caps: u32) #c_call {
        push_context shell_ctx {
            if (caps & WL_SEAT_CAPABILITY_POINTER) && !wl.pointer {
                wl.pointer = wl_seat_get_pointer(seat);
                wl_pointer_add_listener(wl.pointer, *pointer_listener, null);
                if wl.cursor_shape_mgr wl.cursor_shape_dev = wp_cursor_shape_manager_v1_get_pointer(wl.cursor_shape_mgr, wl.pointer);
            }
            if (caps & WL_SEAT_CAPABILITY_KEYBOARD) && !wl.keyboard {
                wl.keyboard = wl_seat_get_keyboard(seat);
                wl_keyboard_add_listener(wl.keyboard, *keyboard_listener, null);
            }
        }
    },
    name = (data: *void, seat: *wl_seat, name: *u8) #c_call {},
};

find_surface :: (ws: *wl_surface) -> *Surface {
    for wl.surfaces if it.wl == ws return it;
    return null;
}

pointer_listener := wl_pointer_listener.{
    enter = (data: *void, p: *wl_pointer, serial: u32, surf: *wl_surface, x: s32, y: s32) #c_call {
        push_context shell_ctx {
            wl.pointer_serial = serial;
            s := find_surface(surf);
            wl.pointer_surface = s;
            wl.cursor_shape = 0;   // force a set_shape
            set_cursor(false);
            if s { s.ui.mx = wl_fixed_to_float(x); s.ui.my = wl_fixed_to_float(y); s.ui.inside = true; s.dirty = true; }
            on_pointer_change(s);
        }
    },
    leave = (data: *void, p: *wl_pointer, serial: u32, surf: *wl_surface) #c_call {
        push_context shell_ctx {
            s := find_surface(surf);
            if s { s.ui.inside = false; s.ui.mx, s.ui.my = -1, -1; s.ui.down = false; s.dirty = true; }
            if wl.pointer_surface == s wl.pointer_surface = null;
            on_pointer_change(null);
        }
    },
    motion = (data: *void, p: *wl_pointer, t: u32, x: s32, y: s32) #c_call {
        push_context shell_ctx {
            s := wl.pointer_surface;
            if !s return;
            s.ui.mx = wl_fixed_to_float(x);
            s.ui.my = wl_fixed_to_float(y);
            s.dirty = true;
            if s == shot.surface shot_pointer_motion(s.ui.mx, s.ui.my);
            on_pointer_change(s);
        }
    },
    button = (data: *void, p: *wl_pointer, serial: u32, t: u32, button: u32, state: u32) #c_call {
        push_context shell_ctx {
            if state == WL_POINTER_BUTTON_STATE_PRESSED wl.last_button_serial = serial;
            s := wl.pointer_surface;
            if s && s == shot.surface { shot_pointer_button(button, state == WL_POINTER_BUTTON_STATE_PRESSED); return; }
            if !s || button != 0x110 return;
            if state == WL_POINTER_BUTTON_STATE_PRESSED { s.ui.down = true; s.ui.pressed = true; }
            else { s.ui.down = false; s.ui.released = true; }
            s.dirty = true;
        }
    },
    axis = (data: *void, p: *wl_pointer, t: u32, axis: u32, value: s32) #c_call {
        push_context shell_ctx {
            s := wl.pointer_surface;
            if !s || axis != 0 return;
            s.ui.scroll_y -= wl_fixed_to_float(value);
            s.dirty = true;
        }
    },
    frame = (data: *void, p: *wl_pointer) #c_call {},
    axis_source = (data: *void, p: *wl_pointer, src: u32) #c_call {},
    axis_stop = (data: *void, p: *wl_pointer, t: u32, axis: u32) #c_call {},
    axis_discrete = (data: *void, p: *wl_pointer, axis: u32, d: s32) #c_call {},
    axis_value120 = (data: *void, p: *wl_pointer, axis: u32, v: s32) #c_call {},
    axis_relative_direction = (data: *void, p: *wl_pointer, axis: u32, d: u32) #c_call {},
};

keyboard_listener := wl_keyboard_listener.{
    keymap = (data: *void, k: *wl_keyboard, format: u32, fd: s32, size: u32) #c_call {
        push_context shell_ctx {
            defer close(fd);
            if format != 1 return;
            m := mmap(null, size, PROT_READ, MAP_PRIVATE, fd, 0);
            if m == MAP_FAILED return;
            defer munmap(m, size);
            km := xkb_keymap_new_from_string(wl.xkb_ctx, m, 1, 0);
            if !km return;
            if wl.kstate xkb_state_unref(wl.kstate);
            if wl.keymap xkb_keymap_unref(wl.keymap);
            wl.keymap = km;
            wl.kstate = xkb_state_new(km);
        }
    },
    enter = (data: *void, k: *wl_keyboard, serial: u32, surf: *wl_surface, keys: *wl_array) #c_call {
        push_context shell_ctx { wl.keyboard_surface = find_surface(surf); }
    },
    leave = (data: *void, k: *wl_keyboard, serial: u32, surf: *wl_surface) #c_call {
        push_context shell_ctx { wl.keyboard_surface = null; wl.repeat_key = 0; }
    },
    key = (data: *void, k: *wl_keyboard, serial: u32, t: u32, key: u32, state: u32) #c_call {
        push_context shell_ctx {
            if state == 1 {
                deliver_key(key);
                wl.repeat_key = key;
                wl.repeat_next = now_ms() + wl.repeat_delay;
            } else if wl.repeat_key == key {
                wl.repeat_key = 0;
            }
        }
    },
    modifiers = (data: *void, k: *wl_keyboard, serial: u32, dep: u32, lat: u32, lock: u32, group: u32) #c_call {
        push_context shell_ctx {
            if wl.kstate xkb_state_update_mask(wl.kstate, dep, lat, lock, 0, 0, group);
        }
    },
    repeat_info = (data: *void, k: *wl_keyboard, rate: s32, delay: s32) #c_call {
        push_context shell_ctx { wl.repeat_rate = rate; wl.repeat_delay = delay; }
    },
};

#scope_export

deliver_key :: (key: u32) {
    if !wl.kstate return;
    code := key + 8;
    sym := xkb_state_key_get_one_sym(wl.kstate, code);
    // modifiers + level-0 keysym (SUPER+SHIFT+1 is "1", not "exclam"), same convention as the compositor's binds
    m: u32;
    if xkb_state_mod_name_is_active(wl.kstate, "Mod4", XKB_STATE_MODS_EFFECTIVE) > 0    m |= MOD_SUPER;
    if xkb_state_mod_name_is_active(wl.kstate, "Control", XKB_STATE_MODS_EFFECTIVE) > 0 m |= MOD_CTRL;
    if xkb_state_mod_name_is_active(wl.kstate, "Mod1", XKB_STATE_MODS_EFFECTIVE) > 0    m |= MOD_ALT;
    if xkb_state_mod_name_is_active(wl.kstate, "Shift", XKB_STATE_MODS_EFFECTIVE) > 0   m |= MOD_SHIFT;
    wl.last_mods = m;
    syms: *u32;
    sym0 := sym;
    if xkb_keymap_key_get_syms_by_level(wl.keymap, code, xkb_state_key_get_layout(wl.kstate, code), 0, *syms) > 0 sym0 = syms[0];
    nb: [64] u8;
    nn := xkb_keysym_get_name(sym0, nb.data, nb.count);
    wl.last_key = ifx nn > 0 then to_lower_copy(to_string(nb.data, nn),, temp) else "";
    buf: [16] u8;
    n := xkb_state_key_get_utf8(wl.kstate, code, buf.data, buf.count);
    utf := ifx n > 0 then copy_temporary_string(to_string(buf.data, n)) else "";
    on_key_event(sym, utf);
}

// Called from the main loop: emits repeats for held keys.
key_repeat_tick :: () -> next_ms: float64 {
    if !wl.repeat_key || wl.repeat_rate <= 0 return -1;
    now := now_ms();
    if now >= wl.repeat_next {
        // only repeat editing keys (backspace) and printable chars
        deliver_key(wl.repeat_key);
        wl.repeat_next = now + 1000.0 / wl.repeat_rate;
    }
    return wl.repeat_next;
}

// ---------------------------------------------------------------- xkbcommon (subset)
xkb_context :: struct { _o: u8; }
xkb_keymap :: struct { _o: u8; }
xkb_state :: struct { _o: u8; }
libxkb :: #system_library "libxkbcommon";
xkb_context_new :: (flags: s32) -> *xkb_context #foreign libxkb;
xkb_keymap_new_from_string :: (ctx: *xkb_context, s: *void, format: s32, flags: s32) -> *xkb_keymap #foreign libxkb;
xkb_keymap_unref :: (km: *xkb_keymap) #foreign libxkb;
xkb_state_new :: (km: *xkb_keymap) -> *xkb_state #foreign libxkb;
xkb_state_unref :: (s: *xkb_state) #foreign libxkb;
xkb_state_update_mask :: (s: *xkb_state, dep: u32, lat: u32, lock: u32, dl: u32, ll: u32, group: u32) -> s32 #foreign libxkb;
xkb_state_mod_name_is_active :: (s: *xkb_state, name: *u8, type: s32) -> s32 #foreign libxkb;
xkb_state_key_get_layout :: (s: *xkb_state, key: u32) -> u32 #foreign libxkb;
xkb_keymap_key_get_syms_by_level :: (km: *xkb_keymap, key: u32, layout: u32, level: u32, syms: **u32) -> s32 #foreign libxkb;
xkb_keysym_get_name :: (sym: u32, buf: *u8, size: u64) -> s32 #foreign libxkb;
XKB_STATE_MODS_EFFECTIVE :: 8;
xkb_state_key_get_one_sym :: (s: *xkb_state, key: u32) -> u32 #foreign libxkb;
xkb_state_key_get_utf8 :: (s: *xkb_state, key: u32, buf: *u8, size: u64) -> s32 #foreign libxkb;

