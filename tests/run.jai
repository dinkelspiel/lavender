// Unit tests for pure logic. Built as build/lavender-tests; run by scripts/check.sh.
#import "Basic";
#import "Math";
#load "../src/compositor/layout.jai";
#load "../src/compositor/config.jai";
#load "../src/compositor/anim.jai";
#load "../src/common/fuzzy.jai";
#load "../src/common/ini.jai";
#import "String";

failures := 0;
checks := 0;

expect :: (cond: bool, what: string, loc := #caller_location) {
    checks += 1;
    if !cond {
        failures += 1;
        print("FAIL %:%: %\n", loc.fully_pathed_filename, loc.line_number, what);
    }
}

near :: (a: float, b: float, eps := 1.0) -> bool { return abs(a - b) <= eps; }

AREA :: Rect.{0, 0, 1868, 1080};   // 1920 - 52 sidebar

main :: () {
    test_dwindle();
    test_growth();
    test_neighbors();
    test_config();
    test_anim();
    test_fuzzy();
    test_ini();
    if failures {
        print("unit tests: % of % checks FAILED\n", failures, checks);
        exit(1);
    }
    print("unit tests: OK (% checks)\n", checks);
}

test_dwindle :: () {
    m: Model;
    ws := model_ws(*m, 1);
    p := current_page(ws);
    a := model_new_win(*m);
    win_attach(a, ws, p, null, AREA, m.cfg);
    page_layout(p, AREA, m.cfg);
    G := m.cfg.gaps_out;
    expect(near(a.box.x, G) && near(a.box.w, 1868 - 2 * G), "single window fills page minus gaps_out");

    b := model_new_win(*m);
    win_attach(b, ws, p, a, AREA, m.cfg);
    page_layout(p, AREA, m.cfg);
    expect(near(a.box.x, G) && near(b.box.x + b.box.w, 1868 - G), "two windows span the page");
    expect(near(b.box.x - (a.box.x + a.box.w), 2 * m.cfg.gaps_in), "gaps_in*2 between windows");
    expect(near(b.box.x - (a.box.x + a.box.w), a.box.x), "default gap between windows equals the outer gap");
    expect(near(a.box.h, b.box.h), "side by side equal height");

    c := model_new_win(*m);
    win_attach(c, ws, p, b, AREA, m.cfg);   // b is ~909 wide, 1040 tall → stacked
    page_layout(p, AREA, m.cfg);
    expect(near(c.box.x, b.box.x) && c.box.y > b.box.y, "third splits focused vertically");
    expect(count_leaves(p.root) == 3, "3 leaves");

    win_detach(b);
    page_layout(p, AREA, m.cfg);
    expect(near(c.box.y, G) && near(c.box.h, 1080 - 2 * G), "sibling takes parent's box after close");

    node_toggle_split(c);
    page_layout(p, AREA, m.cfg);
    expect(near(c.box.x, a.box.x) && c.box.y > a.box.y, "togglesplit stacks");
}

test_growth :: () {
    m: Model;
    ws := model_ws(*m, 1);
    expect(ws_clamp_page_target(ws, 1) == 0, "cannot create page 2 when page 1 empty");
    w := model_new_win(*m);
    win_attach(w, ws, current_page(ws), null, AREA, m.cfg);
    expect(ws_clamp_page_target(ws, 1) == 1, "can create page 2 when page 1 has a window");
    expect(ws_clamp_page_target(ws, 5) == 1, "only one new page at a time");
    ws.cur_page = 1; ws_page(ws, 1);
    expect(ws.pages.count == 2, "page created");
    ws.cur_page = 0;
    ws_prune_pages(ws);
    expect(ws.pages.count == 1, "trailing empty non-current page pruned");

    expect(model_clamp_ws_target(*m, 2) == 2, "ws 2 creatable since ws1 non-empty");
    model_ws(*m, 3);
    expect(m.workspaces.count == 3, "SUPER+3 creates 1..3");
    keep := int.[1];
    model_prune_workspaces(*m, keep);
    expect(m.workspaces.count == 1, "trailing empty workspaces pruned");

    // per-workspace page memory
    ws2 := model_ws(*m, 2);
    w2 := model_new_win(*m);
    win_attach(w2, ws2, current_page(ws2), null, AREA, m.cfg);
    ws2.cur_page = 1; ws_page(ws2, 1);
    ws.cur_page = 0;
    keep2 := int.[1];
    model_prune_workspaces(*m, keep2);
    expect(ws2.cur_page == 1 && ws2.pages.count == 2, "non-visible ws keeps its current (empty) page");
}

test_neighbors :: () {
    m: Model;
    ws := model_ws(*m, 1);
    p := current_page(ws);
    a := model_new_win(*m); win_attach(a, ws, p, null, AREA, m.cfg);
    b := model_new_win(*m); win_attach(b, ws, p, a, AREA, m.cfg);
    c := model_new_win(*m); win_attach(c, ws, p, b, AREA, m.cfg);
    page_layout(p, AREA, m.cfg);
    expect(page_neighbor(p, a.box, .RIGHT) == b, "right of a is b (top)");
    expect(page_neighbor(p, c.box, .LEFT) == a, "left of c is a");
    expect(page_neighbor(p, b.box, .DOWN) == c, "below b is c");
    expect(page_neighbor(p, a.box, .LEFT) == null, "nothing left of a");
    expect(page_edge_window(p, .LEFT, 900) == a, "entering from left picks a");
    swap_wins(a, c);
    page_layout(p, AREA, m.cfg);
    expect(near(c.box.x, m.cfg.gaps_out), "swap moves c to the left slot");
}

test_config :: () {
    cfg: Config;
    config_defaults(*cfg);
    ok := config_parse(*cfg, #string END
# comment
gaps_in = 8
animations = false
terminal = alacritty
bind = SUPER SHIFT, Return, exec, foot --server
bind = SUPER, 1, workspace, 1
END);
    expect(ok, "config parses");
    expect(cfg.layout.gaps_in == 8, "gaps_in parsed");
    expect(cfg.animations == false, "animations parsed");
    expect(cfg.terminal == "alacritty", "terminal parsed");
    found := false;
    for cfg.binds if it.key == "return" && it.mods == (MOD_SUPER | MOD_SHIFT) && it.command == "exec foot --server" found = true;
    expect(found, "bind parsed with mods + args");

    g: Config; config_defaults(*g);
    config_parse(*g, "gaps = 16\naccent = #60a5fa\n");
    expect(g.layout.gaps_out == 16 && g.layout.gaps_in == 8, "gaps sets inner and outer equal");
    expect(g.active_border == 0x60a5faff, "accent drives the focused ring unless active_border is set");

    t1 := config_set_line("# mine\ngaps = 4\nterminal = foot\n", "gaps", "20");
    expect(t1 == "# mine\ngaps = 20\nterminal = foot\n", tprint("config_set_line replaces in place: %", t1));
    t2 := config_set_line("terminal = foot", "wallpaper", "preset:aurora");
    expect(t2 == "terminal = foot\nwallpaper = preset:aurora\n", tprint("config_set_line appends: %", t2));
    d: Config; config_defaults(*d); default_binds(*d);
    has :: (c: *Config, mods: u32, key: string, cmd: string) -> bool { for c.binds if it.mods == mods && it.key == key && it.command == cmd return true; return false; }
    expect(d.overview_on_tap, "tapping SUPER opens the overview / app search");
    expect(has(*d, MOD_SUPER, "left", "page prev") && has(*d, MOD_SUPER, "right", "page next"), "SUPER+←/→ change page (like a swipe)");
    expect(has(*d, MOD_SUPER | MOD_CTRL, "left", "focus left"), "focus left on SUPER+CTRL+←");
    expect(has(*d, MOD_SUPER | MOD_SHIFT, "left", "move-to-page prev") && has(*d, MOD_SUPER | MOD_SHIFT, "right", "move-to-page next"), "SUPER+SHIFT+←/→ move the window to the neighbouring page");
    expect(has(*d, MOD_SUPER | MOD_SHIFT, "3", "move-to-workspace 3"), "SUPER+SHIFT+3 moves the window to workspace 3");
    expect(has(*d, MOD_SUPER | MOD_ALT, "left", "move left"), "swap-with-neighbour on SUPER+ALT+←");

    // Settings → Shortcuts: the complete list replaces every bind line; defaults switched off; round-trips
    custom: [..] Bind;
    array_add(*custom, .{MOD_SUPER | MOD_SHIFT, "t", "exec-terminal"});
    array_add(*custom, .{0, "xf86audiomute", "exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"});
    bt := config_set_binds("# mine\nterminal = foot\nbind = SUPER, q, close\n", custom);
    rc: Config; config_defaults(*rc);
    expect(config_parse(*rc, bt), tprint("written binds parse: %", bt));
    default_binds(*rc);
    expect(rc.binds.count == 2 && has(*rc, MOD_SUPER | MOD_SHIFT, "t", "exec-terminal") && has(*rc, 0, "xf86audiomute", custom[1].command),
           tprint("only the written binds are active (% binds)", rc.binds.count));
    expect(contains(bt, "# mine") && contains(bt, "terminal = foot") && !contains(bt, "q, close"), "other lines kept, old bind lines replaced");
    bt2 := config_set_binds(bt, custom);
    expect(bt2 == bt, "writing the same list twice is stable");
    reset := config_set_binds(bt, .[], reset = true);
    rd: Config; config_defaults(*rd); config_parse(*rd, reset); default_binds(*rd);
    expect(has(*rd, MOD_SUPER, "return", "exec-terminal") && !contains(reset, "default_binds"), "reset restores the defaults");

    t3 := config_set_line("", "clock_24h", "false");
    expect(t3 == "clock_24h = false\n", tprint("config_set_line on an empty file: %", t3));
}

test_anim :: () {
    e := cubic_bezier(0.23, 1, 0.32, 1);
    expect(near(bezier_eval(e, 0), 0, 0.001) && near(bezier_eval(e, 1), 1, 0.001), "bezier endpoints");
    expect(bezier_eval(e, 0.5) > 0.8, "strong ease-out is ahead at t=.5");
    s: Spring;
    spring_reset(*s, 0);
    spring_retarget(*s, 100);
    t := 0.0;
    while t < 1000 && !spring_done(*s) { spring_step(*s, 1000.0/60.0); t += 1000.0/60.0; }
    expect(spring_done(*s) && near(s.x, 100, 0.6), "spring settles at target");
    expect(t < 600, tprint("spring settles quickly (% ms)", t));
    // velocity seed: positive initial velocity toward target settles sooner
    s2: Spring; spring_reset(*s2, 0); spring_retarget(*s2, 100); s2.v = 2.0;
    overshoot := 0.0;
    t = 0;
    while t < 1000 && !spring_done(*s2) { spring_step(*s2, 1000.0/120.0); overshoot = max(overshoot, s2.x - 100); t += 1000.0/120.0; }
    expect(overshoot < 5, "critically damped: little overshoot");
}

test_ini :: () {
    t := "[Added Associations]\ntext/plain=a.desktop;\n\n[Default Applications]\ninode/directory=thunar.desktop;\n";
    expect(ini_get(t, "Default Applications", "inode/directory") == "thunar.desktop", "ini_get reads the first list entry");
    expect(ini_get(t, "Default Applications", "text/plain") == "", "ini_get is per section");
    t2 := ini_set(t, "Default Applications", "inode/directory", "org.gnome.Nautilus.desktop");
    expect(ini_get(t2, "Default Applications", "inode/directory") == "org.gnome.Nautilus.desktop", "ini_set replaces");
    expect(ini_get(t2, "Added Associations", "text/plain") == "a.desktop", "ini_set keeps other sections");
    t3 := ini_set(t2, "Default Applications", "text/plain", "org.gnome.TextEditor.desktop");
    expect(ini_get(t3, "Default Applications", "text/plain") == "org.gnome.TextEditor.desktop", "ini_set appends to the section");
    expect(ini_get(t3, "Added Associations", "text/plain") == "a.desktop", "…not to another section");
    t4 := ini_set("", "Default Applications", "x", "y.desktop");
    expect(t4 == "[Default Applications]\nx=y.desktop\n", tprint("ini_set creates the section: %", t4));
    t5 := ini_set("[Added Associations]\nk=v\n", "Default Applications", "x", "y.desktop");
    expect(t5 == "[Added Associations]\nk=v\n\n[Default Applications]\nx=y.desktop\n", tprint("ini_set appends a new section: %", t5));
}

test_fuzzy :: () {
    expect(fuzzy_score("calculator", "calc") > fuzzy_score("calendar", "calc"), "prefix match beats partial");
    expect(fuzzy_score("calendar", "cal") > 0 && fuzzy_score("calculator", "cal") > 0, "both match a shared prefix");
    expect(fuzzy_score("gnome text editor", "gte") > 0, "word-start subsequence matches");
    expect(fuzzy_score("gnome text editor", "gte") > fuzzy_score("settings", "gte"), "word starts beat scattered letters");
    expect(fuzzy_score("firefox", "xz") == 0, "non-subsequence does not match");
    expect(fuzzy_score("foot", "foot") > fuzzy_score("foot server", "foot"), "exact/shorter ranks first");
    expect(fuzzy_score("text editor", "edit") > fuzzy_score("terminal", "edit"), "substring beats no match");
}
