#!/bin/bash
set -euo pipefail

# Prepare home directories on tmpfs before starting Claude Code.
#
# The binary lives in /opt (see the Containerfile), and /usr/local/bin/claude
# links to it.  Only the launcher is linked to the same file, at
# ~/.local/bin/claude, where a native install keeps it and where Claude Code
# looks for it ("Native installation exists but ~/.local/bin is not in your
# PATH").  It must link straight into the claude/versions/ directory, because
# `claude doctor` reads that one link.  ~/.local itself must stay a writable
# directory of the tmpfs: Claude Code writes its lock files and a .desktop
# entry under it, and pip --user and uv tool install write there too.
#
# Best effort, as before set -e: a container started as another user or
# without the tmpfs home cannot write here, and Claude Code still starts, from
# /usr/local/bin.  CI fails on this warning.
if ! err=$({ mkdir -p ~/.local/bin ~/.cache ~/.config \
        && ln -sfn "$(readlink /usr/local/bin/claude)" ~/.local/bin/claude; } 2>&1); then
    echo "entrypoint: could not set up ~/.local/bin/claude under ${HOME}: ${err}" >&2
fi
export PATH="${HOME}/.local/bin:${PATH}"
exec ai-sandbox-supervise claude "$@"
