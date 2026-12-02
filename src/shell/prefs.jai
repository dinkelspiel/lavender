// User settings shared with the compositor: both read ~/.config/lavender/lavender.conf (src/compositor/config.jai).
// The settings dialog edits keys with prefs_set(); writes are batched (≤ 1 per PREFS_FLUSH_MS, so slider drags don't
// hammer the disk) and followed by `reload`, after which the compositor broadcasts a `config` event to every shell.

prefs: Config;
prefs_text: string;            // the file as last read/written (comments and order are kept)
prefs_dirty_since: float64;    // 0 = nothing to write

PREFS_FLUSH_MS :: 120.0;

prefs_path :: () -> string {
    e := env("LAVENDER_CONFIG");
    if e return e;
    home := env("XDG_CONFIG_HOME");
    if !home home = tprint("%/.config", env("HOME"));
    return tprint("%/lavender/lavender.conf", home);
}

prefs_load :: () {
    if prefs_dirty_since > 0 return;   // our own unsaved edits win
    text, ok := read_entire_file(prefs_path(), log_errors = false);
    free(prefs_text);
    prefs_text = ifx ok then text else "";
    prefs_parse();
}

prefs_arena: Config_Arena;

prefs_parse :: () {
    // default binds included: the keyboard page lists every shortcut. Arena-backed: slider drags re-parse each frame.
    prefs = config_parse_arena(*prefs_arena, prefs_text);
    set_accent(prefs.accent >> 8);
}

// Change one setting: applied in memory at once (the shell redraws with it), written to disk shortly after.
prefs_set :: (key: string, value: string) {
    new_text := config_set_line(prefs_text, key, value);
    free(prefs_text);
    prefs_text = new_text;
    prefs_parse();
    if prefs_dirty_since == 0 prefs_dirty_since = now_ms();
    prefs_applied();
}

// Settings → Shortcuts: write the complete bind list (or `reset` to the defaults), applied like any other setting.
prefs_set_binds :: (binds: [] Bind, reset := false) {
    new_text := config_set_binds(prefs_text, binds, reset);   // copies the strings before the re-parse frees them
    free(prefs_text);
    prefs_text = new_text;
    prefs_parse();
    if prefs_dirty_since == 0 prefs_dirty_since = now_ms();
    prefs_applied();
}

prefs_set_bool  :: (key: string, v: bool)  { prefs_set(key, ifx v then "true" else "false"); }
prefs_set_int   :: (key: string, v: int)   { prefs_set(key, tprint("%", v)); }
prefs_set_color :: (key: string, rgb_hex: u32) { prefs_set(key, tprint("#%", formatInt(rgb_hex & 0xffffff, base = 16, minimum_digits = 6))); }

// Main loop: write batched edits and ask the compositor to re-read them.
prefs_tick :: () {
    if prefs_dirty_since == 0 || now_ms() - prefs_dirty_since < PREFS_FLUSH_MS return;
    prefs_dirty_since = 0;
    path := prefs_path();
    make_directory_if_it_does_not_exist(path_strip_filename(path), recursive = true);
    // atomic replace, unless the config is a symlink (dotfile managers): then write through the link
    lbuf: [8] u8;
    if readlink(temp_c_string(path), lbuf.data, lbuf.count) > 0 { write_entire_file(path, prefs_text); }
    else {
        tmp := tprint("%.tmp", path);
        if write_entire_file(tmp, prefs_text) rename(temp_c_string(tmp), temp_c_string(path));
    }
    ipc_send("reload");
}

// Keep GTK / libadwaita apps in step with the desktop: dark style, Geist UI font and the matching accent
// (GNOME 47+ accent names). Runs gsettings in the background, only when something changed. Never on test runs:
// the headless compositor runs on the developer's own desktop session, whose settings we must not touch.
app_theme_sync :: () {
    if greeter_mode || env("LAVENDER_NO_APP_THEME") || contains(env("WLR_BACKENDS"), "headless") return;
    NAMES :: string.["purple", "blue", "teal", "green", "yellow", "orange", "red", "pink", "slate"];
    name := "purple";
    for ACCENTS if it.hex == (prefs.accent >> 8) name = NAMES[it_index];
    if name == app_theme_synced return;
    free(app_theme_synced);
    app_theme_synced = copy_string(name);
    gs :: "gsettings set org.gnome.desktop.interface";
    spawn_shell(tprint("command -v gsettings >/dev/null || exit 0; % color-scheme prefer-dark; % gtk-theme Adwaita-dark; % accent-color %; % font-name 'Geist 11'; % monospace-font-name 'Geist Mono 10.5'",
                       gs, gs, gs, name, gs, gs));
}
app_theme_synced: string;

prefs_next_deadline :: () -> float64 {
    return ifx prefs_dirty_since > 0 then prefs_dirty_since + PREFS_FLUSH_MS else 0;
}

// Something changed (our edit or a `config` event): refresh everything that depends on settings.
prefs_applied :: () {
    wallpaper_update();
    app_theme_sync();
    for wl.surfaces it.dirty = true;
    desktop_update();
}

// ---------------------------------------------------------------- shortcut display (settings, dashboard hints)

key_display :: (k: string) -> string {
    if k == {
        case "return"; return "Enter";  case "left"; return "←"; case "right"; return "→"; case "up"; return "↑"; case "down"; return "↓";
        case "comma"; return ",";       case "period"; return "."; case "slash"; return "/"; case "space"; return "Space";
        case "page_up"; return "PgUp";  case "page_down"; return "PgDn"; case "escape"; return "Esc"; case "tab"; return "Tab";
        case "print"; return "Print";   case "delete"; return "Del"; case "minus"; return "-"; case "equal"; return "=";
        case "mouse_down"; return "Scroll ↓"; case "mouse_up"; return "Scroll ↑"; case "mouse_left"; return "Scroll ←"; case "mouse_right"; return "Scroll →";
        case "xf86audioraisevolume"; return "Volume +"; case "xf86audiolowervolume"; return "Volume −"; case "xf86audiomute"; return "Mute";
        case "xf86monbrightnessup"; return "Brightness +"; case "xf86monbrightnessdown"; return "Brightness −";
    }
    if k.count == 1 || (k[0] == #char "f" && k.count <= 3) return to_upper_copy(k,, temp);
    return k;
}

combo_keys :: (mods: u32, key: string) -> [..] string {
    keys: [..] string;
    keys.allocator = temp;
    if mods & MOD_SUPER array_add(*keys, "Super");
    if mods & MOD_CTRL  array_add(*keys, "Ctrl");
    if mods & MOD_ALT   array_add(*keys, "Alt");
    if mods & MOD_SHIFT array_add(*keys, "Shift");
    if key array_add(*keys, key_display(key));
    return keys;
}

combo_text :: (mods: u32, key: string) -> string { return join(..combo_keys(mods, key), " + ",, temp); }


// The keys of the first shortcut that runs `command` (e.g. ["Super", "R"]), or none.
bind_keys_for :: (command: string) -> [..] string {
    for prefs.binds if it.command == command return combo_keys(it.mods, it.key);
    empty: [..] string;
    return empty;
}
