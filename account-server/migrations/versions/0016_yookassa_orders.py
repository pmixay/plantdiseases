"""Add a separate sandbox payment ledger without touching RuStore records."""

import sqlalchemy as sa
from alembic import op

revision = "0016_yookassa_orders"
down_revision = "0015_plan_grants"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "yookassa_orders",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("account_id", sa.Uuid(), nullable=False),
        sa.Column("request_id", sa.Uuid(), nullable=False),
        sa.Column("provider", sa.String(16), nullable=False),
        sa.Column("provider_payment_id", sa.Uuid()),
        sa.Column("sandbox", sa.Boolean(), nullable=False),
        sa.Column("plan", sa.String(8), nullable=False),
        sa.Column("period", sa.String(8), nullable=False),
        sa.Column("amount_minor", sa.Integer(), nullable=False),
        sa.Column("currency", sa.String(3), nullable=False),
        sa.Column("status", sa.String(24), nullable=False),
        sa.Column("refunded_minor", sa.Integer(), nullable=False),
        sa.Column("access_until", sa.DateTime(timezone=True)),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False, server_default=sa.func.now()),
        sa.ForeignKeyConstraint(
            ["account_id"], ["accounts.id"], ondelete="CASCADE", name="fk_yookassa_orders_account_id_accounts"
        ),
        sa.UniqueConstraint("account_id", "request_id", name="uq_yookassa_orders_account_request"),
        sa.UniqueConstraint("provider", "provider_payment_id", name="uq_yookassa_orders_payment"),
        sa.CheckConstraint("provider = 'yookassa' AND sandbox", name=op.f("ck_yookassa_orders_sandbox_only")),
        sa.CheckConstraint(
            "plan IN ('plus', 'pro') AND period IN ('month', 'year')",
            name=op.f("ck_yookassa_orders_offer_allowed"),
        ),
        sa.CheckConstraint(
            "currency = 'RUB' AND amount_minor > 0", name=op.f("ck_yookassa_orders_amount_valid")
        ),
        sa.CheckConstraint(
            "refunded_minor BETWEEN 0 AND amount_minor", name=op.f("ck_yookassa_orders_refund_range")
        ),
        sa.CheckConstraint(
            "status IN ('pending', 'waiting_for_capture', 'succeeded', 'canceled')",
            name=op.f("ck_yookassa_orders_status_allowed"),
        ),
    )
    op.create_index(
        "ix_yookassa_orders_owner_status", "yookassa_orders", ["account_id", "status", "access_until"]
    )
    op.create_table(
        "yookassa_refunds",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("order_id", sa.Uuid(), nullable=False),
        sa.Column("amount_minor", sa.Integer(), nullable=False),
        sa.Column("recorded_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(
            ["order_id"],
            ["yookassa_orders.id"],
            ondelete="CASCADE",
            name="fk_yookassa_refunds_order_id_yookassa_orders",
        ),
        sa.CheckConstraint("amount_minor > 0", name=op.f("ck_yookassa_refunds_amount_positive")),
    )
    op.create_index("ix_yookassa_refunds_order_id", "yookassa_refunds", ["order_id"])


def downgrade() -> None:
    op.drop_table("yookassa_refunds")
    op.drop_table("yookassa_orders")
