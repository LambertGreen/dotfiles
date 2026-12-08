"""Bootstrap Python floor: modules must stay importable on Python 3.9.

macOS's bare /usr/bin/python3 is 3.9, and that is the interpreter the
bootstrap path runs before any venv exists. A PEP 604 union in an annotation
(`str | None`) is evaluated at def time on 3.9 and raises TypeError on import,
unless the module has `from __future__ import annotations`.

Checked on the syntax tree, so the test needs no 3.9 interpreter.
"""

import ast
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
SOURCES = sorted((REPO / "src").rglob("*.py"))


def _annotations(tree: ast.AST):
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            if node.returns is not None:
                yield node.returns
            args = node.args
            for a in args.posonlyargs + args.args + args.kwonlyargs:
                if a.annotation is not None:
                    yield a.annotation
            for a in (args.vararg, args.kwarg):
                if a is not None and a.annotation is not None:
                    yield a.annotation
        elif isinstance(node, ast.AnnAssign):
            yield node.annotation


def _has_pep604_union(annotation: ast.AST) -> bool:
    return any(isinstance(n, ast.BinOp) and isinstance(n.op, ast.BitOr)
               for n in ast.walk(annotation))


def _postpones_annotations(tree: ast.Module) -> bool:
    return any(isinstance(n, ast.ImportFrom) and n.module == "__future__"
               and any(a.name == "annotations" for a in n.names)
               for n in tree.body)


@pytest.mark.parametrize("path", SOURCES, ids=lambda p: str(p.relative_to(REPO)))
def test_pep604_unions_are_postponed(path: Path):
    tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    if _postpones_annotations(tree):
        return
    bad = [a.lineno for a in _annotations(tree) if _has_pep604_union(a)]
    assert not bad, (f"{path.relative_to(REPO)}: `X | Y` annotation at line(s) {bad} "
                     "breaks import on Python 3.9; add `from __future__ import annotations`")


def test_detector_catches_the_original_bug():
    tree = ast.parse("def f() -> str | None:\n    return None\n")
    assert not _postpones_annotations(tree)
    assert any(_has_pep604_union(a) for a in _annotations(tree))
