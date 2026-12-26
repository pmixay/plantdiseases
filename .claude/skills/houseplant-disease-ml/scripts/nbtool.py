#!/usr/bin/env python3
"""nbtool: read and edit the PlantVision training notebook without loading it whole.

`server/train_notebook.ipynb` has code cells thousands of lines long. Reading it
whole burns context, and replacing a whole cell to change three lines is how
unrelated lines get lost. Standard library only.

    nbtool.py list   [NB]            one line per cell: index, section, type, size, first line
    nbtool.py section N [NB]         print section N (its text cell and code cells)
    nbtool.py grep PATTERN [NB]      case-insensitive regex over code cells, with cell:line
    nbtool.py dump DIR [NB]          write every cell to DIR/cellNN_<kind>.{py,md}, so that
                                     Read/Grep and `sed -n A,Bp` work with real line numbers
    nbtool.py edit EDITS.py [NB]     apply exact text replacements (see below), all or nothing
    nbtool.py check  [NB]            byte-stable round trip + every code cell parses

NB defaults to ./train_notebook.ipynb, then ./server/train_notebook.ipynb.

EDITS.py defines `EDITS = [(cell_index, old, new), ...]`. Each `old` must occur
exactly once in that cell; `old = None` replaces the whole cell (text cells).
Nothing is written unless every edit applies. The file is re-serialised the way
Jupyter wrote it (indent 1, UTF-8 kept), so the diff holds only the lines that
changed. After an edit run `check`, then the tests that read the notebook:

    cd server && pytest tests/test_data_invariants.py tests/test_notebook_*.py \\
        tests/test_served_gate_mirror.py tests/test_training_boundary.py -q
"""
from __future__ import annotations

import ast
import json
import os
import re
import runpy
import sys
from pathlib import Path

SECTION_RE = re.compile(r"^\s*#+\s*§\s*(\d+)\b", re.MULTILINE)


def _find_notebook(arg: str | None) -> Path:
    if arg:
        p = Path(arg)
        if not p.exists():
            sys.exit(f"notebook not found: {p}")
        return p
    for cand in ("train_notebook.ipynb", "server/train_notebook.ipynb"):
        if Path(cand).exists():
            return Path(cand)
    sys.exit("no notebook given and none found at ./ or ./server/")


def _load(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def _dumps(nb: dict) -> str:
    return json.dumps(nb, indent=1, ensure_ascii=False) + "\n"


def _src(cell: dict) -> str:
    s = cell.get("source", "")
    return "".join(s) if isinstance(s, list) else s


def _split(src: str) -> list[str]:
    """A cell's source as Jupyter stores it: one string per line, newline kept."""
    parts = src.split("\n")
    lines = [ln + "\n" for ln in parts[:-1]]
    if parts[-1]:
        lines.append(parts[-1])
    return lines


def _section_of(cell: dict) -> int | None:
    """The section this cell opens, if its first lines carry a section header."""
    head = "\n".join(_src(cell).strip().splitlines()[:3])
    m = SECTION_RE.search(head)
    return int(m.group(1)) if m else None


def _first_line(cell: dict) -> str:
    for ln in _src(cell).splitlines():
        if ln.strip():
            return ln.strip()[:88]
    return "(empty)"


def cmd_list(nb: dict) -> None:
    print(f"{len(nb['cells'])} cells\n")
    cur = None
    for i, c in enumerate(nb["cells"]):
        sec = _section_of(c)
        if sec is not None:
            cur = sec
        src = _src(c)
        nlines = src.count("\n") + 1 if src else 0
        tag = f"§{cur}" if cur is not None else ""
        print(f"[{i:2}] {tag:>3} {c['cell_type']:8} {nlines:5}L  {_first_line(c)}")


def cmd_section(nb: dict, n: int) -> None:
    cells = nb["cells"]
    start = next((i for i, c in enumerate(cells) if _section_of(c) == n), None)
    if start is None:
        sys.exit(f"§{n} not found. Run `list` to see the sections.")
    end = len(cells)
    for j in range(start + 1, len(cells)):
        s = _section_of(cells[j])
        if s is not None and s != n:
            end = j
            break
    for j in range(start, end):
        print(f"\n{'=' * 72}\n[cell {j}] {cells[j]['cell_type']}\n{'=' * 72}")
        print(_src(cells[j]))


def cmd_grep(nb: dict, pattern: str) -> None:
    rx = re.compile(pattern, re.IGNORECASE)
    hits, sec = 0, None
    for i, c in enumerate(nb["cells"]):
        s = _section_of(c)
        if s is not None:
            sec = s
        if c["cell_type"] != "code":
            continue
        for lineno, ln in enumerate(_src(c).splitlines(), 1):
            if rx.search(ln):
                tag = f"§{sec}" if sec is not None else ""
                print(f"{tag:>3} cell{i:>2}:{lineno:<5} {ln.strip()[:108]}")
                hits += 1
    if not hits:
        print(f"no matches for /{pattern}/")


def cmd_dump(nb: dict, out_dir: str) -> None:
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    sec = None
    for i, c in enumerate(nb["cells"]):
        s = _section_of(c)
        if s is not None:
            sec = s
        code = c["cell_type"] == "code"
        name = f"cell{i:02d}_{'s' + str(sec) if sec is not None else 'intro'}.{'py' if code else 'md'}"
        (out / name).write_text(_src(c), encoding="utf-8")
        print(f"{name}  {_src(c).count(chr(10)) + 1} lines")


def _strip_magics(src: str) -> str:
    return "\n".join("pass" if ln.lstrip().startswith(("!", "%")) else ln for ln in src.split("\n"))


def cmd_check(path: Path) -> None:
    raw = path.read_text(encoding="utf-8")
    nb = json.loads(raw)
    problems = []
    if _dumps(nb) != raw:
        problems.append("file is not in Jupyter's own serialisation (an edit would rewrite every line)")
    for i, c in enumerate(nb["cells"]):
        if isinstance(c.get("source"), list) and _split(_src(c)) != c["source"]:
            problems.append(f"cell {i}: source lines are not split one per line")
        if c["cell_type"] == "code":
            try:
                ast.parse(_strip_magics(_src(c)))
            except SyntaxError as exc:
                problems.append(f"cell {i}: SyntaxError line {exc.lineno}: {exc.msg}")
            if c.get("outputs"):
                problems.append(f"cell {i}: has saved outputs (the repo keeps the notebook clean)")
    if problems:
        sys.exit("\n".join(problems))
    print(f"{path}: {len(nb['cells'])} cells, round trip exact, every code cell parses")


def cmd_edit(path: Path, edits_file: str) -> None:
    edits = runpy.run_path(edits_file)["EDITS"]
    raw = path.read_text(encoding="utf-8")
    nb = json.loads(raw)
    if _dumps(nb) != raw:
        sys.exit("refusing to edit: the file is not in Jupyter's own serialisation (run `check`)")
    failed = 0
    for n, (ci, old, new) in enumerate(edits):
        cell = nb["cells"][ci]
        if old is None:
            cell["source"] = _split(new)
            continue
        src = _src(cell)
        count = src.count(old)
        if count != 1:
            print(f"edit {n} (cell {ci}): {count} matches for {old[:70]!r}")
            failed += 1
            continue
        cell["source"] = _split(src.replace(old, new))
    if failed:
        sys.exit(f"{failed} edit(s) did not apply; nothing written")
    path.write_text(_dumps(nb), encoding="utf-8")
    print(f"applied {len(edits)} edit(s) to {path}")


def main(argv: list[str]) -> None:
    if not argv or argv[0] in ("-h", "--help"):
        print(__doc__)
        return
    cmd, rest = argv[0], argv[1:]
    takes_arg = {"section": "N", "grep": "PATTERN", "dump": "DIR", "edit": "EDITS.py"}
    if cmd in takes_arg:
        if not rest:
            sys.exit(f"usage: nbtool.py {cmd} {takes_arg[cmd]} [NOTEBOOK]")
        arg, rest = rest[0], rest[1:]
    elif cmd not in ("list", "check"):
        sys.exit(f"unknown command: {cmd}\n{__doc__}")
    path = _find_notebook(rest[0] if rest else None)
    if cmd == "list":
        cmd_list(_load(path))
    elif cmd == "section":
        if not arg.lstrip("§").isdigit():
            sys.exit("usage: nbtool.py section N [NOTEBOOK]")
        cmd_section(_load(path), int(arg.lstrip("§")))
    elif cmd == "grep":
        cmd_grep(_load(path), arg)
    elif cmd == "dump":
        cmd_dump(_load(path), arg)
    elif cmd == "edit":
        cmd_edit(path, arg)
    else:
        cmd_check(path)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except BrokenPipeError:  # `nbtool.py grep X | head`: the reader left, not an error
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        sys.exit(0)
