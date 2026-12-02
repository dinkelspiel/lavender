# Default scenario: tiling + pages + workspaces + per-workspace scroll memory. Sourced by scripts/headless.sh.
echo "== tiling"
ctl exec foot; wait_for '.windows == 1'
ctl exec foot; wait_for '.windows == 2'
ctl exec foot; wait_for '.windows == 3'; settle
assert '.workspaces[0].page_windows == [3]' "3 windows tiled on page 1"
assert '[.windows[] | select(.page == 1) | .pos[0]] | min >= 64' "windows start right of the sidebar gap (52+12)" get-windows
shot 01-tiled

echo "== pages"
ctl page next; settle
assert '.workspaces[0].page == 2 and .workspaces[0].pages == 2' "page 2 created from non-empty page 1"
ctl page next; settle
assert '.workspaces[0].page == 2' "cannot create page 3 while page 2 is empty"
ctl exec foot; wait_for '.windows == 4'; settle
shot 02-page2
ctl page next; settle; ctl page next; settle
assert '.workspaces[0].page == 3' "page 3 after page 2 got a window"

echo "== workspaces + per-workspace scroll"
ctl workspace 2; settle
ctl exec foot; wait_for '.windows == 5'; settle
ctl page next; settle
assert '.active_ws == 2 and .workspaces[1].page == 2' "ws2 on page 2"
ctl workspace 1; settle
assert '.workspaces[0].page == 3' "ws1 remembered page 3"
ctl workspace 2; settle
assert '.workspaces[1].page == 2' "ws2 remembered page 2"
shot 03-ws2

echo "== gesture"
ctl workspace 1; settle; ctl page 1; settle
ctl gesture-sim -400 0 120; settle
assert '.workspaces[0].page == 2' "fast 3-finger swipe left → next page"
ctl gesture-sim 60 0 600; settle
assert '.workspaces[0].page == 2' "short slow swipe springs back"
ctl gesture-sim 0 -400 120; settle
assert '.active_ws == 2' "swipe up → next workspace"
ctl set slowmo 8; ctl gesture-sim 0 400 120; sleep 0.25; shot 04-mid-gesture; ctl set slowmo 1; settle
assert '.active_ws == 1' "swipe down → previous workspace"

echo "== focus across pages"
ctl page 1; settle
ctl focus right; ctl focus right; ctl focus right; settle
assert '.workspaces[0].page == 2' "focus right past the edge scrolls to the next page"

echo "== fullscreen + floating"
ctl workspace 1 >/dev/null; settle; ctl page 1 >/dev/null; settle
ctl fullscreen >/dev/null; settle
assert '.windows[] | select(.focused) | .fullscreen == true' "fullscreen toggles on" get-windows
shot 05-fullscreen
ctl fullscreen >/dev/null; settle
ctl float >/dev/null; settle
assert '.windows[] | select(.focused) | .floating == true' "float toggles on" get-windows
shot 06-floating
ctl float >/dev/null; settle
assert '[.windows[] | select(.floating)] | length == 0' "float toggles off" get-windows

echo "== move window to workspace"
ctl move-to-workspace 4 >/dev/null; settle
assert '.workspaces | length >= 4' "workspace 4 created by moving a window"
assert '.workspaces[3].windows == 1' "window landed on ws4"
