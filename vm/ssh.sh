#!/usr/bin/env bash
# vm/ssh.sh [cmd...] — ssh into the running lavender VM as user lavender
# (127.0.0.1:2222, key vm/images/id_ed25519). With no command: interactive shell.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
[[ -f "$SSH_KEY" ]] || die "no ssh key at $SSH_KEY (run vm/create.sh)"
ssh_args
if [[ $# -eq 0 ]]; then
    exec ssh -t "${SSH_ARGS[@]}" lavender@127.0.0.1
fi
exec ssh "${SSH_ARGS[@]}" lavender@127.0.0.1 "$@"
