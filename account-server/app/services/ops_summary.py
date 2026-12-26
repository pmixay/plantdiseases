"""Read-only, aggregate operations figures for the staff admin panel.

Everything here is a count or a configured limit (active accounts, signups
and deletions per day included: counts only). No account, actor,
purchase, order, customer or request identifier, no email and no free text
leaves this module, and nothing is reserved, consumed or written: every query
is a plain ``SELECT`` inside a transaction that changes no row.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Callable
from datetime import UTC, date, datetime, timedelta

from sqlalchemy import distinct, func, select
from sqlalchemy.exc import SQLAlchemyError

from app.db.models import (
    Account,
    AccountDeletionJob,
    FeatureUsage,
    FeatureUsageReceipt,
    PushDevice,
    PushNotificationJob,
    Session,
    Subscription,
    VendorBudgetAuthority,
    VendorBudgetDaily,
)
from app.db.repository import AccountRepository
from app.services.entitlements import FEATURE_ORDER, QuotaPolicy
from app.services.vendor_budgets import PlantNetBudgetPolicy

HISTORY_DAYS = 30
ACTIVE_WINDOWS_DAYS = (("d1", 1), ("d7", 7), ("d30", 30))
_PLANTNET_PROVIDER = "plantnet"


class OpsSummaryUnavailable(RuntimeError):
    """The account database could not be read."""


def _as_utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=UTC)
    return value.astimezone(UTC)


def _days(today: date) -> list[date]:
    return [today - timedelta(days=offset) for offset in range(HISTORY_DAYS - 1, -1, -1)]


class OpsSummaryService:
    def __init__(
        self,
        *,
        repository: AccountRepository,
        quota_policy: QuotaPolicy,
        plantnet_policy: PlantNetBudgetPolicy | None,
        billing_enabled: bool,
        clock: Callable[[], datetime] | None = None,
        push_state: str = "disabled",
    ):
        self.push_state = push_state
        self.repository = repository
        self.quota_policy = quota_policy
        self.plantnet_policy = plantnet_policy
        self.billing_enabled = bool(billing_enabled)
        self.clock = clock or (lambda: datetime.now(UTC))

    def summary(self) -> dict:
        now = self.clock().astimezone(UTC)
        today = now.date()
        try:
            with self.repository.transaction() as session:
                subscriptions = self._subscriptions(session, now=now, today=today)
                budget = self._plantnet_budget(session, today=today)
                usage = self._feature_usage_today(session, today=today)
                active_accounts = self._active_accounts(session, now=now)
                signups = self._per_day(session, Account.created_at, today=today)
                deletions = self._per_day(
                    session, AccountDeletionJob.created_at, today=today
                )
                push = self._push(session, now=now)
        except SQLAlchemyError:
            raise OpsSummaryUnavailable from None
        return {
            "generated_at": int(now.timestamp()),
            "subscriptions": subscriptions,
            "plantnet_budget": budget,
            "feature_limits": self._feature_limits(),
            "feature_usage_today": usage,
            "active_accounts": active_accounts,
            "signups_by_day": signups,
            "deletions_by_day": deletions,
            "push": push,
        }

    def _push(self, session, *, now: datetime) -> dict:
        """How push delivery is doing: counts and fixed error names only.

        ``queued`` is every wake-up waiting to be sent, ``retrying`` those that
        already failed at least once, with the reason they are waiting.
        """
        devices = int(
            session.scalar(
                select(func.count(PushDevice.id)).where(PushDevice.disabled_at.is_(None))
            )
            or 0
        )
        queued = 0
        oldest: datetime | None = None
        errors: Counter[str] = Counter()
        for state, requested_at, error_code in session.execute(
            select(
                PushNotificationJob.state,
                PushNotificationJob.requested_at,
                PushNotificationJob.last_error_code,
            )
        ):
            queued += 1
            requested = _as_utc(requested_at)
            if oldest is None or requested < oldest:
                oldest = requested
            if state == "retry":
                errors[error_code or "unknown"] += 1
        return {
            "state": self.push_state,
            "devices": devices,
            "queued": queued,
            "retrying": sum(errors.values()),
            "oldest_queued_seconds": (
                max(0, int((now - oldest).total_seconds())) if oldest is not None else None
            ),
            "errors": [
                {"code": code, "n": count} for code, count in sorted(errors.items())
            ],
        }

    def _active_accounts(self, session, *, now: datetime) -> dict:
        """Accounts with a session used in the last 1, 7 and 30 days.

        ``sessions.last_used_at`` decides, revoked or not: signing out later
        does not undo the activity. A count of distinct accounts only; no
        account or session id leaves.
        """
        return {
            name: int(
                session.scalar(
                    select(func.count(distinct(Session.account_id))).where(
                        Session.last_used_at >= now - timedelta(days=days),
                    )
                )
                or 0
            )
            for name, days in ACTIVE_WINDOWS_DAYS
        }

    def _per_day(self, session, column, *, today: date) -> list[dict]:
        """Rows per UTC day of ``column`` over the history window, zero-filled."""
        first_day = today - timedelta(days=HISTORY_DAYS - 1)
        start = datetime.combine(first_day, datetime.min.time(), tzinfo=UTC)
        counted: Counter[date] = Counter()
        for (value,) in session.execute(select(column).where(column >= start)):
            if value is not None:
                day = _as_utc(value).date()
                if first_day <= day <= today:
                    counted[day] += 1
        return [{"day": day.isoformat(), "n": counted.get(day, 0)} for day in _days(today)]

    def _subscriptions(self, session, *, now: datetime, today: date) -> dict:
        by_state: Counter[str] = Counter()
        by_plan: Counter[str] = Counter()
        new_by_day: Counter[date] = Counter()
        first_day = today - timedelta(days=HISTORY_DAYS - 1)
        rows = session.execute(
            select(
                Subscription.status,
                Subscription.expires_at,
                Subscription.product_id,
                Subscription.created_at,
            )
        )
        total = 0
        for status, expires_at, product_id, created_at in rows:
            total += 1
            # The stored status is the last provider answer; a lapsed row is
            # expired whatever it said.
            state = "expired" if _as_utc(expires_at) <= now else str(status)
            by_state[state] += 1
            by_plan[str(product_id)] += 1
            if created_at is not None:
                created_day = _as_utc(created_at).date()
                if first_day <= created_day <= today:
                    new_by_day[created_day] += 1
        return {
            "billing_enabled": self.billing_enabled,
            "total": total,
            "by_state": [
                {"state": state, "n": n} for state, n in sorted(by_state.items())
            ],
            "by_plan": [{"plan": plan, "n": n} for plan, n in sorted(by_plan.items())],
            "new_by_day": [
                {"day": day.isoformat(), "n": new_by_day.get(day, 0)}
                for day in _days(today)
            ],
        }

    def _plantnet_budget(self, session, *, today: date) -> dict:
        policy = self.plantnet_policy
        ledger: dict[date, tuple[int, int]] = {}
        authority_id = session.scalar(
            select(VendorBudgetAuthority.id).where(
                VendorBudgetAuthority.provider == _PLANTNET_PROVIDER
            )
        )
        if authority_id is not None:
            first_day = today - timedelta(days=HISTORY_DAYS - 1)
            for usage_date, attempts, cost in session.execute(
                select(
                    VendorBudgetDaily.usage_date,
                    VendorBudgetDaily.attempts_used,
                    VendorBudgetDaily.cost_exposure_micros,
                ).where(
                    VendorBudgetDaily.authority_id == authority_id,
                    VendorBudgetDaily.usage_date >= first_day,
                    VendorBudgetDaily.usage_date <= today,
                )
            ):
                ledger[usage_date] = (int(attempts), int(cost))
        attempts_today, cost_today = ledger.get(today, (0, 0))
        return {
            "usage_date": today.isoformat(),
            "attempts_used": attempts_today,
            "attempt_limit": policy.daily_attempt_limit if policy is not None else None,
            "cost_exposure_micros": cost_today,
            "cost_limit_micros": (
                policy.daily_cost_limit_micros if policy is not None else None
            ),
            "configured": policy is not None,
            "history": [
                {
                    "day": day.isoformat(),
                    "attempts_used": ledger.get(day, (0, 0))[0],
                    "cost_exposure_micros": ledger.get(day, (0, 0))[1],
                }
                for day in _days(today)
            ],
        }

    def _feature_limits(self) -> list[dict]:
        return [
            {"feature": feature, "plan": plan, "daily_limit": limits[feature]}
            for plan, limits in (
                ("free", self.quota_policy.free),
                ("pro", self.quota_policy.pro),
            )
            for feature in FEATURE_ORDER
        ]

    def _feature_usage_today(self, session, *, today: date) -> list[dict]:
        used: dict[str, tuple[int, int]] = {}
        for feature, total, accounts in session.execute(
            select(
                FeatureUsage.feature,
                func.coalesce(func.sum(FeatureUsage.used), 0),
                func.count(distinct(FeatureUsage.account_id)),
            )
            .where(FeatureUsage.usage_date == today, FeatureUsage.used > 0)
            .group_by(FeatureUsage.feature)
        ):
            used[str(feature)] = (int(total), int(accounts))
        denied = {
            str(feature): int(n)
            for feature, n in session.execute(
                select(FeatureUsageReceipt.feature, func.count())
                .where(
                    FeatureUsageReceipt.usage_date == today,
                    FeatureUsageReceipt.allowed.is_(False),
                )
                .group_by(FeatureUsageReceipt.feature)
            )
        }
        return [
            {
                "feature": feature,
                "used": used.get(feature, (0, 0))[0],
                "accounts": used.get(feature, (0, 0))[1],
                "denied": denied.get(feature, 0),
            }
            for feature in FEATURE_ORDER
        ]


__all__ = ["HISTORY_DAYS", "OpsSummaryService", "OpsSummaryUnavailable"]
