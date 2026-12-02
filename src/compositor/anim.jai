// Motion primitives for the compositor (pure; tested). See .claude/skills/motion.
// Units: positions in logical px, time in ms, velocity in px/ms.

Bezier :: struct { x1, y1, x2, y2: float; }

cubic_bezier :: (x1: float, y1: float, x2: float, y2: float) -> Bezier { return .{x1, y1, x2, y2}; }

EASE_OUT    :: Bezier.{0.23, 1, 0.32, 1};
EASE_DRAWER :: Bezier.{0.32, 0.72, 0, 1};
EASE_IN_OUT :: Bezier.{0.77, 0, 0.175, 1};

DUR_PAGE    :: 180.0;
DUR_REFLOW  :: 180.0;
DUR_OPEN    :: 160.0;

bezier_eval :: (b: Bezier, t: float) -> float {
    if t <= 0 return 0;
    if t >= 1 return 1;
    // Solve x(u) = t for u with Newton, fall back to bisection.
    bx :: (u: float, a: float, c: float) -> float { iu := 1 - u; return 3*iu*iu*u*a + 3*iu*u*u*c + u*u*u; }
    dbx :: (u: float, a: float, c: float) -> float { iu := 1 - u; return 3*iu*iu*a + 6*iu*u*(c - a) + 3*u*u*(1 - c); }
    u := t;
    for 1..8 {
        x := bx(u, b.x1, b.x2) - t;
        d := dbx(u, b.x1, b.x2);
        if abs(x) < 0.00001 break;
        if abs(d) < 0.000001 break;
        u -= x / d;
    }
    if u < 0 || u > 1 || abs(bx(u, b.x1, b.x2) - t) > 0.001 {
        lo, hi := 0.0, 1.0;
        for 1..30 {
            u = (lo + hi) / 2;
            if bx(u, b.x1, b.x2) < t lo = u; else hi = u;
        }
    }
    return bx(u, b.y1, b.y2);
}

// Tween: retargetable. When retargeted mid-flight it starts from the current value (no jump).
Tween :: struct {
    from, to:  float;
    start:     float64;     // ms
    duration:  float;
    curve:     Bezier = EASE_OUT;
    active:    bool;
}

tween_value :: (tw: *Tween, now: float64) -> float {
    if !tw.active return tw.to;
    t := cast(float) ((now - tw.start) / max(tw.duration, 0.001));
    if t >= 1 { tw.active = false; return tw.to; }
    return tw.from + (tw.to - tw.from) * bezier_eval(tw.curve, t);
}

tween_start :: (tw: *Tween, to: float, now: float64, duration: float, curve := EASE_OUT) {
    cur := tween_value(tw, now);
    tw.from = cur;
    tw.to = to;
    tw.start = now;
    tw.duration = duration;
    tw.curve = curve;
    tw.active = duration > 0 && abs(to - cur) > 0.01;
}

tween_set :: (tw: *Tween, v: float) { tw.from = v; tw.to = v; tw.active = false; }

// Critically damped spring (mass 1). Interruptible: retarget keeps x and v.
Spring :: struct {
    x, v:       float;      // v in px/ms
    target:     float;
    stiffness:  float = 900;   // per s^2
    active:     bool;
}

spring_reset :: (s: *Spring, x: float) { s.x = x; s.v = 0; s.target = x; s.active = false; }
spring_retarget :: (s: *Spring, target: float) { s.target = target; s.active = true; }

spring_step :: (s: *Spring, dt_ms: float) {
    if !s.active return;
    // integrate in seconds with substeps for stability
    k := s.stiffness;
    c := 2 * sqrt(k);
    steps := max(1, cast(int) ceil(dt_ms / 4));
    h := dt_ms / 1000.0 / steps;
    vs := s.v * 1000.0;      // px/s
    for 1..steps {
        a := -k * (s.x - s.target) - c * vs;
        vs += a * h;
        s.x += vs * h;
    }
    s.v = vs / 1000.0;
    if abs(s.x - s.target) < 0.5 && abs(s.v) < 0.05 {
        s.x = s.target; s.v = 0; s.active = false;
    }
}

spring_done :: (s: *Spring) -> bool { return !s.active; }

// Rubber-band damping for over-drag beyond an edge (Emil/iOS style).
rubber_band :: (x: float, dim: float) -> float {
    if dim <= 0 return 0;
    sign := ifx x < 0 then -1.0 else 1.0;
    ax := abs(x);
    return sign * (1 - 1 / (ax * 0.55 / dim + 1)) * dim;
}

// Velocity tracker: keeps samples of the last 80ms.
Velocity_Tracker :: struct {
    t: [16] float64;
    x: [16] float;
    n: int;
}

vt_reset :: (vt: *Velocity_Tracker) { vt.n = 0; }

vt_add :: (vt: *Velocity_Tracker, t: float64, x: float) {
    if vt.n == vt.t.count {
        for i: 1..vt.n-1 { vt.t[i-1] = vt.t[i]; vt.x[i-1] = vt.x[i]; }
        vt.n -= 1;
    }
    vt.t[vt.n] = t; vt.x[vt.n] = x; vt.n += 1;
}

vt_velocity :: (vt: *Velocity_Tracker, now: float64) -> float {
    if vt.n < 2 return 0;
    // oldest sample within 50ms window
    first := vt.n - 1;
    while first > 0 && now - vt.t[first - 1] <= 50 first -= 1;
    if first == vt.n - 1 first = max(0, vt.n - 2);
    dt := cast(float) (vt.t[vt.n - 1] - vt.t[first]);
    if dt <= 0.5 return 0;
    return (vt.x[vt.n - 1] - vt.x[first]) / dt;
}
