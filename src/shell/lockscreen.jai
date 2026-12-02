// Lock screen (SUPER+L, ext-session-lock-v1 + PAM) and login screen (greetd greeter). Same design as the SUPER
// overview: blurred/ambient backdrop, 58 % dim, centred column, hero field.
//
// Motion (motion skill): content fades in 160 ms ease-out from 0.98; the backdrop is opaque from the first frame
// (no flash of the desktop). A wrong password shakes the field (decaying 8 px, 320 ms) and tints it destructive.
// Switching accounts with ←/→ is keyboard-driven → instant. The avatar ring of the selected account eases 150 ms.

Account :: struct { user: string; name: string; home: string; }

Auth_Screen :: struct {
    active:     bool;
    greeter:    bool;
    accounts:   [..] Account;
    selected:   int;
    password:   Text_Buffer;
    error:      string;
    error_at:   float64;
    shake_at:   float64;
    checking:   bool;
    succeeded:  bool;
    // lock
    lock:       *ext_session_lock_v1;
    lock_state: enum u8 { IDLE; CAPTURING; LOCKING; LOCKED; };
    backdrop:   *Image;
    surfaces:   [..] *Surface;
    opened_at:  float64;
    unlock_pending: bool;
}

ignore_locked_state: bool;   // set after we unlock until the compositor reports "locked":false

auth_screen: Auth_Screen;

// ---------------------------------------------------------------- accounts

accounts_load :: () {
    pw := read_small_file("/etc/passwd");
    for line: split(pw, "\n",, temp) {
        f := split(line, ":",, temp);
        if f.count < 7 continue;
        uid := parse_int(f[2], -1);
        shell := f[6];
        if uid < 1000 || uid >= 60000 continue;
        if ends_with(shell, "nologin") || ends_with(shell, "false") continue;
        a: Account;
        a.user = copy_string(f[0]);
        g := f[4];
        c := find_index_from_left(g, #char ",");
        if c >= 0 g = slice(g, 0, c);
        a.name = copy_string(ifx g then g else f[0]);
        a.home = copy_string(f[5]);
        array_add(*auth_screen.accounts, a);
    }
    if !auth_screen.accounts.count {
        u := env("USER");
        array_add(*auth_screen.accounts, .{user = copy_string(u), name = copy_string(u), home = copy_string(env("HOME"))});
    }
}

// ---------------------------------------------------------------- shared key handling

auth_key :: (sym: u32, utf8: string) {
    if !auth_screen.active return;
    a := *auth_screen;
    if a.checking || a.succeeded return;
    if sym == XKB_BackSpace {
        while a.password.data.count > 0 {
            c := a.password.data[a.password.data.count - 1];
            a.password.data[a.password.data.count - 1] = 0;   // don't leave secrets in the buffer
            a.password.data.count -= 1;
            if (c & 0xc0) != 0x80 break;
        }
    } else if sym == XKB_Escape {
        for * a.password.data it.* = 0;
        a.password.data.count = 0;
    } else if a.greeter && (sym == XKB_Left || sym == XKB_Right) && a.accounts.count > 1 {
        // keyboard account switch: instant (motion skill: keyboard actions aren't animated)
        a.selected = (a.selected + ifx sym == XKB_Right then 1 else a.accounts.count - 1) % a.accounts.count;
        clear_password();
        a.error = "";
    } else if sym == XKB_Return || sym == XKB_KP_Enter {
        auth_submit_password();
    } else if utf8.count && utf8[0] >= 0x20 && utf8[0] != 0x7f {
        for i: 0..utf8.count-1 array_add(*a.password.data, utf8[i]);
        if a.error a.error = "";
    }
    for a.surfaces it.dirty = true;
}

clear_password :: () {
    for * auth_screen.password.data it.* = 0;
    auth_screen.password.data.count = 0;
}

auth_submit_password :: () {
    a := *auth_screen;
    if a.checking || !a.password.data.count return;
    acc := *a.accounts[clamp(a.selected, 0, a.accounts.count - 1)];
    a.checking = true;
    a.error = "";
    pw := text_buffer_string(*a.password);
    if a.greeter auth_submit(.GREETD_LOGIN, acc.user, pw, session_command());
    else         auth_submit(.PAM, acc.user, pw);
}

session_command :: () -> string {
    c := env("LAVENDER_SESSION_CMD");
    if c return c;
    if file_exists("/usr/local/bin/lavender-session") return "/usr/local/bin/lavender-session";
    return tprint("%lavender", exe_dir());
}

// Main loop: auth worker finished.
auth_on_result :: () {
    r := auth_take_result();
    if !r.done return;
    a := *auth_screen;
    a.checking = false;
    defer free(r.message);
    if r.ok {
        a.succeeded = true;
        clear_password();
        if a.greeter {
            // greetd starts the session once we exit; the compositor quits when we do
            log_info("login ok; handing over to the session");
            shell_quit = true;
        } else {
            lock_finish();
        }
    } else {
        a.error = copy_string(ifx r.message then r.message else "Incorrect password");
        a.error_at = now_ms();
        a.shake_at = now_ms();
        clear_password();
    }
    for a.surfaces it.dirty = true;
}

// ---------------------------------------------------------------- lock (ext-session-lock)

lock_request :: () {
    a := *auth_screen;
    if a.lock_state != .IDLE || !wl.session_lock_mgr return;
    if popover.surface popover_close(immediate = true);
    if overview.surface overview_close();
    tooltip_hide();
    a.lock_state = .CAPTURING;
    // blur what's on screen *before* locking (afterwards the compositor hides it)
    o: *Output_Info;
    for comp.outputs if it.focused o = output_by_name(it.name);
    if !o && wl.outputs.count o = wl.outputs[0];
    capture_output_blurred(ifx o then o.wl else null, (img: *Image) {
        image_destroy(auth_screen.backdrop);
        auth_screen.backdrop = img;
        lock_now();
    });
}

// Lock without a capture (e.g. the compositor reports a session left locked by a crashed shell).
lock_now :: () {
    a := *auth_screen;
    if a.lock_state == .LOCKING || a.lock_state == .LOCKED return;
    a.unlock_pending = false;
    // The lock screen authenticates exactly the user running this session (getpwuid(getuid())) — never another
    // account from /etc/passwd, even if this one isn't listed there (homed, LDAP, …).
    a.greeter = false;
    for a.accounts { free(it.user); free(it.name); free(it.home); }
    array_reset(*a.accounts);
    pw := getpwuid(getuid());
    if !pw { log_err("lock: cannot resolve the current user; not locking"); return; }
    me: Account;
    me.user = copy_string(to_string(pw.pw_name));
    g := to_string(pw.pw_gecos);
    c := find_index_from_left(g, #char ",");
    if c >= 0 g = slice(g, 0, c);
    me.name = copy_string(ifx g then g else me.user);
    me.home = copy_string(to_string(pw.pw_dir));
    array_add(*a.accounts, me);
    a.selected = 0;
    a.lock_state = .LOCKING;
    a.active = true;
    a.succeeded = false;
    a.error = "";
    a.opened_at = now_ms();
    clear_password();
    a.lock = ext_session_lock_manager_v1_lock(wl.session_lock_mgr);
    ext_session_lock_v1_add_listener(a.lock, *lock_listener, null);
    for o: wl.outputs lock_surface_create(o);
}

// Monitor hotplug while locked: every output must get a lock surface (protocol), or the new one has no unlock UI.
lock_output_added :: (o: *Output_Info) {
    if auth_screen.lock && (auth_screen.lock_state == .LOCKING || auth_screen.lock_state == .LOCKED) lock_surface_create(o);
}
lock_output_removed :: (o: *Output_Info) {
    for auth_screen.surfaces if it.owner == o { surface_destroy(it); remove it; }
}

lock_surface_create :: (o: *Output_Info) {
    s := surface_new(.BAR, build_auth_screen);
    s.owner = o;
    s.clear = .[0, 0, 0, 1];
    s.lock_surf = ext_session_lock_v1_get_lock_surface(auth_screen.lock, s.wl, o.wl);
    ext_session_lock_surface_v1_add_listener(s.lock_surf, *lock_surface_listener, s);
    array_add(*auth_screen.surfaces, s);
}

lock_finish :: () {
    a := *auth_screen;
    // unlocking before `locked` arrived is a protocol error: finish when it does
    if a.lock_state != .LOCKED { a.unlock_pending = true; return; }
    for a.surfaces surface_destroy(it);
    array_reset(*a.surfaces);
    if a.lock ext_session_lock_v1_unlock_and_destroy(a.lock);
    // state lines queued before the compositor saw the unlock still say "locked": don't relock from those
    ignore_locked_state = true;
    a.lock = null;
    a.lock_state = .IDLE;
    a.active = false;
    image_destroy(a.backdrop); a.backdrop = null;
    wl_display_roundtrip(wl.display);
    log_info("unlocked");
}

lock_listener := ext_session_lock_v1_listener.{
    locked = (data: *void, l: *ext_session_lock_v1) #c_call {
        push_context shell_ctx {
            auth_screen.lock_state = .LOCKED;
            if auth_screen.unlock_pending { auth_screen.unlock_pending = false; lock_finish(); }
        }
    },
    finished = (data: *void, l: *ext_session_lock_v1) #c_call {
        push_context shell_ctx {
            // the compositor refused (another locker) or the lock ended: tear down our side
            a := *auth_screen;
            log_warn("session lock finished by compositor");
            for a.surfaces surface_destroy(it);
            array_reset(*a.surfaces);
            // after `locked`, destroy is a protocol error → unlock_and_destroy (the compositor ended it anyway)
            if a.lock_state == .LOCKED ext_session_lock_v1_unlock_and_destroy(l);
            else ext_session_lock_v1_destroy(l);
            a.lock = null;
            a.lock_state = .IDLE;
            a.active = false;
        }
    },
};

lock_surface_listener := ext_session_lock_surface_v1_listener.{
    configure = (data: *void, ls: *ext_session_lock_surface_v1, serial: u32, w: u32, h: u32) #c_call {
        push_context shell_ctx {
            s := cast(*Surface) data;
            ext_session_lock_surface_v1_ack_configure(ls, serial);
            s.width, s.height = xx w, xx h;
            s.configured = true;
            s.dirty = true;
        }
    },
};

// ---------------------------------------------------------------- greeter

greeter_start :: () {
    a := *auth_screen;
    a.greeter = true;
    a.active = true;
    a.opened_at = now_ms();
    accounts_load();
    for o: wl.outputs {
        s := surface_new(.BAR, build_auth_screen);
        s.owner = o;
        s.clear = .[0, 0, 0, 1];
        make_layer_surface(s, "lavender-greeter", 0, 1 | 2 | 4 | 8, -1,
                           ifx it_index == 0 then ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE else ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE,
                           layer = ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, output = o.wl);
        array_add(*a.surfaces, s);
    }
}

// ---------------------------------------------------------------- UI (shared)

build_auth_screen :: (s: *Surface) {
    a := *auth_screen;
    W := cast(float) s.width;
    H := cast(float) s.height;
    t := tween(anim_key("auth-in"), 1, 160, EASE_OUT, initial = 0);
    if !a.accounts.count accounts_load();
    acc := *a.accounts[clamp(a.selected, 0, a.accounts.count - 1)];

    box("au-root", .{w = GROW, h = GROW});
    // backdrop: opaque from the first frame
    {
        box("au-back", .{floating = true, float_to_root = true, float_z = -1, w = fixed(W), h = fixed(H)});
        if a.backdrop leaf("au-blur", .{w = fixed(W), h = fixed(H), image = a.backdrop});
        else leaf("au-aurora", .{w = fixed(W), h = fixed(H), bg = theme.background, custom = aurora_custom()});
        leaf("au-dim", .{floating = true, float_z = -1, float_attach_self = .CLAY_ATTACH_POINT_LEFT_TOP, float_attach_parent = .CLAY_ATTACH_POINT_LEFT_TOP,
                         w = fixed(W), h = fixed(H), bg = rgb(0x000000, ifx a.backdrop then 0.58 else 0.25)});
    }

    box("au-content", .{col = true, w = fixed(W), h = fixed(H), ax = .CENTER, ay = .CENTER, gap = 14, scale = 0.98 + 0.02 * t, opacity = t});
    tm := local_time();
    // clock (lock) / greeting (login)
    {
        box("au-clock", .{col = true, ax = .CENTER, gap = 2});
        text(clock_text(tm, with_suffix = false), 72, theme.foreground, .SANS_SEMIBOLD);
        WD :: string.["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
        text(tprint("%, % %", WD[tm.day_of_week_starting_at_0], tm.day_of_month_starting_at_0 + 1, MONTH_NAMES[tm.month_starting_at_0]), TEXT_SM, theme.muted_foreground);
    }
    vspace(28);

    // accounts: the selected one large; others as small avatars (login only)
    if a.greeter && a.accounts.count > 1 {
        box("au-accounts", .{gap = 18, ay = .END});
        for acc2, i: a.accounts {
            sel := i == a.selected;
            e := make_id("au-acc", i);
            hov, held, clicked := interact(e);
            if clicked && !a.checking { a.selected = i; clear_password(); a.error = ""; }
            ring := tween(anim_key("au-ring", i), ifx sel then 1.0 else 0.0, 150, EASE_OUT);
            sz := ifx sel then 88.0 else 56.0;
            boxe(e, .{col = true, ax = .CENTER, gap = 8, scale = press_scale(e, held), opacity = ifx sel || hov then 1.0 else 0.6});
            avatar(acc2.name, sz, ring, i);
            text(ifx sel then acc2.name else first_name(acc2.name), ifx sel then TEXT_LG else TEXT_XS, theme.foreground, ifx sel then Font_Id.SANS_SEMIBOLD else .SANS_MEDIUM);
        }
    } else {
        box("au-user", .{col = true, ax = .CENTER, gap = 8});
        avatar(acc.name, 88, 1, 0);
        text(acc.name, TEXT_LG, theme.foreground, .SANS_SEMIBOLD);
    }
    vspace(6);

    // hero password field — same component as the overview search
    shake := 0.0;
    if a.shake_at > 0 {
        k := tween(anim_key("au-shake", cast(int) a.shake_at), 0, 320, EASE_OUT, initial = 1);
        shake = 16 * k * sin((1 - k) * TAU * 3);   // the centred wrapper shows half of the padding shift
    }
    err_t := tween(anim_key("au-err"), ifx a.error then 1.0 else 0.0, 150, EASE_OUT);
    pw := text_buffer_string(*a.password);
    dots := "";
    if pw.count {
        n := 0; i := 0;
        while i < pw.count { _, adv := utf8_next(pw, i); i += adv; n += 1; }
        b: String_Builder; b.allocator = temp;
        for 1..n append(*b, "•");
        dots = builder_to_string(*b,, temp);
    }
    {
        box("au-field-wrap", .{pad = .[cast(float) max(0.0, shake), cast(float) max(0.0, -shake), 0, 0]});
        hero_field("au-field", dots, ifx a.greeter then tprint("Password for %", first_name(acc.name)) else "Password",
                   ifx a.checking then Icon.LOADER_CIRCLE else Icon.LOCK, 380, focused = !a.checking, error_t = err_t,
                   trailing = ifx a.checking then "" else "↵", busy = a.checking, blink = false);
    }
    // status line (fixed height so nothing jumps)
    {
        box("au-status", .{h = fixed(20), ax = .CENTER, ay = .CENTER});
        if a.error text(a.error, TEXT_SM, theme.destructive, .SANS_MEDIUM);
        else if a.checking text("Checking…", TEXT_SM, theme.muted_foreground);
        else if a.greeter && a.accounts.count > 1 text("← → to switch account · ↵ to sign in", TEXT_XS, theme.muted_foreground);
        else if !a.greeter text("Locked", TEXT_XS, theme.muted_foreground);
    }

    // footer: host + power (login screen)
    {
        box("au-footer", .{floating = true, float_to_root = true, float_attach_self = .CLAY_ATTACH_POINT_CENTER_BOTTOM,
                           float_attach_parent = .CLAY_ATTACH_POINT_CENTER_BOTTOM, float_y = -28, gap = 10, ay = .CENTER, opacity = t});
        icon(.MONITOR, 14, theme.muted_foreground);
        text(info.host, TEXT_XS, theme.muted_foreground, .MONO);
        if a.greeter {
            leaf("au-sep", .{w = fixed(1), h = fixed(14), bg = theme.border});
            if icon_button("au-restart", .ROTATE_CW, .GHOST, .ICON_SM, color = theme.muted_foreground) spawn_shell("systemctl reboot");
            if icon_button("au-power", .POWER, .GHOST, .ICON_SM, color = theme.muted_foreground) spawn_shell("systemctl poweroff");
        }
    }
    if a.checking ui.animating = true;   // spinner icon / status
}

avatar :: (name: string, size: float, ring: float, index: int) {
    box("au-avatar", .{w = fixed(size), h = fixed(size), radius = rad_all(size / 2), ax = .CENTER, ay = .CENTER,
                       bg = with_alpha(accent, 0.18), border = mix(with_alpha(accent, 0.35), accent, ring), border_w = 1 + ring, shadow = .LG},
        index = index);
    text(initials(name), size * 0.36, accent, .SANS_SEMIBOLD);
}

// Ambient backdrop for the login screen (nothing to blur yet): three very soft lavender/indigo glows. Static.
aurora_custom :: () -> *Custom {
    c := New(Custom,, temp);
    c.draw = (out: *[..] Instance, x: float, y: float, w: float, h: float, clip: [4] float, data: *void) {
        glow :: (cx: float, cy: float, r: float, col: Color) #expand {
            inst: Instance;
            inst.rect = .[x + cx - r, y + cy - r, 2 * r, 2 * r];
            inst.color = premul(col);
            inst.radius = .[r, r, r, r];
            inst.clip = .[-10000, -10000, 20000, 20000];
            inst.params = .[2, 0, r * 0.9, 0];
            array_add(out, inst);
        }
        glow(w * 0.22, h * 0.28, min(w, h) * 0.42, with_alpha(accent, 0.22));
        glow(w * 0.80, h * 0.72, min(w, h) * 0.46, rgb(0x6366f1, 0.18));
        glow(w * 0.62, h * 0.18, min(w, h) * 0.30, rgb(0xf0abfc, 0.10));
    };
    return c;
}
