"""
org-align-tables (configs/emacs_common/dot-local/bin): aligns every Org table as
plain `emacs -Q` TAB would, so the file text lines up in any editor; --hook runs
it as a Claude Code PostToolUse hook on the .org file an agent just wrote.

Why (2026-12-24, emacs-valign-tables mission): agent-written and generated .org
tables were committed ragged; with hidden emphasis markers they looked aligned
in Lambert's Emacs and broken everywhere else.
"""
import json
import shutil
import subprocess
from pathlib import Path

import pytest

PROJECT_ROOT = Path(__file__).parent.parent
SCRIPT = PROJECT_ROOT / 'configs' / 'emacs_common' / 'dot-local' / 'bin' / 'org-align-tables'

pytestmark = pytest.mark.skipif(shutil.which('emacs') is None, reason='needs emacs')

RAGGED = """\
* Emphasis
| Path | Holds |
|---+---|
| =tis-100-manual.org= | the manual |

* Numbers
| a | b |
|---+---|
| 1 | 2 |
| 10 | 20 |
#+TBLFM: $2=$1*2

* Src block (must not change)
#+begin_src shell
echo a | sort  |   uniq
#+end_src

* table.el (must not change)
+-----+---+
| a   | b |
+-----+---+
"""

ALIGNED = """\
* Emphasis
| Path                 | Holds      |
|----------------------+------------|
| =tis-100-manual.org= | the manual |

* Numbers
|  a |  b |
|----+----|
|  1 |  2 |
| 10 | 20 |
#+TBLFM: $2=$1*2

* Src block (must not change)
#+begin_src shell
echo a | sort  |   uniq
#+end_src

* table.el (must not change)
+-----+---+
| a   | b |
+-----+---+
"""


def run(*args, stdin=None):
    return subprocess.run([str(SCRIPT), *args], input=stdin, capture_output=True,
                          text=True, timeout=60)


@pytest.fixture
def ragged(tmp_path):
    f = tmp_path / 'notes.org'
    f.write_text(RAGGED)
    return f


def test_aligns_like_plain_emacs(ragged):
    r = run(str(ragged))
    assert r.returncode == 0
    assert r.stdout == f'aligned {ragged}\n'
    assert ragged.read_text() == ALIGNED


def test_second_run_changes_nothing(ragged):
    run(str(ragged))
    r = run(str(ragged))
    assert r.returncode == 0 and r.stdout == ''
    assert ragged.read_text() == ALIGNED


def test_check_reports_without_writing(ragged):
    r = run('--check', str(ragged))
    assert r.returncode == 1
    assert r.stdout == f'would align {ragged}\n'
    assert ragged.read_text() == RAGGED


def test_hook_aligns_and_tells_the_agent(ragged):
    payload = json.dumps({'tool_name': 'Write', 'tool_input': {'file_path': str(ragged)}})
    r = run('--hook', stdin=payload)
    assert r.returncode == 0
    ctx = json.loads(r.stdout)['hookSpecificOutput']
    assert ctx['hookEventName'] == 'PostToolUse'
    assert str(ragged) in ctx['additionalContext']
    assert ragged.read_text() == ALIGNED


def test_hook_ignores_non_org_and_never_fails(tmp_path):
    md = tmp_path / 'notes.md'
    md.write_text('| a | bb |\n|-|-|\n')
    payload = json.dumps({'tool_name': 'Edit', 'tool_input': {'file_path': str(md)}})
    r = run('--hook', stdin=payload)
    assert r.returncode == 0 and r.stdout == ''
    assert md.read_text() == '| a | bb |\n|-|-|\n'
    bad = run('--hook', stdin='not json')
    assert bad.returncode == 0 and bad.stdout == ''
