// `lavender-shell --gallery`: every lilac component on one overlay surface (design review / visual regression).

gallery: struct {
    surface: *Surface;
    sw_a: bool = true;
    sw_b: bool;
    slider_v: float = 0.35;
    seg: int = 1;
    buf: Text_Buffer;
    pw: Text_Buffer;
    clicks: int;
    cal_m: int = 12;
};

gallery_create :: () {
    s := surface_new(.BAR, build_gallery);
    s.clear = premul(theme.background);
    gallery.surface = s;
    s.layer = zwlr_layer_shell_v1_get_layer_surface(wl.layer_shell, s.wl, null, ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "lavender-gallery");
    zwlr_layer_surface_v1_add_listener(s.layer, *gallery_layer_listener, s);
    zwlr_layer_surface_v1_set_size(s.layer, 880, 740);
    zwlr_layer_surface_v1_set_keyboard_interactivity(s.layer, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_ON_DEMAND);
    wl_surface_commit(s.wl);
    for "abc" array_add(*gallery.pw.data, it);
}

gallery_layer_listener := zwlr_layer_surface_v1_listener.{
    configure = (data: *void, l: *zwlr_layer_surface_v1, serial: u32, w: u32, h: u32) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            zwlr_layer_surface_v1_ack_configure(l, serial);
            s.width, s.height = xx w, xx h;
            s.configured = true; s.dirty = true;
        }
    },
    closed = (data: *void, l: *zwlr_layer_surface_v1) #c_call {},
};

build_gallery :: (s: *Surface) {
    g := *gallery;
    // keyboard input goes to the focused input
    box("g-root", .{col = true, w = GROW, h = GROW, pad = pad_all(24), gap = 18, bg = theme.background});
    {
        box("g-title", .{col = true, gap = 4});
        text("lilac components", TEXT_2XL, theme.foreground, .SANS_SEMIBOLD);
        text("shadcn/ui new-york-v4 · neutral dark · rendered with Vulkan + Clay", TEXT_SM, theme.muted_foreground);
    }
    {
        box("g-cols", .{w = GROW, h = GROW, gap = 18});
        // column 1
        {
            box("g-c1", .{col = true, w = GROW, gap = 14});
            card_begin("Buttons");
            {
                box("g-btns", .{gap = 8, w = GROW});
                if button("g-b1", "Default") g.clicks += 1;
                button("g-b2", "Secondary", .SECONDARY);
                button("g-b3", "Outline", .OUTLINE);
            }
            {
                box("g-btns2", .{gap = 8, w = GROW, ay = .CENTER});
                button("g-b4", "Ghost", .GHOST);
                button("g-b5", "Delete", .DESTRUCTIVE);
                button("g-b6", "Brand", .BRAND, .SM, lead = .ZAP);
                icon_button("g-b7", .SETTINGS, .OUTLINE);
                button("g-b8", "Disabled", .DEFAULT, .SM, disabled = true);
            }
            card_end();
            card_begin("Form");
            {
                box("g-sw", .{gap = 12, ay = .CENTER, w = GROW});
                if switch_("g-sw1", g.sw_a) g.sw_a = !g.sw_a;
                text("Wi-Fi", TEXT_SM);
                if switch_("g-sw2", g.sw_b) g.sw_b = !g.sw_b;
                text("Airplane mode", TEXT_SM);
            }
            {
                box("g-sl", .{gap = 10, ay = .CENTER, w = GROW});
                icon(.VOLUME_1, ICON_SM, theme.muted_foreground);
                v, ch := slider("g-slider", g.slider_v, brand = true);
                if ch g.slider_v = v;
                text(tprint("%\%", cast(int) (g.slider_v * 100)), TEXT_XS, theme.muted_foreground, .MONO);
            }
            input("g-in", *g.buf, "Search…");
            input("g-pw", *g.pw, "Password", password = true);
            g.seg = segmented("g-seg", string.["Saver", "Balanced", "Performance"], g.seg);
            card_end();
        }
        // column 2
        {
            box("g-c2", .{col = true, w = GROW, gap = 14});
            card_begin("Display");
            {
                box("g-badges", .{gap = 6, ay = .CENTER});
                badge("Default", .DEFAULT); badge("Secondary", .SECONDARY); badge("Outline", .OUTLINE); badge("Brand", .BRAND); badge("Error", .DESTRUCTIVE);
            }
            separator(3);
            {
                box("g-prog", .{gap = 10, ay = .CENTER, w = GROW});
                progress(0.62, 7, accent);
                spinner("g-spin");
            }
            vals: [24] float;
            for i: 0..23 vals[i] = 30 + 25 * sin(cast(float) i * 0.6) + 10 * cos(cast(float) i * 1.7);
            sparkline("g-spark", vals, GROW, 40, accent, 80);
            {
                _, clicked := list_item_begin("g-li", 0, selected = true);
                icon(.HEADPHONES, ICON_SM, accent);
                { box("g-li-t", .{col = true, w = GROW}); text("Lavender Buds", TEXT_SM); text("Connected", TEXT_XS, theme.muted_foreground); }
                badge("Connected", .BRAND, 9);
                list_item_end();
            }
            card_end();
            card_begin("Calendar");
            d := calendar("g-cal", 2026, g.cal_m, 2026, 12, 1);
            g.cal_m = clamp(g.cal_m + d, 1, 12);
            card_end();
        }
    }
}

card_begin :: (title: string) {
    e := make_id("g-card", cast(int) (anim_key(title) & 0xffff));
    ui_open(e, .{col = true, w = GROW, pad = pad_all(16), gap = 12, radius = rad_all(RADIUS_XL), bg = theme.card, border = theme.border, border_w = 1, shadow = .SM});
    text(title, TEXT_SM, theme.foreground, .SANS_SEMIBOLD);
}
card_end :: () { ui_close(); }
