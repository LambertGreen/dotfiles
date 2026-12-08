"""
Guard: ~/.gnupg must not link into the dotfiles repo, except gpg.conf and
gpg-agent.conf (scripts/gnupg/check-links.sh; wired into `just stow` and
`just doctor-check-health`).

Bug (2026-12-01, greenbook): stow folded ~/.gnupg/private-keys-v1.d into the
repo before --no-folding; git cannot see an empty directory, so nothing fired.
"""
import os
import subprocess
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
CHECKER = PROJECT_ROOT / 'scripts' / 'gnupg' / 'check-links.sh'
LIBRARY = PROJECT_ROOT / 'scripts' / 'health' / 'dotfiles-health.sh'


@pytest.fixture
def env(tmp_path):
    home = tmp_path / 'home'
    gnupg = home / '.gnupg'
    gnupg.mkdir(parents=True)
    pkg = tmp_path / 'dotfiles' / 'configs' / 'gnupg_osx' / 'dot-gnupg'
    pkg.mkdir(parents=True)
    for conf in ('gpg.conf', 'gpg-agent.conf'):
        (pkg / conf).write_text('# conf\n')
        # relative, the way stow writes them
        (gnupg / conf).symlink_to(os.path.relpath(pkg / conf, gnupg))
    (gnupg / 'pubring.kbx').write_text('')
    return home, tmp_path / 'dotfiles', pkg


def run(home, dotfiles):
    e = {k: v for k, v in os.environ.items() if k != 'GNUPGHOME'}
    e.update(HOME=str(home), DOTFILES_DIR=str(dotfiles))
    return subprocess.run(['bash', str(CHECKER)], env=e, capture_output=True, text=True)


def test_two_conf_links_are_clean(env):
    home, dotfiles, _ = env
    r = run(home, dotfiles)
    assert (r.returncode, r.stdout) == (0, ''), r.stderr


def test_no_gnupg_dir_is_clean(tmp_path):
    (tmp_path / 'home').mkdir()
    r = run(tmp_path / 'home', tmp_path)
    assert (r.returncode, r.stdout) == (0, '')


def test_folded_keys_dir_is_reported(env):
    home, dotfiles, pkg = env
    (pkg / 'private-keys-v1.d').mkdir()
    link = home / '.gnupg' / 'private-keys-v1.d'
    link.symlink_to(os.path.relpath(pkg / 'private-keys-v1.d', link.parent))
    r = run(home, dotfiles)
    assert r.returncode == 1
    assert r.stdout.splitlines() == [
        f'{link} -> {(pkg / "private-keys-v1.d").resolve()}']


def test_dangling_link_into_repo_is_reported(env):
    home, dotfiles, pkg = env
    (home / '.gnupg' / 'trustdb.gpg').symlink_to(pkg / 'trustdb.gpg')  # target missing
    r = run(home, dotfiles)
    assert r.returncode == 1
    assert 'trustdb.gpg ->' in r.stdout


def test_whole_gnupg_dir_folded_is_reported(tmp_path):
    home = tmp_path / 'home'
    home.mkdir()
    pkg = tmp_path / 'dotfiles' / 'configs' / 'gnupg_osx' / 'dot-gnupg'
    pkg.mkdir(parents=True)
    (home / '.gnupg').symlink_to(pkg)
    r = run(home, tmp_path / 'dotfiles')
    assert r.returncode == 1
    assert r.stdout.startswith(f'{home / ".gnupg"} -> ')


def test_link_outside_repo_is_fine(env, tmp_path):
    home, dotfiles, _ = env
    elsewhere = tmp_path / 'elsewhere.conf'
    elsewhere.write_text('')
    (home / '.gnupg' / 'scdaemon.conf').symlink_to(elsewhere)
    assert run(home, dotfiles).returncode == 0


def health(home, dotfiles):
    script = ('source "$1"; ERRORS=(); WARNINGS=(); _check_gnupg_links echo; '
              'echo "--ERRORS--"; printf "%s\\n" "${ERRORS[@]+"${ERRORS[@]}"}"')
    e = {k: v for k, v in os.environ.items() if k not in ('GNUPGHOME', 'TEST_MODE')}
    e.update(HOME=str(home), TEST_HOME=str(home), DOTFILES_DIR=str(dotfiles))
    r = subprocess.run(['bash', '-c', script, 'x', str(LIBRARY)], env=e,
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    out, errors = r.stdout.split('--ERRORS--\n')
    return out, [x for x in errors.splitlines() if x]


def test_health_clean(env):
    home, dotfiles, _ = env
    out, errors = health(home, dotfiles)
    assert errors == []
    assert '✅ ~/.gnupg keeps its data local' in out


def test_health_flags_folded_dir_as_error(env):
    home, dotfiles, pkg = env
    (pkg / 'private-keys-v1.d').mkdir()
    (home / '.gnupg' / 'private-keys-v1.d').symlink_to(pkg / 'private-keys-v1.d')
    out, errors = health(home, dotfiles)
    assert len(errors) == 1 and 'private-keys-v1.d' in errors[0]
    assert '❌ GnuPG data links into dotfiles' in out
