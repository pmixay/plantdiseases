"""Persistent database-backed email code sending limit events.

Stores only keyed HMAC-SHA256 fingerprints of client IPs and canonicalized
email addresses together with request timestamps so limits survive restarts
without retaining raw addresses or IPs. Rows older than 24 hours are deleted
automatically.

Revision ID: 0013_email_send_events
Revises: 0012_email_verification
Create Date: 2026-11-28
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0013_email_send_events"
down_revision: str | None = "0012_email_verification"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "email_send_events",
        sa.Column("id", sa.Uuid(), nullable=False),
        sa.Column("ip_fingerprint", sa.LargeBinary(length=32), nullable=False),
        sa.Column("address_fingerprint", sa.LargeBinary(length=32), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "length(ip_fingerprint) = 32",
            name=op.f("ck_email_send_events_ip_fingerprint_sha256"),
        ),
        sa.CheckConstraint(
            "length(address_fingerprint) = 32",
            name=op.f("ck_email_send_events_address_fingerprint_sha256"),
        ),
        sa.PrimaryKeyConstraint("id", name=op.f("pk_email_send_events")),
    )
    op.create_index(
        op.f("ix_email_send_events_created_at"),
        "email_send_events",
        ["created_at"],
    )
    op.create_index(
        "ix_email_send_events_ip_created",
        "email_send_events",
        ["ip_fingerprint", "created_at"],
    )
    op.create_index(
        "ix_email_send_events_address_created",
        "email_send_events",
        ["address_fingerprint", "created_at"],
    )


def downgrade() -> None:
    op.drop_table("email_send_events")
