"""
create_terminal_executor over ssh on macOS.

Background (2026-12, setting up the M5 remotely): `just install` over ssh
"spawned" a Terminal.app window via osascript that never opened, then waited
forever with no log. Over ssh without tmux it must fail loudly instead.
"""
import sys
from pathlib import Path
from unittest.mock import patch

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
sys.path.insert(0, str(PROJECT_ROOT))

from src.dotfiles_pm import terminal_executor as te  # noqa: E402

SSH = {'SSH_CONNECTION': '10.0.0.2 50000 10.0.0.3 22'}


def _create(env, platform='darwin', force_system=False):
    with patch.dict('os.environ', env, clear=True), \
         patch.object(te, 'detect_platform', return_value=platform):
        return te.create_terminal_executor(force_system=force_system)


def test_darwin_over_ssh_without_tmux_fails_loudly():
    with pytest.raises(RuntimeError, match='ssh'):
        _create(SSH)


def test_darwin_over_ssh_forced_system_terminal_fails_loudly():
    with pytest.raises(RuntimeError, match='ssh'):
        _create({**SSH, 'TMUX': '/tmp/tmux-1/default,1,0'}, force_system=True)


def test_darwin_over_ssh_inside_tmux_uses_tmux():
    executor = _create({**SSH, 'TMUX': '/tmp/tmux-1/default,1,0'})
    assert isinstance(executor, te.TmuxTerminalExecutor)


def test_darwin_local_gui_uses_terminal_app():
    assert isinstance(_create({}), te.DarwinTerminalExecutor)


def test_linux_over_ssh_is_unchanged():
    assert isinstance(_create(SSH, platform='linux'), te.LinuxTerminalExecutor)
