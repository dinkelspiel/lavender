// Authentication off the Wayland thread: PAM (lock screen) and greetd (login screen).
// Results come back through `auth_wake_fd` (polled by the main loop) → auth_take_result().
//
// Test hook: LAVENDER_INSECURE_TEST_PASSWORD=<pw> replaces PAM/greetd with a plain comparison (headless tests only;
// whoever can set the shell's environment already controls the session).

Auth_Kind :: enum u8 { PAM; GREETD_LOGIN; }

Auth_Result :: struct {
    done:    bool;
    ok:      bool;
    message: string;   // owned; error text for the UI
}

auth_wake_fd: s32 = -1;
auth_busy: bool;      // main thread: a job is running

auth_start :: () {
    fds: [2] s32;
    pipe2(*fds, O_CLOEXEC | O_NONBLOCK);
    auth_wake_fd = fds[0];
    auth_wake_write = fds[1];
    init(*auth_mutex);
    init(*auth_sem);
    thread_init(*auth_thread, auth_proc);
    thread_start(*auth_thread);
}

// Queue a check. `session_cmd` is used for GREETD_LOGIN (started by greetd after a successful login).
auth_submit :: (kind: Auth_Kind, user: string, password: string, session_cmd := "") {
    lock(*auth_mutex);
    job.kind = kind;
    free(job.user); free(job.cmd);
    if job.password { memset(job.password.data, 0, job.password.count); free(job.password); }
    job.user = copy_string(user);
    job.password = copy_string(password);
    job.cmd = copy_string(session_cmd);
    job.pending = true;
    unlock(*auth_mutex);
    auth_busy = true;
    signal(*auth_sem);
}

auth_take_result :: () -> Auth_Result {
    b: [16] u8;
    while read(auth_wake_fd, b.data, b.count) > 0 {}
    lock(*auth_mutex);
    r := result;
    result = .{};
    unlock(*auth_mutex);
    if r.done auth_busy = false;
    return r;
}

#scope_file

Job :: struct { kind: Auth_Kind; user: string; password: string; cmd: string; pending: bool; }
job: Job;
result: Auth_Result;
auth_mutex: Mutex;
auth_sem: Semaphore;
auth_thread: Thread;
auth_wake_write: s32 = -1;

auth_proc :: (t: *Thread) -> s64 {
    while true {
        wait_for(*auth_sem);
        lock(*auth_mutex);
        if !job.pending { unlock(*auth_mutex); continue; }
        j := job;
        job.pending = false;
        job.user = ""; job.password = ""; job.cmd = "";   // ownership moves to this thread
        unlock(*auth_mutex);

        ok: bool;
        msg: string;
        test_pw := env("LAVENDER_INSECURE_TEST_PASSWORD");
        if test_pw {
            sleep_milliseconds(350);
            ok = j.password == test_pw;
            msg = ifx ok then "" else "Incorrect password";
        } else if j.kind == .PAM {
            ok, msg = pam_check(j.user, j.password);
        } else {
            ok, msg = greetd_login(j.user, j.password, j.cmd);
        }
        memset(j.password.data, 0, j.password.count);
        free(j.password); free(j.user); free(j.cmd);

        lock(*auth_mutex);
        result = .{done = true, ok = ok, message = copy_string(msg)};
        unlock(*auth_mutex);
        b: u8 = 1;
        write(auth_wake_write, *b, 1);
        reset_temporary_storage();
    }
    return 0;
}

// ---------------------------------------------------------------- PAM

pam_handle :: struct { _o: u8; }
pam_message :: struct { msg_style: s32; msg: *u8; }
pam_response :: struct { resp: *u8; resp_retcode: s32; }
pam_conv :: struct {
    conv: (num_msg: s32, msg: **pam_message, resp: **pam_response, appdata: *void) -> s32 #c_call;
    appdata_ptr: *void;
}
PAM_SUCCESS :: 0;
PAM_PROMPT_ECHO_OFF :: 1;
PAM_PROMPT_ECHO_ON :: 2;

libpam :: #system_library "libpam";
pam_start :: (service: *u8, user: *u8, conv: *pam_conv, pamh: **pam_handle) -> s32 #foreign libpam;
pam_authenticate :: (pamh: *pam_handle, flags: s32) -> s32 #foreign libpam;
pam_acct_mgmt :: (pamh: *pam_handle, flags: s32) -> s32 #foreign libpam;
pam_end :: (pamh: *pam_handle, status: s32) -> s32 #foreign libpam;
pam_strerror :: (pamh: *pam_handle, errnum: s32) -> *u8 #foreign libpam;
libc_auth :: #system_library "libc";
c_calloc :: (n: u64, size: u64) -> *void #foreign libc_auth "calloc";
c_strdup :: (s: *u8) -> *u8 #foreign libc_auth "strdup";

// The conversation answers every prompt with the password (libpam frees the responses with free()).
pam_conversation :: (num_msg: s32, msg: **pam_message, resp: **pam_response, appdata: *void) -> s32 #c_call {
    responses := cast(*pam_response) c_calloc(cast(u64) num_msg, size_of(pam_response));
    for i: 0..num_msg-1 {
        style := msg[i].msg_style;
        if style == PAM_PROMPT_ECHO_OFF || style == PAM_PROMPT_ECHO_ON responses[i].resp = c_strdup(cast(*u8) appdata);
    }
    resp.* = responses;
    return PAM_SUCCESS;
}

pam_check :: (user: string, password: string) -> bool, string {
    // /etc/pam.d/lavender (installed by the VM provisioning, `auth include login`) or fall back to "login"
    service := ifx file_exists("/etc/pam.d/lavender") then "lavender" else "login";
    pw := temp_c_string(password);
    conv := pam_conv.{conv = pam_conversation, appdata_ptr = pw};
    h: *pam_handle;
    r := pam_start(temp_c_string(service), temp_c_string(user), *conv, *h);
    if r != PAM_SUCCESS return false, "Authentication unavailable";
    r = pam_authenticate(h, 0);
    ok := r == PAM_SUCCESS;
    msg := ifx ok then "" else "Incorrect password";
    pam_end(h, r);
    memset(pw, 0, password.count);
    return ok, msg;
}

// ---------------------------------------------------------------- greetd (length-prefixed JSON over $GREETD_SOCK)

greetd_login :: (user: string, password: string, cmd: string) -> bool, string {
    path := env("GREETD_SOCK");
    if !path return false, "greetd is not running";
    fd := unix_connect(path);
    if fd < 0 return false, "Cannot reach greetd";
    defer close(fd);

    reply := greetd_rpc(fd, tprint("{\"type\":\"create_session\",\"username\":%}", json_str(user)));
    // loop over auth messages: answer secret/visible prompts with the password, ignore info
    authed := false;
    for 1..4 {
        if !reply return false, "greetd did not answer";
        j, ok := json_parse(reply,, temp);
        if !ok return false, "Bad reply from greetd";
        t := json_text(json_field(j, "type"));
        if t == "success" { authed = true; break; }
        if t == "error" {
            greetd_rpc(fd, "{\"type\":\"cancel_session\"}");
            et := json_text(json_field(j, "error_type"));
            return false, ifx et == "auth_error" then "Incorrect password" else json_text(json_field(j, "description"));
        }
        if t == "auth_message" {
            mt := json_text(json_field(j, "auth_message_type"));
            // only secret prompts get the password; visible/info prompts are acknowledged without it
            if mt == "secret" {
                req := tprint("{\"type\":\"post_auth_message_response\",\"response\":%}", json_str(password));
                reply = greetd_rpc(fd, req);
                memset(req.data, 0, req.count);
            } else reply = greetd_rpc(fd, "{\"type\":\"post_auth_message_response\"}");
            continue;
        }
    }
    if !authed {   // fail closed: never start a session without an explicit success
        greetd_rpc(fd, "{\"type\":\"cancel_session\"}");
        return false, "Authentication did not complete";
    }
    // authenticated → ask greetd to start the session (it does so once the greeter exits)
    args := split(cmd, " ",, temp);
    b: String_Builder; b.allocator = temp;
    append(*b, "{\"type\":\"start_session\",\"cmd\":[");
    for args { if it_index append(*b, ","); append(*b, json_str(it)); }
    append(*b, "],\"env\":[\"LAVENDER_FROM_GREETD=1\"]}");
    reply = greetd_rpc(fd, builder_to_string(*b,, temp));
    j, ok := json_parse(reply,, temp);
    if !ok || json_text(json_field(j, "type")) != "success" return false, "Could not start the session";
    return true, "";
}

greetd_rpc :: (fd: s32, msg: string) -> string {
    len: u32 = xx msg.count;
    write_all(fd, to_string(cast(*u8) *len, 4));
    write_all(fd, msg);
    hdr: [4] u8;
    if !read_exact(fd, hdr.data, 4) return "";
    n := (cast(*u32) hdr.data).*;
    if n > 1 << 20 return "";
    buf := NewArray(n, u8,, temp);
    if !read_exact(fd, buf.data, n) return "";
    return to_string(buf.data, n);
}

read_exact :: (fd: s32, p: *u8, n: s64) -> bool {
    got := 0;
    while got < n {
        r := read(fd, p + got, cast(u64) (n - got));
        if r < 0 { if errno() == EINTR continue; return false; }
        if r == 0 return false;
        got += r;
    }
    return true;
}

#import "Thread";
#import "File_Utilities";
