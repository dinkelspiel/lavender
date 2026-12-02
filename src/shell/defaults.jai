// Default apps and GNOME integration.
//
// lavender uses the GNOME app stack: Nautilus for folders (`xdg-open dir`, gio, and Chromium/Firefox "Show in folder"
// via org.freedesktop.FileManager1, which Nautilus provides), and the GNOME GTK4/libadwaita file chooser for every
// open/save dialog (xdg-desktop-portal with the gnome backend; the compositor exports GTK_USE_PORTAL / GDK_DEBUG and
// the activation environment, see session_env_export in src/compositor/main.jai).
//
// Defaults live in the standard ~/.config/mimeapps.list ([Default Applications]), so gio, xdg-open and every
// toolkit agree. On the first start of a lavender session, categories without a choice get the GNOME app (if it is
// installed). Settings → Default Apps changes them; Nautilus is the default for folders and its absence is flagged.

Default_Category :: struct {
    key:      string;     // stable id
    title:    string;
    desc:     string;
    icon:     Icon;
    mimes:    [] string;  // first = the one we read the current default from
    prefer:   [] string;  // GNOME apps in order of preference (desktop ids)
}

DEFAULT_CATEGORIES :: Default_Category.[
    .{"files", "Files", "Folders, Show in folder, file manager", .FOLDER_OPEN,
      .["inode/directory"], .["org.gnome.Nautilus.desktop"]},
    .{"web", "Web", "Links and web pages", .GLOBE,
      .["x-scheme-handler/http", "x-scheme-handler/https", "text/html", "application/xhtml+xml"],
      .["org.gnome.Epiphany.desktop", "firefox.desktop", "chromium.desktop", "google-chrome.desktop", "brave-browser.desktop"]},
    .{"mail", "Mail", "mailto: links", .MAIL,
      .["x-scheme-handler/mailto"], .["org.gnome.Geary.desktop", "org.gnome.Evolution.desktop", "thunderbird.desktop"]},
    .{"text", "Text", "Plain text and code", .FILE_TEXT,
      .["text/plain", "text/markdown", "application/x-shellscript"], .["org.gnome.TextEditor.desktop", "org.gnome.gedit.desktop"]},
    .{"images", "Images", "Photos and pictures", .IMAGE,
      .["image/png", "image/jpeg", "image/gif", "image/webp", "image/svg+xml", "image/avif", "image/heic", "image/tiff", "image/bmp"],
      .["org.gnome.Loupe.desktop", "org.gnome.eog.desktop", "imv.desktop"]},
    .{"video", "Video", "Movies and clips", .FILM,
      .["video/mp4", "video/webm", "video/x-matroska", "video/quicktime", "video/x-msvideo"],
      .["org.gnome.Showtime.desktop", "org.gnome.Totem.desktop", "mpv.desktop", "vlc.desktop"]},
    .{"music", "Music", "Audio files", .MUSIC,
      .["audio/mpeg", "audio/flac", "audio/ogg", "audio/x-wav", "audio/mp4", "audio/x-opus+ogg"],
      .["org.gnome.Decibels.desktop", "org.gnome.Music.desktop", "io.bassi.Amberol.desktop", "mpv.desktop", "vlc.desktop"]},
    .{"pdf", "Documents", "PDF files", .FILE_TEXT,
      .["application/pdf"], .["org.gnome.Papers.desktop", "org.gnome.Evince.desktop", "firefox.desktop"]},
    .{"archives", "Archives", "Zip and tar files", .ARCHIVE,
      .["application/zip", "application/x-tar", "application/x-compressed-tar", "application/x-7z-compressed", "application/vnd.rar"],
      .["org.gnome.FileRoller.desktop", "org.gnome.Nautilus.desktop"]},
];

NAUTILUS_ID :: "org.gnome.Nautilus.desktop";

mimeapps_path :: () -> string {
    e := env("LAVENDER_MIMEAPPS");   // tests point this at a scratch file
    if e return e;
    home := env("XDG_CONFIG_HOME");
    if !home home = tprint("%/.config", env("HOME"));
    return tprint("%/mimeapps.list", home);
}

// Our own desktop session (not the greeter, not a test run on the developer's machine)?
in_real_session :: () -> bool {
    return !greeter_mode && !env("LAVENDER_NO_APP_THEME") && !contains(env("WLR_BACKENDS"), "headless");
}

app_by_id :: (id: string) -> *App {
    for * apps if it.id == id && it.exec return it;
    return null;
}

nautilus_installed :: () -> bool { apps_load(); return app_by_id(NAUTILUS_ID) != null; }

portal_backend_installed :: (name: string) -> bool {
    for d: string.["/usr/share/xdg-desktop-portal/portals", "/usr/local/share/xdg-desktop-portal/portals"]
        if file_exists(tprint("%/%.portal", d, name)) return true;
    return false;
}

// The current default for a category: the user's choice, else the system's (/etc/xdg, /usr/share/applications
// mimeapps.list), or "". `text` = read_mimeapps() (read once per frame).
category_default :: (text: string, c: Default_Category) -> (id: string, from_user: bool) {
    u := ini_get(text, "Default Applications", c.mimes[0]);
    if u return u, true;
    if !system_mimeapps_loaded {
        system_mimeapps_loaded = true;
        b: String_Builder;
        for string.["/etc/xdg/mimeapps.list", "/usr/local/share/applications/mimeapps.list", "/usr/share/applications/mimeapps.list"] {
            t, ok := read_entire_file(it, log_errors = false);
            if ok { append(*b, t); append(*b, "\n"); free(t); }
        }
        system_mimeapps = builder_to_string(*b);
    }
    return ini_get(system_mimeapps, "Default Applications", c.mimes[0]), false;
}
system_mimeapps: string;
system_mimeapps_loaded: bool;

// Terminal emulators (Categories=TerminalEmulator), GNOME's first.
terminal_candidates :: () -> [..] *App {
    apps_load();
    out: [..] *App;
    out.allocator = temp;
    for p: string.["org.gnome.Ptyxis.desktop", "org.gnome.Console.desktop", "foot.desktop"] { a := app_by_id(p); if a array_add(*out, a); }
    for * a: apps {
        if !a.exec || a.hidden || !has_list_item(a.categories, "TerminalEmulator") continue;
        dup := false;
        for out if it == a dup = true;
        if !dup array_add(*out, a);
    }
    return out;
}

// Apps that declare one of the category's MIME types (hidden handlers included), preferred GNOME apps first.
category_candidates :: (c: Default_Category) -> [..] *App {
    apps_load();
    out: [..] *App;
    out.allocator = temp;
    for p: c.prefer { a := app_by_id(p); if a array_add(*out, a); }
    for * a: apps {
        if !a.exec continue;
        handles := false;
        for m: c.mimes if has_list_item(a.mime, m) handles = true;
        if !handles continue;
        dup := false;
        for out if it == a dup = true;
        if !dup array_add(*out, a);
    }
    return out;
}

set_category_default :: (c: Default_Category, id: string) {
    text := read_mimeapps();
    for c.mimes text = ini_set(text, "Default Applications", it, id,, temp);
    write_mimeapps(text);
}

// Session start: categories without a choice get the most-preferred installed GNOME app. Choices we made
// ourselves (recorded in ~/.local/state/lavender/auto-defaults) are upgraded when a more-preferred app appears
// (e.g. Loupe installed after imv was picked); anything the user chose is never touched.
defaults_session_init :: () {
    if !in_real_session() return;
    apps_load();
    text := read_mimeapps();
    state_path := auto_defaults_path();
    auto, _ := read_entire_file(state_path, log_errors = false);
    changed, auto_changed := false, false;
    for c: DEFAULT_CATEGORIES {
        cur := ini_get(text, "Default Applications", c.mimes[0]);
        ours := ini_get(auto, "Auto", c.key);
        if cur && cur != ours continue;   // the user's choice (or another tool's)
        pick := "";
        for c.prefer if app_by_id(it) { pick = it; break; }
        if !pick || pick == cur continue;
        for m: c.mimes text = ini_set(text, "Default Applications", m, pick,, temp);
        auto = ini_set(auto, "Auto", c.key, pick,, temp);
        changed, auto_changed = true, true;
    }
    if changed write_mimeapps(text);
    if auto_changed {
        make_directory_if_it_does_not_exist(path_strip_filename(state_path), recursive = true);
        write_entire_file(state_path, auto);
    }
    if !nautilus_installed() log_warn("Nautilus is not installed: folders and file dialogs fall back to other apps (install `nautilus`)");
    write_portal_preferences();
}

auto_defaults_path :: () -> string {
    st := env("XDG_STATE_HOME");
    if !st st = tprint("%/.local/state", env("HOME"));
    return tprint("%/lavender/auto-defaults", st);
}

// ~/.config/xdg-desktop-portal/lavender-portals.conf (XDG_CURRENT_DESKTOP=lavender): GNOME (GTK4/libadwaita) backend
// for file dialogs and settings, wlr for screenshots/screencasts (the GNOME backend needs gnome-shell for those).
// Written once; the user's own edits are kept.
write_portal_preferences :: () {
    home := env("XDG_CONFIG_HOME");
    if !home home = tprint("%/.config", env("HOME"));
    path := tprint("%/xdg-desktop-portal/lavender-portals.conf", home);
    if file_exists(path) return;
    make_directory_if_it_does_not_exist(path_strip_filename(path), recursive = true);
    write_entire_file(path, PORTALS_CONF);
}

PORTALS_CONF :: #string END
# Written by lavender (Settings → Default Apps). Edit freely; lavender won't overwrite this file.
[preferred]
default=gnome;gtk;
org.freedesktop.impl.portal.FileChooser=gnome;gtk;
org.freedesktop.impl.portal.Settings=gnome;gtk;
org.freedesktop.impl.portal.Screenshot=wlr;
org.freedesktop.impl.portal.ScreenCast=wlr;
org.freedesktop.impl.portal.Inhibit=none;
END

read_mimeapps :: () -> string {
    text, ok := read_entire_file(mimeapps_path(), log_errors = false);
    if !ok return "";
    s := copy_string(text,, temp);
    free(text);
    return s;
}

#scope_file

write_mimeapps :: (text: string) {
    path := mimeapps_path();
    make_directory_if_it_does_not_exist(path_strip_filename(path), recursive = true);
    write_entire_file(path, text);
}

has_list_item :: (list: string, item: string) -> bool {
    for split(list, ";",, temp) if it == item return true;
    return false;
}
