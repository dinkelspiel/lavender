// Config file parsing (pure; tested in tests/run.jai).
// Format: `key = value`, `# comment`, `bind = MODS, KEY, command args...`, `exec_once = cmd`.

// Same bit values as WLR_MODIFIER_*.
MOD_SHIFT :u32: 1;
MOD_CTRL  :u32: 4;
MOD_ALT   :u32: 8;
MOD_SUPER :u32: 64;
MOD_PLACEHOLDER :u32: 0x8000_0000;

Bind :: struct {
    mods:    u32;
    key:     string;    // lower-case keysym name ("return", "1", "left", "xf86audioraisevolume", "mouse_down", ...)
    command: string;    // IPC command line, e.g. "workspace 3"
}

Config :: struct {
    layout:          Layout_Config;
    border_size:     float = 1;
    rounding:        float = 10;            // window corner radius (rounded-lg); 0 = square
    frame_color:     u32 = 0x0a0a0aff;      // window bezel (matches the themed terminal background)
    accent:          u32 = 0xa78bfaff;      // brand colour: shell highlights and (unless set) the focused-window ring
    active_border:   u32 = 0xa78bfaff;
    active_border_set: bool;
    inactive_border: u32 = 0xffffff1a;      // border token (white / 10 %)
    background:      u32 = 0x0e0d12ff;      // solid desktop colour, shown when no wallpaper is set
    // shell settings (lavender-shell reads the same file; the compositor ignores them)
    wallpaper:       string = "builtin:lavender";   // "" (solid colour), "builtin:<name>" or an image path
    clock_24h:       bool = true;
    dashboard:       bool = true;           // bento dashboard on empty workspaces
    idle_lock:       int = 0;               // lock after N minutes without input (0 = never)
    pointer_speed:   float = 0;             // libinput acceleration, -1 … 1
    animations:      bool = true;
    terminal:        string = "foot";
    launcher:        string = "fuzzel";
    shell_cmd:       string;            // default: <exe_dir>/lavender-shell
    gesture_fingers: int = 3;
    gesture_invert:  bool = false;
    overview_on_tap: bool = true;        // tap SUPER (mod) alone → overview / app search
    binds_defaults:  bool = true;        // add the default binds (Settings → Shortcuts writes the full list and turns this off)
    kb_layout:       string;
    kb_variant:      string;
    kb_options:      string;
    repeat_rate:     int = 25;
    repeat_delay:    int = 600;
    cursor_theme:    string;
    cursor_size:     int = 24;
    natural_scroll:  bool = true;
    tap_to_click:    bool = true;
    mod:             u32 = MOD_SUPER;
    output_scales:   [..] Output_Scale;   // `output_scale.<name> = 1.5`
    exec_once:       [..] string;
    binds:           [..] Bind;
}

Output_Scale :: struct { name: string; scale: float; }

config_output_scale :: (c: *Config, name: string) -> float {
    for c.output_scales if it.name == name return it.scale;
    return 0;
}

config_defaults :: (c: *Config) {
    c.* = .{};
    // Binds are added by default_binds() after the file is parsed, so `mod` can be changed by the user first.
}

default_binds :: (c: *Config) {
    if !c.binds_defaults return;   // the config holds the complete list (Settings → Shortcuts)
    M := c.mod;
    add :: (mods: u32, key: string, cmd: string) #expand {
        // user binds take precedence: skip if same combo exists
        for c.binds if it.mods == mods && it.key == key return;
        array_add(*c.binds, .{mods, key, cmd});
    }
    add(M, "return", "exec-terminal");
    add(M, "d", "exec-launcher");
    add(M, "q", "close");
    add(M, "f", "fullscreen");
    add(M, "v", "float");
    add(M, "j", "togglesplit");
    add(M, "left", "page prev");    add(M, "right", "page next");     // like a 3-finger swipe
    add(M, "up", "focus up");       add(M, "down", "focus down");
    add(M|MOD_SHIFT, "left", "move-to-page prev");  add(M|MOD_SHIFT, "right", "move-to-page next");   // to the neighbouring page
    add(M|MOD_SHIFT, "up", "move up");       add(M|MOD_SHIFT, "down", "move down");
    add(M|MOD_CTRL, "left", "focus left");   add(M|MOD_CTRL, "right", "focus right");
    add(M|MOD_CTRL, "up", "workspace prev"); add(M|MOD_CTRL, "down", "workspace next");
    add(M|MOD_ALT, "left", "move left");     add(M|MOD_ALT, "right", "move right");   // swap with the neighbour
    add(M, "page_up", "workspace prev"); add(M, "page_down", "workspace next");
    for i: 1..10 {
        k := ifx i == 10 then "0" else tprint("%", i);
        add(M, copy_string(k), sprint("workspace %", i));
        add(M|MOD_SHIFT, copy_string(k), sprint("move-to-workspace %", i));
    }
    add(M, "mouse_down", "workspace next");  add(M, "mouse_up", "workspace prev");
    add(M|MOD_SHIFT, "mouse_down", "page next"); add(M|MOD_SHIFT, "mouse_up", "page prev");
    add(M, "mouse_right", "page next");      add(M, "mouse_left", "page prev");
    add(M|MOD_SHIFT, "e", "quit");
    add(M, "l", "lock");
    add(M|MOD_SHIFT, "r", "reload");
    add(M, "comma", "settings");
    add(0, "print", "screenshot");
    add(MOD_SHIFT, "print", "screenshot screen");
    add(M|MOD_SHIFT, "s", "screenshot");
    add(0, "xf86audioraisevolume", "exec wpctl set-volume -l 1.5 @DEFAULT_AUDIO_SINK@ 5%+");
    add(0, "xf86audiolowervolume", "exec wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-");
    add(0, "xf86audiomute", "exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle");
    add(0, "xf86monbrightnessup", "exec brightnessctl set 5%+");
    add(0, "xf86monbrightnessdown", "exec brightnessctl set 5%-");
}

parse_mods :: (s: string) -> u32, bool {
    m: u32 = 0;
    parts := split(s, " ",, temp);
    for p: parts {
        for q: split(p, "+",, temp) {
            t := to_lower_copy(trim(q),, temp);
            if !t continue;
            if t == {
                case "super"; #through;
                case "logo";  #through;
                case "win";   m |= MOD_SUPER;
                case "shift"; m |= MOD_SHIFT;
                case "ctrl";  #through;
                case "control"; m |= MOD_CTRL;
                case "alt";   #through;
                case "mod1";  m |= MOD_ALT;
                case "mod";   #through;
                case "$mod";  m |= MOD_PLACEHOLDER;   // placeholder for configured mod, resolved later
                case; return 0, false;
            }
        }
    }
    return m, true;
}

config_parse :: (c: *Config, text: string) -> bool {
    ok := true;
    lines := split(text, "\n",, temp);
    for raw, line_no: lines {
        line := trim(raw);
        if !line || line[0] == #char "#" continue;
        eq := find_index_from_left(line, #char "=");
        if eq < 0 { log_cfg_error(line_no + 1, "expected key = value"); ok = false; continue; }
        key := trim(slice(line, 0, eq));
        val := trim(slice(line, eq + 1, line.count - eq - 1));
        b2 :: (v: string) -> bool { return v == "true" || v == "yes" || v == "1" || v == "on"; }
        if key == {
            case "gaps_in";         c.layout.gaps_in = cast(float) parse_number(val);
            case "gaps_out";        c.layout.gaps_out = cast(float) parse_number(val);
            case "gaps";            g := cast(float) parse_number(val); c.layout.gaps_out = g; c.layout.gaps_in = g / 2;
            case "border_size";     c.border_size = cast(float) parse_number(val);
            case "rounding";        c.rounding = clamp(cast(float) parse_number(val), 0, 24);
            case "frame_color";     c.frame_color = parse_color(val);
            case "accent";          c.accent = parse_color(val); if !c.active_border_set c.active_border = c.accent;
            case "wallpaper";       c.wallpaper = copy_string(val);
            case "clock_24h";       c.clock_24h = b2(val);
            case "dashboard";       c.dashboard = b2(val);
            case "idle_lock";       c.idle_lock = cast(int) parse_number(val);
            case "pointer_speed";   c.pointer_speed = clamp(cast(float) parse_number(val), -1, 1);
            case "active_border";   c.active_border = parse_color(val); c.active_border_set = true;
            case "inactive_border"; c.inactive_border = parse_color(val);
            case "background";      c.background = parse_color(val);
            case "animations";      c.animations = b2(val);
            case "terminal";        c.terminal = copy_string(val);
            case "launcher";        c.launcher = copy_string(val);
            case "shell";           c.shell_cmd = copy_string(val);
            case "gesture_fingers"; c.gesture_fingers = cast(int) parse_number(val);
            case "gesture_invert";  c.gesture_invert = b2(val);
            case "overview_on_tap"; c.overview_on_tap = b2(val);
            case "default_binds";   c.binds_defaults = b2(val);
            case "kb_layout";       c.kb_layout = copy_string(val);
            case "kb_variant";      c.kb_variant = copy_string(val);
            case "kb_options";      c.kb_options = copy_string(val);
            case "repeat_rate";     c.repeat_rate = cast(int) parse_number(val);
            case "repeat_delay";    c.repeat_delay = cast(int) parse_number(val);
            case "cursor_theme";    c.cursor_theme = copy_string(val);
            case "cursor_size";     c.cursor_size = cast(int) parse_number(val);
            case "natural_scroll";  c.natural_scroll = b2(val);
            case "tap_to_click";    c.tap_to_click = b2(val);
            case "exec_once";       array_add(*c.exec_once, copy_string(val));
            case "mod";
                m, mok := parse_mods(val);
                if mok && m c.mod = m; else { log_cfg_error(line_no + 1, "bad mod"); ok = false; }
            case "bind";
                parts := split(val, ",",, temp);
                if parts.count < 3 { log_cfg_error(line_no + 1, "bind = MODS, KEY, command [args]"); ok = false; continue; }
                mods, mok := parse_mods(parts[0]);
                if !mok { log_cfg_error(line_no + 1, "bad modifiers"); ok = false; continue; }
                if mods & MOD_PLACEHOLDER mods = (mods & ~MOD_PLACEHOLDER) | c.mod;
                k := to_lower_copy(trim(parts[1]));
                cmd_parts: [..] string;
                cmd_parts.allocator = temp;
                for i: 2..parts.count-1 { t := trim(parts[i]); if t array_add(*cmd_parts, t); }
                cmd := join(..cmd_parts, " ");
                for c.binds if it.mods == mods && it.key == k { remove it; }
                array_add(*c.binds, .{mods, k, cmd});
            case;
                if begins_with(key, "output_scale.") && key.count > 13 {
                    name := slice(key, 13, key.count - 13);
                    sc := clamp(cast(float) parse_number(val), 0.5, 4);
                    for c.output_scales if it.name == name { remove it; }
                    array_add(*c.output_scales, .{copy_string(name), sc});
                    continue;
                }
                log_cfg_error(line_no + 1, tprint("unknown key '%'", key));
                ok = false;
        }
    }
    return ok;
}

parse_number :: (s: string) -> float64 {
    v, ok := string_to_float64(s);
    if ok return v;
    i, iok := string_to_int(s);
    if iok return cast(float64) i;
    return 0;
}

// "#rrggbb", "#rrggbbaa", "0xrrggbbaa", "rgba(r,g,b,a)" (a 0..1)
parse_color :: (s: string) -> u32 {
    t := s;
    if begins_with(t, "#") t = slice(t, 1, t.count - 1);
    else if begins_with(t, "0x") t = slice(t, 2, t.count - 2);
    v: u32 = 0;
    for i: 0..t.count-1 {
        ch := t[i];
        d: u32;
        if ch >= #char "0" && ch <= #char "9" d = ch - #char "0";
        else if ch >= #char "a" && ch <= #char "f" d = ch - #char "a" + 10;
        else if ch >= #char "A" && ch <= #char "F" d = ch - #char "A" + 10;
        else return 0xff00ffff;
        v = (v << 4) | d;
    }
    if t.count == 6 v = (v << 8) | 0xff;
    return v;
}

// Parse into one of two arenas, alternating, so frequent reloads (settings sliders) never leak: the previous Config
// stays valid until the parse after next. Don't keep pointers into a Config across two reloads.
Config_Arena :: struct { pools: [2] Flat_Pool; gen: int; }

config_parse_arena :: (arena: *Config_Arena, text: string) -> Config, bool {
    arena.gen = 1 - arena.gen;
    pool := *arena.pools[arena.gen];
    reset(pool);
    c: Config;
    ok: bool;
    {
        push_allocator(flat_pool_allocator_proc, pool);
        config_defaults(*c);
        ok = config_parse(*c, text);
        default_binds(*c);
    }
    return c, ok;
}

// Set `key = value` in a config text: replaces the last line that sets `key` (keeping comments and the rest of the
// file as written), or appends it. Used by the settings dialog. Returns a new string (allocated with `context.allocator`).
config_set_line :: (text: string, key: string, value: string) -> string {
    lines := split(text, "\n",, temp);
    hit := -1;
    for raw, i: lines {
        line := trim(raw);
        if !line || line[0] == #char "#" continue;
        eq := find_index_from_left(line, #char "=");
        if eq < 0 continue;
        if trim(slice(line, 0, eq)) == key hit = i;
    }
    new_line := tprint("% = %", key, value);
    b: String_Builder;
    for raw, i: lines {
        if i == lines.count - 1 && raw == "" break;   // trailing newline
        append(*b, ifx i == hit then new_line else raw);
        append(*b, "\n");
    }
    if hit < 0 { append(*b, new_line); append(*b, "\n"); }
    return builder_to_string(*b);
}

mods_to_string :: (m: u32) -> string {
    parts: [..] string;
    parts.allocator = temp;
    if m & MOD_SUPER array_add(*parts, "SUPER");
    if m & MOD_CTRL  array_add(*parts, "CTRL");
    if m & MOD_ALT   array_add(*parts, "ALT");
    if m & MOD_SHIFT array_add(*parts, "SHIFT");
    return join(..parts, " ",, temp);
}

BINDS_HEADER :: "# Shortcuts (Settings → Shortcuts): the complete list. Defaults are off so removed shortcuts stay removed.";

// Replace every `bind =` / `default_binds =` line (and our header) with the complete list at the end of the file.
// An empty list with `reset` restores the defaults instead. Pure; unit-tested.
config_set_binds :: (text: string, binds: [] Bind, reset := false) -> string {
    b: String_Builder;
    lines := split(text, "\n",, temp);
    count := lines.count;
    if count && lines[count - 1] == "" count -= 1;
    for i: 0..count-1 {
        line := trim(lines[i]);
        if line == BINDS_HEADER continue;
        eq := find_index_from_left(line, #char "=");
        if eq > 0 && line[0] != #char "#" {
            k := trim(slice(line, 0, eq));
            if k == "bind" || k == "default_binds" continue;
        }
        append(*b, lines[i]); append(*b, "\n");
    }
    if !reset {
        print_to_builder(*b, "%\ndefault_binds = false\n", BINDS_HEADER);
        for binds print_to_builder(*b, "bind = %, %, %\n", mods_to_string(it.mods), it.key, it.command);
    }
    return builder_to_string(*b);
}

log_cfg_error :: (line: int, msg: string) {
    print("lavender: config line %: %\n", line, msg);
}

#scope_file
#import "String";
#import "Flat_Pool";
