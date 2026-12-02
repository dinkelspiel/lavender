# Login screen: lavender --greeter (fake greetd via LAVENDER_INSECURE_TEST_PASSWORD). Sourced by scripts/headless.sh
# with GREETER=1 (the compositor is started in greeter mode).
sleep 0.4; shot greeter-01
wtype nope; wtype -k Return; sleep 0.9; shot greeter-02-error
wtype hunter2; wtype -k Return; sleep 2.5
if kill -0 "$LAV_PID" 2>/dev/null; then echo "  FAIL compositor still running after login"; FAILED=1; else echo "  ok   greeter + compositor exit after a successful login"; LAV_PID=; fi
