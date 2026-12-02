// lavenderctl — talk to the compositor's IPC socket.
//   lavenderctl <command> [args...]      e.g. lavenderctl workspace 2 ; lavenderctl get-state
//   lavenderctl subscribe               stream state events (one JSON object per line)
#import "Basic";
#import "String";
#import "POSIX";
#import "common";

main :: () {
    args := get_command_line_arguments();
    if args.count < 2 || args[1] == "-h" || args[1] == "--help" {
        print(HELP);
        exit(xx ifx args.count < 2 then 1 else 0);
    }
    path := env("LAVENDER_SOCKET");
    if !path {
        wd := env("WAYLAND_DISPLAY");
        if !wd wd = "wayland-0";
        path = ipc_socket_path(wd);
    }
    fd := unix_connect(path);
    if fd < 0 { print("lavenderctl: cannot connect to %\n", path); exit(2); }
    set_nonblocking(fd);

    parts: [..] string;
    for i: 1..args.count-1 array_add(*parts, args[i]);
    line := join(..parts, " ");
    write_all(fd, tprint("%\n", line));

    subscribe := line == "subscribe";
    reader: Line_Reader;
    while true {
        pfd := pollfd.{fd = fd, events = POLLIN};
        if poll(*pfd, 1, xx ifx subscribe then -1 else 5000) <= 0 { print("lavenderctl: timeout\n"); exit(3); }
        alive := line_reader_fill(*reader, fd);
        while true {
            l, ok := line_reader_pop(*reader);
            if !ok break;
            print("%\n", l);
            if !subscribe {
                exit(xx ifx contains(l, "\"ok\":false") then 1 else 0);
            }
        }
        if !alive break;
        reset_temporary_storage();
    }
}

HELP :: #string END
usage: lavenderctl <command> [args]

navigation:  workspace <n|next|prev>   page <n|next|prev>
             focus <left|right|up|down>   move <left|right|up|down>
             move-to-workspace <n>   move-to-page <next|prev>
windows:     exec <cmd>   close   fullscreen   float   togglesplit
query:       get-state   get-windows   subscribe   version
testing:     gesture-sim <dx> <dy> [ms]   key <MODS+KEY>   pointer-move <x> <y>
             pointer-click <x> <y> [left|right]   pointer-drag <x0> <y0> <x1> <y1> [hold]   pointer-release
             set slowmo <factor>   set animations <on|off>
shell:       overview   settings [page]   lock   screenshot [area|screen]
session:     reload   quit
END
