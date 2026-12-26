"""Plans an admin grants by hand (Plus or Pro for a set time).

A table of its own, apart from ``subscriptions``: RuStore verification,
callbacks and the reconcile job only ever touch purchase rows, so a staff
grant is never rewritten, downgraded or expired by them.

Revision ID: 0015_plan_grants
Revises: 0014_plus_plan
Create Date: 2026-11-30
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0015_plan_grants"
down_revision: str | None = "0014_plus_plan"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "plan_grants",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("account_id", sa.Uuid(), nullable=False),
        sa.Column("plan", sa.String(length=8), nullable=False),
        sa.Column("granted_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("expires_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("note", sa.String(length=500), nullable=False),
        sa.Column("granted_by_account_id", sa.Uuid(), nullable=True),
        sa.Column("revoked_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("revoked_by_account_id", sa.Uuid(), nullable=True),
        sa.Column("revoke_note", sa.String(length=500), nullable=True),
        sa.CheckConstraint(
            "plan IN ('plus', 'pro')", name=op.f("ck_plan_grants_plan_allowed")
        ),
        sa.CheckConstraint(
            "granted_at < expires_at", name=op.f("ck_plan_grants_expiry_order")
        ),
        sa.CheckConstraint(
            "length(note) BETWEEN 1 AND 500", name=op.f("ck_plan_grants_note_length")
        ),
        sa.CheckConstraint(
            "revoke_note IS NULL OR length(revoke_note) BETWEEN 1 AND 500",
            name=op.f("ck_plan_grants_revoke_note_length"),
        ),
        sa.ForeignKeyConstraint(
            ["account_id"], ["accounts.id"],
            name=op.f("fk_plan_grants_account_id_accounts"), ondelete="CASCADE",
        ),
        sa.ForeignKeyConstraint(
            ["granted_by_account_id"], ["accounts.id"],
            name=op.f("fk_plan_grants_granted_by_account_id_accounts"), ondelete="SET NULL",
        ),
        sa.ForeignKeyConstraint(
            ["revoked_by_account_id"], ["accounts.id"],
            name=op.f("fk_plan_grants_revoked_by_account_id_accounts"), ondelete="SET NULL",
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_plan_grants")),
    )
    op.create_index("ix_plan_grants_account", "plan_grants", ["account_id", "revoked_at"])
    op.create_index("ix_plan_grants_expires_at", "plan_grants", ["expires_at"])


def downgrade() -> None:
    op.drop_index("ix_plan_grants_expires_at", table_name="plan_grants")
    op.drop_index("ix_plan_grants_account", table_name="plan_grants")
    op.drop_table("plan_grants")
