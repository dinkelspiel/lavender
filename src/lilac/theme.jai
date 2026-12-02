// shadcn/ui new-york-v4 neutral (dark) tokens → sRGB. See .claude/skills/shadcn-design.

Color :: struct { r, g, b, a: float; }   // straight (non-premultiplied) sRGB 0..1

rgb :: (hex: u32, a := 1.0) -> Color {
    return .{cast(float) ((hex >> 16) & 0xff) / 255.0, cast(float) ((hex >> 8) & 0xff) / 255.0, cast(float) (hex & 0xff) / 255.0, a};
}
with_alpha :: (c: Color, a: float) -> Color { return .{c.r, c.g, c.b, c.a * a}; }
mix :: (a: Color, b: Color, t: float) -> Color {
    return .{a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t};
}
premul :: (c: Color, opacity := 1.0) -> [4] float {
    a := c.a * opacity;
    return .[c.r * a, c.g * a, c.b * a, a];
}

theme :: struct {   // namespace of constants (usable as default arguments)
    background            :: #run rgb(0x0a0a0a);
    foreground            :: #run rgb(0xfafafa);
    card                  :: #run rgb(0x171717);
    popover               :: #run rgb(0x171717);
    primary               :: #run rgb(0xe5e5e5);
    primary_foreground    :: #run rgb(0x171717);
    secondary             :: #run rgb(0x262626);
    muted                 :: #run rgb(0x262626);
    muted_foreground      :: #run rgb(0xa1a1a1);
    accent                :: #run rgb(0x262626);
    destructive           :: #run rgb(0xff6467);
    border                :: #run rgb(0xffffff, 0.10);
    input                 :: #run rgb(0xffffff, 0.15);
    ring                  :: #run rgb(0x737373);
    sidebar               :: #run rgb(0x171717);
    sidebar_accent        :: #run rgb(0x262626);
    sidebar_border        :: #run rgb(0xffffff, 0.10);
    brand                 :: #run rgb(0xa78bfa);    // lavender (violet-400)
    brand_foreground      :: #run rgb(0x1e1b2e);
    success               :: #run rgb(0x4ade80);
    warning               :: #run rgb(0xfbbf24);
    shadow                :: #run rgb(0x000000, 0.35);
}


// The brand accent is a user setting (Settings → Appearance), so it lives in variables rather than in `theme`.
// `theme.brand` stays the default (lavender).
accent:    Color = theme.brand;
accent_fg: Color = theme.brand_foreground;

// Accent presets: name, colour, foreground on top of it (all Tailwind 400 shades, readable on the dark theme).
Accent_Preset :: struct { name: string; hex: u32; fg: u32; }
ACCENTS :: Accent_Preset.[
    .{"Lavender", 0xa78bfa, 0x1e1b2e}, .{"Blue", 0x60a5fa, 0x0b1a2e}, .{"Teal", 0x2dd4bf, 0x05201c},
    .{"Green", 0x4ade80, 0x062010}, .{"Amber", 0xfbbf24, 0x261a02}, .{"Orange", 0xfb923c, 0x2a1203},
    .{"Rose", 0xfb7185, 0x2b0a10}, .{"Pink", 0xf472b6, 0x2b0a1c}, .{"Slate", 0xa1a1aa, 0x18181b},
];

set_accent :: (hex: u32) {
    accent = rgb(hex & 0xffffff);
    accent_fg = theme.brand_foreground;
    for ACCENTS if it.hex == (hex & 0xffffff) accent_fg = rgb(it.fg);
}

// Tailwind spacing scale (1 unit = 4px) and radii (--radius = 10px)
SP :: (n: float) -> float { return n * 4; }
RADIUS_SM :: 6.0;
RADIUS_MD :: 8.0;
RADIUS_LG :: 10.0;
RADIUS_XL :: 14.0;
RADIUS_FULL :: 9999.0;

TEXT_XS :: 12.0;
TEXT_SM :: 14.0;
TEXT_BASE :: 16.0;
TEXT_LG :: 18.0;
TEXT_2XL :: 24.0;
TEXT_4XL :: 36.0;

ICON_SM :: 16.0;
ICON_MD :: 18.0;

// Lucide codepoints (assets/fonts/lucide-codepoints.txt)
Icon :: enum u32 {
    ACTIVITY :: 57400; BATTERY :: 57427; BATTERY_CHARGING :: 57428; BATTERY_FULL :: 57429; BATTERY_LOW :: 57430;
    BATTERY_MEDIUM :: 57431; BATTERY_WARNING :: 58284; BLUETOOTH :: 57436; BLUETOOTH_CONNECTED :: 57784;
    BLUETOOTH_OFF :: 57785; BLUETOOTH_SEARCHING :: 57786; CALENDAR :: 57443; CHECK :: 57452; CHEVRON_DOWN :: 57453;
    CHEVRON_LEFT :: 57454; CHEVRON_RIGHT :: 57455; CHEVRON_UP :: 57456; CIRCLE :: 57462; CLOCK :: 57479; CPU :: 57513;
    ELLIPSIS :: 57526; EYE :: 57530; EYE_OFF :: 57531; HEADPHONES :: 57585; LINK :: 57602; LOADER :: 57609;
    LOADER_CIRCLE :: 57610; LOCK :: 57611; LOG_OUT :: 57614; MONITOR :: 57629; POWER :: 57664; REFRESH_CW :: 57669;
    SEARCH :: 57681; SETTINGS :: 57684; SMARTPHONE :: 57699; SPEAKER :: 57702; SUN :: 57720; SUN_DIM :: 58009;
    VOLUME :: 57769; VOLUME_1 :: 57770; VOLUME_2 :: 57771; VOLUME_X :: 57772; VOLUME_OFF :: 58918;
    WIFI :: 57774; WIFI_OFF :: 57775; WIFI_HIGH :: 58871; WIFI_LOW :: 58872; WIFI_ZERO :: 58873; X :: 57778;
    ZAP :: 57780; GAUGE :: 57791; LAPTOP :: 57805; KEYBOARD :: 57988; MOUSE :: 57998; LEAF :: 58078; PLUG :: 58239;
    PLUG_ZAP :: 58460; UNPLUG :: 58461; MEMORY_STICK :: 58437; DOT :: 58447; ETHERNET :: 58912; NETWORK :: 57637;
    FLAME :: 57554; CIRCLE_X :: 57476; MOON :: 57630; CIRCLE_CHECK :: 57894; ROTATE_CW :: 57673; POWER_OFF :: 57865; THERMOMETER :: 57734;
    ARCHIVE :: 57409; CIRCLE_ALERT :: 57463; FILE_TEXT :: 57548; FILM :: 57552; FOLDER :: 57559; MAIL :: 57615; MUSIC :: 57634;
    TRIANGLE_ALERT :: 57747; CHEVRONS_UP_DOWN :: 57873; COPY :: 57502;
    SQUARE :: 57703; PALETTE :: 57821; LAYOUT_GRID :: 57599; LAYOUT_DASHBOARD :: 57793; INFO :: 57593; IMAGE :: 57590; SETTINGS_2 :: 57925;
    SLIDERS_HORIZONTAL :: 58010; USER :: 57759; FOLDER_OPEN :: 57927; SPARKLES :: 58386; APP_WINDOW :: 58406; SHIELD :: 57688;
    SHIELD_CHECK :: 57855; TIMER :: 57824; MOUSE_POINTER_2 :: 57795; HARD_DRIVE :: 57581; LAYERS :: 58665; COMMAND :: 57498;
    GLOBE :: 57576; LOCK_KEYHOLE :: 58673; SCALING :: 58092; CALENDAR_CLOCK :: 58116; WALLPAPER :: 58443; TERMINAL :: 57729;
    CROP :: 57515; CAMERA :: 57444; SCAN :: 57943; SQUARE_DASHED :: 57803; SQUARE_DASHED_MOUSE_POINTER :: 58633;
    MOVE_HORIZONTAL :: 57798; HAND :: 57815; GALLERY_HORIZONTAL :: 58574; CIRCLE_USER :: 58465; LANGUAGES :: 57598;
}
