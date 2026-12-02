// Desktop wallpaper: one BACKGROUND layer surface per output showing the image from `wallpaper = …` (cover-cropped
// to the output's pixel size by the decode worker). With no wallpaper the surface is not created at all and the
// compositor's solid `background` colour shows. Changing the wallpaper crossfades (260 ms ease-out): a rare action,
// so a gentle transition is allowed (motion skill).
//
// Values: "" (solid colour), "builtin:<name>" (assets/wallpapers/<name>.jpg) or an absolute image path.

Wall_State :: struct {
    surface:  *Surface;
    img:      *Image;
    prev:     *Image;          // previous image, fading out
    key:      string;          // "<path>@<w>x<h>" of img (or of the pending decode)
    fade_at:  float64;
}

wallpaper_resolve :: (v: string) -> string {
    if begins_with(v, "builtin:") return tprint("%/wallpapers/%.jpg", asset_dir(), slice(v, 8, v.count - 8));
    return v;
}

wallpaper_update :: () {
    if greeter_mode return;
    want := prefs.wallpaper.count > 0 && file_exists(wallpaper_resolve(prefs.wallpaper));
    for o: wl.outputs {
        ws := *o.wall;
        if want && !ws.surface {
            s := surface_new(.BAR, build_wallpaper);
            s.owner = o;
            s.clear = .[0, 0, 0, 0];
            ws.surface = s;
            make_layer_surface(s, "lavender-wallpaper", 0, 1 | 2 | 4 | 8, -1, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE,
                               layer = ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND, output = o.wl);
            set_input_region(s, 0, 0, 0, 0);
        } else if !want && ws.surface {
            wallpaper_destroy(o);
        } else if ws.surface surface_mark_dirty(ws.surface);
    }
}

wallpaper_destroy :: (o: *Output_Info) {
    ws := *o.wall;
    if ws.surface surface_destroy(ws.surface);
    image_destroy(ws.img); image_destroy(ws.prev);
    free(ws.key);
    ws.* = .{};
}

#scope_file

build_wallpaper :: (s: *Surface) {
    o := cast(*Output_Info) s.owner;
    ws := *o.wall;
    W := cast(float) s.width;
    H := cast(float) s.height;
    if s.configured && s.width > 0 {
        path := wallpaper_resolve(prefs.wallpaper);
        key := tprint("%@%x%", path, s.width * s.scale, s.height * s.scale);
        if key != ws.key {
            free(ws.key);
            ws.key = copy_string(key);
            img_request(path, s.width * s.scale, s.height * s.scale, tprint("wall:%", o.global_name), on_decoded);
        }
    }
    t := 1.0;
    if ws.prev {
        t = tween(anim_key("wall-fade", cast(int) ws.fade_at), 1, 260, EASE_OUT, initial = 0);
        if t >= 1 { image_destroy(ws.prev); ws.prev = null; }
    }
    box("wall", .{w = fixed(W), h = fixed(H), bg = clay_bg()});
    if ws.prev leaf("wall-prev", .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_LEFT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_LEFT_TOP,
                                   w = fixed(W), h = fixed(H), image = ws.prev});
    if ws.img leaf("wall-img", .{floating = true, float_attach_self = .CLAY_ATTACH_POINT_LEFT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_LEFT_TOP,
                                 w = fixed(W), h = fixed(H), image = ws.img, image_opacity = t});
}

clay_bg :: () -> Color {
    c := prefs.background;
    return rgb(c >> 8);
}

on_decoded :: (tag: string, w: s32, h: s32, rgba: *u8) {
    for o: wl.outputs if tag == tprint("wall:%", o.global_name) {
        ws := *o.wall;
        if !ws.surface || !rgba return;
        image_destroy(ws.prev);
        ws.prev = ws.img;
        ws.img = image_create(w, h, rgba);
        ws.fade_at = now_ms();
        surface_mark_dirty(ws.surface);
        return;
    }
}
