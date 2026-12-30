"""
Tests for `just doctor-check-taps`.

Background (2026-12-29): `brew tap` prints names lowercased, the Brewfile declares
"LambertGreen/emacsmacport-exp". Compared as written, a correctly tapped machine
reported that tap as both missing and extra, forever.

Runs the real recipe against the real personal Brewfile with `brew` stubbed.
"""
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
CLASS = 'laptop_personal_mac'
BREWFILE = PROJECT_ROOT / 'machine-classes' / CLASS / 'brew' / 'Brewfile'

pytestmark = pytest.mark.skipif(shutil.which('just') is None or os.name == 'nt', reason='needs just and bash')


def declared():
    return re.findall(r'^tap "([^"]+)"', BREWFILE.read_text(), re.M)


def check(tmp_path, installed, trusted):
    stub = tmp_path / 'bin' / 'brew'
    stub.parent.mkdir()
    stub.write_text('#!/bin/bash\n[ "$1" = tap ] && printf "%s\\n" $STUB_TAPS\nexit 0\n')
    stub.chmod(0o755)
    home = tmp_path / 'home'
    (home / '.homebrew').mkdir(parents=True)
    (home / '.homebrew' / 'trust.json').write_text(json.dumps({'trustedtaps': trusted}))
    (home / '.dotfiles.env').write_text(f'export DOTFILES_MACHINE_CLASS={CLASS}\n')
    env = dict(os.environ, HOME=str(home), STUB_TAPS=' '.join(installed),
               PATH=f'{stub.parent}:{os.environ["PATH"]}')
    return subprocess.run(['just', '--justfile', str(PROJECT_ROOT / 'justfile'), 'doctor-check-taps'],
                          env=env, capture_output=True, text=True).stdout


def test_tap_names_compare_case_insensitively(tmp_path):
    assert any(t != t.lower() for t in declared()), 'the Brewfile no longer covers this case'
    out = check(tmp_path, [t.lower() for t in declared()], declared())
    assert 'All taps in sync and trusted' in out, out


def test_missing_extra_and_untrusted_are_still_reported(tmp_path):
    kept = [t.lower() for t in declared()[1:]]
    out = check(tmp_path, kept + ['stray/tap'], kept)
    assert f'• {declared()[0].lower()}' in out.split('Extra taps')[0]
    assert '• stray/tap' in out.split('Extra taps')[1].split('Untrusted taps')[0]
    assert '• stray/tap' in out.split('Untrusted taps')[1]
