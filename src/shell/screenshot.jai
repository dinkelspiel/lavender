// Screenshots. The compositor broadcasts {"event":"screenshot","mode":"area"|"screen"} (Print / SUPER+SHIFT+S,
// rebindable in Settings → Keyboard). For an area shot the shell freezes the focused output with wlr-screencopy,
// shows the frozen frame on an overlay layer surface with a crosshair cursor and lets the user drag a rectangle.
// On release the area is cropped, written as PNG to <XDG_PICTURES_DIR>/Screenshots on a worker thread (never on
// the Wayland loop) and copied to the clipboard with `wl-copy --type image/png`; a toast reports the result.
//
// Motion (see the motion skill): dim fades in 150 ms ease-out; the selection follows the pointer 1:1; after the
// capture the dim fades out 120 ms around the kept area; toast in 150 ms (opacity, scale 0.96 → 1), held 2.4 s,
// out 120 ms. Esc / right click cancel instantly (keyboard dismissal is not animated).

Shot_Phase :: enum u8 { NONE; CAPTURING; SELECTING; SAVING; TOAST; }

Shot_State :: struct {
    phase:       Shot_Phase;
    mode_screen: bool;
    capture_started: bool;        // false while another capture (overview, lock) holds the screencopy slot
    queued:      bool;            // a request that arrived while the previous shot was being saved
    queued_screen: bool;
    queued_output: string;        // heap
    surface:     *Surface;
    output:      *Output_Info;
    started_at:  float64;
    frozen:      *Image;          // full-resolution frame shown under the selection
    pixels:      [] u8;           // the same frame as RGBA (physical px)
    pw, ph:      s32;
    dragging:    bool;
    has_sel:     bool;
    x0, y0, x1, y1: float;        // selection corners (logical px, surface coords)
    thumb:       *Image;
    thumb_w, thumb_h: float;      // logical size of the toast thumbnail
    toast_at:    float64;
    toast_closing: bool;
    toast_closed_at: float64;
    ok:          bool;
    title, detail: string;        // toast text (heap)
}
shot: Shot_State;

shot_wake_fd: s32 = -1;          // worker → main loop (polled in main.jai)

SHOT_CAPTURE_TIMEOUT :: 1000.0;
SHOT_TOAST_HOLD      :: 2400.0;
SHOT_DIM             :: 0.45;
SHOT_MIN_SIZE        :: 2;        // physical px; a click without a drag selects nothing

shot_request :: (mode: string, output_name := "") {
    if auth_screen.active || greeter_mode return;
    if shot.phase == .CAPTURING || shot.phase == .SELECTING return;
    if shot_job {   // run it once the previous one is saved
        shot.queued = true;
        shot.queued_screen = mode == "screen";
        free(shot.queued_output);
        shot.queued_output = copy_string(output_name);
        return;
    }
    if shot.surface shot_destroy_surface();   // the toast of the previous shot
    o: *Output_Info;
    if output_name o = output_by_name(output_name);
    if !o for comp.outputs if it.focused o = output_by_name(it.name);
    if !o && wl.outputs.count o = wl.outputs[0];
    shot.output = o;
    shot.mode_screen = mode == "screen";
    shot.phase = .CAPTURING;
    shot.started_at = now_ms();
    shot.capture_started = false;
    shot.dragging = false;
    shot.has_sel = false;
    shot_try_capture();
}

shot_try_capture :: () {
    if capture return;   // the overview or lock screen is capturing; retried from shot_tick
    shot.capture_started = true;
    capture_output_rgba(ifx shot.output then shot.output.wl else null, shot_on_capture);
}

shot_on_capture :: (rgba: [] u8, w: s32, h: s32) {
    if shot.phase != .CAPTURING { array_free(rgba); return; }   // cancelled or timed out meanwhile
    if !rgba.count {
        shot.phase = .NONE;
        shot_map(interactive = false);
        shot_show_result(false, "Screenshot failed", "Couldn't capture the screen");
        return;
    }
    shot.pixels = rgba;
    shot.pw, shot.ph = w, h;
    if shot.mode_screen {
        shot_map(interactive = false);
        shot_save_rect(0, 0, w, h);
        return;
    }
    shot.frozen = image_create(w, h, rgba.data);
    shot.phase = .SELECTING;
    shot_map(interactive = true);
}

shot_map :: (interactive: bool) {
    s := surface_new(.BAR, build_shot);
    s.clear = .[0, 0, 0, 0];
    s.cursor_shape = ifx interactive then WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_CROSSHAIR else 0;
    shot.surface = s;
    if !interactive set_input_region(s, 0, 0, 0, 0);
    kb := ifx interactive then ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE else ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE;
    make_layer_surface(s, "lavender-screenshot", 0, 1 | 2 | 4 | 8, -1, kb,
                       layer = ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, output = ifx shot.output then shot.output.wl else null);
}

// Esc, right click, lock: drop everything at once.
shot_cancel :: () {
    if shot.phase == .CAPTURING {
        if shot.capture_started capture_abort_rgba();
        shot.phase = .NONE;
        return;
    }
    if shot.phase != .SELECTING return;
    shot_destroy_surface();
}

shot_output_removed :: () {
    shot.output = null;
    if shot.phase == .CAPTURING { if shot.capture_started capture_abort_rgba(); shot.phase = .NONE; }
    if shot.surface shot_destroy_surface();
}

shot_destroy_surface :: () {
    if shot.surface surface_destroy(shot.surface);
    shot.surface = null;
    shot.phase = .NONE;
    shot.dragging = false;
    shot.has_sel = false;
    shot.toast_closing = false;
    shot_free_frame();
    image_destroy(shot.thumb); shot.thumb = null;
}

shot_free_frame :: () {
    image_destroy(shot.frozen); shot.frozen = null;
    array_free(shot.pixels); shot.pixels = .[];
}

shot_tick :: () {
    now := now_ms();
    if shot.phase == .CAPTURING && !shot.capture_started shot_try_capture();
    if shot.phase == .CAPTURING && now - shot.started_at > SHOT_CAPTURE_TIMEOUT {
        log_warn("screenshot: screencopy did not answer");
        if shot.capture_started capture_abort_rgba();
        shot.phase = .NONE;
        shot_map(interactive = false);
        shot_show_result(false, "Screenshot failed", "Couldn't capture the screen");
    }
    if shot.phase == .TOAST && !shot.toast_closing && now - shot.toast_at >= SHOT_TOAST_HOLD {
        shot.toast_closing = true;
        shot.toast_closed_at = now;
        surface_mark_dirty(shot.surface);
    }
}

shot_reap :: () {
    // the compositor closed the overlay (e.g. its output went away): forget it so later shots still work
    if shot.surface && shot.surface.reap && shot.phase != .TOAST { shot_destroy_surface(); return; }
    if shot.phase == .TOAST && shot.toast_closing && now_ms() - shot.toast_closed_at >= 120 * motion_slowmo + 20
        shot_destroy_surface();
}

shot_next_deadline :: () -> float64 {
    if shot.phase == .CAPTURING {
        if !shot.capture_started return now_ms() + 16;
        return shot.started_at + SHOT_CAPTURE_TIMEOUT + 1;
    }
    if shot.phase == .TOAST {
        if shot.toast_closing return shot.toast_closed_at + 140 * motion_slowmo;
        return shot.toast_at + SHOT_TOAST_HOLD;
    }
    return 0;
}

shot_key :: (sym: u32) {
    if shot.phase != .SELECTING return;
    if sym == XKB_Escape shot_cancel();
    else if sym == XKB_Return || sym == XKB_KP_Enter shot_save_rect(0, 0, shot.pw, shot.ph);
}

// Called from the wl_pointer listeners for the overlay (so a press/move/release arriving in one batch still works).
shot_pointer_motion :: (x: float, y: float) {
    if shot.phase != .SELECTING || !shot.dragging return;
    shot.x1, shot.y1 = x, y;
    shot.has_sel = true;
}

shot_pointer_button :: (button: u32, pressed: bool) {
    if shot.phase != .SELECTING return;
    s := shot.surface;
    if button == 0x111 { if pressed shot_cancel(); return; }
    if button != 0x110 return;
    if pressed {
        shot.dragging = true;
        shot.has_sel = false;
        shot.x0, shot.y0 = s.ui.mx, s.ui.my;
        shot.x1, shot.y1 = s.ui.mx, s.ui.my;
    } else if shot.dragging {
        shot.dragging = false;
        x, y, w, h := shot_sel_physical();
        if w >= SHOT_MIN_SIZE && h >= SHOT_MIN_SIZE shot_save_rect(x, y, w, h);
        else shot.has_sel = false;
    }
    s.dirty = true;
}

// Selection in logical surface coordinates.
shot_sel_rect :: () -> x: float, y: float, w: float, h: float {
    x := min(shot.x0, shot.x1);
    y := min(shot.y0, shot.y1);
    return x, y, abs(shot.x1 - shot.x0), abs(shot.y1 - shot.y0);
}

// Selection in frame pixels (the capture is in physical pixels, the surface in logical ones).
shot_sel_physical :: () -> x: s32, y: s32, w: s32, h: s32 {
    s := shot.surface;
    fx := cast(float) shot.pw / max(s.width, 1);
    fy := cast(float) shot.ph / max(s.height, 1);
    lx, ly, lw, lh := shot_sel_rect();
    x0 := clamp(cast(s32) floor(lx * fx), 0, shot.pw);
    y0 := clamp(cast(s32) floor(ly * fy), 0, shot.ph);
    x1 := clamp(cast(s32) ceil((lx + lw) * fx), 0, shot.pw);
    y1 := clamp(cast(s32) ceil((ly + lh) * fy), 0, shot.ph);
    return x0, y0, x1 - x0, y1 - y0;
}

// Crop the frozen frame, hand it to the worker and turn the overlay into a pass-through toast surface.
shot_save_rect :: (x: s32, y: s32, w: s32, h: s32) {
    if w <= 0 || h <= 0 || !shot.pixels.count return;
    crop := NewArray(w * h * 4, u8);
    for row: 0..h-1 memcpy(crop.data + row * w * 4, shot.pixels.data + ((y + row) * shot.pw + x) * 4, w * 4);
    s := shot.surface;
    lscale := ifx s && s.width > 0 then cast(float) shot.pw / s.width else 1.0;
    shot_make_thumb(crop, w, h, lscale, ifx s then s.scale else 1);
    shot_free_frame();
    shot.phase = .SAVING;
    shot.dragging = false;
    if s {
        s.cursor_shape = 0;
        set_input_region(s, 0, 0, 0, 0);
        zwlr_layer_surface_v1_set_keyboard_interactivity(s.layer, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
        if wl.pointer_surface == s set_cursor(false);
        s.dirty = true;
    }
    shot_start_job(crop, w, h);
}

// Thumbnail that fits 96 × 64 logical px (box-filtered so text stays legible).
shot_make_thumb :: (rgba: [] u8, w: s32, h: s32, lscale: float, buffer_scale: s32) {
    image_destroy(shot.thumb); shot.thumb = null;
    lw, lh := w / lscale, h / lscale;
    k := min(96.0 / lw, 64.0 / lh, 1.0);
    shot.thumb_w = max(1.0, floor(lw * k));
    shot.thumb_h = max(1.0, floor(lh * k));
    tw := clamp(cast(s32) (shot.thumb_w * buffer_scale), 1, w);
    th := clamp(cast(s32) (shot.thumb_h * buffer_scale), 1, h);
    if tw == w && th == h { shot.thumb = image_create(w, h, rgba.data); return; }
    out := NewArray(tw * th * 4, u8);
    defer array_free(out);
    for ty: 0..th-1 {
        sy0 := cast(s64) ty * h / th;
        sy1 := max(sy0 + 1, cast(s64) (ty + 1) * h / th);
        for tx: 0..tw-1 {
            sx0 := cast(s64) tx * w / tw;
            sx1 := max(sx0 + 1, cast(s64) (tx + 1) * w / tw);
            // at most ~8×8 samples per thumbnail pixel, so a 4K full-screen shot stays cheap on the Wayland thread
            stx := max(1, (sx1 - sx0) / 8);
            sty := max(1, (sy1 - sy0) / 8);
            r, g, b, n: u64;
            yy := sy0;
            while yy < sy1 {
                xx_ := sx0;
                while xx_ < sx1 {
                    p := rgba.data + (yy * w + xx_) * 4;
                    r += p[0]; g += p[1]; b += p[2]; n += 1;
                    xx_ += stx;
                }
                yy += sty;
            }
            o := out.data + (ty * tw + tx) * 4;
            o[0] = xx (r / n); o[1] = xx (g / n); o[2] = xx (b / n); o[3] = 255;
        }
    }
    shot.thumb = image_create(tw, th, out.data);
}

shot_show_result :: (ok: bool, title: string, detail: string) {
    shot.ok = ok;
    free(shot.title); free(shot.detail);
    shot.title = copy_string(title);
    shot.detail = copy_string(detail);
    if !shot.surface return;
    shot.phase = .TOAST;
    shot.toast_at = now_ms();
    shot.toast_closing = false;
    shot.surface.dirty = true;
}

// ---------------------------------------------------------------- saving (worker thread)

Shot_Job :: struct {
    thread: Thread;
    rgba:   [] u8;
    w, h:   s32;
    dir:    string;
    stamp:  string;
    path:   string;      // result (heap)
    ok, copied: bool;
    err:    string;      // static
}
shot_job: *Shot_Job;
shot_wake_write: s32 = -1;

shot_start_job :: (rgba: [] u8, w: s32, h: s32) {
    if shot_wake_fd < 0 {
        p: [2] s32;
        if pipe2(*p, O_CLOEXEC | O_NONBLOCK) == 0 { shot_wake_fd, shot_wake_write = p[0], p[1]; }
    }
    j := New(Shot_Job);
    j.rgba = rgba;
    j.w, j.h = w, h;
    j.dir = copy_string(shot_dir());
    ct := to_calendar(current_time_consensus(), .LOCAL);
    two :: (v: int) -> string { return tprint("%", formatInt(v, minimum_digits = 2)); }
    j.stamp = sprint("Screenshot From %-%-% %-%-%", ct.year, two(ct.month_starting_at_0 + 1), two(ct.day_of_month_starting_at_0 + 1),
                     two(ct.hour), two(ct.minute), two(ct.second));
    shot_job = j;
    if shot_wake_fd < 0 || !thread_init(*j.thread, shot_worker) {
        j.err = "Couldn't start saving";   // never encode/wait on the Wayland thread
        shot_finish_job(started = false);
        return;
    }
    j.thread.data = j;
    thread_start(*j.thread);
}

shot_on_wake :: () {
    b: [16] u8;
    while read(shot_wake_fd, b.data, b.count) > 0 {}
    if shot_job shot_finish_job(started = true);
}

shot_finish_job :: (started: bool) {
    j := shot_job;
    shot_job = null;
    if started { thread_is_done(*j.thread, -1); thread_deinit(*j.thread); }
    if j.ok {
        log_info("screenshot: saved % (clipboard: %)", j.path, j.copied);
        where := shot_pretty_dir(j.dir);
        shot_show_result(true, "Screenshot saved", ifx j.copied then tprint("Copied to clipboard · %", where) else tprint("Saved to %", where));
    } else {
        log_warn("screenshot: % (%)", j.err, j.dir);
        shot_show_result(false, "Screenshot failed", j.err);
    }
    free(j.dir); free(j.stamp); free(j.path);
    array_free(j.rgba);
    free(j);
    if shot.queued {
        shot.queued = false;
        shot_request(ifx shot.queued_screen then "screen" else "area", shot.queued_output);
    }
}

// The XDG pictures dir (user-dirs.dirs) + /Screenshots, like GNOME; $LAVENDER_SCREENSHOT_DIR overrides it (tests).
shot_dir :: () -> string {
    d := env("LAVENDER_SCREENSHOT_DIR");
    if d return d;
    home := env("HOME");
    cfg := env("XDG_CONFIG_HOME");
    if !cfg cfg = tprint("%/.config", home);
    pics := "";
    data := read_entire_file(tprint("%/user-dirs.dirs", cfg), log_errors = false,, temp);
    for line: split(data, "\n",, temp) {
        l := trim(line);
        if !begins_with(l, "XDG_PICTURES_DIR=") continue;
        v := trim(slice(l, 17, l.count - 17));
        if v.count >= 2 && v[0] == #char "\"" && v[v.count - 1] == #char "\"" v = slice(v, 1, v.count - 2);
        if begins_with(v, "$HOME") v = join(home, slice(v, 5, v.count - 5),, temp);
        if v && v != home && v != join(home, "/",, temp) pics = v;   // a dir equal to $HOME means "disabled"
    }
    if !pics pics = tprint("%/Pictures", home);
    return tprint("%/Screenshots", pics);
}

shot_pretty_dir :: (dir: string) -> string {
    home := env("HOME");
    if home && begins_with(dir, home) && (dir.count == home.count || dir[home.count] == #char "/")
        return join("~", slice(dir, home.count, dir.count - home.count),, temp);
    return dir;
}

#scope_file

shot_worker :: (t: *Thread) -> s64 {
    j := cast(*Shot_Job) t.data;
    shot_worker_run(j);
    b: u8 = 1;
    write(shot_wake_write, *b, 1);
    return 0;
}

shot_worker_run :: (j: *Shot_Job) {
    if !make_directory_if_it_does_not_exist(j.dir, recursive = true) { j.err = "Couldn't create the screenshots folder"; return; }
    path := tprint("%/%.png", j.dir, j.stamp);
    n := 2;
    while file_exists(path) { path = tprint("%/% (%).png", j.dir, j.stamp, n); n += 1; }
    if !stbi_write_png(temp_c_string(path), j.w, j.h, 4, j.rgba.data, j.w * 4) { j.err = "Couldn't write the image"; return; }
    j.path = copy_string(path);
    j.ok = true;
    array_free(j.rgba); j.rgba = .[];
    j.copied = shot_wl_copy(path);
    reset_temporary_storage();
}

// `wl-copy --type image/png < file`. wl-copy forks a daemon that serves the selection; we wait for the foreground.
shot_wl_copy :: (path: string) -> bool {
    cpath := temp_c_string(path);
    argv: [4] *u8;
    argv[0] = "wl-copy"; argv[1] = "--type"; argv[2] = "image/png"; argv[3] = null;
    pid := fork();
    if pid == 0 {
        fd := open(cpath, O_RDONLY);
        if fd < 0 _exit(1);
        dup2(fd, 0);
        nul := open("/dev/null", O_RDWR);
        if nul >= 0 { dup2(nul, 1); dup2(nul, 2); }
        close_range(3, 0xFFFF_FFFF, 0);   // the daemon must not hold our Wayland/IPC fds
        signal(SIGCHLD, SIG_DFL);
        signal(13 /* SIGPIPE */, SIG_DFL);
        execvp("wl-copy", argv.data);
        _exit(127);
    }
    if pid < 0 return false;
    status: s32;
    while waitpid(pid, *status, 0) < 0 { if errno() != EINTR return false; }
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

#scope_export

// ---------------------------------------------------------------- overlay UI

build_shot :: (s: *Surface) {
    W := cast(float) s.width;
    H := cast(float) s.height;
    selecting := shot.phase == .SELECTING;
    dim:    float;
    hint:   float;
    toast:  float;
    if selecting dim = tween(anim_key("shot-dim"), 1, 150, EASE_OUT, initial = 0);
    else         dim = tween(anim_key("shot-dim"), 0, 120, EASE_OUT, initial = 0);
    if selecting && !shot.dragging hint = tween(anim_key("shot-hint"), 1, 150, EASE_OUT, initial = 0);
    else                           hint = tween(anim_key("shot-hint"), 0, 100, EASE_OUT, initial = 0);
    if shot.phase == .TOAST && !shot.toast_closing toast = tween(anim_key("shot-toast"), 1, 150, EASE_OUT, initial = 0);
    else                                           toast = tween(anim_key("shot-toast"), 0, 120, EASE_OUT, initial = 0);

    box("shot-root", .{w = fixed(W), h = fixed(H), image = ifx selecting then shot.frozen else null});

    // dim everything but the selection
    if dim > 0.001 {
        c := rgb(0x000000, SHOT_DIM * dim);
        if shot.has_sel {
            x, y, w, h := shot_sel_rect();
            shot_dim_rect(0, 0, W, y, c, 0);
            shot_dim_rect(0, y + h, W, H - y - h, c, 1);
            shot_dim_rect(0, y, x, h, c, 2);
            shot_dim_rect(x + w, y, W - x - w, h, c, 3);
        } else {
            shot_dim_rect(0, 0, W, H, c, 0);
        }
    }

    // selection outline (2 px accent, just outside the kept pixels) + size readout
    if shot.has_sel && dim > 0.001 {
        x, y, w, h := shot_sel_rect();
        box("shot-sel", .{floating = true, float_to_root = true, float_x = x - 2, float_y = y - 2, float_z = 2,
                          w = fixed(w + 4), h = fixed(h + 4), border = with_alpha(accent, dim), border_w = 2});
        if selecting {
            px, py, pw, ph := shot_sel_physical();
            below := y + h + 44 < H;
            box("shot-size", .{floating = true, float_z = 3,
                               float_attach_self = ifx below then .CLAY_ATTACH_POINT_CENTER_TOP else .CLAY_ATTACH_POINT_CENTER_BOTTOM,
                               float_attach_parent = .CLAY_ATTACH_POINT_CENTER_BOTTOM, float_y = ifx below then 8.0 else -10.0,
                               pad = pad_xy(8, 4), bg = theme.popover, border = theme.border, border_w = 1,
                               radius = rad_all(RADIUS_MD), shadow = .MD});
            text(tprint("% × %", pw, ph), TEXT_XS, theme.foreground, .MONO);
        }
    }

    // hint (fades out while dragging so it never covers the selection)
    if hint > 0.001 {
        box("shot-hint", .{floating = true, float_to_root = true, float_attach_self = .CLAY_ATTACH_POINT_CENTER_TOP,
                           float_attach_parent = .CLAY_ATTACH_POINT_CENTER_TOP, float_y = 24, float_z = 3,
                           pad = pad_xy(12, 8), gap = 8, ay = .CENTER, bg = theme.popover, border = theme.border, border_w = 1,
                           radius = rad_all(RADIUS_LG), shadow = .LG, opacity = hint});
        icon(.SQUARE_DASHED_MOUSE_POINTER, 16, theme.muted_foreground);
        text("Drag to select an area", TEXT_SM, theme.foreground, .SANS_MEDIUM);
        leaf("shot-hint-sep", .{w = fixed(1), h = fixed(16), bg = theme.border});
        {
            box("shot-hint-enter", .{gap = 6, ay = .CENTER});
            kbd("enter", 0);
            text("full screen", TEXT_XS, theme.muted_foreground);
        }
        {
            box("shot-hint-esc", .{gap = 6, ay = .CENTER});
            kbd("esc", 1);
            text("cancel", TEXT_XS, theme.muted_foreground);
        }
    }

    // result toast
    if toast > 0.001 && shot.title {
        box("shot-toast", .{floating = true, float_to_root = true, float_attach_self = .CLAY_ATTACH_POINT_CENTER_BOTTOM,
                            float_attach_parent = .CLAY_ATTACH_POINT_CENTER_BOTTOM, float_y = -32, float_z = 4,
                            pad = pad_all(12), gap = 12, ay = .CENTER, bg = theme.popover, border = theme.border, border_w = 1,
                            radius = rad_all(RADIUS_XL), shadow = .LG, opacity = toast, scale = 0.96 + 0.04 * toast});
        if shot.ok && shot.thumb {
            leaf("shot-thumb", .{w = fixed(shot.thumb_w), h = fixed(shot.thumb_h), image = shot.thumb,
                                 radius = rad_all(RADIUS_SM), border = theme.border, border_w = 1});
        } else if !shot.ok {
            icon(.CIRCLE_X, 20, theme.destructive);
        }
        {
            box("shot-toast-text", .{col = true, gap = 2});
            {
                box("shot-toast-title", .{gap = 6, ay = .CENTER});
                if shot.ok icon(.CIRCLE_CHECK, 14, theme.success);
                text(shot.title, TEXT_SM, theme.foreground, .SANS_MEDIUM);
            }
            text(shot.detail, TEXT_XS, theme.muted_foreground);
        }
    }
}

#scope_file

shot_dim_rect :: (x: float, y: float, w: float, h: float, c: Color, index: int) {
    leaf("shot-dim", .{floating = true, float_to_root = true, float_x = x, float_y = y, float_z = 1,
                       w = fixed(max(w, 0)), h = fixed(max(h, 0)), bg = c}, index = index);
}

close_range :: (first: u32, last: u32, flags: s32) -> s32 #foreign libc_shot;   // glibc ≥ 2.34
libc_shot :: #system_library "libc";
