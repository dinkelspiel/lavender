---
name: jai
description: Jai language (beta 0.2.009) cheat-sheet and the C-interop patterns lavender uses (wlroots listeners, wayland-client, Vulkan, Clay). Load before writing or debugging Jai code in this repo.
---

# Jai quick reference for this repo

- The compiler is `~/jai/bin/jai-linux`, run via `./build.sh`. Docs are in `~/jai/how_to/NNN_*.jai` (read the relevant file when unsure), and the stdlib is in `~/jai/modules/`. When you need an API, grep the module source. Don't guess.
- When the compiler reports an error, read the **first** one. Later errors are usually knock-on.

## Syntax reminders
```jai
Foo :: struct { a: s32; b: *u8; next: *Foo; }        // structs; zero-init by default; `= ---` to skip init
Mode :: enum u32 { A; B :: 5; }                      // enum_flags for bitmasks
proc :: (x: int, y := 2.0) -> int, bool { return x, true; }
a, ok := proc(1);
for arr { it, it_index }   for < arr {}  for i: 0..n-1 {}   // ranges are inclusive!
if x == { case 1; ... case 2; ... }                  // switch (no fallthrough; #through to fall)
s := tprint("%/%", a, b);  // temp-allocated; print/sprint/tprint use % for every arg
defer free(p);  #if OS == .LINUX {}  #run compile_time_proc();
using t: *Thing;  // brings members into scope
x := cast(*T) ptr;  y: u32 = xx some_s64;   // xx = auto-cast
#import "Basic"; #load "file.jai";  // #load shares scope; #import is a module
```
- Strings are `{count, data}` and **not** NUL-terminated. Use `to_c_string(s)` (heap) or `temp_c_string(s)`, and `to_string(c_str)` to go the other way.
- Arrays: `[N]T` is fixed, `[..]T` is dynamic (`array_add`, `array_unordered_remove_by_index`, `array_ordered_remove_by_index`), and `[]T` is a view.
- Temporary storage: `temp` is the allocator. Call `reset_temporary_storage()` once per loop iteration in the main loop.
- Integer literal types need care. `u32` and `s32` don't mix without `xx` or `cast`. Float literals default to float32 when assigned to float32.

## C interop
```jai
libwlroots :: #library,system "libwlroots-0.20";   // generated bindings use these
foo :: (x: s32) -> *void #foreign libfoo "foo";     // C function
cb  :: (data: *void, x: u32) #c_call { push_context g_ctx { ... } }  // callback from C
```
- **Every procedure C calls must be `#c_call`.** Inside it there's no context, so you can't use print, allocators or temp until you `push_context`. We keep `g_ctx: #Context;`, set once in `main` (`g_ctx = context;`).
- Static C libs: `#library,no_dll "../build/obj/libclay"`. build.jai compiles them with clang before compiling Jai.
- You can't call a C varargs function. Use the `_array` variants (`wl_proxy_marshal_array_flags`) or write a tiny C shim in `src/c/`.
- Unions in bindings come through as `union { ... }` blocks. Bitfields aren't supported, so check the generated struct-size asserts.
- `wl_list` iteration: `wl_list_for_each` is a macro. Use our helper `for_wl_list(head, T, "link_field")` from `src/common/wl.jai`, or walk `link.next` manually: `container = cast(*T)(cast(*u8)link - offset_of(T, "link"))`.

## Patterns used here
- **Signals**: `listen(*wlr_obj.events.destroy, owner, handler)` returns a `*Listener`. Handlers have the shape `(owner: *Owner, data: *void)`. The owner keeps `listeners: [..] *Listener` and calls `unlisten_all(*owner.listeners)` on destroy.
- **Generated bindings** live in `bindings/` and come from `tools/gen_bindings.jai`, run with `./build.sh gen`. If a binding is wrong, fix the generator options or add a hand-written override in `bindings/overrides.jai`. Never hand-edit the generated file.
- **Logging**: `log_info`, `log_warn`, `log_err` from `src/common/log.jai`, which writes to stderr with a timestamp.

## Gotchas we hit
- **`cast` binds looser than `<<`, `>>`, `|`, `&`**: `cast(u64) a << 56` shifts the *uncast* value first. Always write `(cast(u64) a) << 56`. Arithmetic (`cast(float) i / 2`) is fine.
- No octal (`0o700`) or exponent float literals (`1e-5`). Write `448` and `0.00001`.
- Reverse numeric ranges: `for < i: 0..n` needs `#v2`. Use `for k: 0..n { i := n - k; }` instead.
- Default argument values must be constants, so theme tokens live in a constant struct namespace (`theme :: struct { foreground :: ...; }`).
- A struct field or global named like its type (`xkb_state: *xkb_state`, `foo_listener := foo_listener.{}`) causes a "circular dependency" error. Rename one of them.
- `interface` is a keyword, so generated bindings rename it to `interface_` (tools/fix_bindings.py).
- Library names with dots (`libwlroots-0.20`) break `#library`. We symlink to `libwlroots_0_20.so` (scripts/vendor.sh).
- SIGCHLD set to SIG_IGN is inherited across exec. Children that use `run_command`/`waitpid` must reset it to SIG_DFL (the compositor does this in spawned children).
- `#import "POSIX"` already declares many libc functions. Check there before declaring your own `#foreign libc` duplicate, because duplicates cause redeclaration errors.
- `offset_of` takes the member name as a string literal or an identifier, depending on the version. See `how_to/` and `modules/Basic`.
- Struct literals: `.{x=1, y=2}` needs a known target type. Write `Foo.{...}` if inference fails.
- `for` over a dynamic array while removing from it: iterate in reverse (`for < arr`) or use `remove it;` (supported inside `for`).
