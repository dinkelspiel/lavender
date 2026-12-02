// Window frames: every tiled/floating window gets lavender's card look: rounded-lg corners, a 1 px border token and
// the brand ring when focused (see the shadcn-design skill).
//
// wlroots' scene graph can't clip a client surface to rounded corners. So the frame is a thin "bezel" whose
// thickness is at least r·(1 − 1/√2): the client's square corner then lies inside the outer arc, and four small corner
// images (transparent outside the arc, drawn above the surface) complete the rounded silhouette. The bezel has the
// same colour as our terminal background, so for themed apps it reads as padding, not as a frame.

Frame :: struct {
    ring:    [4] *wlr_scene_rect;      // 1 px border line: top, bottom, left, right
    band:    [4] *wlr_scene_rect;      // bezel fill between the ring and the client
    corner:  [4] *wlr_scene_buffer;    // tl, tr, bl, br (above the client surface)
    focused: bool;
}

// Thickness of the bezel for the current config (≥ border, ≥ what hides a square corner of radius r).
frame_inset :: () -> float {
    r := server.config.rounding;
    b := server.config.border_size;
    if r <= 0 return b;
    return max(b, ceil(r * 0.2929 + 0.01));
}

frame_create :: (f: *Frame, parent: *wlr_scene_tree, above: *wlr_scene_node) {
    black: [4] float = .[0, 0, 0, 1];
    for i: 0..3 {
        f.band[i] = wlr_scene_rect_create(parent, 0, 0, *black);
        f.ring[i] = wlr_scene_rect_create(parent, 0, 0, *black);
        wlr_scene_node_lower_to_bottom(*f.band[i].node);
        wlr_scene_node_lower_to_bottom(*f.ring[i].node);
    }
    for i: 0..3 {
        f.corner[i] = wlr_scene_buffer_create(parent, null);
        wlr_scene_node_place_above(*f.corner[i].node, above);
        wlr_scene_buffer_set_filter_mode(f.corner[i], .WLR_SCALE_FILTER_BILINEAR);
    }
}

// Lay the frame out for a window box of bw × bh (frame-local coordinates). `on` = false hides it (fullscreen).
frame_layout :: (f: *Frame, bw: s32, bh: s32, on: bool) {
    r := cast(s32) ifx on then server.config.rounding else 0;
    t := cast(s32) ifx on then frame_inset() else 0;
    b := cast(s32) ifx on then server.config.border_size else 0;
    r = min(r, bw / 2, bh / 2);
    enable := on && t > 0;
    // rings (along the full edge between the corners)
    set :: (rect: *wlr_scene_rect, x: s32, y: s32, w: s32, h: s32) #expand {
        wlr_scene_rect_set_size(rect, max(w, 0), max(h, 0));
        wlr_scene_node_set_position(*rect.node, x, y);
        wlr_scene_node_set_enabled(*rect.node, enable && w > 0 && h > 0);
    }
    set(f.ring[0], r, 0, bw - 2 * r, b);
    set(f.ring[1], r, bh - b, bw - 2 * r, b);
    set(f.ring[2], 0, r, b, bh - 2 * r);
    set(f.ring[3], bw - b, r, b, bh - 2 * r);
    set(f.band[0], r, b, bw - 2 * r, t - b);
    set(f.band[1], r, bh - t, bw - 2 * r, t - b);
    set(f.band[2], b, r, t - b, bh - 2 * r);
    set(f.band[3], bw - t, r, t - b, bh - 2 * r);
    pos: [4][2] s32 = .[.[0, 0], .[bw - r, 0], .[0, bh - r], .[bw - r, bh - r]];
    for i: 0..3 {
        c := f.corner[i];
        wlr_scene_node_set_position(*c.node, pos[i][0], pos[i][1]);
        wlr_scene_buffer_set_dest_size(c, r, r);
        wlr_scene_node_set_enabled(*c.node, enable && r > 0);
    }
}

frame_set_focus :: (f: *Frame, focused: bool, opacity: float) {
    f.focused = focused;
    ring := frame_ring_color(focused);
    band := color4(server.config.frame_color | 0xff);
    for i: 0..3 { ring[i] *= opacity; band[i] *= opacity; }
    for f.ring wlr_scene_rect_set_color(it, *ring);
    for f.band wlr_scene_rect_set_color(it, *band);
    k := ifx focused then 1 else 0;
    for i: 0..3 {
        if deco.corners[k][i] && f.corner[i].buffer != deco.corners[k][i] wlr_scene_buffer_set_buffer(f.corner[i], deco.corners[k][i]);
        wlr_scene_buffer_set_opacity(f.corner[i], opacity);
    }
}

// Rebuild the shared corner images (after a config load: rounding, border or colours may have changed).
deco_rebuild :: () {
    for k: 0..1 for i: 0..3 if deco.corners[k][i] { wlr_buffer_drop(deco.corners[k][i]); deco.corners[k][i] = null; }
    r := server.config.rounding;
    if r <= 0 return;
    for k: 0..1 for i: 0..3 deco.corners[k][i] = make_corner(i, k == 1);
}

#scope_file

deco: struct {
    corners: [2][4] *wlr_buffer;   // [unfocused, focused][tl, tr, bl, br]
};

SS :: 2;   // corner images are rendered at 2× and scaled to r × r: crisp on HiDPI, supersampled on 1×

// Opaque ring colour: the border colour composited over the bezel (an alpha border would show the wallpaper).
frame_ring_color :: (focused: bool) -> [4] float {
    c := ifx focused then server.config.active_border else server.config.inactive_border;
    a := cast(float) (c & 0xff) / 255.0;
    fr := server.config.frame_color;
    out: [4] float;
    for i: 0..2 {
        sh := cast(u32) (24 - 8 * i);
        top := cast(float) ((c >> sh) & 0xff) / 255.0;
        bot := cast(float) ((fr >> sh) & 0xff) / 255.0;
        out[i] = top * a + bot * (1 - a);
    }
    out[3] = 1;
    return out;
}

make_corner :: (which: int, focused: bool) -> *wlr_buffer {
    R := server.config.rounding;
    T := frame_inset();
    B := server.config.border_size;
    n := cast(s32) ceil(R * SS);
    ring := frame_ring_color(focused);
    band := color4(server.config.frame_color | 0xff);
    px := NewArray(n * n, u32);
    for y: 0..n-1 for x: 0..n-1 {
        // top-left frame of reference: mirror x/y for the other corners
        fx := (x + 0.5) / SS;
        fy := (y + 0.5) / SS;
        if which == 1 || which == 3 fx = R - fx;
        if which == 2 || which == 3 fy = R - fy;
        d := sqrt((R - fx) * (R - fx) + (R - fy) * (R - fy));
        a_out := clamp(R - d + 0.5 / SS, 0, 1);                   // inside the silhouette
        a_in := clamp((R - B) - d + 0.5 / SS, 0, 1);              // inside the ring
        ring_cov := max(a_out - a_in, 0);
        in_client := fx >= T && fy >= T;
        fill_cov := ifx in_client then 0.0 else a_in;
        // premultiplied ARGB
        rr := ring[0] * ring_cov + band[0] * fill_cov;
        gg := ring[1] * ring_cov + band[1] * fill_cov;
        bb := ring[2] * ring_cov + band[2] * fill_cov;
        aa := ring_cov + fill_cov;
        to8 :: (v: float) -> u32 { return cast(u32) clamp(v * 255 + 0.5, 0, 255); }
        px[y * n + x] = (to8(aa) << 24) | (to8(rr) << 16) | (to8(gg) << 8) | to8(bb);
    }
    return pixel_buffer_create(n, n, px);
}

// ---------------------------------------------------------------- a wlr_buffer backed by our own pixels

Pixel_Buffer :: struct {
    base:   wlr_buffer;   // must be first
    pixels: [] u32;
}

DRM_FORMAT_ARGB8888 :: 0x34325241;   // fourcc('A','R','2','4')
WLR_BUFFER_DATA_PTR_ACCESS_WRITE :: 2;

pixel_buffer_impl: wlr_buffer_impl;

pixel_buffer_create :: (w: s32, h: s32, pixels: [] u32) -> *wlr_buffer {
    if !pixel_buffer_impl.destroy {
        pixel_buffer_impl.destroy = (b: *wlr_buffer) #c_call {
            pb := cast(*Pixel_Buffer) b;
            push_context g_ctx { array_free(pb.pixels); free(pb); }
        };
        pixel_buffer_impl.begin_data_ptr_access = (b: *wlr_buffer, flags: u32, data: **void, format: *u32, stride: *u64) -> bool #c_call {
            if flags & WLR_BUFFER_DATA_PTR_ACCESS_WRITE return false;
            pb := cast(*Pixel_Buffer) b;
            data.* = pb.pixels.data;
            format.* = DRM_FORMAT_ARGB8888;
            stride.* = cast(u64) b.width * 4;
            return true;
        };
        pixel_buffer_impl.end_data_ptr_access = (b: *wlr_buffer) #c_call {};
    }
    pb := New(Pixel_Buffer);
    pb.pixels = pixels;
    wlr_buffer_init(*pb.base, *pixel_buffer_impl, w, h);
    return *pb.base;
}
