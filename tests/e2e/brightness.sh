# Brightness slider against the fake backlight (LAVENDER_BACKLIGHT_DIR from scripts/lib.sh).
assert_bl() { local v; v=$(cat "$LAVENDER_BACKLIGHT_DIR/brightness"); if [[ $v -ge $1 && $v -le $2 ]]; then echo "  ok   $3 ($v)"; else echo "  FAIL $3 ($v)"; FAILED=1; fi; }
sleep 1
jq -e 'has("bright")' "$LAVENDER_SHELL_LAYOUT_DUMP" >/dev/null && echo "  ok   brightness item shown with a backlight" || { echo "  FAIL brightness item missing"; FAILED=1; }
click_item bright; sleep 0.5; shot bright-open
# slider track inside the popover: drag to ~25% by clicking (popover card at x≈68..388; slider spans the middle)
read -r x y w h < <(jq -r '.bright | "\(.[0]) \(.[1]) \(.[2]) \(.[3])"' "$LAVENDER_SHELL_LAYOUT_DUMP")
assert_bl 590 610 "initial brightness 60%"
