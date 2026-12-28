"""
docs/app-trials.org and the Brewfiles' `# TRIAL` tags must agree.

Lambert (2026-12-27, mission work-mac-sync-audit): apps on trial are a state of
their own, so none is left installed and forgotten. A Brewfile line ending in
`# TRIAL: docs/app-trials.org` needs a row in the "On trial" table with
verdict `trial` that names that machine class; every such row needs the
tagged line in each class it names; a decided app carries no tag.
"""
import re
from pathlib import Path

PROJECT_ROOT = Path(__file__).parent.parent
TRIALS = PROJECT_ROOT / 'docs' / 'app-trials.org'
CLASSES = PROJECT_ROOT / 'machine-classes'

LINE = re.compile(r'^\s*(cask|brew|mas)\s+"([^"]+)"(.*)$')
TAG = re.compile(r'#\s*TRIAL\b')


def brewfile_lines():
    """(class, name, tagged) for every package line of every Brewfile."""
    for bf in sorted(CLASSES.glob('*/brew/Brewfile')):
        cls = bf.parent.parent.name
        for raw in bf.read_text().splitlines():
            m = LINE.match(raw)
            if m:
                yield cls, m.group(2), bool(TAG.search(m.group(3)))


def table(section: str):
    """Rows of the first Org table under `* <section>`, as dicts by header."""
    text = TRIALS.read_text()
    body = text.split(f'\n* {section}\n', 1)[1].split('\n* ', 1)[0]
    rows = [r for r in body.splitlines() if r.startswith('|') and not r.startswith('|-')]
    header = [c.strip() for c in rows[0].strip('|').split('|')]
    return [dict(zip(header, (c.strip() for c in r.strip('|').split('|')))) for r in rows[1:]]


def on_trial():
    return {r['App']: {c.strip() for c in r['Classes'].split(',')}
            for r in table('On trial') if r['Verdict'] == 'trial'}


def test_on_trial_rows_all_say_trial():
    bad = [r['App'] for r in table('On trial') if r['Verdict'] != 'trial']
    assert not bad, f'decided apps belong under "* Decided": {bad}'


def test_every_tagged_line_has_a_row_naming_its_class():
    trials = on_trial()
    missing = [(cls, name) for cls, name, tagged in brewfile_lines()
               if tagged and cls not in trials.get(name, set())]
    assert not missing, f'tagged # TRIAL but no row for that class in {TRIALS.name}: {missing}'


def test_every_row_is_tagged_in_each_class_it_names():
    tagged = {(cls, name) for cls, name, t in brewfile_lines() if t}
    missing = [(cls, app) for app, classes in on_trial().items()
               for cls in classes if (cls, app) not in tagged]
    assert not missing, f'on trial in {TRIALS.name} but no "# TRIAL" Brewfile line: {missing}'


def test_decided_apps_carry_no_tag():
    decided = {r['App'] for r in table('Decided') if r.get('App')}
    still = [(cls, name) for cls, name, t in brewfile_lines() if t and name in decided]
    assert not still, f'decided but still tagged # TRIAL: {still}'
