// Seat, keyboards, pointer/cursor handling, keybindings, move/resize grabs.

Keyboard :: struct {
    wlr:       *wlr_keyboard;
    device:    *wlr_input_device;
    listeners: [..] *Listener;
}

BTN_LEFT  :u32: 0x110;
MODS_IGNORED :u32: 2 | 16;   // caps lock, num lock
BTN_RIGHT :u32: 0x111;

input_init :: () {
    using server;
    cursor = wlr_cursor_create();
    wlr_cursor_attach_output_layout(cursor, output_layout);
    theme := ifx config.cursor_theme then temp_c_string(config.cursor_theme) else null;
    if config.cursor_theme setenv("XCURSOR_THEME", theme, 1);
    setenv("XCURSOR_SIZE", temp_c_string(tprint("%", config.cursor_size)), 1);
    xcursor_mgr = wlr_xcursor_manager_create(theme, xx config.cursor_size);

    listen(*cursor.events.motion, *server, on_cursor_motion, *listeners);
    listen(*cursor.events.motion_absolute, *server, on_cursor_motion_absolute, *listeners);
    listen(*cursor.events.button, *server, on_cursor_button, *listeners);
    listen(*cursor.events.axis, *server, on_cursor_axis, *listeners);
    listen(*cursor.events.frame, *server, (s: *Server, _: *void) { wlr_seat_pointer_notify_frame(server.seat); }, *listeners);
    listen(*cursor.events.swipe_begin, *server, on_swipe_begin, *listeners);
    listen(*cursor.events.swipe_update, *server, on_swipe_update, *listeners);
    listen(*cursor.events.swipe_end, *server, on_swipe_end, *listeners);
    listen(*cursor.events.pinch_begin, *server, (s: *Server, d: *void) {
        e := cast(*wlr_pointer_pinch_begin_event) d; mod_tap_armed = false; wlr_pointer_gestures_v1_send_pinch_begin(server.gestures, server.seat, e.time_msec, e.fingers);
    }, *listeners);
    listen(*cursor.events.pinch_update, *server, (s: *Server, d: *void) {
        e := cast(*wlr_pointer_pinch_update_event) d; wlr_pointer_gestures_v1_send_pinch_update(server.gestures, server.seat, e.time_msec, e.dx, e.dy, e.scale, e.rotation);
    }, *listeners);
    listen(*cursor.events.pinch_end, *server, (s: *Server, d: *void) {
        e := cast(*wlr_pointer_pinch_end_event) d; wlr_pointer_gestures_v1_send_pinch_end(server.gestures, server.seat, e.time_msec, e.cancelled);
    }, *listeners);
    listen(*cursor.events.hold_begin, *server, (s: *Server, d: *void) {
        e := cast(*wlr_pointer_hold_begin_event) d; mod_tap_armed = false; wlr_pointer_gestures_v1_send_hold_begin(server.gestures, server.seat, e.time_msec, e.fingers);
    }, *listeners);
    listen(*cursor.events.hold_end, *server, (s: *Server, d: *void) {
        e := cast(*wlr_pointer_hold_end_event) d; wlr_pointer_gestures_v1_send_hold_end(server.gestures, server.seat, e.time_msec, e.cancelled);
    }, *listeners);

    listen(*backend.events.new_input, *server, on_new_input, *listeners);

    // virtual input (wtype, ydotool-style tools, remote desktop) — also used by tests in the VM
    vkm := wlr_virtual_keyboard_manager_v1_create(display);
    listen(*vkm.events.new_virtual_keyboard, *server, (s: *Server, d: *void) {
        vk := cast(*wlr_virtual_keyboard_v1) d;
        add_keyboard(*vk.keyboard.base, keep_keymap = true);
    }, *listeners);
    vpm := wlr_virtual_pointer_manager_v1_create(display);
    listen(*vpm.events.new_virtual_pointer, *server, (s: *Server, d: *void) {
        ev := cast(*wlr_virtual_pointer_v1_new_pointer_event) d;
        wlr_cursor_attach_input_device(server.cursor, *ev.new_pointer.pointer.base);
    }, *listeners);

    seat = wlr_seat_create(display, "seat0");
    // Always advertise pointer + keyboard so clients work on the headless backend too.
    wlr_seat_set_capabilities(seat, xx (wl_seat_capability.WL_SEAT_CAPABILITY_POINTER | .WL_SEAT_CAPABILITY_KEYBOARD));
    listen(*seat.events.request_set_cursor, *server, (s: *Server, d: *void) {
        e := cast(*wlr_seat_pointer_request_set_cursor_event) d;
        if e.seat_client == server.seat.pointer_state.focused_client && server.grab_mode == .NONE {
            wlr_cursor_set_surface(server.cursor, e.surface, e.hotspot_x, e.hotspot_y);
            server.cursor_image_default = false;
        }
    }, *listeners);
    listen(*seat.events.request_set_selection, *server, (s: *Server, d: *void) {
        e := cast(*wlr_seat_request_set_selection_event) d;
        wlr_seat_set_selection(server.seat, e.source, e.serial);
    }, *listeners);
    listen(*seat.events.request_set_primary_selection, *server, (s: *Server, d: *void) {
        e := cast(*wlr_seat_request_set_primary_selection_event) d;
        wlr_seat_set_primary_selection(server.seat, e.source, e.serial);
    }, *listeners);

    cursor_shape = wlr_cursor_shape_manager_v1_create(display, 1);
    listen(*cursor_shape.events.request_set_shape, *server, (s: *Server, d: *void) {
        e := cast(*wlr_cursor_shape_manager_v1_request_set_shape_event) d;
        if e.seat_client == server.seat.pointer_state.focused_client && server.grab_mode == .NONE {
            wlr_cursor_set_xcursor(server.cursor, server.xcursor_mgr, wlr_cursor_shape_v1_name(e.shape));
            server.cursor_image_default = false;
        }
    }, *listeners);
}

on_new_input :: (s: *Server, data: *void) {
    dev := cast(*wlr_input_device) data;
    if dev.type == {
        case .WLR_INPUT_DEVICE_KEYBOARD; add_keyboard(dev);
        case .WLR_INPUT_DEVICE_POINTER;
            configure_libinput_pointer(dev);
            pd := New(Pointer_Dev);
            pd.dev = dev;
            array_add(*pointer_devices, pd);
            listen(*dev.events.destroy, pd, (pd: *Pointer_Dev, _: *void) {
                for pointer_devices if it == pd { remove it; }
                unlisten_all(*pd.listeners);
                free(pd);
            }, *pd.listeners);
            wlr_cursor_attach_input_device(server.cursor, dev);
        case .WLR_INPUT_DEVICE_TOUCH;
            wlr_cursor_attach_input_device(server.cursor, dev);
    }
}

// ---------------------------------------------------------------- keyboard

make_keymap :: () -> *xkb_keymap {
    ctx := xkb_context_new(.XKB_CONTEXT_NO_FLAGS);
    names: xkb_rule_names;
    c := *server.config;
    if c.kb_layout  names.layout  = temp_c_string(c.kb_layout);
    if c.kb_variant names.variant = temp_c_string(c.kb_variant);
    if c.kb_options names.options = temp_c_string(c.kb_options);
    km := xkb_keymap_new_from_names(ctx, *names, .XKB_KEYMAP_COMPILE_NO_FLAGS);
    if !km km = xkb_keymap_new_from_names(ctx, null, .XKB_KEYMAP_COMPILE_NO_FLAGS);
    xkb_context_unref(ctx);
    return km;
}

add_keyboard :: (dev: *wlr_input_device, keep_keymap := false) {
    kb := New(Keyboard);
    kb.device = dev;
    kb.wlr = wlr_keyboard_from_input_device(dev);
    if !keep_keymap {
        km := make_keymap();
        wlr_keyboard_set_keymap(kb.wlr, km);
        xkb_keymap_unref(km);
    }
    wlr_keyboard_set_repeat_info(kb.wlr, xx server.config.repeat_rate, xx server.config.repeat_delay);

    listen(*kb.wlr.events.modifiers, kb, (kb: *Keyboard, _: *void) {
        wlr_seat_set_keyboard(server.seat, kb.wlr);
        wlr_seat_keyboard_notify_modifiers(server.seat, *kb.wlr.modifiers);
    }, *kb.listeners);
    listen(*kb.wlr.events.key, kb, on_key, *kb.listeners);
    listen(*dev.events.destroy, kb, (kb: *Keyboard, _: *void) {
        unlisten_all(*kb.listeners);
        for server.keyboards if it == kb { remove it; }
        free(kb);
    }, *kb.listeners);
    wlr_seat_set_keyboard(server.seat, kb.wlr);
    array_add(*server.keyboards, kb);
}

reload_keymaps :: () {
    for server.keyboards {
        km := make_keymap();
        wlr_keyboard_set_keymap(it.wlr, km);
        xkb_keymap_unref(km);
        wlr_keyboard_set_repeat_info(it.wlr, xx server.config.repeat_rate, xx server.config.repeat_delay);
    }
}

keysym_name_lower :: (sym: u32) -> string {
    buf: [64] u8;
    n := xkb_keysym_get_name(sym, buf.data, buf.count);
    if n <= 0 return "";
    return to_lower_copy(to_string(buf.data, n),, temp);
}

// Tapping the mod key alone (press + release, nothing in between, < 600 ms) toggles the overview.
mod_tap_armed: bool;
mod_tap_time: float64;

is_mod_keysym :: (sym: u32) -> bool {
    m := server.config.mod;
    if m == MOD_SUPER return sym == 0xffeb || sym == 0xffec;   // Super_L / Super_R
    if m == MOD_ALT   return sym == 0xffe9 || sym == 0xffea;   // Alt_L / Alt_R
    if m == MOD_CTRL  return sym == 0xffe3 || sym == 0xffe4;
    return false;
}

on_key :: (kb: *Keyboard, data: *void) {
    ev := cast(*wlr_keyboard_key_event) data;
    note_activity();
    keycode := ev.keycode + 8;
    mods := wlr_keyboard_get_modifiers(kb.wlr) & ~MODS_IGNORED;
    handled := false;
    {
        sym := xkb_state_key_get_one_sym(kb.wlr.xkb_state_, keycode);
        if ev.state == .WL_KEYBOARD_KEY_STATE_PRESSED {
            if is_mod_keysym(sym) && (mods & ~server.config.mod) == 0 && kb.wlr.num_keycodes <= 1 {
                mod_tap_armed = true;
                mod_tap_time = now_ms();
            } else {
                mod_tap_armed = false;
            }
        } else if ev.state == .WL_KEYBOARD_KEY_STATE_RELEASED && is_mod_keysym(sym) {
            if mod_tap_armed && now_ms() - mod_tap_time < 600 && server.config.overview_on_tap && !is_locked() {
                mod_tap_armed = false;
                run_command("overview toggle");
            }
            mod_tap_armed = false;
        }
    }
    // locked or greeter: no compositor shortcuts (VT switching stays available below via XF86Switch_VT)
    binds_enabled := !is_locked() && !greeter_mode && now_ms() >= server.binds_off_until;
    if !binds_enabled mod_tap_armed = false;
    if ev.state == .WL_KEYBOARD_KEY_STATE_PRESSED {
        layout := xkb_state_key_get_layout(kb.wlr.xkb_state_, keycode);
        syms: *u32;
        n := xkb_keymap_key_get_syms_by_level(kb.wlr.keymap, keycode, layout, 0, *syms);
        for i: 0..n-1 {
            sym := syms[i];
            // VT switching: Ctrl+Alt+F1..F12
            if sym >= XKB_KEY_XF86Switch_VT_1 && sym <= XKB_KEY_XF86Switch_VT_12 {
                if server.session wlr_session_change_vt(server.session, sym - XKB_KEY_XF86Switch_VT_1 + 1);
                handled = true;
                break;
            }
            if binds_enabled && handle_keybinding(mods, keysym_name_lower(sym)) { handled = true; break; }
        }
        // also try the translated sym (e.g. XF86 keys on some layouts live on level 1)
        if !handled {
            tsyms: *u32;
            tn := xkb_state_key_get_syms(kb.wlr.xkb_state_, keycode, *tsyms);
            for i: 0..tn-1 {
                name := keysym_name_lower(tsyms[i]);
                if begins_with(name, "xf86switch_vt_") {
                    vt := parse_int(slice(name, 14, name.count - 14));
                    if server.session && vt > 0 wlr_session_change_vt(server.session, xx vt);
                    handled = true;
                    break;
                }
                if binds_enabled && handle_keybinding(mods, name) { handled = true; break; }
            }
        }
    }
    if !handled {
        wlr_seat_set_keyboard(server.seat, kb.wlr);
        wlr_seat_keyboard_notify_key(server.seat, ev.time_msec, ev.keycode, xx ev.state);
    }
}

handle_keybinding :: (mods: u32, key: string) -> bool {
    if !key return false;
    for server.config.binds {
        if it.mods == mods && it.key == key {
            run_command(it.command);
            return true;
        }
    }
    return false;
}

keyboard_enter :: (surface: *wlr_surface) {
    if is_locked() && !wlr_session_lock_surface_v1_try_from_wlr_surface(surface) return;   // nothing else gets keys while locked
    kb := wlr_seat_get_keyboard(server.seat);
    if kb wlr_seat_keyboard_notify_enter(server.seat, surface, kb.keycodes.data, kb.num_keycodes, *kb.modifiers);
    else  wlr_seat_keyboard_notify_enter(server.seat, surface, null, 0, null);
}

current_mods :: () -> u32 {
    kb := wlr_seat_get_keyboard(server.seat);
    if !kb return 0;
    return wlr_keyboard_get_modifiers(kb) & ~MODS_IGNORED;
}

// ---------------------------------------------------------------- pointer

// Input activity: idle notify (clients) + the compositor's own idle-lock clock.
note_activity :: () {
    wlr_idle_notifier_v1_notify_activity(server.idle_notifier, server.seat);
    server.last_activity = now_ms();
    server.idle_locked = false;
}

// Pointers we configured (re-applied on `reload`, e.g. from the settings dialog).
Pointer_Dev :: struct { dev: *wlr_input_device; listeners: [..] *Listener; }
pointer_devices: [..] *Pointer_Dev;

reconfigure_pointers :: () { for pointer_devices configure_libinput_pointer(it.dev); }

configure_libinput_pointer :: (dev: *wlr_input_device) {
    if !wlr_input_device_is_libinput(dev) return;
    li := wlr_libinput_get_device_handle(dev);
    if !li return;
    if libinput_device_config_tap_get_finger_count(li) > 0 {
        libinput_device_config_tap_set_enabled(li, xx ifx server.config.tap_to_click then 1 else 0);
        libinput_device_config_tap_set_drag_enabled(li, 1);
    }
    if libinput_device_config_scroll_has_natural_scroll(li) && libinput_device_config_tap_get_finger_count(li) > 0
        libinput_device_config_scroll_set_natural_scroll_enabled(li, xx ifx server.config.natural_scroll then 1 else 0);
    libinput_device_config_dwt_set_enabled(li, 1);
    if libinput_device_config_accel_is_available(li) libinput_device_config_accel_set_speed(li, server.config.pointer_speed);
}

on_cursor_motion :: (s: *Server, data: *void) {
    ev := cast(*wlr_pointer_motion_event) data;
    wlr_relative_pointer_manager_v1_send_relative_motion(server.relative_ptr, server.seat, cast(u64) ev.time_msec * 1000,
        ev.delta_x, ev.delta_y, ev.unaccel_dx, ev.unaccel_dy);
    wlr_cursor_move(server.cursor, *ev.pointer.base, ev.delta_x, ev.delta_y);
    process_cursor_motion(ev.time_msec);
}

on_cursor_motion_absolute :: (s: *Server, data: *void) {
    ev := cast(*wlr_pointer_motion_absolute_event) data;
    wlr_cursor_warp_absolute(server.cursor, *ev.pointer.base, ev.x, ev.y);
    process_cursor_motion(ev.time_msec);
}

process_cursor_motion :: (time: u32) {
    note_activity();
    cx, cy := server.cursor.x, server.cursor.y;
    if server.grab_mode != .NONE { process_grab(cx, cy); return; }

    surf, sx, sy, owner := surface_at(cx, cy);
    if !surf {
        if !server.cursor_image_default {
            wlr_cursor_set_xcursor(server.cursor, server.xcursor_mgr, "default");
            server.cursor_image_default = true;
        }
        wlr_seat_pointer_clear_focus(server.seat);
        return;
    }
    // focus follows mouse for tiled windows (not while buttons are held)
    if owner && owner.kind == .VIEW && server.pointer_buttons_down == 0 {
        v := cast(*View) owner;
        if v != server.focused && v.win && !v.win.floating && !server.gesture.active focus_view(v);
    }
    wlr_seat_pointer_notify_enter(server.seat, surf, sx, sy);
    wlr_seat_pointer_notify_motion(server.seat, time, sx, sy);
}

on_cursor_button :: (s: *Server, data: *void) {
    ev := cast(*wlr_pointer_button_event) data;
    process_button(ev.time_msec, ev.button, ev.state == .WL_POINTER_BUTTON_STATE_PRESSED);
}

process_button :: (time: u32, button: u32, pressed: bool) {
    if is_locked() {
        if pressed server.pointer_buttons_down += 1;
        else server.pointer_buttons_down = max(0, server.pointer_buttons_down - 1);
        surf, _, _, owner := surface_at(server.cursor.x, server.cursor.y);
        if surf && owner && owner.kind == .LOCK {
            lock_focus(cast(*Lock_Surface) owner);
            wlr_seat_pointer_notify_button(server.seat, time, button, xx ifx pressed then wl_pointer_button_state.WL_POINTER_BUTTON_STATE_PRESSED else .WL_POINTER_BUTTON_STATE_RELEASED);
        }
        return;
    }
    note_activity();
    mod_tap_armed = false;   // SUPER+click/drag is not a tap
    if pressed server.pointer_buttons_down += 1;
    else server.pointer_buttons_down = max(0, server.pointer_buttons_down - 1);

    if !pressed && server.grab_mode != .NONE {
        end_grab();
        return;
    }
    if pressed {
        surf, sx, sy, owner := surface_at(server.cursor.x, server.cursor.y);
        if owner && owner.kind == .VIEW {
            v := cast(*View) owner;
            mods := current_mods();
            // SUPER + right-drag resizes (left clicks always go to the app; windows move with keys or their title bar)
            if mods & server.config.mod && v.win && button == BTN_RIGHT {
                server.grab_view = v;
                focus_view(v);
                begin_grab(v, .RESIZE);
                return;
            }
            focus_view(v);
        } else if owner && owner.kind == .LAYER {
            ls := cast(*Layer_Surface) owner;
            if ls.wlr.current.keyboard_interactive != .ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE
                focus_layer(ls, exclusive = false);
        } else if owner && owner.kind == .POPUP {
            // keyboard stays where it is (popup grabs are handled by wlroots)
        }
    }
    wlr_seat_pointer_notify_button(server.seat, time, button, xx ifx pressed then wl_pointer_button_state.WL_POINTER_BUTTON_STATE_PRESSED else .WL_POINTER_BUTTON_STATE_RELEASED);
}

on_cursor_axis :: (s: *Server, data: *void) {
    ev := cast(*wlr_pointer_axis_event) data;
    mod_tap_armed = false;
    mods := current_mods();
    if mods & server.config.mod && !is_locked() && !greeter_mode {
        // SUPER+wheel → workspace / page binds. Accumulate so smooth-scroll touchpads don't fire 60 times.
        axis := cast(int) ev.orientation;
        server.axis_accum[axis] += ev.delta;
        threshold := ifx ev.delta_discrete != 0 then 1.0 else 40.0;
        if abs(server.axis_accum[axis]) >= threshold {
            dir := server.axis_accum[axis] > 0;
            server.axis_accum[axis] = 0;
            name: string;
            if axis == 0 name = ifx dir then "mouse_down" else "mouse_up";
            else         name = ifx dir then "mouse_right" else "mouse_left";
            handle_keybinding(mods, name);
        }
        return;
    }
    wlr_seat_pointer_notify_axis(server.seat, ev.time_msec, ev.orientation, ev.delta, ev.delta_discrete, ev.source, ev.relative_direction);
}

// ---------------------------------------------------------------- grabs (SUPER+drag)

begin_grab :: (v: *View, mode: Grab_Mode) {
    if !v.win return;
    server.grab_mode = mode;
    server.grab_view = v;
    server.grab_x, server.grab_y = server.cursor.x, server.cursor.y;
    server.grab_last_x, server.grab_last_y = server.cursor.x, server.cursor.y;
    server.grab_box = v.win.box;
    wlr_cursor_set_xcursor(server.cursor, server.xcursor_mgr, ifx mode == .MOVE then cast(*u8) "grabbing".data else cast(*u8) "se-resize".data);
    server.cursor_image_default = false;
    wlr_seat_pointer_clear_focus(server.seat);
}

process_grab :: (cx: float64, cy: float64) {
    v := server.grab_view;
    if !v || !v.win { server.grab_mode = .NONE; return; }
    w := v.win;
    out := ws_output(w.ws);
    if !out return;
    dx := cast(float) (cx - server.grab_x);
    dy := cast(float) (cy - server.grab_y);
    if w.floating {
        if server.grab_mode == .MOVE {
            w.float_box.x = server.grab_box.x + dx;
            w.float_box.y = server.grab_box.y + dy;
            v.user_placed = true;
        } else {
            v.client_sized = false;   // the user sets the size from now on
            w.float_box.w = max(120.0, server.grab_box.w + dx);
            w.float_box.h = max(80.0, server.grab_box.h + dy);
        }
        page_layout(w.page, .{0, 0, out.usable.w, out.usable.h}, server.model.cfg);
        // move immediately, no glide while dragging
        view_update_geometry(v, out, now_ms());
        tween_set(*v.pos_x, v.target_x); tween_set(*v.pos_y, v.target_y);
        apply_positions(out);
        schedule_all_frames();
    } else if server.grab_mode == .RESIZE {
        ddx := cast(float) (cx - server.grab_last_x);
        ddy := cast(float) (cy - server.grab_last_y);
        server.grab_last_x, server.grab_last_y = cx, cy;
        node_resize(w, ddx, ddy);
        arrange_output(out);
        schedule_all_frames();
    }
}

end_grab :: () {
    server.grab_mode = .NONE;
    server.grab_view = null;
    wlr_cursor_set_xcursor(server.cursor, server.xcursor_mgr, "default");
    server.cursor_image_default = true;
    process_cursor_motion(0);
}

