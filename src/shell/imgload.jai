// Image decoding off the Wayland thread: wallpapers (cover-cropped to an output) and their settings thumbnails.
// Jobs go in with img_request(); finished pixels come back through `img_wake_fd` → img_on_wake() → the job's callback,
// which runs on the main thread (where Vulkan images are created).

Img_Done :: #type (tag: string, w: s32, h: s32, rgba: *u8);   // rgba = null when decoding failed

img_wake_fd: s32 = -1;

img_start :: () {
    fds: [2] s32;
    pipe2(*fds, O_CLOEXEC | O_NONBLOCK);
    img_wake_fd = fds[0];
    wake_write = fds[1];
    init(*mutex);
    init(*sem);
    thread_init(*thread, img_proc);
    thread_start(*thread);
}

// Decode `path`, scale it to cover w × h (centre crop) and hand the premultiplied RGBA pixels to `done` with `tag`.
// A queued job with the same tag is replaced (e.g. the wallpaper changed twice quickly).
img_request :: (path: string, w: int, h: int, tag: string, done: Img_Done) {
    if img_wake_fd < 0 img_start();
    lock(*mutex);
    replaced := false;
    for * jobs if it.tag == tag {
        free(it.path);
        it.path = copy_string(path); it.w = w; it.h = h; it.done = done;
        replaced = true;
    }
    if !replaced array_add(*jobs, .{path = copy_string(path), w = w, h = h, tag = copy_string(tag), done = done});
    unlock(*mutex);
    if !replaced signal(*sem);
}

img_on_wake :: () {
    b: [64] u8;
    while read(img_wake_fd, b.data, b.count) > 0 {}
    lock(*mutex);
    ready := results;
    results.data = null; results.count = 0; results.allocated = 0;
    unlock(*mutex);
    for ready {
        it.done(it.tag, it.w, it.h, it.pixels.data);
        array_free(it.pixels);
        free(it.tag);
    }
    array_free(ready);
}

#scope_file

Job :: struct { path: string; w, h: int; tag: string; done: Img_Done; }
Result :: struct { tag: string; w, h: s32; pixels: [] u8; done: Img_Done; }

jobs: [..] Job;
results: [..] Result;
mutex: Mutex;
sem: Semaphore;
thread: Thread;
wake_write: s32 = -1;

img_proc :: (t: *Thread) -> s64 {
    while true {
        wait_for(*sem);
        lock(*mutex);
        if !jobs.count { unlock(*mutex); continue; }
        j := jobs[0];
        array_ordered_remove_by_index(*jobs, 0);
        unlock(*mutex);

        r := Result.{tag = j.tag, done = j.done};
        r.pixels, r.w, r.h = decode_cover(j.path, j.w, j.h);
        free(j.path);

        lock(*mutex);
        array_add(*results, r);
        unlock(*mutex);
        b: u8 = 1;
        write(wake_write, *b, 1);
        reset_temporary_storage();
    }
    return 0;
}

// Box-filtered downscale (or nearest upscale) of the centre crop that covers dw × dh.
decode_cover :: (path: string, dw_in: int, dh_in: int) -> [] u8, s32, s32 {
    w, h, comp: s32;
    px := stbi_load(temp_c_string(path), *w, *h, *comp, 4);
    if !px return .[], 0, 0;
    defer stbi_image_free(px);
    dw := cast(s32) clamp(dw_in, 1, 8192);
    dh := cast(s32) clamp(dh_in, 1, 8192);
    // source crop with the target aspect
    s := max(cast(float) dw / w, cast(float) dh / h);
    cw := min(cast(float) w, dw / s);
    ch := min(cast(float) h, dh / s);
    cx := (w - cw) / 2;
    cy := (h - ch) / 2;
    out := NewArray(dw * dh * 4, u8);
    for y: 0..dh-1 {
        sy0 := cast(int) (cy + y * ch / dh);
        sy1 := max(sy0 + 1, cast(int) (cy + (y + 1) * ch / dh));
        sy1 = min(sy1, cast(int) h);
        for x: 0..dw-1 {
            sx0 := cast(int) (cx + x * cw / dw);
            sx1 := max(sx0 + 1, cast(int) (cx + (x + 1) * cw / dw));
            sx1 = min(sx1, cast(int) w);
            r, g, b, a: u32; n: u32;
            for yy: sy0..sy1-1 {
                p := px + (yy * w + sx0) * 4;
                for xx_: sx0..sx1-1 { r += p[0]; g += p[1]; b += p[2]; a += p[3]; n += 1; p += 4; }
            }
            if !n n = 1;
            o := out.data + (y * dw + x) * 4;
            al := a / n;
            o[0] = xx (r / n * al / 255); o[1] = xx (g / n * al / 255); o[2] = xx (b / n * al / 255); o[3] = xx al;
        }
    }
    return out, dw, dh;
}

#import "Thread";
#import "stb_image_write";
