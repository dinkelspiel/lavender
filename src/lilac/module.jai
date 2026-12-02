// lilac — criminally lightweight UI library: Vulkan SDF renderer + FreeType atlas + Clay layout + shadcn components.
#import "Basic";
#import "Math";
#import "String";
#import "File";
#import "Hash_Table";
#import "Vulkan";
#import "freetype-2.12.1";
#import "clay";
#import "common";

#load "theme.jai";
#load "text.jai";
#load "vk.jai";
#load "ui.jai";
#load "components.jai";
#load "../compositor/anim.jai";    // Tween, Spring, cubic-bezier (pure, shared with the compositor)

lilac_init :: (wl_display: *void, assets: string) -> bool {
    lilac_ctx = context;
    t0 := now_ms();
    if !text_init(assets) return false;
    t1 := now_ms();
    if !vk_init(wl_display) return false;
    if env("LAVENDER_TRACE_STARTUP") log_info("lilac: fonts % ms, vulkan % ms (instance % / device % / pipeline %)",
        fmt_fixed(t1 - t0, 1), fmt_fixed(now_ms() - t1, 1), fmt_fixed(vk_timing[0], 1), fmt_fixed(vk_timing[1], 1), fmt_fixed(vk_timing[2], 1));
    return true;
}
