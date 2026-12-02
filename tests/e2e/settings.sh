# Settings dialog: open from the sidebar gear, change wallpaper / accent / corner radius / clock, search, close.
# Run with a throwaway LAVENDER_CONFIG (check.sh does): the dialog writes the config file.
conf_has() { grep -qx "$1" "$LAVENDER_CONFIG"; }
check() { if eval "$1"; then echo "  ok   $2"; else echo "  FAIL $2"; FAILED=1; fi; }

ctl exec foot >/dev/null; wait_for '.windows == 1'; settle
ctl exec foot >/dev/null; wait_for '.windows == 2'; settle; sleep 0.3
shot set-00-before
echo "== settings dialog"
rm -f "$LAVENDER_SHELL_LAYOUT_DUMP.settings"
click_item settings; sleep 1.2
check '[[ -s "$LAVENDER_SHELL_LAYOUT_DUMP.settings" ]] && jq -e "has(\"set-dialog\")" "$LAVENDER_SHELL_LAYOUT_DUMP.settings" >/dev/null' "sidebar gear opens the settings dialog"
check '[[ $(set_page) == appearance ]]' "opens on Appearance"
shot set-01-open

ctl pointer-click $(set_xy wall2) >/dev/null; sleep 0.6
check 'conf_has "wallpaper = builtin:nightfall"' "clicking a wallpaper writes it to the config"
ctl pointer-scroll 1080 600 600 >/dev/null; sleep 0.5   # accent + windows sections are below the fold
ctl pointer-click $(set_xy accent-blue) >/dev/null; sleep 0.3
check 'conf_has "accent = #60a5fa"' "accent swatch writes the accent"
ctl pointer-click $(set_xy radius0) >/dev/null; sleep 0.6
check 'conf_has "rounding = 0"' "corner radius option writes rounding"
shot set-02-changed

ctl pointer-click $(set_xy nav-datetime) >/dev/null; sleep 0.4
check '[[ $(set_page) == datetime ]]' "sidebar navigation switches page"
ctl pointer-click $(set_xy set-24h) >/dev/null; sleep 0.4
check 'conf_has "clock_24h = false"' "24-hour switch writes clock_24h"
shot set-03-datetime

wtype blue; sleep 0.3
check '[[ $(jq -r .search "$LAVENDER_SHELL_LAYOUT_DUMP.settings") == blue ]]' "typing goes to the search field"
shot set-04-search
wtype -k Return; sleep 0.4
check '[[ $(set_page) == bluetooth ]]' "Enter opens the first search match"
wtype -k Escape; sleep 0.8
assert '.windows == 2' "Escape closes without touching windows"
sleep 0.6
shot set-05-desktop-after
ctl settings apps >/dev/null; sleep 1.2
check '[[ $(set_page) == apps ]]' "Default Apps page opens"
shot set-06-apps
rm -f "$LAVENDER_MIMEAPPS"
ctl pointer-click $(set_xy sel0) >/dev/null; sleep 0.5
check 'jq -e "has(\"item0\")" "$LAVENDER_SHELL_LAYOUT_DUMP.settings" >/dev/null' "Files picker opens its app menu"
shot set-07-picker
ctl pointer-click $(set_xy item0) >/dev/null; sleep 0.5
check 'grep -q "^inode/directory=.*\.desktop$" "$LAVENDER_MIMEAPPS" && grep -q "^\[Default Applications\]" "$LAVENDER_MIMEAPPS"' "picking a file manager writes mimeapps.list"
check '[[ $(set_page) == apps ]]' "picking an app keeps the dialog open"
echo "== shortcuts editor"
ctl settings shortcuts >/dev/null; sleep 1.2
check '[[ $(set_page) == shortcuts ]]' "Shortcuts page opens"
shot set-08-shortcuts
n0=$(ctl get-state | jq '.windows')
ctl pointer-click $(set_xy sc:exec-terminal) >/dev/null; sleep 0.4
check '[[ $(jq .recording "$LAVENDER_SHELL_LAYOUT_DUMP.settings") -ge 0 ]]' "clicking a shortcut starts recording"
shot set-09-recording
wtype -M logo -k t -m logo; sleep 0.6
check 'conf_has "bind = SUPER, t, exec-terminal" && conf_has "default_binds = false"' "recorded SUPER+T is written at once (complete list, defaults off)"
check '[[ $(jq .recording "$LAVENDER_SHELL_LAYOUT_DUMP.settings") == -1 ]]' "recording ends after the combo"
ctl key SUPER+t >/dev/null; sleep 1.2
assert ".windows == $((n0 + 1))" "the new shortcut works right after the instant reload"
# conflict: give the terminal SUPER+Q (Close window) → asks, Replace moves it
ctl pointer-click $(set_xy sc:exec-terminal) >/dev/null; sleep 0.4
wtype -M logo -k q -m logo; sleep 0.6
check '[[ $(jq .conflict "$LAVENDER_SHELL_LAYOUT_DUMP.settings") -ge 0 ]]' "a combo in use asks before replacing"
shot set-10-conflict
ctl pointer-click $(set_xy sc-replace) >/dev/null; sleep 0.6
check 'conf_has "bind = SUPER, q, exec-terminal" && ! grep -q ", q, close" "$LAVENDER_CONFIG"' "Replace moves the combo and removes it from Close window"
# add: a custom command with its own combo
ctl pointer-click $(set_xy sc-add) >/dev/null; sleep 0.4
shot set-11-add-menu
ctl pointer-click $(set_xy sc-act-custom) >/dev/null; sleep 0.4
wtype 'foot --title=added'; wtype -k Return; sleep 0.4
check '[[ $(jq .recording "$LAVENDER_SHELL_LAYOUT_DUMP.settings") == -2 ]]' "Add shortcut → custom command → records its keys"
wtype -M logo -k y -m logo; sleep 0.6
check 'conf_has "bind = SUPER, y, exec foot --title=added"' "the added shortcut is saved"
shot set-12-added
ctl pointer-click $(set_xy sc-reset) >/dev/null; sleep 0.6
check '! grep -q "^bind = " "$LAVENDER_CONFIG" && ! grep -q "default_binds" "$LAVENDER_CONFIG"' "Reset all restores the defaults"
ctl settings close >/dev/null; sleep 0.6
n1=$(ctl get-state | jq '.windows')
ctl key SUPER+Return >/dev/null; sleep 1.2
assert ".windows == $((n1 + 1))" "defaults are live again (SUPER+Return)"
ctl settings privacy >/dev/null; sleep 1.2
check '[[ $(set_page) == privacy ]]' "lavenderctl settings <page> opens that page"
ctl settings close >/dev/null; sleep 0.5
