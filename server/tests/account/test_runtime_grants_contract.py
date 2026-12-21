"""deploy/converge-runtime-grants.py must follow the account schema.

The migrate service runs that script right after Alembic and refuses to start the
account API unless the database is exactly at its reviewed SCHEMA_HEAD and holds
exactly its table list. A new migration that does not update both stops production
at the next deploy (2026-12-21: 0018 shipped with SCHEMA_HEAD still at 0017).
"""

from __future__ import annotations

import ast
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
SCRIPT = REPO / "deploy" / "converge-runtime-grants.py"
VERSIONS = REPO / "account-server" / "migrations" / "versions"


def _script_constants() -> dict[str, object]:
    tree = ast.parse(SCRIPT.read_text(encoding="utf-8"))
    found: dict[str, object] = {}
    for node in tree.body:
        if isinstance(node, ast.Assign) and len(node.targets) == 1:
            target = node.targets[0]
            if isinstance(target, ast.Name) and target.id in {"SCHEMA_HEAD", "APPLICATION_TABLES"}:
                found[target.id] = ast.literal_eval(node.value)
    return found


def _migration_graph() -> dict[str, str | None]:
    graph: dict[str, str | None] = {}
    for path in sorted(VERSIONS.glob("*.py")):
        values: dict[str, object] = {}
        for node in ast.parse(path.read_text(encoding="utf-8")).body:
            if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
                if node.target.id in {"revision", "down_revision"} and node.value is not None:
                    values[node.target.id] = ast.literal_eval(node.value)
            elif isinstance(node, ast.Assign) and len(node.targets) == 1:
                target = node.targets[0]
                if isinstance(target, ast.Name) and target.id in {"revision", "down_revision"}:
                    values[target.id] = ast.literal_eval(node.value)
        if "revision" in values:
            down = values.get("down_revision")
            assert down is None or isinstance(down, str), f"{path.name}: merge migrations need review here"
            graph[str(values["revision"])] = down
    return graph


def test_schema_head_is_the_single_alembic_head() -> None:
    graph = _migration_graph()
    parents = {down for down in graph.values() if down is not None}
    heads = sorted(set(graph) - parents)
    assert len(heads) == 1, f"several Alembic heads: {heads}"
    assert _script_constants()["SCHEMA_HEAD"] == heads[0], (
        "a new account migration must update SCHEMA_HEAD (and APPLICATION_TABLES if it "
        "adds or drops a table) in deploy/converge-runtime-grants.py, or the migrate "
        "service refuses to start the account API"
    )


def test_application_tables_match_the_account_models() -> None:
    from app.db.models import Base

    tables = _script_constants()["APPLICATION_TABLES"]
    assert isinstance(tables, tuple)
    assert len(tables) == len(set(tables))
    assert set(tables) == set(Base.metadata.tables)
