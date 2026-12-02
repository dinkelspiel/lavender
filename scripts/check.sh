#!/usr/bin/env bash
# The project's single "is it working?" command: build all, unit tests, headless e2e scenario.
set -uo pipefail
cd "$(dirname "$0")/.."
echo "== build"
if ! ./build.sh debug 2>&1; then echo "check: BUILD FAILED"; exit 1; fi
echo "== unit tests"
if ! ./build/lavender-tests; then echo "check: UNIT TESTS FAILED"; exit 1; fi
echo "== headless e2e"
out=$(./scripts/headless.sh tests/e2e/default.sh 2>&1); rc=$?
echo "$out" | grep -E "^==|  ok|  FAIL|errors in"
if [[ $rc -ne 0 ]] || echo "$out" | grep -q "  FAIL"; then echo "check: E2E FAILED (see build/shots/compositor.log)"; exit 1; fi
echo "== headless super keys"
out=$(./scripts/headless.sh tests/e2e/keys.sh 2>&1); rc=$?
echo "$out" | grep -E "  ok|  FAIL|errors in"
if [[ $rc -ne 0 ]] || echo "$out" | grep -q "  FAIL"; then echo "check: KEYS E2E FAILED"; exit 1; fi
echo "== headless overview"
out=$(./scripts/headless.sh tests/e2e/overview2.sh 2>&1); rc=$?
echo "$out" | grep -E "  ok|  FAIL|errors in"
if [[ $rc -ne 0 ]] || echo "$out" | grep -q "  FAIL"; then echo "check: OVERVIEW E2E FAILED (see build/shots/compositor.log)"; exit 1; fi
echo "== headless screenshot"
out=$(./scripts/headless.sh tests/e2e/screenshot.sh 2>&1); rc=$?
echo "$out" | grep -E "  ok|  FAIL|errors in"
if [[ $rc -ne 0 ]] || echo "$out" | grep -q "  FAIL"; then echo "check: SCREENSHOT E2E FAILED (see build/shots/compositor.log)"; exit 1; fi
echo "== headless lock screen + login screen"
out=$(./scripts/headless.sh tests/e2e/lock.sh 2>&1); rc=$?
out2=$(GREETER=1 ./scripts/headless.sh tests/e2e/greeter.sh 2>&1); rc2=$?
echo "$out"; echo "$out2" | grep -E "  ok|  FAIL"
if [[ $rc -ne 0 || $rc2 -ne 0 ]] || echo "$out$out2" | grep -q "  FAIL"; then echo "check: LOCK/GREETER E2E FAILED"; exit 1; fi
echo "== headless settings dialog"
conf=$(mktemp --suffix=.conf); cp tests/e2e/test.conf "$conf"   # the dialog writes its config file
out=$(LAVENDER_CONFIG="$conf" ./scripts/headless.sh tests/e2e/settings.sh 2>&1); rc=$?
rm -f "$conf"
echo "$out" | grep -E "  ok|  FAIL|errors in"
if [[ $rc -ne 0 ]] || echo "$out" | grep -q "  FAIL"; then echo "check: SETTINGS E2E FAILED"; exit 1; fi
echo "check: OK"
