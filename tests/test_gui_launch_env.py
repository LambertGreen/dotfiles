"""scripts/macos/gui_launch_env.py: reproduce a GUI app's launch environment (Lambert 2026-12-08:
test restart / first-login fixes "from your own gloves", without restarting the app)."""
import importlib.util
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
SCRIPT = PROJECT_ROOT / 'scripts' / 'macos' / 'gui_launch_env.py'

spec = importlib.util.spec_from_file_location('gui_launch_env', SCRIPT)
assert spec is not None and spec.loader is not None
gle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gle)

# Real shape, from greenbook's Alfred-launched wezterm-gui (2026-12-08)
ARGV = '/Users/u/Applications/WezTerm.app/Contents/MacOS/wezterm-gui'
LINE = (ARGV + ' OSLogRateLimit=64 USER=u PATH=/usr/bin:/bin:/usr/sbin:/sbin '
        'SSH_AUTH_SOCK=/var/run/com.apple.launchd.X/Listeners HOME=/Users/u SHELL=/bin/zsh '
        '__CF_USER_TEXT_ENCODING=0x1F5:0x0:0x0 XPC_FLAGS=1')


def test_parse_ps_env_real_shape():
    env = gle.parse_ps_env(LINE, ARGV)
    assert env['SSH_AUTH_SOCK'] == '/var/run/com.apple.launchd.X/Listeners'
    assert env['PATH'] == '/usr/bin:/bin:/usr/sbin:/sbin'
    assert env['__CF_USER_TEXT_ENCODING'] == '0x1F5:0x0:0x0'
    assert list(env)[0] == 'OSLogRateLimit' and len(env) == 8


def test_parse_ps_env_argv_that_looks_like_env_is_not_env():
    argv = '/Applications/Google Chrome Beta.app/Contents/MacOS/Google Chrome Beta --x MODE=argv'
    env = gle.parse_ps_env(argv + ' HOME=/Users/u NAME=two words EQ=a=b', argv)
    assert env == {'HOME': '/Users/u', 'NAME': 'two words', 'EQ': 'a=b'}


def test_parse_ps_env_no_env():
    assert gle.parse_ps_env(ARGV, ARGV) == {}


def test_parse_ps_env_rejects_mismatched_argv():
    with pytest.raises(ValueError):
        gle.parse_ps_env(LINE, '/other')


def test_parse_proc_environ():
    assert gle.parse_proc_environ(b'A=1\0B=x=y\0\0') == {'A': '1', 'B': 'x=y'}


def test_find_pid_by_basename_and_pid():
    table = '  1 /sbin/launchd\n42977 /Users/u/Applications/WezTerm.app/Contents/MacOS/wezterm-gui\n'
    assert gle.find_pid('wezterm-gui', table) == 42977
    assert gle.find_pid('123', table) == 123
    with pytest.raises(LookupError, match='no running process'):
        gle.find_pid('nope', table)
    with pytest.raises(LookupError, match='pass a pid'):
        gle.find_pid('x', '1 /a/x\n2 /b/x\n')


def _spawn(argv, env):
    p = subprocess.Popen(argv, env=env)
    time.sleep(0.3)
    return p


@pytest.fixture
def child():
    """A process with a known, minimal environment, standing in for a GUI app. Not an Apple
    platform binary (macOS hides those processes' env from ps), so: this interpreter, sleeping."""
    env = {'PATH': '/usr/bin:/bin', 'HOME': '/nonexistent-home', 'PROBE_MARK': 'launchd value',
           'SSH_AUTH_SOCK': '/var/run/fake/Listeners'}
    p = _spawn([sys.executable, '-c', 'import time; time.sleep(30)'], env)
    yield p, env
    p.kill()
    p.wait()


@pytest.mark.skipif(sys.platform != 'darwin', reason='macOS hides platform binaries\' env')
def test_platform_binary_env_is_a_clear_error():
    p = _spawn(['/bin/sleep', '30'], {'PATH': '/usr/bin', 'X': '1'})
    try:
        r = subprocess.run([sys.executable, str(SCRIPT), 'env', str(p.pid)], capture_output=True, text=True)
    finally:
        p.kill()
        p.wait()
    assert r.returncode == 1 and 'platform binary' in r.stderr


def test_missing_pid_is_a_clear_error():
    r = subprocess.run([sys.executable, str(SCRIPT), 'env', '999999'], capture_output=True, text=True)
    assert r.returncode == 1 and 'gui_launch_env:' in r.stderr


@pytest.mark.skipif(sys.platform not in ('darwin', 'linux'), reason='ps eww / /proc only')
def test_env_subcommand_reads_a_live_process(child):
    p, env = child
    r = subprocess.run([sys.executable, str(SCRIPT), 'env', str(p.pid)], capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    got = dict(line.split('=', 1) for line in r.stdout.splitlines())
    for k, v in env.items():
        assert got[k] == v


@pytest.mark.skipif(sys.platform not in ('darwin', 'linux'), reason='ps eww / /proc only')
def test_run_subcommand_gives_the_child_exactly_that_env(child):
    p, env = child
    r = subprocess.run([sys.executable, str(SCRIPT), 'run', str(p.pid), '--', 'env'],
                       capture_output=True, text=True,
                       env={**os.environ, 'CALLER_ONLY': 'must not leak'})
    assert r.returncode == 0, r.stderr
    got = dict(line.split('=', 1) for line in r.stdout.splitlines())
    assert 'CALLER_ONLY' not in got
    for k, v in env.items():
        assert got[k] == v


def test_bad_usage_exits_2():
    r = subprocess.run([sys.executable, str(SCRIPT)], capture_output=True, text=True)
    assert r.returncode == 2 and 'usage:' in r.stderr
