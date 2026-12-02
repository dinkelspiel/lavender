// Pure layout model: workspaces (vertical, numbered) → pages (horizontal strip) → dwindle tree + floating.
// NO wlroots here — tests/run.jai exercises this file directly.
//
// Coordinates: boxes computed by page_layout() are relative to the page's usable area origin (0,0 = top-left of usable
// area). The compositor adds output position + page index * output width.

Rect :: struct {
    x, y, w, h: float;
}

Dir :: enum u8 { LEFT; RIGHT; UP; DOWN; }

Win :: struct {
    id:         u32;
    ws:         *Workspace;
    page:       *Page;
    node:       *Node;          // dwindle leaf (null when floating)
    floating:   bool;
    fullscreen: bool;
    float_box:  Rect;           // relative to usable area of its page
    box:        Rect;           // last computed box (relative to usable area of its page)
    min_w, min_h: float;
    user:       *void;          // compositor View
}

Node :: struct {
    parent:   *Node;
    a, b:     *Node;            // children (both null for leaf)
    win:      *Win;             // leaf only
    split_h:  bool;             // true: a | b side by side; false: a over b
    split_locked: bool;         // set by togglesplit; otherwise recomputed from aspect on layout (hyprland preserve_split=false)
    ratio:    float = 0.5;
    box:      Rect;
}

Page :: struct {
    root:     *Node;
    floating: [..] *Win;
}

Workspace :: struct {
    id:        int;             // 1-based number shown to the user
    pages:     [..] *Page;
    cur_page:  int;             // 0-based
    focus:     [..] *Win;       // focus history, most recent last
    user:      *void;           // compositor state (Ws_State)
}

Layout_Config :: struct {
    // gaps_in is applied on each side that touches a sibling (2·gaps_in between windows), gaps_out at the page edge.
    // Defaults keep both equal: 12 px between windows and 12 px to the edge (`gaps = N` in the config sets both).
    gaps_in:  float = 6;
    gaps_out: float = 12;
}

Model :: struct {
    workspaces: [..] *Workspace;   // index i ↔ id i+1
    cfg:        Layout_Config;
    next_win_id: u32 = 1;
}

// ---------------------------------------------------------------- workspace / page access

model_ws :: (m: *Model, id: int) -> *Workspace {
    // Returns workspace with number id, creating 1..id as needed.
    while m.workspaces.count < id {
        ws := New(Workspace);
        ws.id = m.workspaces.count + 1;
        array_add(*ws.pages, New(Page));
        array_add(*m.workspaces, ws);
    }
    return m.workspaces[id - 1];
}

ws_page :: (ws: *Workspace, index: int) -> *Page {
    while ws.pages.count <= index array_add(*ws.pages, New(Page));
    return ws.pages[index];
}

current_page :: (ws: *Workspace) -> *Page { return ws_page(ws, ws.cur_page); }

page_is_empty :: (p: *Page) -> bool { return p.root == null && p.floating.count == 0; }

ws_is_empty :: (ws: *Workspace) -> bool {
    for ws.pages if !page_is_empty(it) return false;
    return true;
}

page_index :: (ws: *Workspace, p: *Page) -> int {
    for ws.pages if it == p return it_index;
    return -1;
}

ws_window_count :: (ws: *Workspace) -> int {
    n := 0;
    for ws.pages n += page_window_count(it);
    return n;
}

page_window_count :: (p: *Page) -> int {
    return count_leaves(p.root) + p.floating.count;
}

count_leaves :: (n: *Node) -> int {
    if !n return 0;
    if n.win return 1;
    return count_leaves(n.a) + count_leaves(n.b);
}

// Growth rule: you may move to page `target` only if every page before it exists, and moving right from the last page
// creates a new one only when the last page is non-empty. Returns the page index actually reached.
ws_clamp_page_target :: (ws: *Workspace, target: int) -> int {
    if target < 0 return 0;
    last := ws.pages.count - 1;
    if target <= last return target;
    // target > last: allow exactly one new page if last is non-empty.
    if page_is_empty(ws.pages[last]) return last;
    return last + 1;
}

model_clamp_ws_target :: (m: *Model, target: int) -> int {
    if target < 1 return 1;
    n := m.workspaces.count;
    if target <= n return target;
    if n == 0 return 1;
    if ws_is_empty(m.workspaces[n - 1]) return n;
    return n + 1;
}

// Remove trailing empty pages that aren't the current page. Middle empty pages are kept so indices stay stable
// (ws.cur_page never shifts).
ws_prune_pages :: (ws: *Workspace) {
    while ws.pages.count > 1 {
        last := ws.pages.count - 1;
        if last == ws.cur_page || !page_is_empty(ws.pages[last]) break;
        free(ws.pages[last]);
        ws.pages.count -= 1;
    }
}

// Remove trailing empty workspaces that are not in `keep` (visible workspaces). Ids stay stable.
model_prune_workspaces :: (m: *Model, keep: [] int) {
    for m.workspaces ws_prune_pages(it);
    while m.workspaces.count > 1 {
        last := m.workspaces[m.workspaces.count - 1];
        visible := false;
        for keep if it == last.id visible = true;
        if visible || !ws_is_empty(last) break;
        // A pruned workspace forgets its page offset, which is fine: it is empty.
        for last.pages free(it);
        array_free(last.pages);
        array_free(last.focus);
        free(last);
        m.workspaces.count -= 1;
    }
}

// ---------------------------------------------------------------- windows

model_new_win :: (m: *Model) -> *Win {
    w := New(Win);
    w.id = m.next_win_id;
    m.next_win_id += 1;
    return w;
}

// Insert into page as tiled, splitting `target` (a window on the same page) or the last leaf.
page_insert_tiled :: (p: *Page, w: *Win, target: *Win, area: Rect, cfg: Layout_Config) {
    leaf := New(Node);
    leaf.win = w;
    w.node = leaf;
    w.floating = false;
    if !p.root { p.root = leaf; return; }

    t: *Node;
    if target && target.page == p && target.node t = target.node;
    else t = last_leaf(p.root);

    // Make sure boxes are fresh so the aspect decision is right.
    page_layout(p, area, cfg);
    parent := New(Node);
    parent.box = t.box;
    parent.split_h = t.box.w > t.box.h;
    parent.parent = t.parent;
    if t.parent {
        if t.parent.a == t t.parent.a = parent; else t.parent.b = parent;
    } else {
        p.root = parent;
    }
    parent.a = t;   // existing stays left/top
    parent.b = leaf;
    t.parent = parent;
    leaf.parent = parent;
}

last_leaf :: (n: *Node) -> *Node {
    while !n.win n = n.b;
    return n;
}

first_leaf :: (n: *Node) -> *Node {
    while !n.win n = n.a;
    return n;
}

// Detach window from its page (tiled or floating). Does not free the Win.
win_detach :: (w: *Win) {
    p := w.page;
    if !p return;
    if w.node {
        leaf := w.node;
        parent := leaf.parent;
        if !parent {
            p.root = null;
        } else {
            sibling := ifx parent.a == leaf then parent.b else parent.a;
            grand := parent.parent;
            sibling.parent = grand;
            if grand {
                if grand.a == parent grand.a = sibling; else grand.b = sibling;
            } else {
                p.root = sibling;
            }
            free(parent);
        }
        free(leaf);
        w.node = null;
    } else {
        for p.floating if it == w { remove it; }
    }
    if w.ws {
        for w.ws.focus if it == w { remove it; }
    }
    w.page = null;
}

win_attach :: (w: *Win, ws: *Workspace, p: *Page, target: *Win, area: Rect, cfg: Layout_Config) {
    w.ws = ws;
    w.page = p;
    if w.floating {
        array_add(*p.floating, w);
    } else {
        page_insert_tiled(p, w, target, area, cfg);
    }
}

// Focus history helpers
ws_touch_focus :: (ws: *Workspace, w: *Win) {
    for ws.focus if it == w { remove it; }
    array_add(*ws.focus, w);
}

// Most recently focused window on the given page (or null).
page_last_focused :: (ws: *Workspace, p: *Page) -> *Win {
    for < ws.focus if it.page == p return it;
    if p.root return first_leaf(p.root).win;
    if p.floating.count return p.floating[p.floating.count - 1];
    return null;
}

// ---------------------------------------------------------------- layout math

// Computes boxes for every window of the page. `area` is the usable area (origin = 0,0 in page space normally).
page_layout :: (p: *Page, area: Rect, cfg: Layout_Config) {
    if p.root {
        outer := Rect.{area.x + cfg.gaps_out, area.y + cfg.gaps_out, area.w - 2*cfg.gaps_out, area.h - 2*cfg.gaps_out};
        layout_node(p.root, outer, cfg);
    }
    for p.floating {
        if it.float_box.w <= 0 {
            fw := min(area.w * 0.5, 900.0);
            fh := min(area.h * 0.6, 640.0);
            it.float_box = .{area.x + (area.w - fw) / 2, area.y + (area.h - fh) / 2, fw, fh};
        }
        it.box = it.float_box;
    }
}

layout_node :: (n: *Node, box: Rect, cfg: Layout_Config) {
    n.box = box;
    if n.win {
        // gaps_in on each side between windows: shrink by gaps_in on sides that touch a sibling.
        n.win.box = box;
        return;
    }
    if !n.split_locked n.split_h = box.w > box.h;
    g := cfg.gaps_in;   // each side contributes gaps_in → 2*gaps_in between windows
    if n.split_h {
        wa := floor((box.w - 2*g) * n.ratio);
        a := Rect.{box.x, box.y, wa, box.h};
        b := Rect.{box.x + wa + 2*g, box.y, box.w - wa - 2*g, box.h};
        layout_node(n.a, a, cfg);
        layout_node(n.b, b, cfg);
    } else {
        ha := floor((box.h - 2*g) * n.ratio);
        a := Rect.{box.x, box.y, box.w, ha};
        b := Rect.{box.x, box.y + ha + 2*g, box.w, box.h - ha - 2*g};
        layout_node(n.a, a, cfg);
        layout_node(n.b, b, cfg);
    }
}

node_toggle_split :: (w: *Win) {
    if !w.node || !w.node.parent return;
    p := w.node.parent;
    p.split_h = !p.split_h;
    p.split_locked = true;
}

// Adjust split ratio of the nearest ancestor split along the axis of `dir` by delta pixels.
node_resize :: (w: *Win, dx: float, dy: float) {
    if !w.node return;
    n := w.node;
    // horizontal
    if dx != 0 {
        c := n;
        while c.parent && !(c.parent.split_h) c = c.parent;
        if c.parent {
            par := c.parent;
            usable := max(par.box.w, 1.0);
            par.ratio = clamp(par.ratio + dx / usable, 0.1, 0.9);
        }
    }
    if dy != 0 {
        c := n;
        while c.parent && c.parent.split_h c = c.parent;
        if c.parent {
            par := c.parent;
            usable := max(par.box.h, 1.0);
            par.ratio = clamp(par.ratio + dy / usable, 0.1, 0.9);
        }
    }
}

// Swap the positions of two tiled windows (can be on different pages).
swap_wins :: (a: *Win, b: *Win) {
    if !a.node || !b.node return;
    na, nb := a.node, b.node;
    na.win, nb.win = b, a;
    a.node, b.node = nb, na;
    pa, pb := a.page, b.page;
    a.page, b.page = pb, pa;
}

// ---------------------------------------------------------------- spatial neighbours

center :: (r: Rect) -> float, float { return r.x + r.w / 2, r.y + r.h / 2; }

// Find the best window in `dir` from `from` among the page's windows (tiled + floating).
page_neighbor :: (p: *Page, from: Rect, dir: Dir) -> *Win {
    best: *Win;
    best_score := FLOAT32_MAX;
    cx, cy := center(from);
    visit :: (w: *Win) #expand {
        r := w.box;
        ok := false;
        overlap := 0.0;
        dist := 0.0;
        if dir == {
            case .LEFT;  ok = r.x + r.w <= from.x + 1; overlap = min(r.y + r.h, from.y + from.h) - max(r.y, from.y); dist = from.x - (r.x + r.w);
            case .RIGHT; ok = r.x >= from.x + from.w - 1; overlap = min(r.y + r.h, from.y + from.h) - max(r.y, from.y); dist = r.x - (from.x + from.w);
            case .UP;    ok = r.y + r.h <= from.y + 1; overlap = min(r.x + r.w, from.x + from.w) - max(r.x, from.x); dist = from.y - (r.y + r.h);
            case .DOWN;  ok = r.y >= from.y + from.h - 1; overlap = min(r.x + r.w, from.x + from.w) - max(r.x, from.x); dist = r.y - (from.y + from.h);
        }
        if ok {
            wx, wy := center(r);
            // prefer overlapping along the perpendicular axis, then nearest
            score := dist + (ifx overlap > 0 then 0.0 else 10000.0) + 0.1 * (abs(wx - cx) + abs(wy - cy));
            if score < best_score { best_score = score; best = w; }
        }
    }
    collect :: (n: *Node, list: *[..] *Win) {
        if !n return;
        if n.win { array_add(list, n.win); return; }
        collect(n.a, list); collect(n.b, list);
    }
    list: [..] *Win;
    list.allocator = temp;
    collect(p.root, *list);
    for p.floating array_add(*list, it);
    for list { if it.box.x == from.x && it.box.y == from.y && it.box.w == from.w && it.box.h == from.h continue; visit(it); }
    return best;
}

// Nearest window on page to an edge (used when focus crosses a page boundary): entering from the left edge picks the
// leftmost window closest in y to `y`.
page_edge_window :: (p: *Page, enter_from: Dir, y: float) -> *Win {
    best: *Win;
    best_score := FLOAT32_MAX;
    collect :: (n: *Node, list: *[..] *Win) {
        if !n return;
        if n.win { array_add(list, n.win); return; }
        collect(n.a, list); collect(n.b, list);
    }
    list: [..] *Win;
    list.allocator = temp;
    collect(p.root, *list);
    for list {
        _, cy := center(it.box);
        edge := ifx enter_from == .LEFT then it.box.x else -(it.box.x + it.box.w);
        score := edge * 10 + abs(cy - y);
        if score < best_score { best_score = score; best = it; }
    }
    return best;
}

#scope_file
#import "Math";
