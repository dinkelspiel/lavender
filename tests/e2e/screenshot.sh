# Area screenshot: Print-equivalent IPC command → frozen overlay with crosshair → drag → PNG saved + clipboard.
rm -rf "$LAVENDER_SCREENSHOT_DIR"
ctl exec foot >/dev/null; wait_for '.windows == 1'; settle; sleep 0.4
wtype 'ls -la /usr/lib | head -40'; wtype -k Return; sleep 0.3
ctl pointer-move 640 360 >/dev/null
ctl screenshot >/dev/null; sleep 0.8
shot screenshot-hint
# Esc cancels without saving
wtype -k Escape; sleep 0.4
[[ -z $(ls "$LAVENDER_SCREENSHOT_DIR" 2>/dev/null) ]] && echo "  ok   esc cancels without saving" || { echo "  FAIL esc saved a file"; FAILED=1; }
# right click cancels; opening the overview mid-selection cancels it (the overview must get the keyboard)
ctl screenshot >/dev/null; sleep 0.8
ctl pointer-click 500 300 right >/dev/null; sleep 0.3
ctl screenshot >/dev/null; sleep 0.8
ctl overview open >/dev/null; sleep 0.5
wtype -k Escape; sleep 0.5
[[ -z $(ls "$LAVENDER_SCREENSHOT_DIR" 2>/dev/null) ]] && echo "  ok   right click / overview cancel without saving" || { echo "  FAIL a cancelled selection saved a file"; FAILED=1; }
ctl screenshot >/dev/null; sleep 0.8
# a click without a drag selects nothing
ctl pointer-click 500 300 >/dev/null; sleep 0.3
[[ -z $(ls "$LAVENDER_SCREENSHOT_DIR" 2>/dev/null) ]] && echo "  ok   a plain click does not capture" || { echo "  FAIL a click captured"; FAILED=1; }
# mid-drag: dimmed surroundings, accent outline, size readout; release saves
ctl pointer-drag 300 200 700 450 hold >/dev/null; sleep 0.3
shot screenshot-selecting
ctl pointer-release >/dev/null
for i in $(seq 40); do ls "$LAVENDER_SCREENSHOT_DIR"/*.png >/dev/null 2>&1 && break; sleep 0.1; done
sleep 0.3; shot screenshot-toast
f=$(ls "$LAVENDER_SCREENSHOT_DIR"/*.png 2>/dev/null | head -1)
if [[ -n $f ]]; then
  echo "  ok   saved $(basename "$f")"
  size=$(python3 -c "import struct,sys;d=open(sys.argv[1],'rb').read(24);print(*struct.unpack('>II',d[16:24]))" "$f")
  [[ $size == "400 250" ]] && echo "  ok   png is the dragged area (400x250)" || { echo "  FAIL png size $size, want 400 250"; FAILED=1; }
else
  echo "  FAIL no screenshot in $LAVENDER_SCREENSHOT_DIR"; FAILED=1
fi
types=$(timeout 2 wl-paste --list-types 2>/dev/null)
echo "$types" | grep -qx image/png && echo "  ok   clipboard holds image/png" || { echo "  FAIL clipboard types: $types"; FAILED=1; }
cp "$f" "$SHOTS/screenshot-saved.png" 2>/dev/null
sleep 3   # toast leaves on its own
shot screenshot-after
# full-screen variant
ctl screenshot screen >/dev/null
for i in $(seq 40); do [[ $(ls "$LAVENDER_SCREENSHOT_DIR"/*.png 2>/dev/null | wc -l) -ge 2 ]] && break; sleep 0.1; done
g=$(ls -t "$LAVENDER_SCREENSHOT_DIR"/*.png 2>/dev/null | head -1)
size=$([[ $g != "$f" && -n $g ]] && python3 -c "import struct,sys;d=open(sys.argv[1],'rb').read(24);print(*struct.unpack('>II',d[16:24]))" "$g")
[[ $size == "1920 1080" ]] && echo "  ok   'screenshot screen' saves the whole output (1920x1080)" || { echo "  FAIL screen shot size '$size'"; FAILED=1; }
