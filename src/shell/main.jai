// lavender-shell — left sidebar + GNOME-style quick-settings popovers, rendered with lilac (Vulkan + Clay).
#import "Basic";
#import "Math";
#import "String";
#import "POSIX";
#import "File";
#import "File_Utilities";
#import "Hash_Table";
#import "wayland_client";
#import "clay";
#import "common";
#import "lilac";

#load "wl.jai";
#load "system.jai";
#load "bar.jai";
#load "popovers.jai";
#load "gallery.jai";
#load "capture.jai";
#load "apps.jai";
#load "sysinfo.jai";
#load "desktop.jai";
#load "overview.jai";
#load "screenshot.jai";
#load "auth.jai";
#load "lockscreen.jai";
#load "imgload.jai";
#load "prefs.jai";
#load "wallpaper.jai";
#load "settings.jai";
#load "defaults.jai";
#load "../compositor/layout.jai";   // pure: Layout_Config (shared config format)
#load "../compositor/config.jai";   // pure: the config file parser/writer the compositor uses too

shell_ctx: #Context;
shell_quit: bool;
greeter_mode: bool;
first_frame_done: bool;
shell_t0: float64;

// LAVENDER_TRACE_STARTUP=1: ms since process start at each milestone (also logged with -d)
trace :: (what: string) {
    if env("LAVENDER_TRACE_STARTUP") || log_min_level == .DEBUG log_info("startup +% ms: %", fmt_fixed(now_ms() - shell_t0, 1), what);
}

SIDEBAR_W :: 52;

// ---------------------------------------------------------------- compositor state (IPC)

Ws_Info :: struct { id: int; windows: int; pages: int; page: int; visible: bool; page_windows: [..] int; }
Out_Info :: struct { name: string; ws: int; w, h: int; scale: float = 1; focused: bool; }
Comp_State :: struct {
    active_ws: int = 1;
    workspaces: [..] Ws_Info;
    outputs: [..] Out_Info;
    connected: bool;
}

comp_output :: (name: string) -> *Out_Info {
    for * comp.outputs if it.name == name return it;
    if comp.outputs.count == 1 return *comp.outputs[0];   // single output: names may differ in tests
    return null;
}
comp_ws :: (id: int) -> *Ws_Info {
    for * comp.workspaces if it.id == id return it;
    return null;
}
comp: Comp_State;
ipc_fd: s32 = -1;
ipc_reader: Line_Reader;

ipc_connect :: () {
    path := env("LAVENDER_SOCKET");
    if !path path = ipc_socket_path(env("WAYLAND_DISPLAY"));
    ipc_fd = unix_connect(path);
    if ipc_fd < 0 { log_warn("no compositor IPC at % (workspaces unavailable)", path); return; }
    set_nonblocking(ipc_fd);
    write_all(ipc_fd, "subscribe\n");
    comp.connected = true;
}

ipc_send :: (cmd: string) {
    if ipc_fd < 0 return;
    write_all(ipc_fd, tprint("%\n", cmd));
}

ipc_on_readable :: () {
    alive := line_reader_fill(*ipc_reader, ipc_fd);
    while true {
        line, ok := line_reader_pop(*ipc_reader);
        if !ok break;
        if contains(line, "\"event\":\"lock\"") { if settings.surface settings_close(); shot_cancel(); lock_request(); continue; }
        if contains(line, "\"event\":\"config\"") { prefs_load(); prefs_applied(); continue; }
        if contains(line, "\"event\":\"settings\"") {
            j, jok := json_parse(line,, temp);
            p := ifx jok then json_text(json_field(j, "page")) else "";
            if p != "close" shot_cancel();
            if p == "close" settings_close();
            else if p settings_open(p);
            else settings_toggle();
            continue;
        }
        if contains(line, "\"event\":\"overview\"") {
            j, jok := json_parse(line,, temp);
            a := ifx jok then json_text(json_field(j, "action")) else "toggle";
            if a != "close" shot_cancel();
            if a == "open" overview_open(); else if a == "close" overview_close(); else overview_toggle();
            continue;
        }
        if contains(line, "\"event\":\"screenshot\"") {
            j, jok := json_parse(line,, temp);
            shot_request(ifx jok then json_text(json_field(j, "mode")) else "area", ifx jok then json_text(json_field(j, "output")) else "");
            continue;
        }
        if begins_with(line, "{\"ok\":true,\"windows\":") {
            j, jok := json_parse(line,, temp);
            if jok overview_on_windows(j);
            continue;
        }
        if begins_with(line, "{\"ok\":false,\"thumb_error\":") {
            j, jok := json_parse(line,, temp);
            if jok overview_on_thumb_error(j);
            continue;
        }
        if begins_with(line, "{\"ok\":true,\"thumb\":") {
            j, jok := json_parse(line,, temp);
            if jok overview_on_thumb(j);
            continue;
        }
        if !contains(line, "\"event\":\"state\"") continue;
        j, jok := json_parse(line,, temp);
        if !jok continue;
        comp.active_ws = json_int(json_field(j, "active_ws"), 1);
        // a session left locked (e.g. the previous shell crashed while locked) → lock again so it can be unlocked
        locked := json_bool(json_field(j, "locked"));
        if !locked ignore_locked_state = false;
        if locked && !auth_screen.active && !greeter_mode && !ignore_locked_state lock_now();
        for comp.outputs free(it.name);
        array_reset_keeping_memory(*comp.outputs);
        for o: json_field(j, "outputs").items {
            array_add(*comp.outputs, .{name = copy_string(json_text(json_field(o, "name"))), ws = json_int(json_field(o, "ws"), 1),
                w = json_int(json_field(o, "w")), h = json_int(json_field(o, "h")), scale = cast(float) json_num(json_field(o, "scale"), 1),
                focused = json_bool(json_field(o, "focused"))});
        }
        motion_slowmo = cast(float) json_num(json_field(j, "slowmo"), 1);   // `lavenderctl set slowmo N` slows shell motion too
        for * comp.workspaces array_free(it.page_windows);
        array_reset_keeping_memory(*comp.workspaces);
        wsl := json_field(j, "workspaces");
        if wsl.kind == .ARRAY {
            for w: wsl.items {
                wi := Ws_Info.{
                    id = json_int(json_field(w, "id")), windows = json_int(json_field(w, "windows")),
                    pages = json_int(json_field(w, "pages"), 1), page = json_int(json_field(w, "page"), 1),
                    visible = json_bool(json_field(w, "visible")),
                };
                for pw: json_field(w, "page_windows").items array_add(*wi.page_windows, cast(int) pw.n);
                array_add(*comp.workspaces, wi);
            }
        }
        surface_mark_dirty(bar_surface);
        desktop_update();
        overview_on_state();
    }
    if !alive {
        log_warn("compositor IPC closed");
        close(ipc_fd);
        ipc_fd = -1;
        comp.connected = false;
    }
}

// ---------------------------------------------------------------- system snapshot

sys: *Sys_State;
sys_empty: Sys_State;

on_sys_wake :: () {
    b: [64] u8;
    while read(sys_wake_fd, b.data, b.count) > 0 {}
    snap := sys_take_snapshot();
    if !snap return;
    old := sys;
    apply_optimistic(snap, old);
    sys = snap;
    if old != *sys_empty sys_free_snapshot(old);
    // only redraw the sidebar when something it shows changed
    sig := bar_signature();
    if sig != last_bar_sig { free(last_bar_sig); last_bar_sig = copy_string(sig); surface_mark_dirty(bar_surface); }
    if popover.surface surface_mark_dirty(popover.surface);
    for wl.outputs if it.desktop surface_mark_dirty(it.desktop);
}
last_bar_sig: string;

// Values the user just changed stay as set (optimistic) until the poller has re-read them after the action ran;
// otherwise a 1 s CPU snapshot would make switches and sliders bounce back.
optimistic_profile: string;
apply_optimistic :: (new: *Sys_State, old: *Sys_State) {
    pending :: (r: Refresh) -> bool #expand { return new.done[refresh_index(r)] < sys_issued(r); }
    if pending(.NET)   new.wifi_enabled = old.wifi_enabled;
    if pending(.BT)    new.bt_powered = old.bt_powered;
    if pending(.AUDIO) { new.volume = old.volume; new.muted = old.muted; }
    if pending(.BRIGHTNESS) new.brightness = old.brightness;
    if pending(.POWER) && optimistic_profile new.power_profile = optimistic_profile;
}

// ---------------------------------------------------------------- input routing

on_pointer_change :: (s: *Surface) {
    // hover changes on the sidebar drive tooltips (handled in bar build)
}

on_key_event :: (sym: u32, utf8: string) {
    if auth_screen.active { auth_key(sym, utf8); return; }
    if shot.phase == .SELECTING { shot_key(sym); return; }
    if settings.surface { settings_key(sym, utf8); return; }
    if overview.surface { overview_key(sym, utf8); return; }
    // keyboard is routed to the open popover (the sidebar requests exclusive focus while one is open)
    if gallery.surface && !popover.surface {
        array_add(*gallery.surface.ui.keys, .{sym = sym, utf8 = copy_string(utf8)});
        gallery.surface.dirty = true;
        return;
    }
    if !popover.surface return;
    if sym == XKB_Escape { popover_close(); return; }
    ps := popover.surface;
    array_add(*ps.ui.keys, .{sym = sym, utf8 = copy_string(utf8)});
    ps.dirty = true;
}

// ---------------------------------------------------------------- main

main :: () {
    shell_ctx = context;
    log_tag = "shell";
    signal(SIGCHLD, SIG_DFL);   // in case we inherited SIG_IGN (run_command needs waitpid)
    want_gallery := false;
    for get_command_line_arguments() {
        if it == "-d" log_min_level = .DEBUG;
        if it == "--gallery" want_gallery = true;
        if it == "--greeter" greeter_mode = true;
    }
    prefs_load();   // accent and clock format before the first frame (one small file read)
    shell_t0 = now_ms();
    sys = *sys_empty;

    if !wl_connect() exit(1);
    if !lilac_init(wl.display, asset_dir()) { log_err("lilac init failed"); exit(1); }
    trace("lilac (vulkan + fonts) ready");
    if !wl_init() exit(1);
    trace("wayland globals bound");
    auth_start();
    if greeter_mode {
        info.host = copy_string(trim(read_small_file("/proc/sys/kernel/hostname")));
    } else {
        sysinfo_load();
    }
    on_popup_done = (s: *Surface) {
        if popover.surface == s popover_close(immediate = false);
        if tooltip.surface == s tooltip_hide();
    };
    // Startup priority: put pixels on screen first; system pollers (nmcli, bluetoothctl, wpctl…) start after the
    // first frame so they don't compete with it for CPU.
    if greeter_mode greeter_start();
    else {
        ipc_connect();
        if want_gallery gallery_create();
        else bar_create();
    }
    wl_display_roundtrip(wl.display);
    trace("surfaces created");

    wl_fd := wl_display_get_fd(wl.display);
    pollers_started := false;
    while !shell_quit {
        for wl.surfaces surface_render(it);
        if !first_frame_done {
            for wl.surfaces if it.frame_pending || it.frame_cb { first_frame_done = true; trace("first frame presented"); break; }
        }
        if first_frame_done && !pollers_started && !greeter_mode { pollers_started = true; sys_start(); wallpaper_update(); app_theme_sync(); defaults_session_init(); }
        // closing surfaces are destroyed once their exit motion finished
        popover_reap();
        overview_tick();
        overview_reap();
        shot_tick();
        shot_reap();
        settings_tick();
        settings_reap();
        prefs_tick();
        desktop_reap();

        while wl_display_prepare_read(wl.display) != 0 wl_display_dispatch_pending(wl.display);
        wl_display_flush(wl.display);

        timeout := next_timeout_ms();
        fds: [6] pollfd;
        fds[0] = .{fd = wl_fd, events = POLLIN};
        fds[1] = .{fd = sys_wake_fd, events = POLLIN};
        fds[2] = .{fd = ifx ipc_fd >= 0 then ipc_fd else -1, events = POLLIN};
        fds[3] = .{fd = auth_wake_fd, events = POLLIN};
        fds[4] = .{fd = img_wake_fd, events = POLLIN};
        fds[5] = .{fd = shot_wake_fd, events = POLLIN};
        n := poll(fds.data, 6, timeout);
        if n < 0 && errno() != EINTR { wl_display_cancel_read(wl.display); break; }
        if fds[0].revents & POLLIN {
            if wl_display_read_events(wl.display) < 0 { log_err("wayland connection lost"); break; }
        } else {
            wl_display_cancel_read(wl.display);
        }
        if wl_display_dispatch_pending(wl.display) < 0 { log_err("wayland dispatch failed"); break; }
        if fds[1].revents & POLLIN on_sys_wake();
        if fds[3].revents & POLLIN auth_on_result();
        if fds[4].revents & POLLIN img_on_wake();
        if fds[5].revents & POLLIN shot_on_wake();
        if ipc_fd >= 0 && (fds[2].revents & (POLLIN | POLLHUP)) ipc_on_readable();
        timers_tick();
        reset_temporary_storage();
    }
}

// Earliest pending deadline (tooltip delay, key repeat, clock minute, popover reposition) → poll timeout.
next_timeout_ms :: () -> s32 {
    now := now_ms();
    deadline := now + 60_000.0;
    // clock: wake at the next minute boundary
    sec := current_second_of_minute();
    deadline = min(deadline, now + (60 - sec) * 1000.0 + 5);
    if tooltip_deadline > 0 deadline = min(deadline, tooltip_deadline);
    if overview.pending deadline = min(deadline, overview.pending_since + OV_CAPTURE_TIMEOUT + 1);
    if overview.surface && overview.closing deadline = min(deadline, overview.closed_at + 140 * motion_slowmo);
    shd := shot_next_deadline();    if shd > 0 deadline = min(deadline, shd);
    sd := settings_next_deadline(); if sd > 0 deadline = min(deadline, sd);
    pd := prefs_next_deadline();    if pd > 0 deadline = min(deadline, pd);
    r := key_repeat_tick();
    if r > 0 deadline = min(deadline, r);
    for wl.surfaces {
        if it.redraw_at > 0 deadline = min(deadline, it.redraw_at);
        if it.dirty && !it.frame_pending && it.configured deadline = min(deadline, max(now, it.retry_at));
    }
    return cast(s32) clamp(deadline - now, 0, 60_000);
}

last_minute := -1;
timers_tick :: () {
    m := current_minute_of_day();
    if m != last_minute {
        last_minute = m;
        surface_mark_dirty(bar_surface);
        if popover.kind == .DATE surface_mark_dirty(popover.surface);
        for wl.outputs if it.desktop surface_mark_dirty(it.desktop);
    }
    if tooltip_deadline > 0 && now_ms() >= tooltip_deadline surface_mark_dirty(bar_surface);
    for wl.surfaces if it.redraw_at > 0 && now_ms() >= it.redraw_at { it.redraw_at = 0; it.dirty = true; }
    if atlas_was_reset() for wl.surfaces it.dirty = true;   // bar build shows it and clears the deadline
}

local_time :: () -> Calendar_Time {
    return to_calendar(current_time_consensus(), .LOCAL);
}
// "13:05", or "1:05 PM" with `clock_24h = false`.
clock_text :: (t: Calendar_Time, with_suffix := true) -> string {
    if prefs.clock_24h return tprint("%:%", formatInt(t.hour, minimum_digits = 2), formatInt(t.minute, minimum_digits = 2));
    h := t.hour % 12;
    if h == 0 h = 12;
    if !with_suffix return tprint("%:%", h, formatInt(t.minute, minimum_digits = 2));
    return tprint("%:% %", h, formatInt(t.minute, minimum_digits = 2), ifx t.hour < 12 then "AM" else "PM");
}
clock_hour :: (t: Calendar_Time) -> string {
    if prefs.clock_24h return tprint("%", formatInt(t.hour, minimum_digits = 2));
    h := t.hour % 12;
    return tprint("%", ifx h == 0 then 12 else h);
}

current_second_of_minute :: () -> int { return local_time().second; }
current_minute_of_day :: () -> int { t := local_time(); return t.hour * 60 + t.minute; }
