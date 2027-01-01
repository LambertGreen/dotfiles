"""
Tests for `just doctor-check-emacs-version` (scripts/health/doctor-emacs-version-change.sh).

Background (2026-12-29): after an Emacs upgrade the package recompile died at 126 of 218
packages. The new version's eln-cache existed, so the check passed anyway.
"""
import os
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).parent.parent / 'scripts' / 'health' / 'doctor-emacs-version-change.sh'

pytestmark = pytest.mark.skipif(os.name == 'nt', reason='bash script')


@pytest.fixture
def home(tmp_path):
    stub = tmp_path / 'bin' / 'emacs'
    stub.parent.mkdir()
    stub.write_text('#!/bin/bash\necho "GNU Emacs 31.1.50"\n')
    stub.chmod(0o755)
    built = tmp_path / '.emacs.d' / 'elpaca' / 'builds' / 'magit'
    built.mkdir(parents=True)
    (built / 'magit.elc').write_text('')
    (tmp_path / '.emacs.d' / 'eln-cache' / '31.1.50-abc').mkdir(parents=True)
    return tmp_path


def check(home):
    env = dict(os.environ, HOME=str(home), PATH=f'{home}/bin:/usr/bin:/bin')
    return subprocess.run(['bash', '-c', f'source "{SCRIPT}" && doctor_emacs_version_change'],
                          env=env, capture_output=True, text=True)


def test_complete_builds_for_this_version_pass(home):
    p = check(home)
    assert p.returncode == 0 and 'check complete' in p.stdout


def test_an_empty_build_fails_by_name(home):
    (home / '.emacs.d' / 'elpaca' / 'builds' / 'cmake-mode').mkdir()
    p = check(home)
    assert p.returncode == 1
    assert 'empty build' in p.stdout and 'cmake-mode' in p.stdout


def test_packages_built_for_another_version_fail(home):
    cache = home / '.emacs.d' / 'eln-cache'
    (cache / '31.1.50-abc').rename(cache / '31.0.50-abc')
    p = check(home)
    assert p.returncode == 1 and 'packages not rebuilt' in p.stdout
