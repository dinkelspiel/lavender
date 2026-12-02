#!/usr/bin/env python3
"""Post-process generated Jai bindings:
- rename identifiers that clash with Jai keywords (`interface`) or with their own type (`foo: *foo`)
- declare opaque C structs the generator referenced but never emitted (e.g. wl_display, wl_resource)
- give libwlroots an explicit .so name (".20" looks like an extension to Jai)"""
import re, sys
p = sys.argv[1]
MARK = "\n// ---- opaque types added by tools/fix_bindings.py ----\n"
text = open(p).read().split(MARK)[0]
out = []
for line in text.splitlines(keepends=True):
    line = line.replace("*wlr_session.udev", "*udev")
    line = re.sub(r"\binterface([:,)])", r"interface_\1", line)
    if "#foreign" in line or "#type" in line:
        line = re.sub(r"([(,] *)(\w+): (\**)\2\b", r"\1\2_: \3\2", line)
    out.append(line)
text = "".join(out)
# `libinput` is both the struct type and the library identifier.
text = text.replace('#foreign libinput;', '#foreign libinput_lib;').replace('libinput :: #library,system "libinput";', 'libinput_lib :: #library,system "libinput";')
# wayland-server-protocol.h declares both `extern struct wl_interface foo_interface` and a server vtable
# `struct foo_interface {...}`. We only need the former; drop the vtable structs.
externs = set(re.findall(r"^(\w+_interface): wl_interface #elsewhere", text, re.M))
text = re.sub(r"^(\w+_interface) :: struct \{.*?^\}\n", lambda m: "" if m.group(1) in externs else m.group(0), text, flags=re.M | re.S)
# Jai can't name a library with dots in it ("-0.20" looks like an extension and -l breaks). build.sh symlinks
# vendor/sysroot/usr/lib/libwlroots_0_20.so → libwlroots-0.20.so; the SONAME recorded at link time is still libwlroots-0.20.so.
text = text.replace('#library,system "libwlroots-0.20";', '#library "../vendor/sysroot/usr/lib/libwlroots_0_20";')

declared = set(re.findall(r"^\s*(\w+)\s*::", text, re.M))
used = set(re.findall(r"\*+(\w+)", text))
builtin = {"void", "u8", "s8", "u16", "s16", "u32", "s32", "u64", "s64", "float", "float32", "float64", "bool", "int", "string"}
# POSIX-provided types are resolved by the module's #import "POSIX"
posix = {"timespec", "FILE", "pid_t", "clockid_t", "time_t", "dev_t", "va_list", "__va_list_tag", "uid_t", "gid_t", "size_t"}
missing = sorted(t for t in used if t not in declared and t not in builtin and t not in posix)
# by-value uses of undeclared types are protocol enums from scanner headers → u32
values = set(re.findall(r":\s+(\w+)\s*[;,)=]", text)) | set(re.findall(r"->\s*(\w+)\s", text))
enums = sorted(t for t in values if t not in declared and t not in builtin and t not in posix and t not in missing
               and not t[0].isdigit() and t not in ("null", "true", "false"))
if missing or enums:
    text += MARK + "#scope_export\n" + "".join(f"{t} :: struct {{ _opaque: u8; }}\n" for t in missing)
    text += "".join(f"{t} :: u32;\n" for t in enums)
open(p, "w").write(text)
print("fix_bindings: opaque:", " ".join(missing), "| enums as u32:", " ".join(enums))
