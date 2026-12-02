# Empty-workspace dashboard, SUPER overview (masonry + hover), app search. Sourced by scripts/headless.sh.
sleep 1.5
shot ov-01-desktop-bento
ctl exec foot >/dev/null; wait_for '.windows == 1'; ctl exec foot >/dev/null; wait_for '.windows == 2'
ctl exec foot >/dev/null; wait_for '.windows == 3'; settle; sleep 0.6
shot ov-02-windows
ctl overview >/dev/null; sleep 1.2
shot ov-03-overview
ctl pointer-move 700 400 >/dev/null; sleep 0.5
shot ov-04-hover
wtype cal; sleep 1.8
shot ov-05-search
wtype -k BackSpace -k BackSpace -k BackSpace; sleep 0.2
wtype -k Escape; sleep 0.5
assert '.windows == 3' "overview closed without side effects"
ctl workspace 2 >/dev/null; settle; sleep 0.6
shot ov-06-desktop-ws2
