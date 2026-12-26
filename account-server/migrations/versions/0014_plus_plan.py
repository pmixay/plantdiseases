"""Allow the Plus plan in feature usage receipts.

Subscriptions gain a middle tier between Free and Pro. Quota receipts record
the plan they were decided under, so the plan check admits 'plus', and a
zero Plus limit (frontier analysis) may answer pro_required like Free does.

Revision ID: 0014_plus_plan
Revises: 0013_email_send_events
Create Date: 2026-11-29
"""

from collections.abc import Sequence

from alembic import op

revision: str = "0014_plus_plan"
down_revision: str | None = "0013_email_send_events"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_TABLE = "feature_usage_receipts"


def _decision(pro_required_plans: str) -> str:
    return (
        "(allowed AND reason IS NULL AND daily_limit > 0 AND "
        "remaining < daily_limit) OR "
        "(NOT allowed AND remaining = 0 AND "
        f"((reason = 'pro_required' AND {pro_required_plans} AND daily_limit = 0) OR "
        "(reason = 'quota_exhausted' AND daily_limit > 0)))"
    )


def _replace(plan_check: str, decision_check: str) -> None:
    op.drop_constraint(op.f("ck_feature_usage_receipts_plan_allowed"), _TABLE, type_="check")
    op.create_check_constraint(
        op.f("ck_feature_usage_receipts_plan_allowed"), _TABLE, plan_check
    )
    op.drop_constraint(
        op.f("ck_feature_usage_receipts_decision_consistent"), _TABLE, type_="check"
    )
    op.create_check_constraint(
        op.f("ck_feature_usage_receipts_decision_consistent"), _TABLE, decision_check
    )


def upgrade() -> None:
    _replace(
        "plan IN ('free', 'plus', 'pro')",
        _decision("plan IN ('free', 'plus')"),
    )


def downgrade() -> None:
    # Plus receipts cannot satisfy the old checks; they are short-lived usage
    # records (pruned after eight days), so a downgrade drops them first.
    op.execute(f"DELETE FROM {_TABLE} WHERE plan = 'plus'")
    _replace("plan IN ('free', 'pro')", _decision("plan = 'free'"))
