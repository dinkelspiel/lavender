// Application index (.desktop files), fuzzy search and icons for the overview's app picker.

App :: struct {
    id:        string;     // desktop file id (e.g. org.gnome.Calculator.desktop)
    name:      string;
    generic:   string;
    keywords:  string;
    exec:      string;     // field codes stripped
    icon_name: string;
    terminal:  bool;
    hidden:    bool;       // NoDisplay: not in the app picker, but may still handle files (default apps)
    mime:      string;     // MimeType list, ";"-separated
    categories: string;    // Categories list, ";"-separated
    icon:      *Image;     // loaded lazily; null → lettered tile
    icon_tried: bool;
    icon_retry_at: float64; // waiting for a background SVG → PNG conversion
    icon_tries: int;
    name_lc, generic_lc, keywords_lc, exec_lc: string;
}

apps: [..] App;
apps_loaded: bool;

apps_load :: () {
    if apps_loaded return;
    apps_loaded = true;
    dirs: [..] string;
    dirs.allocator = temp;
    home := env("XDG_DATA_HOME");
    if !home home = tprint("%/.local/share", env("HOME"));
    array_add(*dirs, home);
    data_dirs := env("XDG_DATA_DIRS");
    if !data_dirs data_dirs = "/usr/local/share:/usr/share";
    for split(data_dirs, ":",, temp) if it array_add(*dirs, it);
    // earlier dirs win (user overrides system)
    for d: dirs scan_dir(tprint("%/applications", d), "");
    // stable alphabetical base order
    quick_sort(apps, (a: App, b: App) -> s64 { return compare(a.name_lc, b.name_lc); });
    log_info("indexed % applications", apps.count);
}

#scope_file

scan_dir :: (dir: string, prefix: string) {
    Ctx :: struct { prefix: string; files: [..] string; subdirs: [..] string; }
    ctx: Ctx;
    ctx.prefix = prefix;
    visitor :: (info: *File_Visit_Info, ctx: *Ctx) {
        if info.is_directory { array_add(*ctx.subdirs, copy_string(info.full_name,, temp)); info.descend_into_directory = false; return; }
        if ends_with(info.short_name, ".desktop") array_add(*ctx.files, copy_string(info.full_name,, temp));
    }
    visit_files(dir, false, *ctx, visitor, visit_files = true, visit_directories = true, follow_directory_symlinks = true);
    for ctx.files {
        id := tprint("%1%2", prefix, path_filename(it));
        dup := false;
        for a: apps if a.id == id { dup = true; break; }
        if dup continue;
        parse_desktop(it, id);
    }
    for ctx.subdirs scan_dir(it, tprint("%1%2-", prefix, path_filename(it)));   // vendor/foo.desktop → vendor-foo.desktop
}

parse_desktop :: (path: string, id: string) {
    text, ok := read_entire_file(path, log_errors = false);
    if !ok return;
    defer free(text);
    in_entry := false;
    a: App;
    type := "";
    hidden := false;
    for raw: split(text, "\n",, temp) {
        line := trim(raw);
        if !line || line[0] == #char "#" continue;
        if line[0] == #char "[" { in_entry = line == "[Desktop Entry]"; continue; }
        if !in_entry continue;
        eq := find_index_from_left(line, #char "=");
        if eq <= 0 continue;
        k := trim(slice(line, 0, eq));
        v := trim(slice(line, eq + 1, line.count - eq - 1));
        if k == {
            case "Type";        type = v;
            case "Name";        a.name = v;
            case "GenericName"; a.generic = v;
            case "Keywords";    a.keywords = v;
            case "Exec";        a.exec = v;
            case "Icon";        a.icon_name = v;
            case "Terminal";    a.terminal = v == "true";
            case "MimeType";    a.mime = v;
            case "Categories";  a.categories = v;
            case "NoDisplay";   if v == "true" a.hidden = true;
            case "Hidden";      if v == "true" hidden = true;
        }
    }
    if hidden { array_add(*apps, .{id = copy_string(id), hidden = true}); return; }   // masks the same id in later dirs
    if type != "Application" || !a.name || !a.exec return;
    a.mime = copy_string(a.mime);
    a.categories = copy_string(a.categories);
    a.id = copy_string(id);
    a.name = copy_string(a.name);
    a.generic = copy_string(a.generic);
    a.keywords = copy_string(a.keywords);
    a.icon_name = copy_string(a.icon_name);
    a.exec = strip_field_codes(a.exec);
    a.name_lc = to_lower_copy(a.name);
    a.generic_lc = to_lower_copy(a.generic);
    a.keywords_lc = to_lower_copy(a.keywords);
    a.exec_lc = to_lower_copy(path_filename(first_word(a.exec)));
    array_add(*apps, a);
}

first_word :: (s: string) -> string {
    i := find_index_from_left(s, #char " ");
    return ifx i < 0 then s else slice(s, 0, i);
}

// Exec keys may contain %f %F %u %U %i %c %k (and %% for a literal %). We launch without files.
strip_field_codes :: (exec: string) -> string {
    b: String_Builder;
    i := 0;
    while i < exec.count {
        c := exec[i];
        if c == #char "%" && i + 1 < exec.count {
            n := exec[i + 1];
            if n == #char "%" append(*b, "%");
            i += 2;
            continue;
        }
        append(*b, c);
        i += 1;
    }
    return trim(builder_to_string(*b));
}

#scope_export

// ---------------------------------------------------------------- fuzzy matching

// fuzzy_score lives in src/common/fuzzy.jai (unit-tested)

App_Match :: struct { index: int; score: float; }

apps_search :: (query: string) -> [] App_Match {
    q := to_lower_copy(trim(query),, temp);
    out: [..] App_Match;
    out.allocator = temp;
    for a, i: apps {
        if a.hidden continue;
        s := fuzzy_score(a.name_lc, q);
        s = max(s, 0.6 * fuzzy_score(a.generic_lc, q));
        s = max(s, 0.5 * fuzzy_score(a.keywords_lc, q));
        s = max(s, 0.5 * fuzzy_score(a.exec_lc, q));
        if s > 0 array_add(*out, .{i, s});
    }
    quick_sort(out, (a: App_Match, b: App_Match) -> s64 { return ifx a.score > b.score then -1 else ifx a.score < b.score then 1 else 0; });
    // drop weak tail matches (e.g. a stray keyword hit) once there is a good one
    if out.count && out[0].score > 60 {
        cut := min(out[0].score * 0.35, 150.0);   // never cuts word/substring matches (≥ 400 − len)
        n := 0;
        while n < out.count && out[n].score >= cut n += 1;
        out.count = n;
    }
    return out;
}

app_command :: (a: *App) -> string {
    if a.terminal return tprint("foot -e %", a.exec);
    return a.exec;
}

// ---------------------------------------------------------------- icons

ICON_PX :: 96;

app_icon :: (a: *App) -> *Image {
    if a.icon_tried && !a.icon_retry_at return a.icon;
    if a.icon_retry_at && now_ms() < a.icon_retry_at { ui_redraw_at(a.icon_retry_at); return null; }
    first_try := !a.icon_tried;
    a.icon_tried = true;
    a.icon_retry_at = 0;
    path := find_icon_png(a.icon_name);
    if !path {
        // SVG-only icon (most GNOME apps): rasterise once in the background with rsvg-convert, cached on disk
        svg := find_icon_svg(a.icon_name);
        if svg && first_try && have_rsvg() {
            cache := icon_cache_path(a.icon_name);
            make_directory_if_it_does_not_exist(path_strip_filename(cache), recursive = true);
            tmp := tprint("%.tmp", cache);
            spawn_shell(tprint("rsvg-convert -w % -h % % -o % && mv % %", ICON_PX, ICON_PX, shell_quote(svg), shell_quote(tmp), shell_quote(tmp), shell_quote(cache)));
            a.icon_retry_at = now_ms() + 250;
            ui_redraw_at(a.icon_retry_at);
        } else if svg && !first_try {
            // conversion still running? try a few more times
            if !file_exists(icon_cache_path(a.icon_name)) && a.icon_tries < 8 { a.icon_tries += 1; a.icon_retry_at = now_ms() + 250; ui_redraw_at(a.icon_retry_at); }
        }
        return null;
    }
    w, h, comp: s32;
    px := stbi_load(temp_c_string(path), *w, *h, *comp, 4);
    if !px return null;
    defer stbi_image_free(px);
    // premultiply + box-scale to ICON_PX
    s := min(1.0, cast(float) ICON_PX / max(w, h));
    dw := max(1, cast(s32) (w * s)); dh := max(1, cast(s32) (h * s));
    out := NewArray(dw * dh * 4, u8,, temp);
    for y: 0..dh-1 for x: 0..dw-1 {
        sx0 := x * w / dw; sx1 := max(sx0 + 1, (x + 1) * w / dw);
        sy0 := y * h / dh; sy1 := max(sy0 + 1, (y + 1) * h / dh);
        r, g, b, al: float; n := 0;
        for yy: sy0..sy1-1 for xx_: sx0..sx1-1 {
            p := px + (yy * w + xx_) * 4;
            aa := p[3] / 255.0;
            r += p[0] * aa; g += p[1] * aa; b += p[2] * aa; al += p[3]; n += 1;
        }
        o := out.data + (y * dw + x) * 4;
        o[0] = xx (r / n); o[1] = xx (g / n); o[2] = xx (b / n); o[3] = xx (al / n);
    }
    a.icon = image_create(xx dw, xx dh, out.data);
    return a.icon;
}

icon_cache_path :: (name: string) -> string {
    base := env("XDG_CACHE_HOME");
    if !base base = tprint("%/.cache", env("HOME"));
    return tprint("%/lavender/icons/%-%.png", base, path_filename(name), ICON_PX);
}

rsvg_state := 0;   // 0 unknown, 1 yes, 2 no
have_rsvg :: () -> bool {
    if rsvg_state == 0 rsvg_state = ifx file_exists("/usr/bin/rsvg-convert") then 1 else 2;
    return rsvg_state == 1;
}

find_icon_svg :: (name: string) -> string {
    if !name return "";
    if name[0] == #char "/" return ifx ends_with(name, ".svg") && file_exists(name) then name else "";
    for th: string.["hicolor", "Adwaita", "breeze", "Papirus"] {
        for sub: string.["scalable/apps", "symbolic/apps"] {
            p := tprint("/usr/share/icons/%/%/%.svg", th, sub, name);
            if file_exists(p) return p;
            p = tprint("/usr/share/icons/%/%/%-symbolic.svg", th, sub, name);
            if file_exists(p) return p;
        }
    }
    p := tprint("/usr/share/pixmaps/%.svg", name);
    if file_exists(p) return p;
    return "";
}

find_icon_png :: (name: string) -> string {
    if !name return "";
    cached := icon_cache_path(name);
    if file_exists(cached) return cached;
    if name[0] == #char "/" return ifx ends_with(name, ".png") && file_exists(name) then name else "";
    themes := string.["hicolor", "Adwaita", "AdwaitaLegacy", "breeze", "Papirus"];
    sizes := string.["128x128", "96x96", "256x256", "64x64", "512x512", "48x48", "scalable"];
    for base: string.["/usr/share/icons", "/usr/local/share/icons", tprint("%/.local/share/icons", env("HOME"))] {
        for th: themes for sz: sizes {
            p := tprint("%/%/%/apps/%.png", base, th, sz, name);
            if file_exists(p) return p;
        }
    }
    p := tprint("/usr/share/pixmaps/%.png", name);
    if file_exists(p) return p;
    return "";
}

#scope_file
#import "Sort";
#import "stb_image";
