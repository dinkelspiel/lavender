# Overview interactions by element id: hover → close button, close a window, click to focus (+scroll), swipe ws.
ctl exec foot >/dev/null; wait_for '.windows == 1'
ctl page next >/dev/null; settle; ctl exec foot >/dev/null; wait_for '.windows == 2'
ctl exec foot >/dev/null; wait_for '.windows == 3'; settle; sleep 0.4
assert '.workspaces[0].page == 2' "on page 2 before opening the overview"
ctl overview >/dev/null; sleep 1.2
ctl pointer-move $(ov_xy win3) >/dev/null; sleep 0.5
ctl pointer-move $(ov_xy close3) >/dev/null; sleep 0.4
shot ov2-hover-close
ctl pointer-click $(ov_xy close3) >/dev/null; sleep 1.2
assert '.windows == 2' "close button closed window 3"
jq -e 'has("win1")' "$LAVENDER_SHELL_LAYOUT_DUMP.overview" >/dev/null && echo "  ok   overview stayed open after closing a window" || { echo "  FAIL overview closed"; FAILED=1; }
shot ov2-after-close
ctl pointer-click $(ov_xy win1) >/dev/null; sleep 0.8
assert '.workspaces[0].page == 1 and .focused.id == 1' "clicking window 1 scrolls to page 1 and focuses it"
ctl overview >/dev/null; sleep 1.0
ctl gesture-sim 0 -400 120 >/dev/null; sleep 0.09; shot ov2-swipe-mid; sleep 1.0
assert '.active_ws == 2' "3-finger swipe in the overview changes workspace"
shot ov2-ws2
ctl gesture-sim 0 400 120 >/dev/null; sleep 1.0
assert '.active_ws == 1' "swipe back"
wtype -k Escape; sleep 0.4
