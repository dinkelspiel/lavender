# Opens each sidebar popover and screenshots it. Sourced by scripts/headless.sh.
ctl exec foot; wait_for '.windows == 1'; settle
sleep 1.2   # let cpu history fill
for item in cpu mem bt wifi bright vol clock bat; do
  jq -e --arg n "$item" 'has($n)' "$LAVENDER_SHELL_LAYOUT_DUMP" >/dev/null || { echo "  skip $item (not shown)"; continue; }
  click_item "$item"; sleep 0.45; shot "pop-$item"
  ctl pointer-click 1200 500 >/dev/null; sleep 0.3
done
