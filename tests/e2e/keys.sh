# Default SUPER keys: tap SUPER → overview / app search, SUPER+←/→ pages (swipe replacement),
# SUPER+SHIFT+←/→ move the window to the neighbouring page, SUPER+SHIFT+N move it to workspace N.
check() { if eval "$1"; then echo "  ok   $2"; else echo "  FAIL $2"; FAILED=1; fi; }
winf() { ctl get-windows | jq -r --argjson id "$1" ".windows[] | select(.id == \$id) | .$2"; }

echo "== super keys"
ctl exec foot >/dev/null; wait_for '.windows == 1'
ctl exec foot >/dev/null; wait_for '.windows == 2'; settle; sleep 0.3
rm -f "$LAVENDER_SHELL_LAYOUT_DUMP.overview"
wtype -P Super_L -p Super_L; sleep 1.2
check '[[ -s "$LAVENDER_SHELL_LAYOUT_DUMP.overview" ]] && jq -e "has(\"win1\")" "$LAVENDER_SHELL_LAYOUT_DUMP.overview" >/dev/null' "tapping SUPER opens the overview / app search"
shot keys-01-overview
ctl overview close >/dev/null; sleep 0.6
check '! ctl key SUPER+r >/dev/null 2>&1' "SUPER+R is no longer bound"

ctl key SUPER+right >/dev/null; settle
assert '.workspaces[0].page == 2' "SUPER+→ goes to the next page (creating it, like a swipe)"
ctl key SUPER+left >/dev/null; settle
assert '.workspaces[0].page == 1' "SUPER+← goes back"

f=$(ctl get-state | jq '.focused.id')
ctl key SUPER+SHIFT+right >/dev/null; settle
check '[[ $(winf $f page) == 2 ]]' "SUPER+SHIFT+→ moves the focused window to the next page"
assert '.workspaces[0].page == 2' "…and follows it"
shot keys-02-moved-to-page2
ctl key SUPER+SHIFT+left >/dev/null; settle
check '[[ $(winf $f page) == 1 ]]' "SUPER+SHIFT+← moves it back"

ctl key SUPER+SHIFT+3 >/dev/null; settle
check '[[ $(winf $f ws) == 3 ]]' "SUPER+SHIFT+3 moves the focused window to workspace 3"
