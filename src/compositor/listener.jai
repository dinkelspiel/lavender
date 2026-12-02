// wl_signal listeners with a typed owner. See CLAUDE.md: never write raw wl_listeners.

g_ctx: #Context;

Listener :: struct {
    base:    wl_listener;   // must be first: C hands us *wl_listener
    owner:   *void;
    handler: (owner: *void, data: *void);
}

listen :: (signal: *wl_signal, owner: *$T, handler: (owner: *T, data: *void), list: *[..] *Listener) -> *Listener {
    l := New(Listener);
    l.owner = owner;
    l.handler = cast((*void, *void)) handler;
    l.base.notify = listener_notify;
    wl_list_insert(signal.listener_list.prev, *l.base.link);
    if list array_add(list, l);
    return l;
}

unlisten :: (l: *Listener) {
    wl_list_remove(*l.base.link);
    free(l);
}

unlisten_all :: (list: *[..] *Listener) {
    for list.* unlisten(it);
    array_reset(list);
}

#scope_file
listener_notify :: (l: *wl_listener, data: *void) #c_call {
    L := cast(*Listener) l;
    push_context g_ctx {
        L.handler(L.owner, data);
    }
}
