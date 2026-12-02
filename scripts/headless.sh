#!/usr/bin/env bash
# Run a headless lavender session and execute a scenario script (default: tests/e2e/default.sh).
# Screenshots + logs → build/shots/. See .claude/skills/visual-test.
set -uo pipefail
cd "$(dirname "$0")/.."
. scripts/lib.sh
export WLR_RENDERER=${WLR_RENDERER:-gles2}   # gles2 gives linux-dmabuf so the shell's Vulkan WSI can present
SCENARIO=${1:-tests/e2e/default.sh}
FAILED=0
start_compositor ${GREETER:+--greeter}
wait_for '.workspaces | length >= 1' 5 >/dev/null
sleep 1.2   # shell startup (vulkan init + first poll)
. "$SCENARIO"
stop_compositor
if grep -qiE "vulkan: .* failed|segmentation|panic|assert" "$SHOTS/compositor.log"; then
  echo "errors in compositor/shell log:"; grep -iE "vulkan: .* failed|segmentation|panic|assert" "$SHOTS/compositor.log"; FAILED=1
fi
exit $FAILED
