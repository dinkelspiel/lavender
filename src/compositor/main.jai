// lavender — scrolling-page tiling Wayland compositor.
#import "Basic";
#import "Math";
#import "String";
#import "POSIX";
#import "File";
#import "File_Utilities";
#import "wlroots";
#import "common";

#load "listener.jai";
#load "layout.jai";
#load "config.jai";
#load "anim.jai";
#load "server.jai";
#load "output.jai";
#load "view.jai";
#load "layer.jai";
#load "input.jai";
#load "gestures.jai";
#load "commands.jai";
#load "ipc_server.jai";
#load "lock.jai";
#load "deco.jai";

VERSION :: "1.0.0";

main :: () {
    g_ctx = context;
    startup_mark("start");
    log_tag = "lavender";

    args := get_command_line_arguments();
    startup_cmds: [..] string;
    no_shell := false;
    for i: 1..args.count-1 {
        a := args[i];
        if a == "-v" || a == "--version" { print("lavender %\n", VERSION); return; }
        if a == "-d" || a == "--debug"   { log_min_level = .DEBUG; continue; }
        if a == "--no-shell"             { no_shell = true; continue; }
        if a == "--greeter"              { greeter_mode = true; continue; }
        if (a == "-s" || a == "--startup") && i + 1 < args.count { array_add(*startup_cmds, args[i + 1]); i += 1; continue; }
        if a == "-h" || a == "--help" {
            print("usage: lavender [-d] [--no-shell] [-s CMD]...\n");
            print("  env: WLR_BACKENDS=headless for testing; LAVENDER_HEADLESS_SIZE=WxH, LAVENDER_HEADLESS_SCALE=N\n");
            return;
        }
    }

    wlr_log_init(ifx log_min_level == .DEBUG then .WLR_DEBUG else .WLR_ERROR, null);

    // Reap children automatically; we never wait() on spawned clients.
    signal(SIGCHLD, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);

    load_config();
    if greeter_mode {
        // login screen: no user config, no binds (nothing to launch as the greeter user), just the greeter UI
        cfg: Config;
        config_defaults(*cfg);
        cfg.overview_on_tap = false;
        server.config = cfg;
        server.model.cfg = cfg.layout;
    }
    startup_mark("config");

    // Startup order (speed first): socket → spawn the shell → initialise wlroots → start the backend.
    // The shell's Vulkan/font init (its slow part) runs while we bring up the renderer and DRM; its first roundtrip
    // simply waits until our event loop runs.
    // wlroots picks its backend from the *parent* environment (WAYLAND_DISPLAY → nested); remember it before we
    // export our own socket for the early-spawned shell, and restore it around backend creation.
    parent_wayland := copy_string(env("WAYLAND_DISPLAY"));
    server.display = wl_display_create();
    server.loop = wl_display_get_event_loop(server.display);
    socket_name := wl_display_add_socket_auto(server.display);
    if !socket_name { log_err("failed to create wayland socket"); exit(1); }
    server.socket_name = copy_string(to_string(socket_name));

    setenv("WAYLAND_DISPLAY", socket_name, 1);
    setenv("XDG_CURRENT_DESKTOP", "lavender", 1);
    setenv("XDG_SESSION_TYPE", "wayland", 1);
    setenv("MOZ_ENABLE_WAYLAND", "1", 1);
    setenv("QT_QPA_PLATFORM", "wayland", 1);
    setenv("SDL_VIDEODRIVER", "wayland", 1);
    setenv("_JAVA_AWT_WM_NONREPARENTING", "1", 1);
    // GNOME integration: open/save dialogs go through xdg-desktop-portal (→ the GTK4/libadwaita GNOME file chooser),
    // also for GTK3 apps and GTK4 apps outside flatpak. Chromium/Firefox use the portal on their own.
    if !env("GTK_USE_PORTAL") setenv("GTK_USE_PORTAL", "1", 1);
    if !env("GDK_DEBUG") setenv("GDK_DEBUG", "portals", 1);
    // make the bundled Geist fonts visible to clients (foot, fuzzel, …) without installing them
    fc := tprint("%/config/fonts.conf", asset_dir());
    if !env("FONTCONFIG_FILE") && file_exists(fc) setenv("FONTCONFIG_FILE", temp_c_string(fc), 1);

    ipc_init();
    if !no_shell shell_supervise_start();
    startup_mark("shell spawned (early)");
    if parent_wayland setenv("WAYLAND_DISPLAY", temp_c_string(parent_wayland), 1); else unsetenv("WAYLAND_DISPLAY");
    ok := server_init();
    setenv("WAYLAND_DISPLAY", socket_name, 1);   // children launched from now on talk to us
    if !ok exit(1);
    startup_mark("wlroots initialised");
    if !wlr_backend_start(server.backend) { log_err("failed to start backend"); exit(1); }
    startup_mark("backend started");
    log_info("running on WAYLAND_DISPLAY=% (ipc %)", server.socket_name, ipc_socket_path(server.socket_name));

    if !greeter_mode {
        session_env_export(parent_wayland);
        for server.config.exec_once spawn_shell(it);
        for startup_cmds spawn_shell(it);
    }
    startup_mark("shell spawned");

    while !server.quit {
        wl_display_flush_clients(server.display);
        if wl_event_loop_dispatch(server.loop, -1) < 0 && errno() != EINTR break;
        reset_temporary_storage();
    }

    log_info("shutting down");
    session_env_stop();
    if shell_pid > 0 kill(shell_pid, 15);
    if shell_timer wl_event_source_remove(shell_timer);
    ipc_shutdown();
    wl_display_destroy_clients(server.display);
    // wlroots asserts that nobody listens on objects it destroys: remove every server-level listener first.
    // (View/Layer/Popup/Output/Keyboard listeners are removed by their own destroy handlers.)
    unlisten_all(*server.listeners);
    wlr_backend_destroy(server.backend);
    wl_display_destroy(server.display);
}

// The shell is restarted if it exits (crash or `pkill lavender-shell` after a rebuild), with backoff.
shell_pid: s32;
shell_crashes: int;
shell_last_start: float64;
shell_next_restart: float64;
shell_timer: *wl_event_source;

shell_supervise_start :: () {
    shell_pid = spawn_supervised(shell_command());
    shell_last_start = now_ms();
    shell_timer = wl_event_loop_add_timer(server.loop, (data: *void) -> s32 #c_call {
        push_context g_ctx {
            if !process_alive(shell_pid) && !server.quit && greeter_mode {
                // the greeter exits after a successful login (greetd then starts the session) → we're done
                log_info("greeter exited");
                server.quit = true;
                wl_display_terminate(server.display);
            } else if !process_alive(shell_pid) && !server.quit {
                // Restart with exponential backoff (1 s, 2 s, 4 s … 30 s), never giving up: the shell is also the
                // screen locker — a locked session must always get a working unlock UI back.
                now := now_ms();
                if shell_next_restart == 0 {
                    if now - shell_last_start > 60_000 shell_crashes = 0;
                    shell_crashes += 1;
                    delay := min(1000.0 * (1 << min(shell_crashes - 1, 5)), 30_000.0);
                    if shell_crashes <= 1 delay = 0;
                    shell_next_restart = now + delay;
                    log_warn("lavender-shell exited; restarting in % ms", cast(int) delay);
                }
                if now >= shell_next_restart {
                    shell_next_restart = 0;
                    shell_last_start = now;
                    shell_pid = spawn_supervised(shell_command());
                }
            }
            idle_lock_tick();
            // the greeter is watched closely: login → session hand-over latency is user-visible
            wl_event_source_timer_update(shell_timer, xx ifx greeter_mode then 50 else 250);
        }
        return 0;
    }, null);
    wl_event_source_timer_update(shell_timer, xx ifx greeter_mode then 50 else 1000);
}

shell_command :: () -> string {
    if greeter_mode return tprint("%lavender-shell --greeter", exe_dir());
    if server.config.shell_cmd return server.config.shell_cmd;
    return tprint("%lavender-shell", exe_dir());
}

greeter_mode: bool;

// Startup tracing (LAVENDER_TRACE_STARTUP=1 or -d): ms since process start at each milestone.
startup_t0: float64;
startup_mark :: (what: string) {
    if startup_t0 == 0 startup_t0 = now_ms();
    if env("LAVENDER_TRACE_STARTUP") || log_min_level == .DEBUG log_info("startup +% ms: %", fmt_fixed(now_ms() - startup_t0, 1), what);
}

config_path :: () -> string {
    e := env("LAVENDER_CONFIG");
    if e return e;
    home := env("XDG_CONFIG_HOME");
    if !home home = tprint("%/.config", env("HOME"));
    return tprint("%/lavender/lavender.conf", home);
}

config_arena: Config_Arena;

load_config :: () {
    path := config_path();
    text, ok := read_entire_file(path, log_errors = false);
    defer free(text);
    cfg, parsed := config_parse_arena(*config_arena, ifx ok then text else "");
    if ok {
        if !parsed log_warn("config % has errors (see above)", path);
        else log_info("loaded config %", path);
    }
    server.config = cfg;
    server.model.cfg = cfg.layout;
    deco_rebuild();
}

#scope_file
SIGPIPE :: 13;

// Lock after `idle_lock` minutes without input (unless a client inhibits idle, e.g. a video player).
idle_lock_tick :: () {
    mins := server.config.idle_lock;
    if mins <= 0 || greeter_mode || is_locked() || server.idle_locked return;
    if server.last_activity == 0 server.last_activity = now_ms();
    if server.idle_inhibit && wl_list_empty(*server.idle_inhibit.inhibitors) == 0 { server.last_activity = now_ms(); return; }
    if now_ms() - server.last_activity < mins * 60_000.0 return;
    server.idle_locked = true;
    log_info("idle for % min: locking", mins);
    ipc_broadcast_event("{\"event\":\"lock\"}");
}

// D-Bus/systemd-activated services (xdg-desktop-portal, Nautilus, …) are started by the user manager, not by us:
//  1. give them this session's Wayland socket and desktop name (activation environment),
//  2. restart portals that already run with a stale environment (e.g. after a compositor restart),
//  3. start lavender-session.target, which binds graphical-session.target: xdg-desktop-portal-gnome (the GNOME file
//     chooser) is `Requisite=graphical-session.target` and refuses to start without it. The unit is created in
//     ~/.config/systemd/user if no system copy exists; session_env_stop() (and lavender-session) stop it again.
// Only when we *are* the session: never nested or headless, which would point the developer's own desktop services
// at a test compositor.
session_env_export :: (parent_wayland: string) {
    if parent_wayland || env("LAVENDER_NO_SESSION_ENV") || headless_backend() return;
    session_env_active = true;
    vars :: "WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE XDG_SESSION_DESKTOP GTK_USE_PORTAL GDK_DEBUG FONTCONFIG_FILE MOZ_ENABLE_WAYLAND QT_QPA_PLATFORM";
    script := replace(#string SH
command -v systemctl >/dev/null || exit 0
d="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"; reload=
if ! systemctl --user cat lavender-session.target >/dev/null 2>&1; then
    mkdir -p "$d"
    printf '%s\n' '[Unit]' 'Description=lavender session' 'BindsTo=graphical-session.target' \
        'Wants=graphical-session-pre.target' 'After=graphical-session-pre.target' > "$d/lavender-session.target"
    reload=1
fi
# The portal backends are GTK apps themselves: with GDK_DEBUG=portals they would ask the portal they are about to
# provide for their own settings and stall until the 25 s D-Bus timeout. Apps get the variables, backends don't.
for u in xdg-desktop-portal-gnome xdg-desktop-portal-gtk; do
    if [ ! -f "$d/$u.service.d/lavender.conf" ]; then
        mkdir -p "$d/$u.service.d"
        printf '%s\n' '[Service]' 'UnsetEnvironment=GDK_DEBUG GTK_USE_PORTAL' > "$d/$u.service.d/lavender.conf"
        reload=1
    fi
done
[ -n "$reload" ] && systemctl --user daemon-reload
command -v dbus-update-activation-environment >/dev/null && dbus-update-activation-environment --systemd @VARS@
systemctl --user try-restart xdg-desktop-portal.service xdg-desktop-portal-gnome.service xdg-desktop-portal-gtk.service >/dev/null 2>&1
systemctl --user start lavender-session.target
SH, "@VARS@", vars);
    spawn_shell(script);
}
session_env_active: bool;

session_env_stop :: () {
    if session_env_active spawn_shell("systemctl --user stop lavender-session.target >/dev/null 2>&1");
}
