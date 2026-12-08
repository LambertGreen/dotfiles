"""
_check_git_status in scripts/health/dotfiles-health.sh (doctor-check-health).

Bug (2026-11-27, gardening): in a git worktree `.git` is a file, not a
directory, so the check reported CRITICAL "Not a git repository".
"""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
LIBRARY = PROJECT_ROOT / 'scripts' / 'health' / 'dotfiles-health.sh'

pytestmark = pytest.mark.skipif(shutil.which('git') is None, reason='git not installed')

GIT_ENV = {
    'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@example.invalid',
    'GIT_COMMITTER_NAME': 't', 'GIT_COMMITTER_EMAIL': 't@example.invalid',
    'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1',
}


def git(*args, cwd):
    subprocess.run(['git', *args], cwd=cwd, check=True, capture_output=True,
                   env={**os.environ, **GIT_ENV})


def check(dotfiles: Path, tmp_path: Path):
    """Run only _check_git_status; print ERRORS one per line after a marker."""
    script = ('source "$1"; ERRORS=(); WARNINGS=(); _check_git_status echo; '
              'echo "--ERRORS--"; printf "%s\\n" "${ERRORS[@]+"${ERRORS[@]}"}"')
    env = {k: v for k, v in os.environ.items() if k != 'TEST_MODE'}
    env.update(DOTFILES_DIR=str(dotfiles), TEST_HOME=str(tmp_path / 'home'),
               HOME=str(tmp_path / 'home'), **GIT_ENV)
    r = subprocess.run(['bash', '-c', script, 'x', str(LIBRARY)], env=env,
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    out, errors = r.stdout.split('--ERRORS--\n')
    return out, [e for e in errors.splitlines() if e]


@pytest.fixture
def repo(tmp_path):
    d = tmp_path / 'dotfiles'
    (d / 'configs').mkdir(parents=True)
    git('init', '-q', '-b', 'master', cwd=d)
    (d / 'README').write_text('x\n')
    git('add', 'README', cwd=d)
    git('commit', '-q', '-m', 'init', cwd=d)
    return d


def test_clone_is_a_repository(repo, tmp_path):
    out, errors = check(repo, tmp_path)
    assert errors == []
    assert 'Branch: master' in out


def test_worktree_is_a_repository(repo, tmp_path):
    wt = tmp_path / 'wt'
    git('worktree', 'add', '-q', '-b', 'mission', str(wt), cwd=repo)
    (wt / 'configs').mkdir()
    assert (wt / '.git').is_file()
    out, errors = check(wt, tmp_path)
    assert errors == []
    assert 'Branch: mission' in out


def test_plain_directory_is_not_a_repository(tmp_path):
    d = tmp_path / 'plain'
    d.mkdir()
    _, errors = check(d, tmp_path)
    assert errors == [f'Not a git repository: {d}']


def test_stray_git_file_is_not_a_repository(tmp_path):
    d = tmp_path / 'stray'
    d.mkdir()
    (d / '.git').write_text('gitdir: /nonexistent\n')
    _, errors = check(d, tmp_path)
    assert errors == [f'Not a git repository: {d}']
