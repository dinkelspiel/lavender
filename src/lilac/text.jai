// FreeType glyph atlas (R8, shelf-packed). Glyphs are rasterized at physical pixel size (font_px * scale).

ATLAS_SIZE :: 2048;
atlas_pixels: [ATLAS_SIZE * ATLAS_SIZE] u8;

Font_Id :: enum u16 { SANS; SANS_MEDIUM; SANS_SEMIBOLD; MONO; ICONS; }

Glyph :: struct {
    x, y, w, h:   s32;       // atlas rect
    left, top:    s32;       // bearing (physical px)
    advance:      float;     // physical px
    valid:        bool;
}

Glyph_Key :: struct { font: u16; px: u16; cp: u32; }

Font :: struct {
    face: FT_Face;
    data: string;
    ascender_per_px: float;    // ascender / pixel size
    descender_per_px: float;   // negative
}

Text_State :: struct {
    lib:     FT_Library;
    fonts:   [#run type_info(Font_Id).values.count] Font;
    glyphs:  Table(u64, Glyph);
    shelf_x, shelf_y, shelf_h: s32;
    reset_requested: bool;
    reset_count:     int;
    reset_seen:      int;
    scratch:         Glyph;
    cur_px:  [#run type_info(Font_Id).values.count] u16;
}

txt: Text_State;

text_init :: (asset_dir: string) -> bool {
    if FT_Init_FreeType(*txt.lib) != 0 { log_err("freetype init failed"); return false; }
    files := string.["Geist-Regular.ttf", "Geist-Medium.ttf", "Geist-SemiBold.ttf", "GeistMono-Regular.ttf", "lucide.ttf"];
    for files {
        path := tprint("%/fonts/%", asset_dir, it);
        data, ok := read_entire_file(path);
        if !ok { log_err("missing font %", path); return false; }
        f := *txt.fonts[it_index];
        f.data = data;
        if FT_New_Memory_Face(txt.lib, data.data, xx data.count, 0, *f.face) != 0 { log_err("bad font %", path); return false; }
        FT_Set_Pixel_Sizes(f.face, 0, 100);
        f.ascender_per_px = cast(float) f.face.size.metrics.ascender / 64.0 / 100.0;
        f.descender_per_px = cast(float) f.face.size.metrics.descender / 64.0 / 100.0;
        txt.cur_px[it_index] = 100;
    }
    init(*txt.glyphs, 1024);
    txt.shelf_x, txt.shelf_y, txt.shelf_h = 1, 1, 0;
    return true;
}

glyph_key :: (font: Font_Id, px: u16, cp: u32) -> u64 {
    return ((cast(u64) font) << 56) | ((cast(u64) px) << 40) | (cast(u64) cp);   // NB: cast binds looser than <<
}

get_glyph :: (font: Font_Id, px: u16, cp: u32) -> *Glyph {
    key := glyph_key(font, px, cp);
    g := table_find_pointer(*txt.glyphs, key);
    if g return g;
    f := *txt.fonts[cast(int) font];
    if txt.cur_px[cast(int) font] != px { FT_Set_Pixel_Sizes(f.face, 0, px); txt.cur_px[cast(int) font] = px; }
    ng: Glyph;
    flags: s32 = FT_LOAD_RENDER | FT_LOAD_TARGET_LIGHT_;
    if FT_Load_Char(f.face, cp, flags) == 0 {
        slot := f.face.glyph;
        bm := *slot.bitmap;
        ng.left = slot.bitmap_left;
        ng.top = slot.bitmap_top;
        ng.advance = cast(float) slot.advance.x / 64.0;
        ng.w = xx bm.width;
        ng.h = xx bm.rows;
        if ng.w > 0 && ng.h > 0 {
            if txt.shelf_x + ng.w + 1 >= ATLAS_SIZE {
                txt.shelf_x = 1;
                txt.shelf_y += txt.shelf_h + 1;
                txt.shelf_h = 0;
            }
            if txt.shelf_y + ng.h + 1 >= ATLAS_SIZE {
                // Atlas full. Resetting now would invalidate UVs already emitted this frame, so request a reset at the
                // start of the next frame (text_frame_begin) and skip this glyph (not cached) for now.
                txt.reset_requested = true;
                ng.valid = true;
                ng.w, ng.h = 0, 0;
                return *txt.scratch;
            }
            ng.x = txt.shelf_x;
            ng.y = txt.shelf_y;
            for row: 0..ng.h-1 {
                src := bm.buffer + row * bm.pitch;
                dst := atlas_pixels.data + (ng.y + row) * ATLAS_SIZE + ng.x;
                memcpy(dst, src, ng.w);
            }
            atlas_mark_dirty(ng.x, ng.y, ng.w, ng.h);
            txt.shelf_x += ng.w + 1;
            txt.shelf_h = max(txt.shelf_h, ng.h);
        }
        ng.valid = true;
    }
    return table_add(*txt.glyphs, key, ng);
}

text_frame_begin :: () {
    if !txt.reset_requested return;
    log_warn("glyph atlas full, resetting");
    txt.reset_requested = false;
    table_reset(*txt.glyphs);
    memset(atlas_pixels.data, 0, atlas_pixels.count);
    txt.shelf_x, txt.shelf_y, txt.shelf_h = 1, 1, 0;
    atlas_mark_dirty(0, 0, ATLAS_SIZE, ATLAS_SIZE);
    txt.reset_count += 1;
}

// True once after each atlas reset (the shell redraws every surface).
atlas_was_reset :: () -> bool {
    if txt.reset_seen == txt.reset_count return false;
    txt.reset_seen = txt.reset_count;
    return true;
}

font_px :: (size: float, scale: float) -> u16 { return cast(u16) max(1, cast(int) (size * scale + 0.5)); }

// Width in logical px of `s` at `size` (logical px) for `scale`.
measure_text :: (s: string, font: Font_Id, size: float, scale: float, letter_spacing := 0.0) -> float, float {
    px := font_px(size, scale);
    w := 0.0;
    i := 0;
    while i < s.count {
        cp, n := utf8_next(s, i);
        i += n;
        g := get_glyph(font, px, cp);
        w += g.advance + letter_spacing * scale;
    }
    f := *txt.fonts[cast(int) font];
    h := (f.ascender_per_px - f.descender_per_px) * size;
    return w / scale, h;
}

line_height :: (font: Font_Id, size: float) -> float {
    f := *txt.fonts[cast(int) font];
    return (f.ascender_per_px - f.descender_per_px) * size;
}

// Emits glyph instances for `s` with its line box at (x, y) (logical px). Pen snapped to physical pixels.
emit_text :: (out: *[..] Instance, s: string, x: float, y: float, box_h: float, font: Font_Id, size: float, scale: float,
              color: [4] float, clip: [4] float, letter_spacing := 0.0) {
    px := font_px(size, scale);
    f := *txt.fonts[cast(int) font];
    lh := (f.ascender_per_px - f.descender_per_px) * size;
    baseline := y + (box_h - lh) / 2 + f.ascender_per_px * size;
    pen := floor(x * scale + 0.5);
    by := floor(baseline * scale + 0.5);
    i := 0;
    while i < s.count {
        cp, n := utf8_next(s, i);
        i += n;
        g := get_glyph(font, px, cp);
        if g.w > 0 {
            gx := (pen + g.left) / scale;
            gy := (by - g.top) / scale;
            inst: Instance;
            inst.rect = .[gx, gy, g.w / scale, g.h / scale];
            inst.color = color;
            inst.uv = .[cast(float) g.x / ATLAS_SIZE, cast(float) g.y / ATLAS_SIZE, cast(float) (g.x + g.w) / ATLAS_SIZE, cast(float) (g.y + g.h) / ATLAS_SIZE];
            inst.clip = clip;
            inst.params = .[1, 0, 0, 0];
            array_add(out, inst);
        }
        pen += g.advance + letter_spacing * scale;
    }
}

utf8_next :: (s: string, i: int) -> u32, int {
    c := s[i];
    if c < 0x80 return c, 1;
    if c >> 5 == 0x6 && i + 1 < s.count return ((cast(u32) c & 0x1f) << 6) | (s[i+1] & 0x3f), 2;
    if c >> 4 == 0xe && i + 2 < s.count return ((cast(u32) c & 0x0f) << 12) | ((cast(u32) s[i+1] & 0x3f) << 6) | (s[i+2] & 0x3f), 3;
    if c >> 3 == 0x1e && i + 3 < s.count return ((cast(u32) c & 0x07) << 18) | ((cast(u32) s[i+1] & 0x3f) << 12) | ((cast(u32) s[i+2] & 0x3f) << 6) | (s[i+3] & 0x3f), 4;
    return 0xfffd, 1;
}

utf8_encode :: (cp: u32) -> string {
    b: [4] u8;
    n := 0;
    if cp < 0x80 { b[0] = xx cp; n = 1; }
    else if cp < 0x800 { b[0] = xx (0xc0 | (cp >> 6)); b[1] = xx (0x80 | (cp & 0x3f)); n = 2; }
    else if cp < 0x10000 { b[0] = xx (0xe0 | (cp >> 12)); b[1] = xx (0x80 | ((cp >> 6) & 0x3f)); b[2] = xx (0x80 | (cp & 0x3f)); n = 3; }
    else { b[0] = xx (0xf0 | (cp >> 18)); b[1] = xx (0x80 | ((cp >> 12) & 0x3f)); b[2] = xx (0x80 | ((cp >> 6) & 0x3f)); b[3] = xx (0x80 | (cp & 0x3f)); n = 4; }
    return copy_temporary_string(to_string(b.data, n));
}

FT_LOAD_TARGET_LIGHT_ :: 1 << 16;   // FT_LOAD_TARGET_(FT_RENDER_MODE_LIGHT)
