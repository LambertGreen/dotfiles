#!/usr/bin/env python3
"""Reproduce a GUI app's launch environment, to test restart / first-login fixes without restarting.

A mission shell (herdr pane, an agent's Bash) inherits an environment that predates the change, so
"check it in my shell" proves nothing; asking the human to quit and relaunch the app makes them the
bottleneck. Instead: copy the environment launchd gave the running app (Alfred / Spotlight / Dock
launches all get it) and start a *fresh* process under exactly that.

    gui_launch_env.py env <app>              print KEY=VALUE lines, one per line
    gui_launch_env.py run <app> -- CMD...    exec CMD under exactly that environment (env -i style)

<app> is a pid or an executable basename (e.g. wezterm-gui). Linux reads /proc/<pid>/environ (exact);
macOS takes the suffix `ps eww` adds over plain `ps -ww` (env entries joined by spaces, so a value
containing " KEY=" would split wrongly). macOS hides the env of Apple platform binaries; that errors.

Worked example (2026-12-08, keychain vs WezTerm's agent symlink): A/B a WezTerm config change in two
fresh WezTerm processes, the running one untouched:

    P=scripts/macos/probes/ssh-agent-first-login.sh
    gui_launch_env.py run wezterm-gui -- wezterm start --always-new-process -- "$PWD/$P" /tmp/A.txt
    gui_launch_env.py run wezterm-gui -- wezterm --config mux_enable_ssh_agent=true \\
        start --always-new-process -- "$PWD/$P" /tmp/B.txt

    A: handed_in is the launchd socket, no keychain warning. B: handed_in is the agent.<pid> symlink and
    keychain prints "rejected socket (symlink)". Each fresh WezTerm leaves a dead
    ~/.local/share/wezterm/gui-sock-<pid>; trash those afterwards.

Stdlib only, Python 3.9+: macOS's bare /usr/bin/python3 must run it.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Optional

USAGE = "usage: gui_launch_env.py env <app> | run <app> -- CMD...   (<app>: pid or executable basename)"
ENV_START = re.compile(r"(?:^| )(?=[A-Za-z_][A-Za-z0-9_]*=)")


def parse_ps_env(with_env: str, argv_only: str) -> Dict[str, str]:
    """Env from `ps eww -o command=` (argv + env), given `ps -ww -o command=` (argv alone).

    The env is exactly the suffix after argv, so argv words never read as env. Inside the env, a
    value containing " KEY=" would split wrongly: ps joins entries with spaces, nothing better exists.
    """
    if not with_env.startswith(argv_only):
        raise ValueError("ps output with env does not start with the argv-only output (process changed?)")
    rest = with_env[len(argv_only):].lstrip(" ")
    env: Dict[str, str] = {}
    for item in ENV_START.split(rest):
        if not item:
            continue
        key, _, value = item.partition("=")
        env[key] = value
    return env


def parse_proc_environ(data: bytes) -> Dict[str, str]:
    env: Dict[str, str] = {}
    for item in data.split(b"\0"):
        if b"=" in item:
            key, _, value = item.partition(b"=")
            env[key.decode(errors="surrogateescape")] = value.decode(errors="surrogateescape")
    return env


def _ps(*args: str) -> str:
    return subprocess.run(["ps", *args], capture_output=True, text=True, check=True).stdout


def find_pid(app: str, ps_table: Optional[str] = None) -> int:
    """A pid as-is, or the single process whose executable basename is `app`."""
    if app.isdigit():
        return int(app)
    table = ps_table if ps_table is not None else _ps("-Ao", "pid=,comm=")
    pids: List[int] = []
    for line in table.splitlines():
        pid, _, comm = line.strip().partition(" ")
        if pid.isdigit() and os.path.basename(comm.strip()) == app:
            pids.append(int(pid))
    if not pids:
        raise LookupError(f"no running process named {app!r}")
    if len(pids) > 1:
        raise LookupError(f"{len(pids)} processes named {app!r} ({', '.join(map(str, pids))}); pass a pid")
    return pids[0]


def launch_env(pid: int) -> Dict[str, str]:
    proc = Path(f"/proc/{pid}/environ")
    if proc.exists():
        return parse_proc_environ(proc.read_bytes())
    try:
        argv_only = _ps("-ww", "-o", "command=", "-p", str(pid)).rstrip("\n")
        with_env = _ps("eww", "-o", "command=", "-p", str(pid)).rstrip("\n")
    except subprocess.CalledProcessError:
        raise LookupError(f"no process {pid}") from None
    env = parse_ps_env(with_env, argv_only)
    if not env:
        # macOS hides the env of Apple platform binaries (/bin/sleep, Terminal.app): nothing to copy.
        raise LookupError(f"ps shows no environment for pid {pid} (an Apple platform binary?)")
    return env


def main(argv: List[str]) -> int:
    if len(argv) < 2 or argv[0] not in ("env", "run"):
        print(USAGE, file=sys.stderr)
        return 2
    try:
        env = launch_env(find_pid(argv[1]))
    except (LookupError, ValueError, subprocess.CalledProcessError) as e:
        print(f"gui_launch_env: {e}", file=sys.stderr)
        return 1
    if argv[0] == "env":
        for key, value in env.items():
            print(f"{key}={value}")
        return 0
    cmd = argv[2:]
    if cmd[:1] == ["--"]:
        cmd = cmd[1:]
    if not cmd:
        print("gui_launch_env: run needs a command after --", file=sys.stderr)
        return 2
    # Resolve CMD on the caller's PATH: launchd's PATH (/usr/bin:/bin:...) has no brew/app binaries.
    # Only the child runs under the launch environment.
    exe = shutil.which(cmd[0]) or cmd[0]
    os.execve(exe, cmd, env)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
