// Shared helpers for all lavender binaries. No wlroots / wayland-client dependencies here.
#import "Basic";
#import "String";
#import "POSIX";
#import "File";
#import "File_Utilities";

#load "json.jai";
#load "fuzzy.jai";
#load "ini.jai";

// ---------------------------------------------------------------- logging
Log_Level :: enum u8 { DEBUG; INFO; WARN; ERROR; }
log_min_level := Log_Level.INFO;
log_tag := "lavender";

log_at :: (level: Log_Level, fmt: string, args: ..Any) {
    if level < log_min_level return;
    names :: string.["debug", "info", "warn", "error"];
    t := now_ms();
    msg := tprint(fmt, ..args);
    s := tprint("[%.%] % %: %\n", formatInt(cast(s64)(t / 1000) % 100000, minimum_digits=5),
                formatInt(cast(s64) t % 1000, minimum_digits=3), log_tag, names[cast(s64) level], msg);
    write(2, s.data, cast(u64) s.count);
}
log_debug :: (fmt: string, args: ..Any) { log_at(.DEBUG, fmt, ..args); }
log_info  :: (fmt: string, args: ..Any) { log_at(.INFO,  fmt, ..args); }
log_warn  :: (fmt: string, args: ..Any) { log_at(.WARN,  fmt, ..args); }
log_err   :: (fmt: string, args: ..Any) { log_at(.ERROR, fmt, ..args); }

// ---------------------------------------------------------------- time
now_ns :: () -> u64 {
    ts: timespec;
    clock_gettime(.MONOTONIC, *ts);
    return cast(u64) ts.tv_sec * 1_000_000_000 + cast(u64) ts.tv_nsec;
}
now_ms :: () -> float64 { return cast(float64) now_ns() / 1_000_000.0; }

// ---------------------------------------------------------------- env / paths
env :: (name: string) -> string {
    v := getenv(temp_c_string(name));
    if !v return "";
    return to_string(v);
}

runtime_dir :: () -> string {
    d := env("XDG_RUNTIME_DIR");
    if !d d = tprint("/tmp/lavender-%", getuid());
    return d;
}

// $XDG_RUNTIME_DIR/lavender/<WAYLAND_DISPLAY>.sock
ipc_socket_path :: (wayland_display: string) -> string {
    return tprint("%/lavender/%.sock", runtime_dir(), wayland_display);
}

exe_dir :: () -> string {
    buf: [4096] u8;
    n := readlink("/proc/self/exe", buf.data, buf.count);
    if n <= 0 return ".";
    p := copy_string(to_string(buf.data, n));
    return path_strip_filename(p);
}

// Locate assets/: next to build/ when running from the repo, else /usr/local/share/lavender.
asset_dir :: () -> string {
    e := env("LAVENDER_ASSETS");
    if e return e;
    d := tprint("%../assets", exe_dir());
    if file_exists(tprint("%/fonts/Geist-Regular.ttf", d)) return copy_string(d);
    return "/usr/local/share/lavender";
}

// ---------------------------------------------------------------- strings
trim_all :: (s: string) -> string { return trim(s, " \t\r\n"); }

split_lines :: (s: string) -> [] string {
    return split(s, "\n");
}

parse_int :: (s: string, default := 0) -> int {
    v, ok := string_to_int(trim_all(s));
    if !ok return default;
    return v;
}

parse_float :: (s: string, default := 0.0) -> float {
    v, ok := string_to_float(trim_all(s));
    if !ok return default;
    return v;
}

// Very small JSON string escaper (enough for titles/app ids).
json_str :: (s: string) -> string {
    b: String_Builder;
    b.allocator = temp;
    append(*b, "\"");
    for i: 0..s.count-1 {
        c := s[i];
        if c == {
            case #char "\""; append(*b, "\\\"");
            case #char "\\"; append(*b, "\\\\");
            case #char "\n"; append(*b, "\\n");
            case #char "\t"; append(*b, "\\t");
            case;
                if c < 0x20 print_to_builder(*b, "\\u%", formatInt(c, base=16, minimum_digits=4));
                else append(*b, c);
        }
    }
    append(*b, "\"");
    return builder_to_string(*b,, temp);
}

// Minimal JSON value lookup: finds `"key":` at top level-ish and returns the raw token (number/bool/string without quotes).
// Good enough for our own flat state messages; not a general parser.
json_get :: (json: string, key: string) -> string, bool {
    pat := tprint("\"%\":", key);
    i := find_index_from_left(json, pat);
    if i < 0 return "", false;
    rest := advance(json, i + pat.count);
    rest = trim_left(rest, " ");
    if rest.count == 0 return "", false;
    if rest[0] == #char "\"" {
        rest = advance(rest, 1);
        j := 0;
        while j < rest.count && rest[j] != #char "\"" { if rest[j] == #char "\\" j += 1; j += 1; }
        return slice(rest, 0, j), true;
    }
    j := 0;
    depth := 0;
    while j < rest.count {
        c := rest[j];
        if c == #char "[" || c == #char "{" depth += 1;
        if c == #char "]" || c == #char "}" { if depth == 0 break; depth -= 1; if depth == 0 { j += 1; break; } }
        if c == #char "," && depth == 0 break;
        j += 1;
    }
    return trim_all(slice(rest, 0, j)), true;
}

// ---------------------------------------------------------------- fds
set_nonblocking :: (fd: s32) {
    flags := fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}
set_cloexec :: (fd: s32) {
    fcntl(fd, F_SETFD, FD_CLOEXEC);
}

write_all :: (fd: s32, s: string) -> bool {
    p := s.data;
    n := s.count;
    while n > 0 {
        w := write(fd, p, cast(u64) n);
        if w < 0 {
            e := errno();
            if e == EINTR continue;
            if e == EAGAIN { pfd := pollfd.{fd = fd, events = POLLOUT}; poll(*pfd, 1, 100); continue; }
            return false;
        }
        p += w; n -= w;
    }
    return true;
}

// Spawn a shell command detached (double fork, new session). Never blocks.
// Returns the session id of the new process tree (every descendant that doesn't setsid itself shares it).
spawn_shell :: (cmd: string) -> sid: s32 {
    if !cmd return -1;
    c := to_c_string(cmd);   // leaked in child only
    defer free(c);
    pid := fork();
    if pid == 0 {
        setsid();
        pid2 := fork();
        if pid2 == 0 {
            // dispositions set to SIG_IGN survive exec; give children a clean slate
            signal(SIGCHLD, SIG_DFL);
            signal(13 /* SIGPIPE */, SIG_DFL);
            argv: [4] *u8;
            argv[0] = "/bin/sh"; argv[1] = "-c"; argv[2] = c; argv[3] = null;
            execv("/bin/sh", argv.data);
            _exit(127);
        }
        _exit(0);
    }
    if pid > 0 {
        status: s32;
        waitpid(pid, *status, 0);
    }
    return pid;
}

// Single-quote a string for /bin/sh ('it'\''s').
shell_quote :: (s: string) -> string {
    b: String_Builder; b.allocator = temp;
    append(*b, "'");
    for i: 0..s.count-1 { if s[i] == #char "'" append(*b, "'\\''"); else append(*b, s[i]); }
    append(*b, "'");
    return builder_to_string(*b,, temp);
}

// Spawn a command as a direct child in its own session and return its pid (for supervised processes).
// With SIGCHLD ignored the kernel reaps it; `process_alive(pid)` tells whether it is still running.
spawn_supervised :: (cmd: string) -> s32 {
    c := to_c_string(cmd);
    defer free(c);
    pid := fork();
    if pid == 0 {
        setsid();
        signal(SIGCHLD, SIG_DFL);
        signal(13, SIG_DFL);
        argv: [4] *u8;
        argv[0] = "/bin/sh"; argv[1] = "-c"; argv[2] = c; argv[3] = null;
        execv("/bin/sh", argv.data);
        _exit(127);
    }
    return pid;
}

process_alive :: (pid: s32) -> bool {
    if pid <= 0 return false;
    return kill(pid, 0) == 0;
}

// ---------------------------------------------------------------- unix sockets
sockaddr_un :: struct {
    sun_family: u16;
    sun_path: [108] u8;
}

unix_listen :: (path: string) -> s32 {
    fd := socket(AF_UNIX, .STREAM, 0);
    if fd < 0 return -1;
    set_cloexec(fd);
    addr: sockaddr_un;
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path.data, path.data, min(path.count, 107));
    unlink(temp_c_string(path));
    if bind(fd, cast(*sockaddr) *addr, size_of(sockaddr_un)) < 0 { close(fd); return -1; }
    if listen(fd, 16) < 0 { close(fd); return -1; }
    set_nonblocking(fd);
    return fd;
}

unix_connect :: (path: string) -> s32 {
    fd := socket(AF_UNIX, .STREAM, 0);
    if fd < 0 return -1;
    set_cloexec(fd);
    addr: sockaddr_un;
    addr.sun_family = AF_UNIX;
    memcpy(addr.sun_path.data, path.data, min(path.count, 107));
    if connect(fd, cast(*sockaddr) *addr, size_of(sockaddr_un)) < 0 { close(fd); return -1; }
    return fd;
}

// Line reader over a nonblocking fd.
Line_Reader :: struct {
    buf: [..] u8;
}

// Reads what's available. Returns false on EOF/error.
line_reader_fill :: (r: *Line_Reader, fd: s32) -> bool {
    tmp: [4096] u8;
    while true {
        n := read(fd, tmp.data, tmp.count);
        if n > 0 {
            for i: 0..n-1 array_add(*r.buf, tmp[i]);
            continue;
        }
        if n == 0 return false;
        e := errno();
        if e == EINTR continue;
        if e == EAGAIN return true;
        return false;
    }
    return true;
}

// Pops one complete line (without '\n') into temp storage.
line_reader_pop :: (r: *Line_Reader) -> string, bool {
    for i: 0..r.buf.count-1 {
        if r.buf[i] == #char "\n" {
            s := copy_temporary_string(to_string(r.buf.data, i));
            for j: i+1..r.buf.count-1 r.buf[j - i - 1] = r.buf[j];
            r.buf.count -= i + 1;
            return s, true;
        }
    }
    return "", false;
}

#scope_file
#import "Socket";
#import "Math";
readlink :: (path: *u8, buf: *u8, size: u64) -> s64 #foreign libc;
libc :: #system_library "libc";
POLLOUT :: 0x004;

#scope_export
round :: (x: float) -> float { return floor(x + 0.5); }
round :: (x: float64) -> float64 { return floor(x + 0.5); }

// Read a file until EOF (procfs/sysfs report size 0, so read_entire_file returns nothing). Temp-allocated.
read_small_file :: (path: string) -> string, bool {
    fd := open(temp_c_string(path), O_RDONLY | O_CLOEXEC);
    if fd < 0 return "", false;
    defer close(fd);
    b: String_Builder;
    b.allocator = temp;
    buf: [4096] u8;
    while true {
        n := read(fd, buf.data, buf.count);
        if n < 0 { if errno() == EINTR continue; return "", false; }
        if n == 0 break;
        append(*b, buf.data, n);
    }
    return builder_to_string(*b,, temp), true;
}

// Fixed-point formatting without padding: fmt_fixed(0.756, 2) → "0.76". (formatFloat pads to a width.)
fmt_fixed :: (v: float64, decimals := 1) -> string {
    neg := v < 0;
    a := ifx neg then -v else v;
    scale := 1;
    for 1..decimals scale *= 10;
    n := cast(s64) (a * scale + 0.5);
    ip := n / scale;
    fp := n % scale;
    if decimals == 0 return tprint("%1%2", ifx neg then "-" else "", ip);
    return tprint("%1%2.%3", ifx neg then "-" else "", ip, formatInt(fp, minimum_digits = decimals));
}
