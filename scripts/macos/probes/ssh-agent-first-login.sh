#!/bin/bash
# Probe: what SSH agent does a fresh terminal hand its shell, and does keychain complain on first login?
# Run inside a fresh terminal process started by scripts/macos/gui_launch_env.py (see its docstring).
#
#   ssh-agent-first-login.sh <outfile>
#
# Non-interactive bash reads no startup files (launchd sets no BASH_ENV), so SSH_AUTH_SOCK is what the
# terminal handed in; bash 3.2-safe for macOS's /bin/bash. Then the .zprofile keychain
# flags run against a throwaway --dir, which forces the first-login spawn (keychain warns only when it
# spawns) without touching the live ~/.keychain agent; that throwaway agent is stopped and its dir removed.
# SSH only: the live gpg-agent is shared and left alone.

out="${1:?usage: ssh-agent-first-login.sh <outfile>}"
# Short dir: unix socket paths cap at 104 chars on macOS.
tmp="${TMPDIR:-/tmp}"
kc=$(mktemp -d "${tmp%/}/kc.XXXXXX") || exit 1
{
  echo "handed_in SSH_AUTH_SOCK=$SSH_AUTH_SOCK"
  if [[ -L "$SSH_AUTH_SOCK" ]]; then
    echo "handed_in is_symlink=yes -> $(readlink "$SSH_AUTH_SOCK")"
  else
    echo "handed_in is_symlink=no"
  fi
  # Recorded the handed-in env; now find keychain/trash the way the login shell would (launchd's PATH
  # has no Homebrew), without running the profile itself.
  PATH="/opt/homebrew/bin:/usr/local/bin:/home/linuxbrew/.linuxbrew/bin:$PATH"
  command -v keychain >/dev/null || echo "probe: keychain not found on $PATH"
  echo "--- keychain stderr (first-login spawn) ---"
  ev=$(keychain --nogui --quiet --ignore-missing --eval --dir "$kc" --absolute 2>"$kc/stderr")
  cat "$kc/stderr"
  echo "--- end stderr ---"
  eval "$ev"
  echo "after SSH_AUTH_SOCK=$SSH_AUTH_SOCK"
  if [[ -n "$SSH_AGENT_PID" && "$SSH_AUTH_SOCK" == "$kc"* ]]; then
    ssh-agent -k >/dev/null 2>&1 && echo "throwaway agent $SSH_AGENT_PID stopped"
  else
    echo "no throwaway agent spawned (SSH_AGENT_PID=${SSH_AGENT_PID:-unset})"
  fi
} >> "$out" 2>&1
trash -- "$kc" 2>/dev/null || echo "probe: left $kc (no trash command)" >> "$out"
