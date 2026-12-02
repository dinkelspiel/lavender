// System state backends. Two threads, never the Wayland thread:
//   poller  — reads /proc, /sys and runs cheap query commands on a schedule, publishes snapshots
//   actions — runs user-triggered (possibly slow) commands: nmcli connect, bluetoothctl connect, …
// The main thread is woken through `sys_wake_fd` and takes the latest snapshot with sys_take_snapshot().

Network :: struct { ssid: string; signal: int; secure: bool; in_use: bool; known: bool; }
Bt_Device :: struct { mac: string; name: string; connected: bool; paired: bool; icon: string; }
Sink :: struct { id: int; name: string; is_default: bool; }

Sys_State :: struct {
    version:        u64;
    cpu:            float;              // 0..100
    cpu_hist:       [60] float;
    mem_used, mem_total, swap_used, swap_total: u64;   // bytes
    mem_hist:       [60] float;         // percent
    load1:          float;
    uptime_s:       float64;
    disk_used, disk_total: u64;     // bytes, filesystem of /
    temp_c:         float;              // -1 if unknown

    bat_present:    bool;
    bat_pct:        int;
    bat_status:     string;             // Charging, Discharging, Full, Not charging
    bat_minutes:    int;                // -1 unknown
    ac_online:      bool;
    has_ppd:        bool;
    power_profile:  string;             // power-saver, balanced, performance

    bl_present:     bool;
    brightness:     float;              // 0..1

    audio_ok:       bool;
    volume:         float;              // 0..1.5
    muted:          bool;
    sinks:          [..] Sink;

    nm_ok:          bool;
    wifi_dev:       string;
    wifi_enabled:   bool;
    wifi_ssid:      string;             // connected SSID or ""
    wifi_signal:    int;
    wifi_ip:        string;
    wired:          bool;
    wired_name:     string;
    networks:       [..] Network;
    wifi_scanning:  bool;
    wifi_connecting: string;            // SSID being connected

    bt_ok:          bool;               // a controller exists
    bt_powered:     bool;
    bt_devices:     [..] Bt_Device;
    bt_scanning:    bool;
    bt_busy:        string;             // MAC being (dis)connected

    last_error:     string;

    // done[i] counts completed user actions in category i whose effect has been re-polled
    // (the main thread keeps optimistic values until done catches up with what it issued).
    done:           [REFRESH_COUNT] u64;
}

REFRESH_COUNT :: 5;
refresh_index :: (r: Refresh) -> int {
    for i: 0..REFRESH_COUNT-1 if (cast(u8) r) & (cast(u8) 1 << i) return i;
    return 0;
}

sys_wake_fd: s32 = -1;      // read end, polled by the main loop

sys_start :: () {
    fds: [2] s32;
    pipe2(*fds, O_CLOEXEC | O_NONBLOCK);
    sys_wake_fd = fds[0];
    wake_write_fd = fds[1];
    init(*state_mutex);
    for * queues { init(*it.mutex); init(*it.sem); }
    for * cat_pools set_allocators(it);
    thread_init(*poll_thread, poller_proc);
    thread_start(*poll_thread);
    // two action runners: slow ones (nmcli connect, bluetooth pairing/scans) never delay volume/brightness
    thread_init(*action_threads[0], action_proc);
    action_threads[0].data = *queues[0];
    thread_start(*action_threads[0]);
    thread_init(*action_threads[1], action_proc);
    action_threads[1].data = *queues[1];
    thread_start(*action_threads[1]);
}

// Main thread: returns the newest snapshot (owned by caller until the next call) or null if none.
sys_take_snapshot :: () -> *Sys_State {
    lock(*state_mutex);
    defer unlock(*state_mutex);
    s := published;
    published = null;
    return s;
}

sys_free_snapshot :: (s: *Sys_State) {
    if !s return;
    snap := cast(*Snapshot) s;
    release(*snap.pool);
    free(snap);
}

// Queue a command for the action thread. `refresh` = which category to re-poll afterwards.
Refresh :: enum_flags u8 { NET; BT; AUDIO; BRIGHTNESS; POWER; }

// Returns the per-category sequence number of this action (see Sys_State.done).
// `coalesce_key`: a queued, not yet started action with the same key is replaced (slider drags).
sys_action :: (refresh: Refresh, args: ..string, coalesce_key := "") -> u64 {
    q := ifx refresh & (.NET | .BT) then *queues[1] else *queues[0];
    a: Action;
    a.refresh = refresh;
    a.key = copy_string(coalesce_key);
    for args array_add(*a.args, copy_string(it));
    lock(*q.mutex);
    replaced := false;
    if coalesce_key {
        for * q.items if it.key == coalesce_key {
            free_action(it);
            it.* = a;
            replaced = true;
            break;
        }
    }
    if !replaced array_add(*q.items, a);
    unlock(*q.mutex);
    idx := refresh_index(refresh);
    issued[idx] += 1;
    if !replaced signal(*q.sem);
    else { lock(*state_mutex); done_pending[idx] += 1; unlock(*state_mutex); }   // the replaced one never runs
    return issued[idx];
}

// How many actions the main thread issued per category (compare with Sys_State.done).
sys_issued :: (r: Refresh) -> u64 { return issued[refresh_index(r)]; }
issued: [REFRESH_COUNT] u64;   // main thread only

// Ask the poller to refresh categories as soon as possible (e.g. popover opened).
sys_poke :: (r: Refresh) {
    lock(*state_mutex);
    poke_flags |= r;
    unlock(*state_mutex);
}

// Mark transient UI state immediately (scanning, connecting) so the popover can show spinners.
sys_set_busy :: (wifi_connecting := "", bt_busy := "", wifi_scanning := false, bt_scanning := false) {
    lock(*state_mutex);
    if wifi_connecting { free(busy_wifi); busy_wifi = copy_string(wifi_connecting); }
    if bt_busy { free(busy_bt); busy_bt = copy_string(bt_busy); }
    if wifi_scanning busy_wifi_scan_until = now_ms() + 4000;
    if bt_scanning busy_bt_scan_until = now_ms() + 10000;
    unlock(*state_mutex);
}

#scope_file

Action :: struct { args: [..] string; refresh: Refresh; key: string; }
Action_Queue :: struct { mutex: Mutex; sem: Semaphore; items: [..] Action; }

free_action :: (a: *Action) {
    for a.args free(it);
    array_free(a.args);
    free(a.key);
}

state_mutex: Mutex;
queues: [2] Action_Queue;     // 0: fast (audio, brightness, power)  1: slow (network, bluetooth)
poll_thread: Thread;
action_threads: [2] Thread;
done_pending: [REFRESH_COUNT] u64;   // completed actions (under state_mutex), published after a re-poll

// Strings/arrays a category owns live in that category's pool, released before the category is re-polled.
// This keeps the long-running poller from leaking on every poll.
CAT_BAT :: 0; CAT_PPD :: 1; CAT_AUDIO :: 2; CAT_NET :: 3; CAT_BT :: 4;
cat_pools: [5] Pool;
in_category :: (cat: int, body: Code) #expand {
    release(*cat_pools[cat]);
    push_allocator(pool_allocator_proc, *cat_pools[cat]);
    #insert body;
}
wake_write_fd: s32 = -1;
published: *Sys_State;
poke_flags: Refresh;
busy_wifi: string;
busy_bt: string;
busy_wifi_scan_until: float64;
busy_bt_scan_until: float64;
last_error: string;

cur: Sys_State;   // poller-owned

// ---------------------------------------------------------------- poller

poller_proc :: (t: *Thread) -> s64 {
    cur.temp_c = -1;
    cur.bat_minutes = -1;
    next: [8] float64;   // per category next-due time
    CPU :: 0; MEM :: 1; BAT :: 2; BL :: 3; AUDIO :: 4; NET :: 5; BT :: 6; PPD :: 7;
    interval :: float64.[1000, 2000, 10000, 2000, 2000, 5000, 5000, 30000];
    have_ppd := file_exists("/usr/bin/powerprofilesctl");
    cur.has_ppd = have_ppd;
    while true {
        now := now_ms();
        lock(*state_mutex);
        pk := poke_flags;
        poke_flags = 0;
        dc := done_pending;     // actions finished before these pokes → their effect is visible after this pass
        unlock(*state_mutex);
        if pk & .NET        next[NET] = 0;
        if pk & .BT         next[BT] = 0;
        if pk & .AUDIO      next[AUDIO] = 0;
        if pk & .BRIGHTNESS next[BL] = 0;
        if pk & .POWER      { next[BAT] = 0; next[PPD] = 0; }

        changed := false;
        // next-due times use the clock *after* each poll, so a slow command doesn't make its category due again at once
        if now >= next[CPU]   { poll_cpu();   next[CPU] = now_ms() + interval[CPU]; changed = true; }
        if now >= next[MEM]   { poll_mem();   next[MEM] = now_ms() + interval[MEM]; changed = true; }
        if now >= next[BAT]   { in_category(CAT_BAT, #code poll_battery()); next[BAT] = now_ms() + interval[BAT]; changed = true; }
        if now >= next[BL]    { poll_backlight(); next[BL] = now_ms() + interval[BL]; changed = true; }
        if now >= next[AUDIO] { in_category(CAT_AUDIO, #code poll_audio()); next[AUDIO] = now_ms() + interval[AUDIO]; changed = true; }
        if now >= next[NET]   { in_category(CAT_NET, #code poll_net()); next[NET] = now_ms() + interval[NET]; changed = true; }
        if now >= next[BT]    { in_category(CAT_BT, #code poll_bt()); next[BT] = now_ms() + interval[BT]; changed = true; }
        if have_ppd && now >= next[PPD] { in_category(CAT_PPD, #code poll_ppd()); next[PPD] = now_ms() + interval[PPD]; changed = true; }
        if changed { cur.done = dc; publish(); }
        reset_temporary_storage();
        // sleep until the next due item (max 250ms so pokes are picked up quickly)
        sleep_milliseconds(100);
    }
    return 0;
}

publish :: () {
    lock(*state_mutex);
    cur.wifi_connecting = busy_wifi;
    cur.bt_busy = busy_bt;
    cur.wifi_scanning = now_ms() < busy_wifi_scan_until;
    cur.bt_scanning = now_ms() < busy_bt_scan_until;
    cur.last_error = last_error;
    cur.version += 1;
    if published sys_free_snapshot(published);
    published = deep_copy(*cur);
    unlock(*state_mutex);
    b: u8 = 1;
    write(wake_write_fd, *b, 1);
}

Snapshot :: struct { state: Sys_State; pool: Pool; }   // state first: *Sys_State == *Snapshot

deep_copy :: (s: *Sys_State) -> *Sys_State {
    snap := New(Snapshot);
    set_allocators(*snap.pool);
    push_allocator(pool_allocator_proc, *snap.pool);
    d := *snap.state;
    d.* = s.*;
    cs :: (x: string) -> string #expand { return copy_string(x); }
    d.bat_status = cs(s.bat_status);
    d.power_profile = cs(s.power_profile);
    d.wifi_dev = cs(s.wifi_dev); d.wifi_ssid = cs(s.wifi_ssid); d.wifi_ip = cs(s.wifi_ip); d.wired_name = cs(s.wired_name);
    d.wifi_connecting = cs(s.wifi_connecting); d.bt_busy = cs(s.bt_busy); d.last_error = cs(s.last_error);
    empty_sinks: [..] Sink; empty_nets: [..] Network; empty_bt: [..] Bt_Device;
    d.sinks = empty_sinks; d.networks = empty_nets; d.bt_devices = empty_bt;
    for s.sinks { x := it; x.name = cs(it.name); array_add(*d.sinks, x); }
    for s.networks { x := it; x.ssid = cs(it.ssid); array_add(*d.networks, x); }
    for s.bt_devices { x := it; x.mac = cs(it.mac); x.name = cs(it.name); x.icon = cs(it.icon); array_add(*d.bt_devices, x); }
    return d;
}

run :: (args: ..string) -> string, ok: bool {
    // command output is per-iteration scratch: temp storage (reset every poll pass)
    push_allocator(temp);
    res, out, err := run_command(..args, capture_and_return_output = true, timeout_ms = 3000);
    ok := res.type == .EXITED && res.exit_code == 0;
    return out, ok;
}

read_file_trim :: (path: string) -> string, bool {
    s, ok := read_small_file(path);
    if !ok return "", false;
    return trim(s), true;
}

push_hist :: (h: *[60] float, v: float) {
    for i: 0..58 h.*[i] = h.*[i + 1];
    h.*[59] = v;
}

prev_idle, prev_total: u64;

poll_cpu :: () {
    s, ok := read_small_file("/proc/stat");
    if !ok return;
    line := s;
    nl := find_index_from_left(s, #char "\n");
    if nl >= 0 line = slice(s, 0, nl);
    parts := split(line, " ",, temp);
    vals: [..] u64;
    vals.allocator = temp;
    for parts { if it && it != "cpu" { v, k := string_to_int(it); if k array_add(*vals, cast(u64) v); } }
    if vals.count < 5 return;
    total: u64;
    for vals total += it;
    idle := vals[3] + vals[4];   // idle + iowait
    if prev_total > 0 && total > prev_total {
        dt := cast(s64) (total - prev_total);
        di := cast(s64) idle - cast(s64) prev_idle;     // iowait can go backwards (proc(5)) → signed, clamped
        cur.cpu = clamp(100.0 * (1.0 - cast(float) di / cast(float) dt), 0, 100);
    }
    prev_idle, prev_total = idle, total;
    push_hist(*cur.cpu_hist, cur.cpu);
    up, uok := read_file_trim("/proc/uptime");
    if uok { p := split(up, " ",, temp); if p.count cur.uptime_s = parse_float(p[0]); }
    la, lok := read_file_trim("/proc/loadavg");
    if lok { p := split(la, " ",, temp); if p.count cur.load1 = parse_float(p[0]); }
    // CPU temperature: first thermal zone of type x86_pkg_temp/cpu, else zone0
    t, tok := read_file_trim("/sys/class/thermal/thermal_zone0/temp");
    cur.temp_c = ifx tok then parse_float(t) / 1000.0 else -1.0;
}

poll_mem :: () {
    s, ok := read_small_file("/proc/meminfo");
    if !ok return;
    get :: (key: string) -> u64 #expand {
        i := find_index_from_left(s, key);
        if i < 0 return 0;
        rest := slice(s, i + key.count, s.count - i - key.count);
        rest = trim_left(rest, " :");
        e := find_index_from_left(rest, #char " ");
        v, k := string_to_int(slice(rest, 0, e));
        return cast(u64) v * 1024;
    }
    total := get("MemTotal:");
    avail := get("MemAvailable:");
    st := get("SwapTotal:");
    sf := get("SwapFree:");
    cur.mem_total = total;
    cur.mem_used = total - avail;
    cur.swap_total = st;
    cur.swap_used = st - sf;
    push_hist(*cur.mem_hist, ifx total then 100.0 * cast(float) cur.mem_used / cast(float) total else 0);
    sv: Statvfs;
    if statvfs("/", *sv) == 0 {
        cur.disk_total = sv.f_blocks * sv.f_frsize;
        cur.disk_used = (sv.f_blocks - sv.f_bfree) * sv.f_frsize;
    }
}

first_dir_entry :: (dir: string, prefix: string) -> string {
    found := "";
    visitor :: (info: *File_Visit_Info, data: *[2] string) {
        if begins_with(info.short_name, data.*[0]) && !data.*[1] data.*[1] = copy_string(info.full_name,, temp);
    }
    d: [2] string;
    d[0] = prefix;
    visit_files(dir, false, *d, visitor, visit_files = true, visit_directories = true, follow_directory_symlinks = true);
    return d[1];
}

// First power supply whose `type` file matches (Battery, Mains). Names vary: BAT0, test_battery, ACAD, AC0…
supply_of_type :: (want: string) -> string {
    found := "";
    visitor :: (info: *File_Visit_Info, data: *[2] string) {
        if data.*[1] return;
        t, ok := read_file_trim(tprint("%/type", info.full_name));
        if ok && t == data.*[0] data.*[1] = copy_string(info.full_name,, temp);
    }
    d: [2] string;
    d[0] = want;
    visit_files("/sys/class/power_supply", false, *d, visitor, visit_files = true, visit_directories = true, follow_directory_symlinks = true);
    return d[1];
}

poll_battery :: () {
    cur.bat_status = "";
    bat := supply_of_type("Battery");
    cur.bat_present = bat != "";
    if cur.bat_present {
        cap, _ := read_file_trim(tprint("%/capacity", bat));
        cur.bat_pct = parse_int(cap);
        st, _ := read_file_trim(tprint("%/status", bat));
        cur.bat_status = copy_string(st);
        // energy_now / power_now (µWh, µW) or charge_now / current_now (µAh, µA)
        en, eok := read_file_trim(tprint("%/energy_now", bat));
        pw, pok := read_file_trim(tprint("%/power_now", bat));
        ef, fok := read_file_trim(tprint("%/energy_full", bat));
        if !eok { en, eok = read_file_trim(tprint("%/charge_now", bat)); pw, pok = read_file_trim(tprint("%/current_now", bat)); ef, fok = read_file_trim(tprint("%/charge_full", bat)); }
        cur.bat_minutes = -1;
        if eok && pok {
            p := parse_float(pw);
            if p > 0 {
                if st == "Discharging" cur.bat_minutes = cast(int) (parse_float(en) / p * 60);
                else if st == "Charging" && fok cur.bat_minutes = cast(int) ((parse_float(ef) - parse_float(en)) / p * 60);
            }
        }
    }
    ac := supply_of_type("Mains");
    if ac { o, _ := read_file_trim(tprint("%/online", ac)); cur.ac_online = o == "1"; }
}

poll_ppd :: () {
    cur.power_profile = "";
    out, ok := run("powerprofilesctl", "get");
    if ok cur.power_profile = copy_string(trim(out));
    else cur.has_ppd = false;
}

dir_has_entries :: (dir: string) -> bool {
    found := false;
    visitor :: (info: *File_Visit_Info, found: *bool) { found.* = true; info.descend_into_directory = false; }
    visit_files(dir, false, *found, visitor, visit_files = true, visit_directories = true, follow_directory_symlinks = false);
    return found;
}

// LAVENDER_BACKLIGHT_DIR points at a directory with `brightness` + `max_brightness` (tests / unusual setups).
backlight_dir :: () -> string {
    o := env("LAVENDER_BACKLIGHT_DIR");
    if o return o;
    return first_dir_entry("/sys/class/backlight", "");
}

poll_backlight :: () {
    bl := backlight_dir();
    cur.bl_present = bl != "";
    if !bl return;
    b, _ := read_file_trim(tprint("%/brightness", bl));
    m, _ := read_file_trim(tprint("%/max_brightness", bl));
    mx := parse_float(m);
    if mx > 0 cur.brightness = parse_float(b) / mx;
}

poll_audio :: () {
    { e: [..] Sink; cur.sinks = e; }
    out, ok := run("wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@");
    cur.audio_ok = ok;
    if !ok return;
    // "Volume: 0.40 [MUTED]"
    s := trim(out);
    i := find_index_from_left(s, ":");
    if i >= 0 {
        rest := trim(slice(s, i + 1, s.count - i - 1));
        sp := find_index_from_left(rest, " ");
        cur.volume = parse_float(ifx sp >= 0 then slice(rest, 0, sp) else rest);
    }
    cur.muted = contains(s, "MUTED");
    // sinks from `wpctl status`
    st, sok := run("wpctl", "status");
    if sok {
        in_audio := false;
        in_sinks := false;
        for line: split(st, "\n",, temp) {
            l := trim(line, " │├└─\t");
            if begins_with(line, "Audio") { in_audio = true; continue; }
            if begins_with(line, "Video") || begins_with(line, "Settings") { in_audio = false; }
            if !in_audio continue;
            if contains(line, "Sinks:") { in_sinks = true; continue; }
            if contains(line, "Sources:") || contains(line, "Filters:") || contains(line, "Streams:") { in_sinks = false; continue; }
            if !in_sinks || !l continue;
            is_def := begins_with(l, "*");
            l = trim(trim_left(l, "*"));
            dot := find_index_from_left(l, ".");
            if dot <= 0 continue;
            id, idok := string_to_int(slice(l, 0, dot));
            if !idok continue;
            name := trim(slice(l, dot + 1, l.count - dot - 1));
            br := find_index_from_left(name, "[vol:");
            if br >= 0 name = trim(slice(name, 0, br));
            array_add(*cur.sinks, .{id = id, name = copy_string(name), is_default = is_def});
        }
    }
}

// nmcli -t escapes ':' and '\' with a backslash
split_nm :: (line: string) -> [] string {
    out: [..] string;
    out.allocator = temp;
    b: String_Builder; b.allocator = temp;
    i := 0;
    while i < line.count {
        c := line[i];
        if c == #char "\\" && i + 1 < line.count { append(*b, line[i + 1]); i += 2; continue; }
        if c == #char ":" { array_add(*out, builder_to_string(*b,, temp)); i += 1; continue; }
        append(*b, c);
        i += 1;
    }
    array_add(*out, builder_to_string(*b,, temp));
    return out;
}

poll_net :: () {
    cur.wifi_dev = ""; cur.wifi_ssid = ""; cur.wifi_ip = ""; cur.wired_name = "";
    { e: [..] Network; cur.networks = e; }
    out, ok := run("nmcli", "-t", "-f", "DEVICE,TYPE,STATE,CONNECTION", "device");
    cur.nm_ok = ok;
    if !ok return;
    cur.wifi_dev = ""; cur.wired = false; cur.wired_name = "";
    wifi_connected := false;
    for line: split(trim(out), "\n",, temp) {
        f := split_nm(line);
        if f.count < 4 continue;
        if f[1] == "wifi" && !cur.wifi_dev { cur.wifi_dev = copy_string(f[0]); wifi_connected = f[2] == "connected"; }
        if f[1] == "ethernet" && f[2] == "connected" { cur.wired = true; cur.wired_name = copy_string(f[3]); }
    }
    r, rok := run("nmcli", "-t", "-f", "WIFI", "radio");
    cur.wifi_enabled = rok && trim(r) == "enabled";
    cur.wifi_ssid = ""; cur.wifi_signal = 0; cur.wifi_ip = "";
    if !cur.wifi_dev || !cur.wifi_enabled return;
    known_out, _ := run("nmcli", "-t", "-f", "NAME,TYPE", "connection", "show");
    known: [..] string; known.allocator = temp;
    for line: split(trim(known_out), "\n",, temp) { f := split_nm(line); if f.count >= 2 && contains(f[1], "wireless") array_add(*known, f[0]); }
    list, lok := run("nmcli", "-t", "-f", "IN-USE,SSID,SIGNAL,SECURITY", "device", "wifi", "list", "--rescan", "no");
    if !lok return;
    for line: split(trim(list), "\n",, temp) {
        f := split_nm(line);
        if f.count < 4 || !f[1] continue;
        // dedupe by SSID (keep strongest)
        dup := false;
        sig := parse_int(f[2]);
        for * cur.networks if it.ssid == f[1] { dup = true; if sig > it.signal it.signal = sig; if f[0] == "*" it.in_use = true; }
        if dup continue;
        n: Network;
        n.ssid = copy_string(f[1]);
        n.signal = sig;
        n.secure = f[3] != "" && f[3] != "--";
        n.in_use = f[0] == "*";
        for known if it == n.ssid n.known = true;
        array_add(*cur.networks, n);
        if n.in_use { cur.wifi_ssid = n.ssid; cur.wifi_signal = sig; }
    }
    // strongest first, connected on top
    for i: 1..cur.networks.count-1 {
        j := i;
        while j > 0 {
            a, b := cur.networks[j - 1], cur.networks[j];
            if (b.in_use && !a.in_use) || (b.in_use == a.in_use && b.signal > a.signal) { cur.networks[j - 1], cur.networks[j] = b, a; j -= 1; }
            else break;
        }
    }
    if cur.wifi_ssid {
        ip, iok := run("nmcli", "-t", "-f", "IP4.ADDRESS", "device", "show", cur.wifi_dev);
        if iok { f := split_nm(trim(ip)); if f.count >= 2 { a := f[1]; sl := find_index_from_left(a, "/"); cur.wifi_ip = copy_string(ifx sl > 0 then slice(a, 0, sl) else a); } }
    }
}

poll_bt :: () {
    { e: [..] Bt_Device; cur.bt_devices = e; }
    // no controller → don't run bluetoothctl at all (it blocks waiting for bluetoothd)
    if !dir_has_entries("/sys/class/bluetooth") { cur.bt_ok = false; cur.bt_powered = false; return; }
    out, ok := run("bluetoothctl", "show");
    cur.bt_ok = ok && contains(out, "Controller");
    if !cur.bt_ok { cur.bt_powered = false; return; }
    cur.bt_powered = contains(out, "Powered: yes");
    if !cur.bt_powered return;
    list, lok := run("bluetoothctl", "devices");
    if !lok return;
    for line: split(trim(list), "\n",, temp) {
        // "Device AA:BB:CC:DD:EE:FF Name"
        if !begins_with(line, "Device ") continue;
        rest := slice(line, 7, line.count - 7);
        sp := find_index_from_left(rest, " ");
        if sp < 0 continue;
        d: Bt_Device;
        d.mac = copy_string(slice(rest, 0, sp));
        d.name = copy_string(trim(slice(rest, sp + 1, rest.count - sp - 1)));
        info, iok := run("bluetoothctl", "info", d.mac);
        if iok {
            d.connected = contains(info, "Connected: yes");
            d.paired = contains(info, "Paired: yes");
            ii := find_index_from_left(info, "Icon: ");
            if ii >= 0 { e := find_index_from_left(slice(info, ii, info.count - ii), "\n"); d.icon = copy_string(slice(info, ii + 6, e - 6)); }
        }
        array_add(*cur.bt_devices, d);
    }
    // connected first, then paired, then name
    for i: 1..cur.bt_devices.count-1 {
        j := i;
        while j > 0 {
            a, b := cur.bt_devices[j - 1], cur.bt_devices[j];
            ka := cast(int) a.connected * 2 + cast(int) a.paired;
            kb := cast(int) b.connected * 2 + cast(int) b.paired;
            if kb > ka { cur.bt_devices[j - 1], cur.bt_devices[j] = b, a; j -= 1; } else break;
        }
    }
}

// ---------------------------------------------------------------- actions

action_proc :: (t: *Thread) -> s64 {
    q := cast(*Action_Queue) t.data;
    while true {
        wait_for(*q.sem);
        lock(*q.mutex);
        if !q.items.count { unlock(*q.mutex); continue; }
        a := q.items[0];
        array_ordered_remove_by_index(*q.items, 0);
        unlock(*q.mutex);

        res, out, err: string;
        r: Process_Result;
        {
            push_allocator(temp);
            r, out, err = run_command(..a.args, capture_and_return_output = true, timeout_ms = 30000);
        }
        ok := r.type == .EXITED && r.exit_code == 0 && !contains(out, "Error") && !contains(out, "Failed");
        msg := "";
        if !ok {
            // prefer the line that actually says what failed (bluetoothctl/nmcli print progress chatter too)
            all := tprint("%\n%", out, err);
            for line: split(all, "\n",, temp) {
                l := trim(line);
                if contains(l, "Fail") || contains(l, "Error") || contains(l, "rror:") msg = l;
            }
            if !msg msg = trim(ifx err then err else out);
            // strip ANSI colour codes bluetoothctl emits
            b: String_Builder; b.allocator = temp;
            i := 0;
            while i < msg.count {
                if msg[i] == 0x1b { while i < msg.count && msg[i] != #char "m" i += 1; i += 1; continue; }
                if msg[i] >= 0x20 append(*b, msg[i]);
                i += 1;
            }
            msg = builder_to_string(*b,, temp);
            if msg.count > 140 msg = slice(msg, 0, 140);
        }
        lock(*state_mutex);
        free(last_error);
        last_error = copy_string(msg);
        // clear busy markers when their action finishes
        if a.args.count && (a.args[0] == "nmcli" || a.args[0] == "sh") && (a.refresh & .NET) { free(busy_wifi); busy_wifi = ""; }
        if a.refresh & .BT { free(busy_bt); busy_bt = ""; }
        poke_flags |= a.refresh;
        done_pending[refresh_index(a.refresh)] += 1;
        unlock(*state_mutex);
        free_action(*a);
        reset_temporary_storage();
    }
    return 0;
}

Statvfs :: struct {   // glibc x86_64 struct statvfs
    f_bsize, f_frsize, f_blocks, f_bfree, f_bavail, f_files, f_ffree, f_favail, f_fsid, f_flag, f_namemax: u64;
    f_type: u32;
    spare: [5] s32;
}
statvfs :: (path: *u8, buf: *Statvfs) -> s32 #foreign libc_sys;
libc_sys :: #system_library "libc";

#import "Thread";
#import "Process";
#import "Pool";
#import "File_Utilities";
