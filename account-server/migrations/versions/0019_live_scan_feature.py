"""Allow the live_scan feature in usage counters and receipts.

A live scan is metered per plant covered, as its own feature, so the two
feature checks admit it.

Revision ID: 0019_live_scan_feature
Revises: 0018_reset_code_tokens
Create Date: 2026-12-21
"""

from collections.abc import Sequence

from alembic import op

revision: str = "0019_live_scan_feature"
down_revision: str | None = "0018_reset_code_tokens"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_TABLES = ("feature_usage", "feature_usage_receipts")
_BEFORE = (
    "feature IN ('gamma_analysis', 'frontier_analysis', "
    "'plant_identification', 'ai_doctor', 'care_plan')"
)
_AFTER = (
    "feature IN ('gamma_analysis', 'frontier_analysis', "
    "'plant_identification', 'ai_doctor', 'care_plan', 'live_scan')"
)


def _replace(check: str) -> None:
    for table in _TABLES:
        name = op.f(f"ck_{table}_feature_allowed")
        op.drop_constraint(name, table, type_="check")
        op.create_check_constraint(name, table, check)


def upgrade() -> None:
    _replace(_AFTER)


def downgrade() -> None:
    # Live-scan rows cannot satisfy the old checks; they are short-lived usage
    # records (pruned after eight days), so a downgrade drops them first.
    for table in _TABLES:
        op.execute(f"DELETE FROM {table} WHERE feature = 'live_scan'")
    _replace(_BEFORE)
