---
name: shadcn-design
description: shadcn/ui (new-york-v4, neutral) design tokens and component specs translated to lilac (our Vulkan UI lib). Load before building or restyling any shell/popover UI or lilac component.
---

# shadcn → lilac reference

Lavender uses the **dark** theme. The tokens live in `src/lilac/theme.jai`, and they're sRGB conversions of shadcn's oklch values. Never hard-code colours in components. Use theme fields.

## Tokens (dark, neutral)
| token | oklch | sRGB |
|---|---|---|
| background | 0.145 0 0 | #0a0a0a |
| foreground | 0.985 0 0 | #fafafa |
| card / popover | 0.205 0 0 | #171717 |
| primary | 0.922 0 0 | #e5e5e5 |
| primary-foreground | 0.205 0 0 | #171717 |
| secondary / muted / accent | 0.269 0 0 | #262626 |
| muted-foreground | 0.708 0 0 | #a1a1a1 |
| destructive | 0.704 0.191 22.2 | #ff6467 |
| border | white @ 10 % | |
| input | white @ 15 % | |
| ring | 0.556 0 0 | #737373 |
| sidebar | 0.205 0 0 | #171717 |
| sidebar-accent | 0.269 0 0 | #262626 |
| sidebar-border | white @ 10 % | |

- Brand accent, used sparingly: lavender `#a78bfa` (violet-400). It marks the active workspace pill, the active window border, and slider and switch fills on the "brand" variant.
- Radius `--radius = 10px`. sm = 6, md = 8, lg = 10, xl = 14.
- The font is Geist; GeistMono is for numbers in tight places. Sizes: text-xs 12/16, text-sm 14/20, text-base 16/24. Weights: medium 500 for buttons and labels, semibold 600 for headings.
- Spacing comes from the Tailwind scale, where 1 unit = 4 px.

## Shadows (Tailwind v4)
- `shadow-xs`: 0 1px 2px 0 rgb(0 0 0 / .05)
- `shadow-sm`: 0 1px 3px 0 rgb(0 0 0 / .1), plus 0 1px 2px -1px rgb(0 0 0 / .1)
- `shadow-md`: 0 4px 6px -1px rgb(0 0 0 / .1), plus 0 2px 4px -2px rgb(0 0 0 / .1)
- `shadow-lg`: 0 10px 15px -3px rgb(0 0 0 / .1), plus 0 4px 6px -4px rgb(0 0 0 / .1)

On a dark background these are nearly invisible. Popovers rely on their 1 px border, and we use alpha 0.35 for a visible shadow-lg.

## Components (from the registry source, new-york-v4)
- **Button**: `inline-flex gap-2 rounded-md text-sm font-medium`.
  - Sizes: default `h-9 px-4 py-2`, sm `h-8 px-3 gap-1.5`, lg `h-10 px-6`, icon `size-9`, icon-sm `size-8`. Icons are 16 px.
  - default: `bg-primary text-primary-foreground hover:bg-primary/90`
  - secondary: `bg-secondary hover:bg-secondary/80`
  - outline (dark): `border bg-input/30 hover:bg-input/50 shadow-xs`
  - ghost (dark): `hover:bg-accent/50`
  - destructive (dark): `bg-destructive/60 text-white`
  - disabled: opacity 50 %
  - focus: `border-ring ring-[3px] ring-ring/50`
- **Switch**: track `h-[1.15rem] w-8` (18.4×32) `rounded-full`. Checked is `bg-primary`; unchecked is `bg-input/80` on dark. The thumb is `size-4` (16) `rounded-full`. On dark the thumb is `foreground` when unchecked and `primary-foreground` when checked. It translates by `calc(100% - 2px)`, i.e. 14 px.
- **Slider**: track `h-1.5 rounded-full bg-muted`, range `bg-primary`, thumb `size-4 rounded-full border border-primary bg-white shadow-sm` with `hover:ring-4 ring-ring/50`.
- **Card**: `rounded-xl border bg-card py-6 gap-6 shadow-sm`, with header and content `px-6`. Popovers are compact: use `p-4 gap-4`.
- **Popover**: `w-72 rounded-md border bg-popover p-4 shadow-md`. It animates in with fade-in-0, zoom-in-95, and a 2 px slide from its side. Ours is 320 wide for quick settings.
- **Tooltip**: `rounded-md bg-foreground text-background px-3 py-1.5 text-xs`. It's inverted: light on dark. Its arrow is a 10 px square rotated 45°.
- **Badge**: `rounded-full border px-2 py-0.5 text-xs font-medium`. Variants: secondary is `bg-secondary`, outline is `border-border`.
- **Input**: `h-9 rounded-md border border-input bg-input/30 px-3 py-1 text-sm shadow-xs`. Placeholder is `muted-foreground`. Focus is `border-ring ring-[3px] ring-ring/50`.
- **Progress**: track `h-2 rounded-full bg-primary/20`, fill `bg-primary`.
- **Separator**: 1 px `bg-border`.
- **Sidebar**: background `bg-sidebar`, a `border-r` in `sidebar-border`, items `rounded-md`, hover `bg-sidebar-accent`.
- **Calendar**: day cells `size-8 rounded-md text-sm`. Today is `bg-accent`, selected is `bg-primary text-primary-foreground`, and outside days are `text-muted-foreground opacity-50`. The nav buttons are ghost `size-8`.

## Rules
- Hierarchy comes from **muted-foreground** for secondary text, not from smaller sizes. The usual sizes are 14 for body text and 12 for meta.
- Borders are 1 physical px × scale, and always the `border` token.
- Don't add gradients. The only colour is the lavender accent and the destructive red.
- Icons are Lucide at 16 px (18 in the sidebar) with stroke weight as shipped. Codepoints are in `assets/fonts/lucide-codepoints.txt`.
