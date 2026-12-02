---
name: motion
description: Animation rules for lavender (compositor transitions, gesture physics, lilac UI micro-interactions), distilled from Emil Kowalski (emilkowal.ski). Load before writing or tuning ANY animation, easing, spring, gesture release, hover/press feedback, popover or tooltip motion.
---

# Motion rules (after Emil Kowalski)

Sources: emilkowal.ski/ui/great-animations, /7-practical-animation-tips, /you-dont-need-animations, /building-a-toast-component, /building-a-drawer-component. His examples are CSS; I've translated them to our Jai primitives in `src/lilac/motion.jai` (UI) and `src/compositor/anim.jai` (compositor).

## Decide whether to animate at all
- Only animate when there's a reason: to explain spatial relationships (pages and workspaces), to show a change of state, or to stop something from appearing jarringly.
- "Delight" animations are acceptable only on things the user rarely sees.
- **How often an action happens sets the budget.** If the user does something tens or hundreds of times a day, the animation should be minimal or absent. Hover colour on bar items therefore changes instantly. It is not animated.
- **Never animate a keyboard-initiated action for its own sake.** Spatial navigation by keyboard (SUPER+CTRL+arrows) is an exception, because it explains where you went. Keep it at 180 ms or less, and make sure a repeated key press retargets mid-flight instead of queueing.
- Honour `animations = false` in the config, which works like a reduced-motion setting. With it off, opacity still changes but nothing slides or scales.

## Where each rule is applied (keep this list current)
| Element | Motion |
|---|---|
| Buttons, icon buttons, sidebar items, ws pills, list rows, app tiles, segmented options | press 0.97, 150 ms ease-out (`press_scale`) |
| Popover | in 150 ms / out 100 ms; opacity and scale 0.96 from the trigger's y on the card's left edge |
| Tooltip | 500 ms first delay, instant within 300 ms, in 125 ms from 0.97 |
| Overview | in 160 ms / out 120 ms: backdrop fade, content 0.98 → 1 |
| Overview cards | hover lift 1.03 at 150 ms; close button opacity + scale 0.9 → 1 at 120 ms; closing card fades with scale 0.94 at 150 ms |
| Overview workspace change | grid slides 32 px in the direction of travel, 180 ms ease-out |
| Overview keyboard selection, search typing | none (keyboard-driven) |
| Bento dashboard | in 220 ms ease-out (opacity, scale 0.985); out 140 ms |
| Workspace indicator | spring (k = 700) |
| Page dots | 180 ms |
| Switch thumb | 150 ms |
| Compositor page / workspace keys | 180 ms drawer curve; gesture follows the fingers 1:1, then a spring with release velocity |
| Window open | 160 ms fade plus 8 px rise (the frame fades with it); reflow glide 180 ms |
| Settings dialog | in 160 ms (backdrop fade, opacity + scale 0.96 → 1) / out 120 ms; page switches, search filtering and ↑/↓ are instant |
| Wallpaper change | 260 ms ease-out crossfade (rare action) |
| Screenshot overlay | dim in 150 ms / out 120 ms; selection follows the pointer 1:1 (no tween); toast in 150 ms (opacity, scale 0.96 → 1), held 2.4 s, out 120 ms; Esc / right-click cancel instantly |

## Duration
- UI motion stays **under 300 ms**: tooltip 125 ms, popover open 150 ms and close 100 ms, page or workspace switch 180 ms, window reflow 180 ms, window open 160 ms, switch thumb 150 ms.
- Exits are faster than enters.
- Something faster that feels the same is better. A 180 ms dropdown feels more responsive than a 400 ms one.

## Easing
- Enter and exit use **ease-out** (fast start, so it feels responsive). **Never use ease-in for UI**, because it feels slow at the same duration.
- The built-in curves are too weak. Our defaults:
  - `EASE_OUT  = cubic_bezier(0.23, 1, 0.32, 1)`: a strong ease-out for general UI.
  - `EASE_DRAWER = cubic_bezier(0.32, 0.72, 0, 1)`: the iOS-sheet curve, used for page and workspace slides.
  - `EASE_IN_OUT = cubic_bezier(0.77, 0, 0.175, 1)`: for things moving on screen from A to B that the user didn't initiate. Rare.
- For anything driven by a gesture, or that can be interrupted mid-flight, use **springs**, not tweens.

## Springs and gestures (compositor scrolling)
- While the fingers are down, the view follows them **1:1**. Write the offset directly, with no smoothing lag.
- **Rubber-band** past an edge that can't grow: damped offset `d = (1 - 1/(x*0.55/W + 1)) * W`. The more you drag, the less it moves. Don't hard-stop.
- On release, commit if `|offset| > 25 % of W` **or** `|velocity| > 0.4 px/ms`. A momentum flick commits even over a short distance. Velocity comes from the last ~50 ms of samples, not the whole gesture.
- Settle with a critically damped spring seeded with the release velocity: stiffness ≈ 900, damping = 2·√(stiffness·mass). Snap when |x| < 0.5 px and |v| < 0.05 px/ms.
- **Interruptible**: a new gesture or key press starts from the current position and velocity. It never restarts from zero, and it never waits for the previous animation to finish.
- Ignore extra fingers once a swipe has locked direction. Lock the axis after 16 px.

## Scale, opacity and origin
- **Never animate from scale 0.** Start at 0.95–0.97. Popover enter: opacity 0→1 and scale 0.96→1. Tooltip: 0.97→1.
- **The transform origin is the trigger**, not the centre. A popover opening to the right of a sidebar item scales from its left edge at the item's y.
- Press feedback: scale **0.97** while the pointer is held on a button or bar item, released with the 150 ms ease-out.
- Enter and exit move in the **same direction**, for spatial consistency.
- Animate only transform and opacity, never layout properties. In lilac, a scale or opacity group multiplies at render time, so it never re-runs the Clay layout.

## Tooltips
- Wait about 500 ms before the first tooltip. While moving between items within the next ~300 ms, later tooltips appear **instantly with no animation**.

## Performance
- Run at the display refresh rate or not at all. Request a frame callback only while an animation or spring is active. When nothing moves, the shell must sit at 0 % CPU.
- Interpolate in the frame callback with the presentation timestamp. Don't use timers for animation.

## Process
- Tune by trial and error, and look at it again the next day. Record the values in the constants above rather than scattering magic numbers.
- If an animation feels slow, shorten it before changing the curve. If it feels "off", check the origin and the direction first.
