// Build metaprogram. Invoked by ./build.sh (which first builds C deps + shaders).
//   jai build.jai - debug|release [only=<target>]
#import "Basic";
#import "Compiler";
#import "File";
#import "File_Utilities";
#import "String";

Target :: struct { name: string; main: string; }
TARGETS :: Target.[
    .{"lavender",       "src/compositor/main.jai"},
    .{"lavender-shell", "src/shell/main.jai"},
    .{"lavenderctl",    "src/ctl/main.jai"},
    .{"lavender-tests", "tests/run.jai"},
];

#run build();

build :: () {
    set_build_options_dc(.{do_output=false});
    args := get_build_options().compile_time_command_line;
    release := array_find(args, "release");
    only := "";
    for args if begins_with(it, "only=") only = slice(it, 5, it.count - 5);

    root := #filepath;   // directory of this file, with trailing slash
    make_directory_if_it_does_not_exist(tprint("%build", root));

    for t: TARGETS {
        if only && only != t.name continue;
        if !file_exists(tprint("%1%2", root, t.main)) continue;

        w := compiler_create_workspace(t.name);
        o := get_build_options(w);
        o.output_executable_name = t.name;
        o.output_path            = tprint("%build", root);
        o.intermediate_path      = tprint("%.build/%", root, t.name);
        o.text_output_flags      = 0;

        paths: [..] string;
        array_add(*paths, tprint("%modules", root), tprint("%src", root));
        for o.import_path array_add(*paths, it);
        o.import_path = paths;

        o.additional_linker_arguments = .["-L", tprint("%vendor/sysroot/usr/lib", root), "-rpath-link", tprint("%vendor/sysroot/usr/lib", root)];

        if release set_optimization(*o, .OPTIMIZED);
        else       set_optimization(*o, .DEBUG);
        o.backend = ifx release then .LLVM else .X64;

        set_build_options(o, w);
        add_build_string(tprint("LAVENDER_ROOT :: \"%\"; LAVENDER_RELEASE :: %;", root, release), w);
        add_build_file(tprint("%1%2", root, t.main), w);
    }
}
