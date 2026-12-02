# Helpers for headless runs. Source me:  . scripts/lib.sh
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export LD_LIBRARY_PATH=$ROOT/vendor/sysroot/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export PATH=$ROOT/build:$ROOT/vendor/sysroot/usr/bin:$PATH
SHOTS=$ROOT/build/shots
mkdir -p "$SHOTS"

# Isolated runtime dir so we never touch the host session.
export XDG_RUNTIME_DIR=${LAVENDER_TEST_RUNTIME:-/tmp/lavender-test-$UID-$$}
mkdir -p "$XDG_RUNTIME_DIR"; chmod 700 "$XDG_RUNTIME_DIR"
unset WAYLAND_DISPLAY DISPLAY LAVENDER_SOCKET
# never touch the host's real backlight from tests: use a fake sysfs dir
export LAVENDER_BACKLIGHT_DIR=$XDG_RUNTIME_DIR/fake-backlight
mkdir -p "$LAVENDER_BACKLIGHT_DIR"; echo 1000 > "$LAVENDER_BACKLIGHT_DIR/max_brightness"; echo 600 > "$LAVENDER_BACKLIGHT_DIR/brightness"

start_compositor() {   # start_compositor [extra lavender args]
  export LAVENDER_INSECURE_TEST_PASSWORD=${LAVENDER_INSECURE_TEST_PASSWORD:-hunter2}   # lock/greeter tests only
  export WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1
  export WLR_RENDERER=${WLR_RENDERER:-pixman}
  export LAVENDER_CONFIG=${LAVENDER_CONFIG:-$ROOT/tests/e2e/test.conf}
  rm -f "$XDG_RUNTIME_DIR"/wayland-* "$XDG_RUNTIME_DIR"/lavender/*.sock
  "$ROOT/build/lavender" "$@" >"$SHOTS/compositor.log" 2>&1 &
  LAV_PID=$!
  for _ in $(seq 100); do
    s=$(ls "$XDG_RUNTIME_DIR"/lavender/*.sock 2>/dev/null | head -1)
    [[ -n "$s" ]] && break
    sleep 0.05
  done
  [[ -n "$s" ]] || { echo "compositor did not start"; cat "$SHOTS/compositor.log"; return 1; }
  export LAVENDER_SOCKET=$s
  export WAYLAND_DISPLAY=$(basename "$s" .sock)
  trap stop_compositor EXIT
}

stop_compositor() {
  pkill -P "${LAV_PID:-0}" 2>/dev/null
  [[ -n "${LAV_PID:-}" ]] && kill "$LAV_PID" 2>/dev/null && wait "$LAV_PID" 2>/dev/null
  LAV_PID=
}

ctl() { "$ROOT/build/lavenderctl" "$@"; }

# Sidebar item geometry (written by the shell, see bar.jai dump_layout)
export LAVENDER_SHELL_LAYOUT_DUMP=$XDG_RUNTIME_DIR/shell-layout.json
export LAVENDER_NO_APP_THEME=1   # never run gsettings against the developer's own desktop
export LAVENDER_NO_SESSION_ENV=1  # never point the developer's D-Bus/systemd activation env at a test compositor
export LAVENDER_MIMEAPPS=$XDG_RUNTIME_DIR/mimeapps.list   # Settings → Default Apps writes here, not ~/.config
export LAVENDER_SCREENSHOT_DIR=$XDG_RUNTIME_DIR/screenshots   # screenshots land here, not in ~/Pictures
# ov_xy NAME → centre of an overview element (win<ID>, close<ID>) from the shell's overview dump
ov_xy() { jq -r --arg n "$1" '.[$n] | "\(.[0] + .[2]/2) \(.[1] + .[3]/2)"' "$LAVENDER_SHELL_LAYOUT_DUMP.overview"; }

# set_xy NAME → centre of a settings-dialog element (nav-<page>, wall<N>, accent-<name>, radius<N>, set-24h, set-close …)
set_xy() { jq -r --arg n "$1" '.[$n] | "\(.[0] + .[2]/2) \(.[1] + .[3]/2)"' "$LAVENDER_SHELL_LAYOUT_DUMP.settings"; }
set_page() { jq -r '.page' "$LAVENDER_SHELL_LAYOUT_DUMP.settings" 2>/dev/null; }

# click_item NAME — click the centre of a sidebar item (cpu mem bt wifi bright vol clock bat ws1 ws2 …)
click_item() {
  local xy
  xy=$(jq -r --arg n "$1" '.[$n] | "\(.[0] + .[2]/2) \(.[1] + .[3]/2)"' "$LAVENDER_SHELL_LAYOUT_DUMP")
  ctl pointer-click $xy >/dev/null
}

# shot NAME — screenshot via wlr-screencopy (grim)
shot() { grim "$SHOTS/$1.png" && echo "shot: $SHOTS/$1.png"; }

# wait_for 'JQ_EXPR' [timeout_s] — poll get-state until expression is true
wait_for() {
  local expr=$1 t=${2:-5} i
  for i in $(seq $((t * 20))); do
    ctl get-state | jq -e "$expr" >/dev/null 2>&1 && return 0
    sleep 0.05
  done
  echo "wait_for timed out: $expr"; ctl get-state; return 1
}

# settle — wait until no animation is running
settle() { wait_for '.animating == false' 5; sleep 0.05; }

assert() {  # assert 'JQ_EXPR' 'message' [command]
  local expr=$1 msg=$2 cmd=${3:-get-state}
  if ctl $cmd | jq -e "$expr" >/dev/null; then echo "  ok   $msg"; else echo "  FAIL $msg"; ctl $cmd; FAILED=1; fi
}
