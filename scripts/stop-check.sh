#!/usr/bin/env bash
# Claude Code Stop hook: if source changed since the last green check, run scripts/check.sh.
# Exit 2 + stderr blocks the stop and hands the failure back to Claude.
cd "$(dirname "$0")/.."
stamp=build/.last-green
hash=$(cat build.jai build.sh $(find src tests bindings shaders -type f 2>/dev/null | sort) 2>/dev/null | sha1sum | cut -d' ' -f1)
[[ -f $stamp && "$(cat $stamp)" == "$hash" ]] && exit 0
if out=$(./scripts/check.sh 2>&1); then
  echo "$hash" > "$stamp"
  exit 0
fi
echo "$out" | tail -40 >&2
echo "scripts/check.sh failed — fix before finishing (see build/shots/ for logs)." >&2
exit 2
