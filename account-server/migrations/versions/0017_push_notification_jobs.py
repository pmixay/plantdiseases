"""Queue of push wake-ups waiting to be sent.

One row per account and kind, deleted on delivery. It holds no content: the
message only tells the app to fetch its own activity. Retries and their
back-off live in the row, so a restart or an FCM outage loses nothing.

Revision ID: 0017_push_notification_jobs
Revises: 0016_yookassa_orders
Create Date: 2026-12-14
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0017_push_notification_jobs"
down_revision: str | None = "0016_yookassa_orders"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "push_notification_jobs",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("account_id", sa.Uuid(), nullable=False),
        sa.Column("kind", sa.String(length=24), nullable=False),
        sa.Column(
            "state", sa.String(length=16), server_default=sa.text("'pending'"), nullable=False
        ),
        sa.Column("attempt_count", sa.Integer(), server_default=sa.text("0"), nullable=False),
        sa.Column("requested_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("next_attempt_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("last_error_code", sa.String(length=64), nullable=True),
        sa.Column(
            "created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False
        ),
        sa.Column(
            "updated_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False
        ),
        sa.CheckConstraint(
            "kind IN ('forum_activity')", name=op.f("ck_push_notification_jobs_kind_allowed")
        ),
        sa.CheckConstraint(
            "state IN ('pending', 'retry')", name=op.f("ck_push_notification_jobs_state_allowed")
        ),
        sa.CheckConstraint(
            "attempt_count >= 0",
            name=op.f("ck_push_notification_jobs_attempt_count_nonnegative"),
        ),
        sa.ForeignKeyConstraint(
            ["account_id"], ["accounts.id"],
            name=op.f("fk_push_notification_jobs_account_id_accounts"), ondelete="CASCADE",
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_push_notification_jobs")),
        sa.UniqueConstraint(
            "account_id", "kind", name="uq_push_notification_jobs_account_kind"
        ),
    )
    op.create_index(
        op.f("ix_push_notification_jobs_next_attempt_at"),
        "push_notification_jobs",
        ["next_attempt_at"],
    )


def downgrade() -> None:
    op.drop_index(
        op.f("ix_push_notification_jobs_next_attempt_at"),
        table_name="push_notification_jobs",
    )
    op.drop_table("push_notification_jobs")
