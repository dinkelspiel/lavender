// IPC: $XDG_RUNTIME_DIR/lavender/<WAYLAND_DISPLAY>.sock — newline-delimited commands, one JSON line per reply.
// `subscribe` turns a connection into an event stream of state lines.

Ipc_Client :: struct {
    fd:         s32;
    source:     *wl_event_source;
    reader:     Line_Reader;
    outbuf:     [..] u8;      // bytes the client hasn't read yet
    subscribed: bool;
    dead:       bool;
}

IPC_MAX_OUTBUF :: 1024 * 1024;   // a client this far behind is disconnected
IPC_MAX_LINE   :: 64 * 1024;

ipc_listen_fd: s32 = -1;
ipc_listen_source: *wl_event_source;
ipc_clients: [..] *Ipc_Client;
ipc_path: string;
ipc_pending_broadcast: bool;
ipc_idle: *wl_event_source;

ipc_init :: () {
    dir := tprint("%/lavender", runtime_dir());
    mkdir(temp_c_string(dir), 448);
    ipc_path = copy_string(ipc_socket_path(server.socket_name));
    ipc_listen_fd = unix_listen(ipc_path);
    if ipc_listen_fd < 0 { log_err("ipc: cannot listen on %", ipc_path); return; }
    ipc_listen_source = wl_event_loop_add_fd(server.loop, ipc_listen_fd, WL_EVENT_READABLE, ipc_on_accept, null);
    setenv("LAVENDER_SOCKET", temp_c_string(ipc_path), 1);
}

ipc_shutdown :: () {
    for < ipc_clients ipc_close(it);
    if ipc_listen_source wl_event_source_remove(ipc_listen_source);
    if ipc_listen_fd >= 0 { close(ipc_listen_fd); unlink(temp_c_string(ipc_path)); }
}

// One-off event line to every subscriber (e.g. {"event":"overview"}).
ipc_broadcast_event :: (line: string) {
    l := tprint("%\n", line);
    for c: ipc_clients if c.subscribed ipc_queue(c, l);
    // no ipc_reap() here: this can run inside ipc_on_client for a client that is already dead
}

// Coalesce many state changes in one dispatch into a single broadcast (sent when the loop goes idle).
ipc_broadcast_state :: () {
    if ipc_pending_broadcast return;
    ipc_pending_broadcast = true;
    wl_event_loop_add_idle(server.loop, ipc_on_idle_broadcast, null);
}

#scope_file

WL_EVENT_READABLE :u32: 1;
WL_EVENT_WRITABLE :u32: 2;
WL_EVENT_HANGUP   :u32: 4;
WL_EVENT_ERROR    :u32: 8;

ipc_on_idle_broadcast :: (data: *void) #c_call {
    push_context g_ctx {
        ipc_pending_broadcast = false;
        line := tprint("%\n", state_json());
        for c: ipc_clients {
            if c.subscribed ipc_queue(c, line);
        }
        ipc_reap();
    }
}

ipc_on_accept :: (fd: s32, mask: u32, data: *void) -> s32 #c_call {
    push_context g_ctx {
        while true {
            cfd := accept(fd, null, null);
            if cfd < 0 break;
            set_nonblocking(cfd);
            set_cloexec(cfd);
            c := New(Ipc_Client);
            c.fd = cfd;
            c.source = wl_event_loop_add_fd(server.loop, cfd, WL_EVENT_READABLE, ipc_on_client, c);
            array_add(*ipc_clients, c);
        }
    }
    return 0;
}

// Non-blocking send: write what the socket takes now, buffer the rest and wait for WRITABLE.
ipc_queue :: (c: *Ipc_Client, s_in: string) {
    if c.dead return;
    s := s_in;
    if c.outbuf.count == 0 {
        n := write(c.fd, s.data, cast(u64) s.count);
        if n == s.count return;
        if n < 0 { e := errno(); if e != EAGAIN && e != EINTR { c.dead = true; return; } n = 0; }
        s = advance(s, n);
    }
    if c.outbuf.count + s.count > IPC_MAX_OUTBUF { log_warn("ipc: client not reading; disconnecting"); c.dead = true; return; }
    for i: 0..s.count-1 array_add(*c.outbuf, s[i]);
    wl_event_source_fd_update(c.source, WL_EVENT_READABLE | WL_EVENT_WRITABLE);
}

ipc_flush :: (c: *Ipc_Client) {
    while c.outbuf.count > 0 {
        n := write(c.fd, c.outbuf.data, cast(u64) c.outbuf.count);
        if n < 0 { e := errno(); if e == EINTR continue; if e != EAGAIN c.dead = true; break; }
        for i: n..c.outbuf.count-1 c.outbuf[i - n] = c.outbuf[i];
        c.outbuf.count -= n;
    }
    if c.outbuf.count == 0 wl_event_source_fd_update(c.source, WL_EVENT_READABLE);
}

ipc_close :: (c: *Ipc_Client) {
    wl_event_source_remove(c.source);
    close(c.fd);
    for ipc_clients if it == c { remove it; }
    array_free(c.reader.buf);
    array_free(c.outbuf);
    free(c);
}

ipc_reap :: () {
    for < ipc_clients if it.dead ipc_close(it);
}

ipc_on_client :: (fd: s32, mask: u32, data: *void) -> s32 #c_call {
    c := cast(*Ipc_Client) data;
    push_context g_ctx {
        if mask & WL_EVENT_WRITABLE ipc_flush(c);
        alive := line_reader_fill(*c.reader, fd);
        if c.reader.buf.count > IPC_MAX_LINE && find_index_from_left(to_string(c.reader.buf.data, c.reader.buf.count), "\n") < 0 alive = false;
        while true {
            line, ok := line_reader_pop(*c.reader);
            if !ok break;
            line = trim_all(line);
            if !line continue;
            if line == "subscribe" {
                c.subscribed = true;
                ipc_queue(c, tprint("%\n", state_json()));
                continue;
            }
            reply := run_command(line);
            for ipc_clients if it == c { ipc_queue(c, tprint("%\n", reply)); break; }   // command may have quit/closed things
        }
        if !alive || (mask & (WL_EVENT_HANGUP | WL_EVENT_ERROR)) c.dead = true;
        ipc_reap();
    }
    return 0;
}

#import "Socket";
