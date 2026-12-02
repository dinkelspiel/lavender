// lilac core: immediate-mode API on top of Clay. One Ui per surface.
//
//   ui_begin(*ui, now)  …  { box("id", .{...}); text("hello"); }  …  instances := ui_end(*ui)
//
// Interaction uses the previous frame's layout (Clay_PointerOver), which is exact because we only re-layout on change.

Size_Kind :: enum u8 { FIT; GROW; FIXED; PCT; }
Size :: struct { kind: Size_Kind; v: float; min: float; max: float; }
FIT   :: Size.{kind = .FIT};
GROW  :: Size.{kind = .GROW};
fixed :: (v: float) -> Size { return .{kind = .FIXED, v = v, min = v, max = v}; }
grow_min :: (mn: float) -> Size { return .{kind = .GROW, min = mn}; }
pct   :: (v: float) -> Size { return .{kind = .PCT, v = v}; }

Align :: enum u8 { START; END; CENTER; }
Shadow :: enum u8 { NONE; XS; SM; MD; LG; }

Decl :: struct {
    col:      bool;          // false: row (left→right), true: column
    w:        Size = FIT;
    h:        Size = FIT;
    pad:      [4] float;     // left, right, top, bottom
    gap:      float;
    ax:       Align;
    ay:       Align;
    bg:       Color;
    radius:   [4] float;     // tl, tr, bl, br (Clay order)
    border:   Color;
    border_w: float;
    clip_x, clip_y: bool;
    shadow:   Shadow;
    floating: bool;
    float_x, float_y: float;           // offset
    float_attach_self, float_attach_parent: Clay_FloatingAttachPointType;
    float_z:  s16;
    float_to_root: bool;
    custom:   *Custom;
    image:    *Image;         // draw this texture in the element's box (with its corner radius)
    image_opacity: float = 1;
    // Motion group: the element and everything inside it is scaled about its centre and faded at render time
    // (no re-layout) — hover lift, press 0.97, enter/exit transitions. See the motion skill.
    scale:    float = 1;
    opacity:  float = 1;
}

pad_all :: (p: float) -> [4] float { return .[p, p, p, p]; }
pad_xy  :: (x: float, y: float) -> [4] float { return .[x, x, y, y]; }
rad_all :: (r: float) -> [4] float { return .[r, r, r, r]; }

Custom :: struct {
    draw: (out: *[..] Instance, x: float, y: float, w: float, h: float, clip: [4] float, data: *void);
    data: *void;
}

Key_Event :: struct { sym: u32; mods: u32; utf8: string; }

Anim :: struct {
    tw:    Tween;
    sp:    Spring;
    spring: bool;
    touched: bool;
}

Ui :: struct {
    clay:       *Clay_Context;
    clay_mem:   *void;
    width, height: float;    // logical
    scale:      float = 1;
    now:        float64;
    last_now:   float64;

    // input (set by the shell between frames; cleared each frame)
    mx, my:     float = -1;
    inside:     bool;
    down:       bool;
    pressed:    bool;        // went down this frame
    released:   bool;        // went up this frame
    scroll_y:   float;
    keys:       [..] Key_Event;

    active_id:  u32;         // element under a held press
    focus_id:   u32;         // text input focus
    caret_blink_start: float64;
    hover_changed: bool;

    anims:      Table(u64, Anim);
    animating:  bool;        // something requested another frame
    redraw_at:  float64;     // or: redraw at this time (0 = never), e.g. caret blink
    instances:  [..] Instance;
    cursor_pointer: bool;    // the hovered element is clickable (shell sets cursor shape)
}

ui: *Ui;      // current

ui_init :: (u: *Ui) {
    size := lil_clay_min_memory();
    u.clay_mem = alloc(size);
    u.clay = lil_clay_init(u.clay_mem, size, 100, 100);
    // Clay_Initialize makes the new context current; restore the one being laid out (surfaces may be created mid-build)
    if ui && ui.clay lil_clay_set_context(ui.clay);
    init(*u.anims, 64);
}

ui_begin :: (u: *Ui, now: float64) {
    ui = u;
    u.last_now = ifx u.now > 0 then u.now else now;
    u.now = now;
    u.animating = false;
    u.redraw_at = 0;
    u.cursor_pointer = false;
    text_frame_begin();
    lil_clay_set_context(u.clay);
    lil_clay_set_measure(measure_cb, null);
    lil_clay_set_dimensions(u.width, u.height);
    lil_clay_set_pointer(u.mx, u.my, u.down);
    lil_clay_update_scroll(false, 0, u.scroll_y * 1, cast(float) (now - u.last_now) / 1000.0);
    for * u.anims it.touched = false;
    lil_clay_begin();
}

ui_end :: (u: *Ui) -> [] Instance {
    cmds: Clay_RenderCommandArray;
    lil_clay_end(*cmds);
    u.instances.count = 0;
    clip_stack: [..] [4] float;
    clip_stack.allocator = temp;
    clip := float.[0, 0, u.width, u.height];
    groups: [..] Group;
    groups.allocator = temp;
    close_groups :: (until_inside: [4] float, all := false) #expand {
        while groups.count {
            g := groups[groups.count - 1];
            inside := until_inside[0] >= g.bb[0] - 1 && until_inside[1] >= g.bb[1] - 1 &&
                      until_inside[0] + until_inside[2] <= g.bb[0] + g.bb[2] + 1 && until_inside[1] + until_inside[3] <= g.bb[1] + g.bb[3] + 1;
            if inside && !all break;
            apply_group(u.instances, g);
            groups.count -= 1;
        }
    }
    for i: 0..cmds.length-1 {
        c := *cmds.internalArray[i];
        bb := c.boundingBox;
        // a command outside the innermost group's box ends that group (children always lie inside their parent)
        if c.commandType != .CLAY_RENDER_COMMAND_TYPE_SCISSOR_END close_groups(.[bb.x, bb.y, bb.width, bb.height]);
        if c.commandType == {
            case .CLAY_RENDER_COMMAND_TYPE_RECTANGLE;
                r := *c.renderData.rectangle;
                ext := cast(*Ext) c.userData;
                if ext && (ext.scale != 1 || ext.opacity != 1)
                    array_add(*groups, .{start = u.instances.count, bb = .[bb.x, bb.y, bb.width, bb.height], scale = ext.scale, opacity = ext.opacity});
                if ext && ext.shadow != .NONE emit_shadow(*u.instances, bb, r.cornerRadius, ext.shadow, clip);
                inst: Instance;
                inst.rect = .[bb.x, bb.y, bb.width, bb.height];
                inst.color = premul(clay_to_color(r.backgroundColor));
                inst.radius = .[r.cornerRadius.topLeft, r.cornerRadius.topRight, r.cornerRadius.bottomRight, r.cornerRadius.bottomLeft];
                inst.clip = clip;
                array_add(*u.instances, inst);
            case .CLAY_RENDER_COMMAND_TYPE_BORDER;
                b := *c.renderData.border;
                wd := b.width;
                col := premul(clay_to_color(b.color));
                if wd.left == wd.right && wd.left == wd.top && wd.left == wd.bottom {
                    inst: Instance;
                    inst.rect = .[bb.x, bb.y, bb.width, bb.height];
                    inst.border = col;
                    inst.radius = .[b.cornerRadius.topLeft, b.cornerRadius.topRight, b.cornerRadius.bottomRight, b.cornerRadius.bottomLeft];
                    inst.clip = clip;
                    inst.params = .[0, cast(float) wd.left, 0, 0];
                    array_add(*u.instances, inst);
                } else {
                    side :: (x: float, y: float, w: float, h: float) #expand {
                        if w <= 0 || h <= 0 return;
                        inst: Instance;
                        inst.rect = .[x, y, w, h];
                        inst.color = col;
                        inst.clip = clip;
                        array_add(*u.instances, inst);
                    }
                    side(bb.x, bb.y, bb.width, xx wd.top);
                    side(bb.x, bb.y + bb.height - wd.bottom, bb.width, xx wd.bottom);
                    side(bb.x, bb.y, xx wd.left, bb.height);
                    side(bb.x + bb.width - wd.right, bb.y, xx wd.right, bb.height);
                }
            case .CLAY_RENDER_COMMAND_TYPE_TEXT;
                t := *c.renderData.text;
                s := to_string(t.stringContents.chars, t.stringContents.length);
                emit_text(*u.instances, s, bb.x, bb.y, bb.height, cast(Font_Id) t.fontId, cast(float) t.fontSize, u.scale,
                          premul(clay_to_color(t.textColor)), clip, cast(float) t.letterSpacing);
            case .CLAY_RENDER_COMMAND_TYPE_SCISSOR_START;
                array_add(*clip_stack, clip);
                clip = intersect(clip, .[bb.x, bb.y, bb.width, bb.height]);
            case .CLAY_RENDER_COMMAND_TYPE_SCISSOR_END;
                if clip_stack.count clip = pop(*clip_stack);
            case .CLAY_RENDER_COMMAND_TYPE_CUSTOM;
                cd := cast(*Custom) c.renderData.custom.customData;
                if cd && cd.draw cd.draw(*u.instances, bb.x, bb.y, bb.width, bb.height, clip, cd.data);
            case .CLAY_RENDER_COMMAND_TYPE_IMAGE;
                im := *c.renderData.image;
                img := cast(*Image) im.imageData;
                if img {
                    inst: Instance;
                    inst.rect = .[bb.x, bb.y, bb.width, bb.height];
                    tint := clay_to_color(im.backgroundColor);
                    if tint.a <= 0 tint = .{1, 1, 1, 1};
                    inst.color = premul(tint);
                    inst.radius = .[im.cornerRadius.topLeft, im.cornerRadius.topRight, im.cornerRadius.bottomRight, im.cornerRadius.bottomLeft];
                    inst.uv = .[0, 0, 1, 1];
                    inst.clip = clip;
                    inst.params = .[3, 0, 0, cast(float) img.slot];
                    array_add(*u.instances, inst);
                }
        }
    }
    close_groups(.[0, 0, 0, 0], all = true);
    // drop animations that were not used this frame
    for * u.anims if !it.touched remove it;
    // one-frame input flags
    u.pressed = false;
    u.released = false;
    u.scroll_y = 0;
    for u.keys free(it.utf8);
    u.keys.count = 0;
    return u.instances;
}

// Scale instances emitted inside a group about the group's centre and multiply their opacity.
apply_group :: (all: [] Instance, g: Group) {
    if g.scale == 1 && g.opacity == 1 return;
    cx := g.bb[0] + g.bb[2] / 2;
    cy := g.bb[1] + g.bb[3] / 2;
    s := g.scale;
    for i: g.start..all.count-1 {
        it := *all[i];
        if s != 1 {
            it.rect[0] = cx + (it.rect[0] - cx) * s;
            it.rect[1] = cy + (it.rect[1] - cy) * s;
            it.rect[2] *= s; it.rect[3] *= s;
            for * it.radius it.* *= s;
            it.params[1] *= s;     // border width
            it.params[2] *= s;     // shadow blur
            if it.clip[2] < 9000 {  // leave "unclipped" shadows alone
                it.clip[0] = cx + (it.clip[0] - cx) * s;
                it.clip[1] = cy + (it.clip[1] - cy) * s;
                it.clip[2] *= s; it.clip[3] *= s;
            }
        }
        if g.opacity != 1 {
            for * it.color it.* *= g.opacity;
            for * it.border it.* *= g.opacity;
        }
    }
}

intersect :: (a: [4] float, b: [4] float) -> [4] float {
    x0 := max(a[0], b[0]); y0 := max(a[1], b[1]);
    x1 := min(a[0] + a[2], b[0] + b[2]); y1 := min(a[1] + a[3], b[1] + b[3]);
    return .[x0, y0, max(0.0, x1 - x0), max(0.0, y1 - y0)];
}

ui_needs_frame :: (u: *Ui) -> bool { return u.animating; }

// Ask for one redraw at time `t` (ms, now_ms clock) without animating every frame until then.
ui_redraw_at :: (t: float64) {
    if ui.redraw_at == 0 || t < ui.redraw_at ui.redraw_at = t;
}

// ---------------------------------------------------------------- elements

Ext :: struct { shadow: Shadow; scale: float = 1; opacity: float = 1; }

Group :: struct { start: int; bb: [4] float; scale: float; opacity: float; }

Id :: struct { eid: Clay_ElementId; }

make_id :: (name: string, index := 0) -> Clay_ElementId {
    e: Clay_ElementId;
    lil_clay_hash(name.data, xx name.count, cast,trunc(u32) index, *e);
    return e;
}

hovered :: (e: Clay_ElementId) -> bool {
    if !ui.inside return false;
    return lil_clay_pointer_over(*e);
}

element_box :: (e: Clay_ElementId) -> (x: float, y: float, w: float, h: float, found: bool) {
    bb: Clay_BoundingBox;
    found := lil_clay_element_box(*e, *bb);
    return bb.x, bb.y, bb.width, bb.height, found;
}

// Press/click tracking for an element id. Returns (hovered, held, clicked).
interact :: (e: Clay_ElementId) -> hov: bool, held: bool, clicked: bool {
    h := hovered(e);
    if h ui.cursor_pointer = true;
    if h && ui.pressed ui.active_id = e.id;
    held := ui.active_id == e.id && ui.down && h;
    clicked := false;
    if ui.released && ui.active_id == e.id {
        clicked = h;
        ui.active_id = 0;
    }
    return h, held, clicked;
}

ui_open :: (e: Clay_ElementId, d: Decl) {
    cd: Clay_ElementDeclaration;
    cd.id = e;
    cd.layout.layoutDirection = ifx d.col then .CLAY_TOP_TO_BOTTOM else .CLAY_LEFT_TO_RIGHT;
    cd.layout.sizing.width = to_axis(d.w);
    cd.layout.sizing.height = to_axis(d.h);
    cd.layout.padding = .{xx d.pad[0], xx d.pad[1], xx d.pad[2], xx d.pad[3]};
    cd.layout.childGap = xx d.gap;
    cd.layout.childAlignment.x = ifx d.ax == .START then Clay_LayoutAlignmentX.CLAY_ALIGN_X_LEFT else ifx d.ax == .END then .CLAY_ALIGN_X_RIGHT else .CLAY_ALIGN_X_CENTER;
    cd.layout.childAlignment.y = ifx d.ay == .START then Clay_LayoutAlignmentY.CLAY_ALIGN_Y_TOP else ifx d.ay == .END then .CLAY_ALIGN_Y_BOTTOM else .CLAY_ALIGN_Y_CENTER;
    cd.backgroundColor = color_to_clay(d.bg);
    cd.cornerRadius = .{d.radius[0], d.radius[1], d.radius[2], d.radius[3]};
    if d.border_w > 0 && d.border.a > 0 {
        bw := cast(u16) d.border_w;
        cd.border = .{color_to_clay(d.border), .{bw, bw, bw, bw, 0}};
    }
    cd.clip.horizontal = d.clip_x;
    cd.clip.vertical = d.clip_y;
    if d.clip_y || d.clip_x {
        sx, sy: float;
        lil_clay_scroll_offset(*e, *sx, *sy);
        cd.clip.childOffset = .{sx, sy};
    }
    if d.floating {
        cd.floating.attachTo = ifx d.float_to_root then Clay_FloatingAttachToElement.CLAY_ATTACH_TO_ROOT else .CLAY_ATTACH_TO_PARENT;
        cd.floating.offset = .{d.float_x, d.float_y};
        cd.floating.attachPoints = .{d.float_attach_self, d.float_attach_parent};
        cd.floating.zIndex = d.float_z;
    }
    if d.custom cd.custom.customData = d.custom;
    if d.image {
        cd.image.imageData = d.image;
        cd.backgroundColor = color_to_clay(.{1, 1, 1, d.image_opacity});   // tint
    }
    grouped := d.scale != 1 || d.opacity != 1;
    if d.shadow != .NONE || grouped {
        ext := New(Ext,, temp);
        ext.shadow = d.shadow;
        ext.scale = d.scale;
        ext.opacity = d.opacity;
        cd.userData = ext;
        // a group needs a RECTANGLE command to start from; Clay skips fully transparent backgrounds
        if grouped && cd.backgroundColor.a <= 0 && !d.image cd.backgroundColor = .{0, 0, 0, 0.01};
    }
    lil_clay_open(*cd);
}

ui_close :: () { lil_clay_close(); }

// Usage:  { box("name", .{...}); ...children... }   — closes at end of the caller's scope.
box :: (name: string, d: Decl, index := 0) -> Clay_ElementId #expand {
    e := make_id(name, index);
    ui_open(e, d);
    `defer ui_close();
    return e;
}
// An element without children: opened and closed immediately (box() would stay open until the caller's scope ends
// and swallow the following siblings).
leaf :: (name: string, d: Decl, index := 0) {
    ui_open(make_id(name, index), d);
    ui_close();
}

boxe :: (e: Clay_ElementId, d: Decl) #expand {
    ui_open(e, d);
    `defer ui_close();
}

text :: (s: string, size := TEXT_SM, color := theme.foreground, font := Font_Id.SANS, wrap := false, align := Align.START) {
    cfg: Clay_TextElementConfig;
    cfg.textColor = color_to_clay(color);
    cfg.fontId = xx font;
    cfg.fontSize = xx size;
    cfg.wrapMode = ifx wrap then Clay_TextElementConfigWrapMode.CLAY_TEXT_WRAP_WORDS else .CLAY_TEXT_WRAP_NONE;
    cfg.textAlignment = ifx align == .CENTER then Clay_TextAlignment.CLAY_TEXT_ALIGN_CENTER else ifx align == .END then .CLAY_TEXT_ALIGN_RIGHT else .CLAY_TEXT_ALIGN_LEFT;
    // Clay keeps the pointer until EndLayout → copy into temp storage.
    t := copy_temporary_string(s);
    lil_clay_text(t.data, xx t.count, *cfg);
}

icon :: (i: Icon, size := ICON_SM, color := theme.foreground) {
    text(utf8_encode(cast(u32) i), size, color, .ICONS);
}

// ---------------------------------------------------------------- motion (keyed, retargetable)

anim_key :: (name: string, index := 0) -> u64 {
    h: u64 = 1469598103934665603;
    for i: 0..name.count-1 { h ^= name[i]; h *= 1099511628211; }
    return h ^ (cast(u64) index * 0x9E3779B97F4A7C15);
}

// Tween toward `target`; retargets from the current value when target changes. Returns current value.
tween :: (key: u64, target: float, duration: float, curve := EASE_OUT, initial := -12345.0) -> float {
    a, is_new := find_or_add(*ui.anims, key);
    a.touched = true;
    if is_new {
        start := ifx initial != -12345.0 then initial else target;
        tween_set(*a.tw, start);
        if start != target tween_start(*a.tw, target, ui.now, duration * motion_slowmo, curve);
    } else if a.tw.to != target {
        tween_start(*a.tw, target, ui.now, duration * motion_slowmo, curve);
    }
    v := tween_value(*a.tw, ui.now);
    if a.tw.active ui.animating = true;
    return v;
}

spring :: (key: u64, target: float, stiffness := 500.0, initial := -12345.0) -> float {
    a, is_new := find_or_add(*ui.anims, key);
    a.touched = true;
    if is_new {
        spring_reset(*a.sp, ifx initial != -12345.0 then initial else target);
        a.sp.stiffness = stiffness / (motion_slowmo * motion_slowmo);
    }
    if a.sp.target != target spring_retarget(*a.sp, target);
    dt := cast(float) min(ui.now - ui.last_now, 50.0);
    spring_step(*a.sp, dt);
    if a.sp.active ui.animating = true;
    return a.sp.x;
}

motion_slowmo := 1.0;

// ---------------------------------------------------------------- helpers

clay_to_color :: (c: Clay_Color) -> Color { return .{c.r / 255.0, c.g / 255.0, c.b / 255.0, c.a / 255.0}; }
color_to_clay :: (c: Color) -> Clay_Color { return .{c.r * 255, c.g * 255, c.b * 255, c.a * 255}; }

to_axis :: (s: Size) -> Clay_SizingAxis {
    a: Clay_SizingAxis;
    if s.kind == {
        case .FIT;   a.type = .CLAY__SIZING_TYPE_FIT;   a.size.minMax = .{s.min, ifx s.max > 0 then s.max else FLOAT32_MAX};
        case .GROW;  a.type = .CLAY__SIZING_TYPE_GROW;  a.size.minMax = .{s.min, ifx s.max > 0 then s.max else FLOAT32_MAX};
        case .FIXED; a.type = .CLAY__SIZING_TYPE_FIXED; a.size.minMax = .{s.v, s.v};
        case .PCT;   a.type = .CLAY__SIZING_TYPE_PERCENT; a.size.percent = s.v;
    }
    return a;
}

emit_shadow :: (out: *[..] Instance, bb: Clay_BoundingBox, r: Clay_CornerRadius, kind: Shadow, clip: [4] float) {
    layer :: (dy: float, blur: float, spread: float, alpha: float) #expand {
        inst: Instance;
        inst.rect = .[bb.x - spread, bb.y + dy - spread, bb.width + 2 * spread, bb.height + 2 * spread];
        inst.color = premul(with_alpha(theme.shadow, alpha / 0.35 * theme.shadow.a / 0.35 * 0.35));
        inst.radius = .[r.topLeft + spread, r.topRight + spread, r.bottomRight + spread, r.bottomLeft + spread];
        inst.clip = .[-10000, -10000, 20000, 20000];   // shadows may extend past clip of their container
        inst.params = .[2, 0, blur, 0];
        array_add(out, inst);
    }
    if kind == {
        case .XS; layer(1, 1, 0, 0.15);
        case .SM; layer(1, 1.5, 0, 0.3); layer(1, 1, -1, 0.3);
        case .MD; layer(4, 3, -1, 0.35); layer(2, 2, -2, 0.35);
        case .LG; layer(10, 7.5, -3, 0.45); layer(4, 3, -4, 0.45);
    }
}

measure_cb :: (chars: *u8, len: s32, cfg: *Clay_TextElementConfig, out_w: *float, out_h: *float, ud: *void) #c_call {
    push_context lilac_ctx {
        s := to_string(chars, len);
        w, h := measure_text(s, cast(Font_Id) cfg.fontId, cast(float) cfg.fontSize, ui.scale, cast(float) cfg.letterSpacing);
        out_w.* = w;
        out_h.* = ifx cfg.lineHeight > 0 then cast(float) cfg.lineHeight else h;
    }
}

lilac_ctx: #Context;

// ---------------------------------------------------------------- C shim (src/c/clay_shim.c)
lil_measure_fn :: #type (chars: *u8, len: s32, cfg: *Clay_TextElementConfig, out_w: *float, out_h: *float, ud: *void) #c_call;
lil_clay_min_memory :: () -> u32 #foreign libclay;
lil_clay_init :: (memory: *void, size: u64, w: float, h: float) -> *Clay_Context #foreign libclay;
lil_clay_set_measure :: (fn: lil_measure_fn, ud: *void) #foreign libclay;
lil_clay_set_context :: (ctx: *Clay_Context) #foreign libclay;
lil_clay_set_dimensions :: (w: float, h: float) #foreign libclay;
lil_clay_set_pointer :: (x: float, y: float, down: bool) #foreign libclay;
lil_clay_update_scroll :: (drag: bool, dx: float, dy: float, dt: float) #foreign libclay;
lil_clay_begin :: () #foreign libclay;
lil_clay_end :: (out: *Clay_RenderCommandArray) #foreign libclay;
lil_clay_open :: (decl: *Clay_ElementDeclaration) #foreign libclay;
lil_clay_close :: () #foreign libclay;
lil_clay_text :: (chars: *u8, len: s32, cfg: *Clay_TextElementConfig) #foreign libclay;
lil_clay_hash :: (chars: *u8, len: s32, offset: u32, out: *Clay_ElementId) #foreign libclay;
lil_clay_pointer_over :: (id: *Clay_ElementId) -> bool #foreign libclay;
lil_clay_element_box :: (id: *Clay_ElementId, out: *Clay_BoundingBox) -> bool #foreign libclay;
lil_clay_scroll_offset :: (id: *Clay_ElementId, x: *float, y: *float) #foreign libclay;
