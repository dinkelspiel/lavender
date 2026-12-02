# Component gallery (lavender-shell --gallery on an overlay layer). Sourced by scripts/headless.sh.
lavender-shell --gallery >"$SHOTS/gallery.log" 2>&1 &
GPID=$!
sleep 1.5
shot gallery
# interact: toggle the second switch, type into the search input
ctl pointer-click 1180 410 >/dev/null; sleep 0.3
shot gallery-after
kill $GPID 2>/dev/null
