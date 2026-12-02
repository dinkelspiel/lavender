// Screen capture: wlr-screencopy of one output.
//   capture_output_blurred — overview backdrop: CPU downscale + blur → lilac Image (blurred at ~1/10 size; bilinear
//                            sampling when it is stretched back to full screen does the rest)
//   capture_output_rgba    — screenshots: the full-resolution frame as top-down RGBA pixels

Capture :: struct {
    frame:   *zwlr_screencopy_frame_v1;
    buffer:  *wl_buffer;
    data:    *u8;
    size:    s64;
    w, h, stride: s32;
    format:  u32;
    y_invert: bool;
    done:    (img: *Image);      // called with the blurred image (or null on failure)
    done_rgba: (rgba: [] u8, w: s32, h: s32);   // full-resolution variant (empty on failure; the callee owns rgba)
}

capture: *Capture;

capture_output_blurred :: (output: *wl_output, done: (img: *Image)) {
    if capture || !wl.screencopy || !wl.shm || !output { done(null); return; }
    capture = New(Capture);
    capture.done = done;
    capture_start(output);
}

capture_output_rgba :: (output: *wl_output, done: (rgba: [] u8, w: s32, h: s32)) {
    if capture || !wl.screencopy || !wl.shm || !output { done(.[], 0, 0); return; }
    capture = New(Capture);
    capture.done_rgba = done;
    capture_start(output);
}

// Drop an in-flight full-resolution capture (screenshot cancelled or timed out) so the slot frees up.
capture_abort_rgba :: () {
    if !capture || !capture.done_rgba return;
    c := capture;
    capture = null;
    if c.frame zwlr_screencopy_frame_v1_destroy(c.frame);
    if c.buffer wl_buffer_destroy(c.buffer);
    if c.data munmap(c.data, xx c.size);
    free(c);
}

#scope_file

capture_start :: (output: *wl_output) {
    capture.frame = zwlr_screencopy_manager_v1_capture_output(wl.screencopy, 0, output);
    zwlr_screencopy_frame_v1_add_listener(capture.frame, *capture_listener, capture);
}

capture_finish :: (img: *Image, rgba: [] u8 = .[], w: s32 = 0, h: s32 = 0) {
    c := capture;
    capture = null;
    if c.frame zwlr_screencopy_frame_v1_destroy(c.frame);
    if c.buffer wl_buffer_destroy(c.buffer);
    if c.data munmap(c.data, xx c.size);
    done, done_rgba := c.done, c.done_rgba;
    free(c);
    if done_rgba done_rgba(rgba, w, h);
    else done(img);
}

capture_listener := zwlr_screencopy_frame_v1_listener.{
    buffer = (data: *void, f: *zwlr_screencopy_frame_v1, format: u32, width: u32, height: u32, stride: u32) #c_call {
        push_context shell_ctx {
            c := cast(*Capture) data;
            if c.buffer return;   // first advertised shm format is enough
            c.w, c.h, c.stride, c.format = xx width, xx height, xx stride, format;
            c.size = cast(s64) stride * height;
            path := tprint("%/lavender-cap-%", runtime_dir(), getpid());
            fd := open(temp_c_string(path), O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 384);
            if fd < 0 { if zwlr_screencopy_frame_v1_get_version(f) < 3 capture_finish(null); return; }   // v3: buffer_done finishes
            unlink(temp_c_string(path));
            ftruncate(fd, c.size);
            c.data = mmap(null, xx c.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
            pool := wl_shm_create_pool(wl.shm, fd, xx c.size);
            c.buffer = wl_shm_pool_create_buffer(pool, 0, xx width, xx height, xx stride, format);
            wl_shm_pool_destroy(pool);
            close(fd);
            if zwlr_screencopy_frame_v1_get_version(f) < 3 zwlr_screencopy_frame_v1_copy(f, c.buffer);
        }
    },
    flags = (data: *void, f: *zwlr_screencopy_frame_v1, flags: u32) #c_call {
        (cast(*Capture) data).y_invert = (flags & 1) != 0;
    },
    ready = (data: *void, f: *zwlr_screencopy_frame_v1, a: u32, b: u32, c_: u32) #c_call {
        push_context shell_ctx {
            c := cast(*Capture) data;
            if c.done_rgba { px, w, h := to_rgba(c); capture_finish(null, px, w, h); }
            else capture_finish(blur_to_image(c));
        }
    },
    failed = (data: *void, f: *zwlr_screencopy_frame_v1) #c_call {
        push_context shell_ctx { log_warn("screencopy failed"); capture_finish(null); }
    },
    damage = (data: *void, f: *zwlr_screencopy_frame_v1, x: u32, y: u32, w: u32, h: u32) #c_call {},
    linux_dmabuf = (data: *void, f: *zwlr_screencopy_frame_v1, format: u32, w: u32, h: u32) #c_call {},
    buffer_done = (data: *void, f: *zwlr_screencopy_frame_v1) #c_call {
        push_context shell_ctx {
            c := cast(*Capture) data;
            if c.buffer zwlr_screencopy_frame_v1_copy(f, c.buffer);
            else capture_finish(null);
        }
    },
};

// wl_shm XRGB/ARGB8888 are B,G,R,A in memory; XBGR/ABGR8888 ('XB24'/'AB24') are R,G,B,A.
to_rgba :: (c: *Capture) -> [] u8, s32, s32 {
    if !c.data || c.w <= 0 || c.h <= 0 return .[], 0, 0;
    out := NewArray(c.w * c.h * 4, u8);
    swap := c.format == 0 || c.format == 1;
    for y: 0..c.h-1 {
        row := ifx c.y_invert then c.h - 1 - y else y;
        src := c.data + row * c.stride;
        dst := out.data + y * c.w * 4;
        if swap {
            for x: 0..c.w-1 { dst[0] = src[2]; dst[1] = src[1]; dst[2] = src[0]; dst[3] = 255; src += 4; dst += 4; }
        } else {
            for x: 0..c.w-1 { dst[0] = src[0]; dst[1] = src[1]; dst[2] = src[2]; dst[3] = 255; src += 4; dst += 4; }
        }
    }
    return out, c.w, c.h;
}

BLUR_DIV :: 10;

blur_to_image :: (c: *Capture) -> *Image {
    if !c.data || c.w <= 0 || c.h <= 0 return null;
    dw := cast(s32) max(1, c.w / BLUR_DIV);
    dh := cast(s32) max(1, c.h / BLUR_DIV);
    small := NewArray(dw * dh * 4, float,, temp);
    // box-downscale (wl_shm ARGB/XRGB8888 = bytes B,G,R,A)
    for y: 0..dh-1 {
        sy0 := y * c.h / dh; sy1 := max(sy0 + 1, (y + 1) * c.h / dh);
        for x: 0..dw-1 {
            sx0 := x * c.w / dw; sx1 := max(sx0 + 1, (x + 1) * c.w / dw);
            r, g, b: float; n := 0;
            yy := sy0;
            while yy < sy1 {
                row := ifx c.y_invert then c.h - 1 - yy else yy;
                xx_ := sx0;
                while xx_ < sx1 {
                    p := c.data + row * c.stride + xx_ * 4;
                    b += p[0]; g += p[1]; r += p[2]; n += 1;
                    xx_ += 2;
                }
                yy += 2;
            }
            o := small.data + (y * dw + x) * 4;
            o[0] = r / n; o[1] = g / n; o[2] = b / n; o[3] = 255;
        }
    }
    // three box-blur passes (≈ gaussian), radius 2 at 1/10 scale ≈ 20 px on screen
    tmp := NewArray(dw * dh * 4, float,, temp);
    for pass: 0..2 {
        box_blur(small.data, tmp.data, dw, dh, 2, horizontal = true);
        box_blur(tmp.data, small.data, dw, dh, 2, horizontal = false);
    }
    out := NewArray(dw * dh * 4, u8,, temp);
    for i: 0..out.count-1 out[i] = cast(u8) clamp(small[i], 0, 255);
    return image_create(dw, dh, out.data);
}

box_blur :: (src: *float, dst: *float, w: s32, h: s32, r: s32, horizontal: bool) {
    for y: 0..h-1 for x: 0..w-1 {
        acc: [3] float;
        n := 0;
        for k: -r..r {
            sx := ifx horizontal then clamp(x + k, 0, w - 1) else x;
            sy := ifx horizontal then y else clamp(y + k, 0, h - 1);
            p := src + (sy * w + sx) * 4;
            acc[0] += p[0]; acc[1] += p[1]; acc[2] += p[2]; n += 1;
        }
        o := dst + (y * w + x) * 4;
        o[0] = acc[0] / n; o[1] = acc[1] / n; o[2] = acc[2] / n; o[3] = 255;
    }
}
