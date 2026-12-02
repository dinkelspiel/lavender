# Mid-animation frames with 10× slow motion. Sourced by scripts/headless.sh.
ctl exec foot; wait_for '.windows == 1'; settle
ctl set slowmo 10 >/dev/null; sleep 0.3
ctl pointer-click 26 1030 >/dev/null; sleep 0.6; shot motion-popover-open
sleep 1.4; shot motion-popover-done
ctl pointer-click 900 500 >/dev/null; sleep 0.4
ctl workspace 3 >/dev/null; sleep 0.8; shot motion-ws-switch
ctl set slowmo 1 >/dev/null; settle
