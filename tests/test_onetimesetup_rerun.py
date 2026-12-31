"""
onetimesetup: new-step detection, pending items, first-run app checks.

Bug (mission work-mac-sync-audit, 2026-12-27): `run_all` stopped at the
onetimesetup.done marker, so steps added after a Mac's first setup never ran
there (the work Mac missed the Spotlight hotkey, screenshot, Caps Lock and
treesit steps). Lambert D10: compare the marker's mtime with the step scripts
and re-run when a script is newer. D11: apps that need a first GUI launch stay
"pending" in the marker until their probe passes, and the reminder repeats.

Every run uses a throwaway HOME. The platform script is a stub, so no real
macOS setting is read or written; the first-run tests source the real macOS
script but feed it a saved Login Items list.
"""
import os
import shutil
import subprocess
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
COMMON = PROJECT_ROOT / 'configs' / 'onetimesetup_common' / 'dot-onetimesetup.sh'
OSX = PROJECT_ROOT / 'configs' / 'onetimesetup_osx' / 'dot-onetimesetup_osx.sh'

pytestmark = pytest.mark.skipif(shutil.which('bash') is None, reason='bash not installed')

STUB_PLATFORM = '''
lgreen_onetimesetup_run_platform() {
    echo "STUB full run"
    lgreen_onetimesetup_record_task "stub_task"
}
lgreen_onetimesetup_run_platform_checks() {
    echo "STUB checks only"
}
'''


@pytest.fixture
def home(tmp_path):
    h = tmp_path / 'home'
    (h / '.dotfiles').mkdir(parents=True)
    shutil.copy(COMMON, h / '.onetimesetup.sh')
    (h / '.onetimesetup_osx.sh').write_text(STUB_PLATFORM)
    return h


def _stub_bin(home: Path) -> Path:
    """A real gpg on a fresh GNUPGHOME under pytest's long tmp path waits ~9s per
    key (its socket path is too long), so gpg_trust gets a stub that finds no key."""
    stub = home / 'stub-bin'
    if not stub.exists():
        stub.mkdir()
        gpg = stub / 'gpg'
        gpg.write_text('#!/bin/sh\nexit 2\n')
        gpg.chmod(0o755)
    return stub


def run(home: Path, script: str, extra_env=None):
    env = {'HOME': str(home), 'PATH': f"{_stub_bin(home)}:{os.environ['PATH']}"}
    env.update(extra_env or {})
    return subprocess.run(
        ['bash', '-c', f'source ~/.onetimesetup.sh && source ~/.onetimesetup_osx.sh && {script}'],
        cwd=home, env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)


def marker(home):
    return home / '.dotfiles' / 'onetimesetup.done'


def age_scripts(home, seconds_before_marker=100):
    """Make the step scripts older than the marker."""
    m = marker(home).stat().st_mtime
    for f in ('.onetimesetup.sh', '.onetimesetup_osx.sh'):
        os.utime(home / f, (m - seconds_before_marker, m - seconds_before_marker))


def test_never_run_hint(home):
    r = run(home, 'lgreen_onetimesetup_hint')
    assert 'never run here' in r.stdout


def test_up_to_date_does_nothing(home):
    assert run(home, 'lgreen_onetimesetup_run_all').returncode == 0
    age_scripts(home)
    before = marker(home).read_text()
    r = run(home, 'lgreen_onetimesetup_run_all')
    assert 'up to date' in r.stdout
    assert 'STUB' not in r.stdout
    assert marker(home).read_text() == before
    assert run(home, 'lgreen_onetimesetup_hint').stdout == ''


def test_newer_script_reruns_every_step(home):
    run(home, 'lgreen_onetimesetup_run_all')
    age_scripts(home)
    # A git pull rewrites a step script: it is now newer than the marker.
    (home / '.onetimesetup_osx.sh').write_text(STUB_PLATFORM + '\n# new step\n')
    hint = run(home, 'lgreen_onetimesetup_hint').stdout
    assert 'new or changed steps' in hint
    r = run(home, 'lgreen_onetimesetup_run_all')
    assert 'Steps changed since the last run' in r.stdout
    assert '.onetimesetup_osx.sh' in r.stdout
    assert 'STUB full run' in r.stdout
    assert 'stub_task' in marker(home).read_text()
    # The rewritten marker is newer again: nothing left to say.
    assert run(home, 'lgreen_onetimesetup_hint').stdout == ''


def test_pending_only_rechecks_without_full_run(home):
    run(home, 'lgreen_onetimesetup_run_all')
    with marker(home).open('a') as f:
        f.write('  - pending: Irvue: open it once\n')
    age_scripts(home)
    hint = run(home, 'lgreen_onetimesetup_hint').stdout
    assert 'waiting on you' in hint and 'Irvue: open it once' in hint
    r = run(home, 'lgreen_onetimesetup_run_all')
    assert 'STUB checks only' in r.stdout
    assert 'STUB full run' not in r.stdout
    # The checks (a stub here) found nothing pending, so the old line is gone.
    assert 'pending:' not in marker(home).read_text()


def test_dryrun_never_writes_the_marker(home):
    r = run(home, 'lgreen_onetimesetup_run_all', {'LGREEN_ONETIMESETUP_DRYRUN': '1'})
    assert r.returncode == 0
    assert not marker(home).exists()


# ── first-run app checks (real macOS script, saved Login Items list) ──────────

@pytest.fixture
def mac_home(home):
    shutil.copy(OSX, home / '.onetimesetup_osx.sh')
    for app in ('Irvue.app', 'Alfred 6.app'):
        (home / 'Applications' / app).mkdir(parents=True)
    # Start from a written marker, as run_all would.
    run(home, 'lgreen_onetimesetup_mark_done')
    return home


def firstrun(home, login_items: str):
    items = home / 'login-items.txt'
    items.write_text(login_items)
    return run(home, 'lgreen_onetimesetup_macos_app_firstrun',
               {'ONETIMESETUP_LOGIN_ITEMS_FILE': str(items),
                'ONETIMESETUP_APP_DIRS': str(home / 'Applications')})


def test_firstrun_flags_unlaunched_app_missing_login_and_dead_item(mac_home):
    r = firstrun(mac_home, f'Alfred 4\t\nStats\t{mac_home}/Applications/Irvue.app\n')
    text = marker(mac_home).read_text()
    assert '- pending: Irvue: never launched' in text
    assert '- pending: Alfred 6: not a login item' in text
    assert '- pending: Login item Alfred 4: its app is gone' in text
    assert 'Login item Stats' not in text      # its path exists
    assert 'macos_app_firstrun' not in text    # not recorded while anything is pending
    assert 'PENDING (yours)' in r.stdout


def test_firstrun_passes_once_set_up(mac_home):
    (mac_home / 'Library' / 'Containers' / 'com.leonspok.osx.Irvue').mkdir(parents=True)
    alfred = mac_home / 'Applications' / 'Alfred 6.app'
    r = firstrun(mac_home, f'Alfred\t{alfred}\n')
    text = marker(mac_home).read_text()
    assert 'pending:' not in text
    assert 'macos_app_firstrun' in text
    assert 'Nothing waiting on a first run' in r.stdout


def test_firstrun_skips_apps_not_installed(mac_home):
    shutil.rmtree(mac_home / 'Applications')
    firstrun(mac_home, '')
    assert 'pending:' not in marker(mac_home).read_text()


def test_irvue_safari_helper_container_is_not_a_first_run(mac_home):
    (mac_home / 'Library' / 'Containers' / 'com.leonspok.osx.Irvue.Irvue-Safari-Helper').mkdir(parents=True)
    firstrun(mac_home, '')
    assert '- pending: Irvue' in marker(mac_home).read_text()


# ── git_remotes: no prompt when the remote already uses an alias ─────────────

def test_git_remotes_skips_prompt_on_alias(home, tmp_path):
    if shutil.which('git') is None:
        pytest.skip('git not installed')
    (home / '.ssh').mkdir()
    (home / '.ssh' / 'config').write_text('Host github.com-personal\n')
    repo = tmp_path / 'repo'
    env = {**os.environ, 'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1'}
    subprocess.run(['git', 'init', '-q', str(repo)], check=True, env=env)
    subprocess.run(['git', '-C', str(repo), 'remote', 'add', 'origin',
                    'git@github.com-personal:someone/dotfiles.git'], check=True, env=env)
    r = subprocess.run(
        ['bash', '-c', 'source ~/.onetimesetup.sh && lgreen_onetimesetup_git_remotes'],
        cwd=repo, env={'HOME': str(home), 'PATH': os.environ['PATH'],
                       'GIT_CONFIG_GLOBAL': os.devnull, 'GIT_CONFIG_NOSYSTEM': '1'},
        capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30)
    assert 'Already uses a GitHub SSH host alias' in r.stdout
    assert 'Configure GitHub SSH host' not in r.stdout


# gpg_trust (2026-12-28): the step fed the 16-hex key id to --import-ownertrust,
# which wants the 40-hex fingerprint ("invalid fingerprint"), and then printed
# "✓ GPG trust configured" anyway. The fake gpg knows only C1D12B816253EFFD.
FAKE_FPR = 'A' * 24 + 'C1D12B816253EFFD'
FAKE_GPG = f'''#!/bin/sh
log="$(dirname "$0")/gpg.log"
case "$*" in
  *--fingerprint*C1D12B816253EFFD*) echo "pub:u:255:22:C1D12B816253EFFD:::::::"; echo "fpr:::::::::{FAKE_FPR}:"; exit 0;;
  *--fingerprint*) exit 2;;
  *--export-ownertrust*) [ -f "$(dirname "$0")/trusted" ] && echo "{FAKE_FPR}:6:"; exit 0;;
  *--import-ownertrust*) cat >> "$log"; touch "$(dirname "$0")/trusted"; exit 0;;
esac
exit 2
'''


def _fake_gpg(home):
    stub = _stub_bin(home)
    (stub / 'gpg').write_text(FAKE_GPG)
    return stub


def test_gpg_trust_uses_full_fingerprint(home):
    stub = _fake_gpg(home)
    r = run(home, 'lgreen_onetimesetup_gpg_trust')
    assert (stub / 'gpg.log').read_text().strip() == f'{FAKE_FPR}:6:'
    assert 'C1D12B816253EFFD set to ultimate trust' in r.stdout
    assert '66C09F6FD3D4A735 not in this keyring' in r.stdout
    assert '1 trusted, 1 not in keyring, 0 failed' in r.stdout
    assert 'invalid fingerprint' not in r.stdout + r.stderr


def test_gpg_trust_skips_when_already_trusted(home):
    stub = _fake_gpg(home)
    (stub / 'trusted').touch()
    r = run(home, 'lgreen_onetimesetup_gpg_trust')
    assert 'C1D12B816253EFFD already ultimately trusted' in r.stdout
    assert not (stub / 'gpg.log').exists()


# ── tap_to_click_off (2026-12-31): reset only where it was switched on ───────
# A fake `defaults` keeps each value in a file, so the real prefs are never
# touched; every write is logged.
FAKE_DEFAULTS = '''#!/bin/sh
d="$(dirname "$0")/defaults.d"; mkdir -p "$d"
[ "$1" = "-currentHost" ] && shift
verb=$1 domain=$2 key=$3
f="$d/$domain.$key"
case "$verb" in
  read) [ -f "$f" ] && cat "$f" && exit 0; exit 1;;
  write) echo "$domain $key $4 $5" >> "$(dirname "$0")/defaults.log"
         case "$5" in false|0) echo 0 > "$f";; *) echo 1 > "$f";; esac; exit 0;;
esac
exit 1
'''
TAP_KEYS = ('com.apple.AppleMultitouchTrackpad.Clicking',
            'com.apple.driver.AppleBluetoothMultitouch.trackpad.Clicking',
            '-g.com.apple.mouse.tapBehavior')


def _fake_defaults(home, values):
    stub = _stub_bin(home)
    (stub / 'defaults').write_text(FAKE_DEFAULTS)
    (stub / 'defaults').chmod(0o755)
    (stub / 'defaults.d').mkdir(exist_ok=True)
    for key, value in values.items():
        (stub / 'defaults.d' / key).write_text(f'{value}\n')
    return stub


@pytest.fixture
def osx_home(home):
    shutil.copy(OSX, home / '.onetimesetup_osx.sh')
    return home


@pytest.mark.parametrize('values', [{}, dict.fromkeys(TAP_KEYS, 0)], ids=['unset', 'off'])
def test_tap_to_click_off_writes_nothing_when_already_off(osx_home, values):
    stub = _fake_defaults(osx_home, values)
    r = run(osx_home, 'lgreen_onetimesetup_macos_tap_to_click_off')
    assert 'Already off' in r.stdout
    assert not (stub / 'defaults.log').exists()
    assert 'macos_tap_to_click_off' in marker(osx_home).read_text()


def test_tap_to_click_off_resets_when_on(osx_home):
    stub = _fake_defaults(osx_home, {TAP_KEYS[0]: 1, TAP_KEYS[2]: 1})
    r = run(osx_home, 'lgreen_onetimesetup_macos_tap_to_click_off')
    assert 'Tap to click off' in r.stdout
    assert len((stub / 'defaults.log').read_text().splitlines()) == 3
    for key in TAP_KEYS:
        assert (stub / 'defaults.d' / key).read_text().strip() == '0'
    again = run(osx_home, 'lgreen_onetimesetup_macos_tap_to_click_off')
    assert 'Already off' in again.stdout


def test_tap_to_click_off_dryrun_writes_nothing(osx_home):
    stub = _fake_defaults(osx_home, {TAP_KEYS[1]: 1})
    r = run(osx_home, 'lgreen_onetimesetup_macos_tap_to_click_off',
            {'LGREEN_ONETIMESETUP_DRYRUN': '1'})
    assert 'DRYRUN: Would set Clicking = false' in r.stdout
    assert not (stub / 'defaults.log').exists()
