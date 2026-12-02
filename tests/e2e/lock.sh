# SUPER+L lock screen (ext-session-lock): locked state, wrong password shake, unlock. Sourced by scripts/headless.sh.
ctl exec foot >/dev/null; wait_for '.windows == 1'; settle; sleep 0.3
ctl key SUPER+l >/dev/null
wait_for '.locked == true' 5
sleep 0.6; shot lock-01
out=$(ctl exec foot); [[ $out == *'"ok":false'* ]] && echo "  ok   exec refused while locked" || { echo "  FAIL exec allowed while locked ($out)"; FAILED=1; }
wtype wrong; sleep 0.2; shot lock-02-typing
wtype -k Return; sleep 0.45; shot lock-03-checking-or-shake; sleep 0.5; shot lock-04-error
assert '.locked == true' "wrong password keeps the session locked"
wtype hunter2; wtype -k Return
wait_for '.locked == false' 5 && echo "  ok   correct password unlocks"
sleep 0.4; shot lock-05-unlocked
assert '.windows == 1 and .focused != null' "desktop and focus restored after unlock"

echo "== monitor hotplug while locked"
ctl key SUPER+l >/dev/null
wait_for '.locked == true' 5; sleep 0.5
ctl debug-output add >/dev/null; sleep 1.0
assert '.outputs | length == 2' "second output appeared while locked"
shot lock-06-hotplug
ctl debug-output remove >/dev/null; sleep 0.5
wtype hunter2; wtype -k Return
wait_for '.locked == false' 5 && echo "  ok   unlock still works after hotplug"
