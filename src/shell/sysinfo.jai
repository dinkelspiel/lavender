// Static system facts for the empty-workspace dashboard (gathered once at startup; cheap file reads).

Sys_Info :: struct {
    user, real_name, host: string;
    os, kernel, cpu_model, gpu, shell: string;
    cores: int;
    packages: int;
}

info: Sys_Info;

sysinfo_load :: () {
    info.user = copy_string(env("USER"));
    if !info.user info.user = "user";
    info.host = copy_string(trim(read_small_file("/proc/sys/kernel/hostname")));
    info.kernel = copy_string(trim(read_small_file("/proc/sys/kernel/osrelease")));
    info.shell = copy_string(path_filename(env("SHELL")));
    if !info.shell info.shell = "sh";
    info.gpu = copy_string(vk_device_name());

    osr := read_small_file("/etc/os-release");
    for line: split(osr, "\n",, temp) {
        if begins_with(line, "PRETTY_NAME=") info.os = copy_string(trim(slice(line, 12, line.count - 12), "\""));
    }
    if !info.os info.os = "Linux";

    cpu := read_small_file("/proc/cpuinfo");
    for line: split(cpu, "\n",, temp) {
        if begins_with(line, "model name") && !info.cpu_model {
            i := find_index_from_left(line, #char ":");
            if i > 0 info.cpu_model = copy_string(compact_spaces(trim(slice(line, i + 1, line.count - i - 1))));
        }
        if begins_with(line, "processor") info.cores += 1;
    }
    if !info.cpu_model info.cpu_model = "Unknown CPU";

    // GECOS real name from /etc/passwd
    pw := read_small_file("/etc/passwd");
    for line: split(pw, "\n",, temp) {
        f := split(line, ":",, temp);
        if f.count >= 5 && f[0] == info.user {
            g := f[4];
            c := find_index_from_left(g, #char ",");
            if c >= 0 g = slice(g, 0, c);
            if g info.real_name = copy_string(g);
        }
    }
    if !info.real_name info.real_name = info.user;

    // pacman package count = entries in the local db (minus ALPM_DB_VERSION)
    n := 0;
    counter :: (fi: *File_Visit_Info, n: *int) { if fi.is_directory n.* += 1; fi.descend_into_directory = false; }
    visit_files("/var/lib/pacman/local", false, *n, counter, visit_files = false, visit_directories = true);
    info.packages = n;
}

compact_spaces :: (s: string) -> string {
    b: String_Builder; b.allocator = temp;
    prev_space := false;
    for i: 0..s.count-1 {
        sp := s[i] == #char " ";
        if sp && prev_space continue;
        append(*b, s[i]);
        prev_space = sp;
    }
    return builder_to_string(*b,, temp);
}

initials :: (name: string) -> string {
    parts := split(trim(name), " ",, temp);
    b: String_Builder; b.allocator = temp;
    count := 0;
    for parts {
        if !it continue;
        cp, n := utf8_next(it, 0);
        if n == 1 append(*b, to_upper(it[0])); else append(*b, slice(it, 0, n));
        count += 1;
        if count == 2 break;
    }
    return builder_to_string(*b,, temp);
}

fmt_uptime :: (s: float64) -> string {
    m := cast(int) (s / 60);
    d := m / (60 * 24); h := (m / 60) % 24; mm := m % 60;
    if d > 0 return tprint("%d %h %m", d, h, mm);
    if h > 0 return tprint("%h %m", h, mm);
    return tprint("% min", mm);
}

fmt_bytes :: (b: u64) -> string {
    g := cast(float64) b / (1024.0 * 1024.0 * 1024.0);
    if g >= 100 return tprint("% GiB", cast(int) g);
    return tprint("% GiB", fmt_fixed(g, 1));
}
