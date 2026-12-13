"""
scripts/git/sync.sh: the default --ff-only path and the opt-in --merge.

Bug (2026-12-03, work Mac, gardening): `just git-sync` failed because master
was ahead AND behind origin, with uncommitted shell rc edits. Fixed by hand:
merge origin/master, land submodules on their pins, push. Lambert D3
(2026-12-13): opt-in `just git-sync --merge`, default stays --ff-only.

Every repo here is a throwaway under tmp_path: a bare "origin", a "laptop"
clone (the machine running git-sync) and an "other" clone (another machine
pushing). Global git config is /dev/null, so nothing is signed or pushed live.
"""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
SYNC = PROJECT_ROOT / 'scripts' / 'git' / 'sync.sh'

pytestmark = pytest.mark.skipif(shutil.which('git') is None, reason='git not installed')

GIT_ENV = {
    'GIT_AUTHOR_NAME': 't', 'GIT_AUTHOR_EMAIL': 't@example.invalid',
    'GIT_COMMITTER_NAME': 't', 'GIT_COMMITTER_EMAIL': 't@example.invalid',
    'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1',
    # Local-path submodules need the file transport (off by default since 2.38).
    'GIT_CONFIG_COUNT': '1',
    'GIT_CONFIG_KEY_0': 'protocol.file.allow', 'GIT_CONFIG_VALUE_0': 'always',
}
RC = 'configs/shell/dot-zshrc'


def git(*args, cwd) -> str:
    r = subprocess.run(['git', *args], cwd=cwd, check=True, capture_output=True,
                       text=True, env={**os.environ, **GIT_ENV})
    return r.stdout.strip()


def commit(repo: Path, path: str, text: str, msg: str):
    f = repo / path
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(text)
    git('add', path, cwd=repo)
    git('commit', '-q', '-m', msg, cwd=repo)


def sync(repo: Path, tmp_path: Path, *args):
    home = tmp_path / 'home'
    home.mkdir(exist_ok=True)
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env.update(DOTFILES_DIR=str(repo), HOME=str(home), **GIT_ENV)
    return subprocess.run(['bash', str(SYNC), *args], env=env,
                          capture_output=True, text=True)


def head(repo):
    return git('rev-parse', 'HEAD', cwd=repo)


def parents(repo):
    return git('rev-list', '--parents', '-n1', 'HEAD', cwd=repo).split()[1:]


@pytest.fixture
def world(tmp_path):
    origin = tmp_path / 'origin.git'
    git('init', '-q', '--bare', '-b', 'master', str(origin), cwd=tmp_path)
    seed = tmp_path / 'seed'
    git('clone', '-q', str(origin), str(seed), cwd=tmp_path)
    git('checkout', '-q', '-b', 'master', cwd=seed)
    commit(seed, 'README', 'x\n', 'init')
    commit(seed, RC, 'export A=1\n', 'rc')
    git('push', '-q', '-u', 'origin', 'master', cwd=seed)
    laptop = tmp_path / 'laptop'
    other = tmp_path / 'other'
    git('clone', '-q', str(origin), str(laptop), cwd=tmp_path)
    git('clone', '-q', str(origin), str(other), cwd=tmp_path)
    return origin, laptop, other


@pytest.fixture
def diverged(world):
    """The 2026-12-03 state: ahead 1, behind 1, a dirty rc file the merge doesn't touch."""
    origin, laptop, other = world
    commit(other, 'incoming.txt', 'from the other machine\n', 'incoming')
    git('push', '-q', 'origin', 'master', cwd=other)
    commit(laptop, 'local.txt', 'local work\n', 'local')
    (laptop / RC).write_text('export A=1\nexport DIRTY=1\n')
    git('fetch', '-q', cwd=laptop)
    return origin, laptop, other


def test_default_refuses_divergence_and_names_merge(diverged, tmp_path):
    _, laptop, _ = diverged
    before = head(laptop)
    r = sync(laptop, tmp_path)
    assert r.returncode == 1, r.stdout + r.stderr
    assert 'not a fast-forward' in r.stdout
    assert 'just git-sync --merge' in r.stdout
    assert head(laptop) == before
    assert 'DIRTY=1' in (laptop / RC).read_text()


def test_merge_merges_diverged_master_keeping_dirty_rc(diverged, tmp_path):
    origin, laptop, other = diverged
    local, incoming = head(laptop), head(other)
    r = sync(laptop, tmp_path, '--merge')
    assert r.returncode == 0, r.stdout + r.stderr
    assert 'Diverged' in r.stdout
    assert sorted(parents(laptop)) == sorted([local, incoming])
    assert (laptop / 'incoming.txt').exists()
    assert (laptop / RC).read_text() == 'export A=1\nexport DIRTY=1\n'
    assert git('status', '--porcelain', cwd=laptop) == f'M {RC}'
    # Never pushes.
    assert git('rev-parse', 'master', cwd=origin) == incoming
    assert 'just git-push' in r.stdout


def test_merge_fast_forwards_when_only_behind(world, tmp_path):
    _, laptop, other = world
    commit(other, 'incoming.txt', 'x\n', 'incoming')
    git('push', '-q', 'origin', 'master', cwd=other)
    r = sync(laptop, tmp_path, '--merge')
    assert r.returncode == 0, r.stdout + r.stderr
    assert head(laptop) == head(other)
    assert len(parents(laptop)) == 1


def test_merge_refuses_when_it_would_touch_a_dirty_file(world, tmp_path):
    _, laptop, other = world
    commit(other, RC, 'export A=2\n', 'rc upstream')
    git('push', '-q', 'origin', 'master', cwd=other)
    commit(laptop, 'local.txt', 'x\n', 'local')
    (laptop / RC).write_text('export A=1\nexport DIRTY=1\n')
    before = head(laptop)
    r = sync(laptop, tmp_path, '--merge')
    assert r.returncode == 1, r.stdout + r.stderr
    assert 'Merge refused' in r.stdout
    assert RC in r.stdout                      # git lists the file in the way
    assert head(laptop) == before
    assert (laptop / RC).read_text() == 'export A=1\nexport DIRTY=1\n'
    assert not (laptop / '.git' / 'MERGE_HEAD').exists()


def test_merge_conflict_stops_in_merge_state(world, tmp_path):
    _, laptop, other = world
    commit(other, RC, 'export A=2\n', 'rc upstream')
    git('push', '-q', 'origin', 'master', cwd=other)
    commit(laptop, RC, 'export A=3\n', 'rc local')
    r = sync(laptop, tmp_path, '--merge')
    assert r.returncode == 1, r.stdout + r.stderr
    assert 'IN MERGE STATE' in r.stdout
    assert RC in r.stdout
    assert 'git merge --abort' in r.stdout
    assert (laptop / '.git' / 'MERGE_HEAD').exists()
    assert '<<<<<<<' in (laptop / RC).read_text()  # left for a human, not resolved
    assert 'Syncing submodules' not in r.stdout


def test_merge_lands_submodules_on_merged_pins(world, tmp_path):
    """The rest of the 12-03 hand fix: after the merge, submodules follow the pins."""
    _, laptop, other = world
    sub_origin = tmp_path / 'sub.git'
    git('init', '-q', '--bare', '-b', 'main', str(sub_origin), cwd=tmp_path)
    sub_seed = tmp_path / 'sub-seed'
    git('clone', '-q', str(sub_origin), str(sub_seed), cwd=tmp_path)
    git('checkout', '-q', '-b', 'main', cwd=sub_seed)
    commit(sub_seed, 'init.lua', 'v1\n', 'v1')
    git('push', '-q', '-u', 'origin', 'main', cwd=sub_seed)

    git('submodule', 'add', '-q', '-b', 'main', str(sub_origin), 'configs/sub', cwd=other)
    git('commit', '-q', '-m', 'add sub', cwd=other)
    git('push', '-q', 'origin', 'master', cwd=other)
    git('pull', '-q', '--ff-only', cwd=laptop)
    git('submodule', 'update', '-q', '--init', cwd=laptop)

    # Upstream bumps the pin; the laptop has its own commit and a dirty rc.
    commit(sub_seed, 'init.lua', 'v2\n', 'v2')
    git('push', '-q', 'origin', 'main', cwd=sub_seed)
    git('-C', 'configs/sub', 'pull', '-q', 'origin', 'main', cwd=other)
    git('add', 'configs/sub', cwd=other)
    git('commit', '-q', '-m', 'bump sub', cwd=other)
    git('push', '-q', 'origin', 'master', cwd=other)
    commit(laptop, 'local.txt', 'x\n', 'local')
    (laptop / RC).write_text('export DIRTY=1\n')

    r = sync(laptop, tmp_path, '--merge')
    assert r.returncode == 0, r.stdout + r.stderr
    assert len(parents(laptop)) == 2
    assert (laptop / 'configs/sub/init.lua').read_text() == 'v2\n'
    assert git('rev-parse', '--abbrev-ref', 'HEAD', cwd=laptop / 'configs/sub') == 'main'


def test_merge_with_submodules_only_is_a_usage_error(world, tmp_path):
    _, laptop, _ = world
    r = sync(laptop, tmp_path, '--submodules', '--merge')
    assert r.returncode == 2
    assert '--merge' in r.stderr


def test_unknown_option_is_a_usage_error(world, tmp_path):
    _, laptop, _ = world
    r = sync(laptop, tmp_path, '--rebase')
    assert r.returncode == 2
