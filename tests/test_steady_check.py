"""
Tests for `just steady-check` (scripts/health/steady-check.sh).

Background (2026-12-29): a Mac that had not been touched while another was set up had
drifted in five areas. Every doctor recipe that saw it exited 0, so nothing could say
"this machine is not in its declared state". steady-check reads what the recipes print.

Runs the real script with `just`, `brew` and `npm` stubbed: each stub replays canned
output and logs its arguments. The canned text is what the real recipes print.
"""
import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
SCRIPT = PROJECT_ROOT / 'scripts' / 'health' / 'steady-check.sh'

pytestmark = pytest.mark.skipif(
    os.name == 'nt' or not all(map(shutil.which, ('jq', 'perl', 'git'))),
    reason='needs a POSIX shell with jq, perl and git')

# Replays $STUBS/<key>.out and exits with $STUBS/<key>.rc.
STUB = """#!/bin/bash
name=${0##*/}
echo "$name $*" >> "$STUBS/calls.log"
case "$name" in
  just) shift 2; [ "$1" = --working-directory ] && shift 2; key=$1 ;;
  brew) key=brew-$1 ;;
  *)    key=$name ;;
esac
[ -f "$STUBS/$key.sleep" ] && exec sleep 30
cat "$STUBS/$key.out" 2>/dev/null
exit "$(cat "$STUBS/$key.rc" 2>/dev/null || echo 0)"
"""

GREEN = {
    'git-status': '📦 dotfiles (master)\n   ✓ in sync with origin/master\n\n✓ Everything matches its pin.\n',
    'stow-check': '',
    'doctor-check-claude-settings': '  ✓ ~/.claude → ai_claude_my (folder link)\n',
    'doctor-check-undeclared': '  ✓ Everything installed is declared\n',
    'doctor-check-taps': '✅ All taps in sync and trusted\n',
    'doctor-check-file-associations': '  • ✅ All 1 file-association rule(s) in sync\n',
    'doctor-check-path': '✅ All checks passed! System is healthy.\n',
    'doctor-check-fsmonitor': '  ✓ core.fsmonitor is not global\n',
    'doctor-check-emacs-version': '✅ Emacs version check complete\n',
    'accounts': '  missing=0 ok=10 n/a=1\n',
    'npm': json.dumps({'dependencies': {'npm': {}, 'prettier': {}, '@scope/cli': {}}}),
}

BREWFILE = 'brew "ripgrep"\ncask "firefox"\ncask "raycast"   # TRIAL: docs/app-trials.org\n'


class Machine:
    def __init__(self, tmp_path):
        self.home = tmp_path / 'home'
        self.repo = tmp_path / 'repo'
        self.stubs = tmp_path / 'stubs'
        self.council = tmp_path / 'council'
        self.bin = tmp_path / 'bin'
        for d in (self.home, self.repo / 'scripts', self.stubs, self.council, self.bin):
            d.mkdir(parents=True)
        for d in ('health', 'gnupg'):
            (self.repo / 'scripts' / d).symlink_to(PROJECT_ROOT / 'scripts' / d)
        cls = self.repo / 'machine-classes' / 'cls'
        (cls / 'brew').mkdir(parents=True)
        (cls / 'npm').mkdir()
        (cls / 'brew' / 'Brewfile').write_text(BREWFILE)
        (cls / 'npm' / 'packages.txt').write_text('# tools\nprettier\n@scope/cli\n')
        (self.council / 'justfile').write_text('')
        (self.home / '.dotfiles.env').write_text('export DOTFILES_MACHINE_CLASS=cls\n')
        self.hint('')
        for tool in ('just', 'brew', 'npm', 'emacs'):
            stub = self.bin / tool
            stub.write_text(STUB)
            stub.chmod(0o755)
        (self.bin / 'jq').symlink_to(shutil.which('jq'))
        for key, out in GREEN.items():
            self.says(key, out)

    def says(self, key, out, rc=0):
        (self.stubs / f'{key}.out').write_text(out)
        (self.stubs / f'{key}.rc').write_text(str(rc))

    def hint(self, text):
        (self.home / '.onetimesetup.sh').write_text(
            f"lgreen_onetimesetup_hint() {{ printf '%s' '{text}'; }}\n")

    def check(self, **extra):
        env = {k: v for k, v in os.environ.items() if not k.startswith('DOTFILES_')}
        env.update(HOME=str(self.home), DOTFILES_DIR=str(self.repo), STUBS=str(self.stubs),
                   AI_COUNCIL_DIR=str(self.council), PATH=f'{self.bin}:/usr/bin:/bin', **extra)
        env.pop('GNUPGHOME', None)
        env.pop('TEST_HOME', None)
        p = subprocess.run(['bash', str(SCRIPT)], env=env, capture_output=True, text=True)
        self.out = p.stdout + p.stderr
        return p.returncode

    def line(self, area):
        """(status, detail) printed for an area."""
        for text in self.out.splitlines():
            parts = text.split(None, 2)
            if len(parts) == 3 and parts[1] == area:
                return parts[0], parts[2]
        raise AssertionError(f'no line for {area} in:\n{self.out}')


@pytest.fixture
def machine(tmp_path):
    return Machine(tmp_path)


def test_a_converged_machine_is_steady(machine):
    assert machine.check() == 0, machine.out
    assert '✓ Steady.' in machine.out
    assert 'WARN' not in machine.out and '????' not in machine.out
    assert machine.line('mcp')[0] == 'N/A'


DRIFT = [
    ('git', 'git-status', '   ⬇ 3 behind origin/master — run: just git-sync\n', 0, '3 behind'),
    ('git', 'git-status', '→ Unpushed submodule commits. Push them\n', 0, 'Unpushed'),
    ('stow', 'stow-check', 'herdr_common: LINK: .config/herdr\n', 1, 'herdr_common'),
    ('claude', 'doctor-check-claude-settings', '  ⚠ ~/.claude is a real directory\n', 0, 'real directory'),
    ('brew-declared', 'brew-bundle', '→ Cask firefox needs to be installed.\n', 1, 'firefox'),
    ('brew-undeclared', 'doctor-check-undeclared',
     '  ⚠ Formulae installed on request but not in the Brewfile:\n      tldr\n\n'
     '  ⚠ Casks installed but not in the Brewfile:\n      divvy\n\n  Decide, do not ignore:\n', 0, 'tldr, divvy'),
    ('taps', 'doctor-check-taps',
     '🗑️  Extra taps (installed but not in Brewfile):\n  • old/tap\n  💡 Fix: brew untap\n', 0, 'extra old/tap'),
    ('npm', 'npm', json.dumps({'dependencies': {'prettier': {}, 'stray': {}}}), 0,
     'not installed: @scope/cli; not in packages.txt: stray'),
    ('file-associations', 'doctor-check-file-associations',
     '  • ⚠️  .md → a (config wants: b)\n', 0, '.md → a'),
    ('path', 'doctor-check-path', '  [WARNING] Duplicate PATH entry: /x\n', 2, 'Duplicate PATH entry'),
    ('fsmonitor', 'doctor-check-fsmonitor', '  ⚠ core.fsmonitor is set globally\n', 0, 'set globally'),
    ('emacs', 'doctor-check-emacs-version',
     '⚠️  WARNING: Emacs version changed but packages not rebuilt!\n', 1, 'packages not rebuilt'),
    ('emacs', 'doctor-check-emacs-version',
     '⚠️  Emacs packages with an empty build:\n    cmake-mode\n    magit\n💡 Start Emacs\n', 1, 'cmake-mode, magit'),
    ('accounts', 'accounts', '  MISSING  personal   gh:someone\n  missing=1 ok=9\n', 1, 'gh:someone'),
]


@pytest.mark.parametrize('area,key,out,rc,named', DRIFT, ids=[f'{d[0]}-{i}' for i, d in enumerate(DRIFT)])
def test_drift_is_a_warn_that_names_it(machine, area, key, out, rc, named):
    machine.says(key, out, rc)
    assert machine.check() == 1
    status, detail = machine.line(area)
    assert status == 'WARN' and named in detail
    assert 'fix: ' in machine.out
    assert '→ 1 area(s) drifted.' in machine.out


@pytest.mark.parametrize('area,key', sorted({(d[0], d[1]) for d in DRIFT if d[0] != 'stow'}))
def test_a_check_that_breaks_is_never_ok(machine, area, key):
    machine.says(key, 'Error: something new\n', 1)
    assert machine.check() == 2
    assert machine.line(area)[0] == '????'


def test_stow_check_cannot_tell(machine):
    machine.says('stow-check', 'stow-check: stow not on PATH\n', 2)
    assert machine.check() == 2
    assert machine.line('stow')[0] == '????'


def test_a_hung_check_is_cut_off(machine):
    (machine.stubs / 'doctor-check-taps.sleep').write_text('')
    assert machine.check(STEADY_CHECK_TIMEOUT='2') == 2
    assert machine.line('taps') == ('????', 'no output (failed or timed out)')


def test_pending_onetimesetup_step_is_drift(machine):
    machine.hint('ℹ onetimesetup has new or changed steps since its last run: just onetimesetup')
    assert machine.check() == 1
    assert machine.line('onetimesetup')[0] == 'WARN'


def test_pending_first_run_items_are_named_without_the_heading(machine):
    machine.hint('ℹ onetimesetup is waiting on you (just onetimesetup re-checks):\n    - Alfred 6: not a login item\n')
    assert machine.check() == 1
    assert machine.line('onetimesetup') == ('WARN', 'Alfred 6: not a login item')


def test_missing_mcp_server_is_drift_by_name_only(machine):
    (machine.home / '.claude.json.template').write_text(
        json.dumps({'mcpServers': {'gus': {'token': 'tmpl-secret'}, 'web': {}}}))
    (machine.home / '.claude.json').write_text(json.dumps({'mcpServers': {'web': {'a': 1}}}))
    assert machine.check() == 1
    assert machine.line('mcp') == ('WARN', 'not in ~/.claude.json: gus')
    assert 'tmpl-secret' not in machine.out


def test_broken_dotfiles_link_is_drift(machine):
    (machine.home / '.foorc').symlink_to(machine.repo / 'configs' / 'gone')
    assert machine.check() == 1
    assert '.foorc' in machine.line('health')[1]


def test_binary_that_does_not_run_is_a_fail(machine):
    machine.says('emacs', '', 1)
    assert machine.check() == 1
    assert machine.line('health')[0] == 'FAIL'


def test_broken_path_entry_is_a_fail(machine):
    machine.says('doctor-check-path', '  [ERROR] PATH entry does not exist: /gone\n', 1)
    assert machine.check() == 1
    assert machine.line('path')[0] == 'FAIL'


def test_things_that_are_not_drift_are_notes(machine):
    machine.says('git-status', '   ● 2 uncommitted change(s) in the parent repo\n✓ Everything matches its pin.\n')
    machine.says('brew-bundle', '→ Cask raycast needs to be installed.\n', 1)
    machine.says('brew-outdated', 'a\nb\n')
    machine.says('doctor-check-path',
                 '  [WARNING] PATH entry does not exist: /pkg/bin (from /etc/paths.d/10-pmk)\n'
                 f'  [WARNING] PATH contains version-specific directory: {machine.repo}/.direnv/python-3.13/bin\n', 2)
    assert machine.check() == 0, machine.out
    assert 'uncommitted edits in 1' in machine.line('git')[1]
    brew = machine.line('brew-declared')[1]
    assert 'on trial, not installed: raycast' in brew and '2 outdated' in brew
    assert '1 missing dirs' in machine.line('path')[1]


def test_no_machine_class_cannot_tell(machine):
    (machine.home / '.dotfiles.env').unlink()
    assert machine.check() == 2
    assert 'just configure' in machine.out


def test_it_changes_nothing(machine):
    def snapshot():
        return {p: (p.lstat().st_mtime_ns, p.lstat().st_size)
                for root in (machine.home, machine.repo, machine.council) for p in root.rglob('*')}
    for _, key, out, rc, _ in DRIFT:  # drift everywhere: still only reports
        machine.says(key, out, rc)
    before = snapshot()
    assert machine.check() == 1
    assert snapshot() == before
    calls = (machine.stubs / 'calls.log').read_text().splitlines()
    for call in calls:
        tool, args = call.split(' ', 1)
        if tool == 'just':
            assert any(w in args for w in ('git-status', 'stow-check', 'doctor-check-', 'accounts --check')), call
        elif tool == 'brew':
            assert args.startswith(('bundle check ', 'outdated ')), call
        elif tool == 'npm':
            assert args.startswith('ls '), call
