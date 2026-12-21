"""Password-reset codes bound to the token their request returned.

A reset code used to die after five wrong guesses from anyone, so whoever knew
an address could void each code as it was mailed. A build that asks for a token
gets one with its code; only a confirm presenting that token can guess the code,
and another request no longer retires it. Codes of older builds keep the column
empty and the old rules.

Revision ID: 0018_reset_code_tokens
Revises: 0017_push_notification_jobs
Create Date: 2026-12-21
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0018_reset_code_tokens"
down_revision: str | None = "0017_push_notification_jobs"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.add_column(
        "email_codes", sa.Column("request_token_hash", sa.LargeBinary(length=32), nullable=True)
    )
    op.create_check_constraint(
        op.f("ck_email_codes_request_token_hash_sha256"),
        "email_codes",
        "request_token_hash IS NULL OR length(request_token_hash) = 32",
    )
    op.create_index(
        op.f("ix_email_codes_request_token_hash"), "email_codes", ["request_token_hash"]
    )


def downgrade() -> None:
    op.drop_index(op.f("ix_email_codes_request_token_hash"), table_name="email_codes")
    op.drop_constraint(
        op.f("ck_email_codes_request_token_hash_sha256"), "email_codes", type_="check"
    )
    op.drop_column("email_codes", "request_token_hash")
