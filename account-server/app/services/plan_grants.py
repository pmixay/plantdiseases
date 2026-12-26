"""Plus and Pro plans an admin grants by hand, owned by the account service.

The staff panel lets an admin give a member Plus or Pro for a number of days
or until a date, change it, or take it back. The app API only forwards the
request with the admin's community actor id; this service checks again that
the actor holds ``admin`` before any change, so the rule holds even if the
app API were wrong.

A grant lives in ``plan_grants``, never in ``subscriptions``. The RuStore
paths (purchase verification, server notifications, the reconcile job) only
read and write purchase rows, so they cannot downgrade, extend or expire a
staff grant. Quotas and the plan the app sees take the stronger of the two:
``EntitlementService`` asks :func:`active_plan_grant` beside the purchases.

Expiry needs no job: a grant counts while ``granted_at <= now < expires_at``
and ``revoked_at`` is unset. Each account has at most one open row; a new
grant closes the old one, so the rows double as the grant history.
"""

from __future__ import annotations

import uuid
from collections.abc import Callable
from datetime import UTC, datetime, timedelta
from typing import TYPE_CHECKING

from sqlalchemy import select
from sqlalchemy.orm import aliased

from app.db.models import Account, CommunityRole, PlanGrant
from app.db.repository import AccountRepository
from app.nicknames import normalize_nickname

if TYPE_CHECKING:
    from app.services.entitlements import EntitlementService

PLAN_RANK = {"free": 0, "plus": 1, "pro": 2}
GRANTABLE_PLANS = ("plus", "pro")
SOURCE_STAFF = "staff_grant"
SOURCE_FREE = "free"
MAX_GRANT_DAYS = 730
NOTE_MAX = 500
HISTORY_LIMIT = 10
_MIN_LEAD = timedelta(minutes=1)
_REPLACED_NOTE = "Replaced by a newer grant"


class PlanGrantError(ValueError):
    """A grant change was refused; ``code`` is a stable error string."""

    def __init__(self, code: str, status_code: int = 422) -> None:
        super().__init__(code)
        self.code = code
        self.status_code = status_code


def _as_utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=UTC)
    return value.astimezone(UTC)


def _iso(value: datetime | None) -> str | None:
    return _as_utc(value).isoformat() if value is not None else None


def _counts(grant: PlanGrant, now: datetime) -> bool:
    return (
        grant.revoked_at is None
        and _as_utc(grant.granted_at) <= now < _as_utc(grant.expires_at)
    )


def stronger_plan(first: str, second: str | None) -> str:
    """The higher of two plan names (``free`` < ``plus`` < ``pro``)."""

    if second is None:
        return first
    return second if PLAN_RANK.get(second, 0) > PLAN_RANK.get(first, 0) else first


def active_plan_grant(session, account_id: uuid.UUID, *, now: datetime) -> PlanGrant | None:
    """The staff grant that counts for ``account_id`` at ``now``, if any."""

    rows = [
        row
        for row in session.scalars(
            select(PlanGrant).where(
                PlanGrant.account_id == account_id, PlanGrant.revoked_at.is_(None)
            )
        )
        if _counts(row, now)
    ]
    if not rows:
        return None
    return max(rows, key=lambda row: (PLAN_RANK[row.plan], _as_utc(row.expires_at)))


def _clean_note(note: str | None) -> str:
    value = " ".join((note or "").split())
    if not value:
        raise PlanGrantError("note_required")
    if len(value) > NOTE_MAX:
        raise PlanGrantError("note_too_long")
    return value


class PlanGrantService:
    def __init__(
        self,
        *,
        repository: AccountRepository,
        entitlements: EntitlementService | None = None,
        clock: Callable[[], datetime] | None = None,
    ) -> None:
        self._repository = repository
        self._entitlements = entitlements
        self._clock = clock or (lambda: datetime.now(UTC))

    def _now(self) -> datetime:
        return _as_utc(self._clock())

    # ── lookups ────────────────────────────────────────────────────────

    @staticmethod
    def _target(
        session, *, actor_id: uuid.UUID | None, nickname: str | None, lock: bool = False
    ) -> Account | None:
        if (actor_id is None) == (not (nickname or "").strip()):
            raise PlanGrantError("invalid_target")
        query = select(Account).where(Account.state == "active")
        if actor_id is not None:
            query = query.where(Account.community_actor_id == actor_id)
        else:
            query = query.where(
                Account.normalized_nickname == normalize_nickname((nickname or "").strip())
            )
        if lock:
            query = query.with_for_update()
        return session.scalar(query)

    @staticmethod
    def _require_admin(session, actor_id: uuid.UUID) -> Account:
        account = session.scalar(
            select(Account).where(
                Account.community_actor_id == actor_id, Account.state == "active"
            )
        )
        if account is None or session.scalar(
            select(CommunityRole.id).where(
                CommunityRole.account_id == account.id,
                CommunityRole.role == "admin",
                CommunityRole.revoked_at.is_(None),
            )
        ) is None:
            raise PlanGrantError("admin_required", 403)
        return account

    @staticmethod
    def _actor_of(session, account_id: uuid.UUID | None) -> tuple[str | None, str | None]:
        if account_id is None:
            return None, None
        account = session.get(Account, account_id)
        if account is None:
            return None, None
        return str(account.community_actor_id), account.nickname

    def _grant_payload(self, session, grant: PlanGrant, now: datetime) -> dict:
        by_actor, by_nickname = self._actor_of(session, grant.granted_by_account_id)
        revoked_actor, revoked_nickname = self._actor_of(session, grant.revoked_by_account_id)
        return {
            "plan": grant.plan,
            "granted_at": _iso(grant.granted_at),
            "expires_at": _iso(grant.expires_at),
            "note": grant.note,
            "granted_by_actor_id": by_actor,
            "granted_by_nickname": by_nickname,
            "revoked_at": _iso(grant.revoked_at),
            "revoked_by_actor_id": revoked_actor,
            "revoked_by_nickname": revoked_nickname,
            "revoke_note": grant.revoke_note,
            "active": _counts(grant, now),
        }

    def active_grants(self) -> list[dict]:
        """Every staff grant that counts right now, soonest expiry first."""

        now = self._now()
        granter = aliased(Account)
        with self._repository.transaction() as session:
            rows = session.execute(
                select(PlanGrant, Account, granter)
                .join(Account, Account.id == PlanGrant.account_id)
                .outerjoin(granter, granter.id == PlanGrant.granted_by_account_id)
                .where(PlanGrant.revoked_at.is_(None), Account.state == "active")
            ).all()
            items = [
                {
                    "actor_id": str(account.community_actor_id),
                    "nickname": account.nickname,
                    "plan": grant.plan,
                    "granted_at": _iso(grant.granted_at),
                    "expires_at": _iso(grant.expires_at),
                    "note": grant.note,
                    "granted_by_actor_id": (
                        str(by.community_actor_id) if by is not None else None
                    ),
                    "granted_by_nickname": by.nickname if by is not None else None,
                }
                for grant, account, by in rows
                if _counts(grant, now)
            ]
        items.sort(key=lambda item: (item["expires_at"], item["nickname"]))
        return items

    def lookup(self, *, actor_id: uuid.UUID | None = None, nickname: str | None = None) -> dict:
        """One member's plan right now, where it comes from, and recent grants."""

        now = self._now()
        with self._repository.transaction() as session:
            account = self._target(session, actor_id=actor_id, nickname=nickname)
            if account is None:
                raise PlanGrantError("account_not_found", 404)
            grant = active_plan_grant(session, account.id, now=now)
            history = [
                self._grant_payload(session, row, now)
                for row in session.scalars(
                    select(PlanGrant)
                    .where(PlanGrant.account_id == account.id)
                    .order_by(PlanGrant.granted_at.desc(), PlanGrant.id)
                    .limit(HISTORY_LIMIT)
                )
            ]
            current = self._grant_payload(session, grant, now) if grant is not None else None
            account_id = account.id
            identity = {"actor_id": str(account.community_actor_id), "nickname": account.nickname}
        if self._entitlements is not None:
            paid = self._entitlements.paid_access(account_id)
            paid_plan, paid_status, paid_until = paid.plan, paid.status, paid.valid_until
            paid_source = paid.source
        else:
            paid_plan, paid_status, paid_until = "free", "none", None
            paid_source = SOURCE_FREE
        plan = stronger_plan(paid_plan, grant.plan if grant is not None else None)
        if grant is not None and PLAN_RANK[grant.plan] > PLAN_RANK[paid_plan]:
            source, valid_until = SOURCE_STAFF, _iso(grant.expires_at)
        elif paid_plan != "free":
            source, valid_until = paid_source, _iso(paid_until)
        else:
            source, valid_until = SOURCE_FREE, None
        return {
            **identity,
            "plan": plan,
            "source": source,
            "valid_until": valid_until,
            "purchase": {
                "plan": paid_plan,
                "status": paid_status,
                "valid_until": _iso(paid_until),
            },
            "grant": current,
            "history": history,
        }

    # ── changes ────────────────────────────────────────────────────────

    def _expiry(self, now: datetime, days: int | None, expires_at: datetime | None) -> datetime:
        if (days is None) == (expires_at is None):
            raise PlanGrantError("invalid_expiry")
        if days is not None:
            if not 1 <= int(days) <= MAX_GRANT_DAYS:
                raise PlanGrantError("invalid_expiry")
            return now + timedelta(days=int(days))
        assert expires_at is not None
        if expires_at.tzinfo is None:
            raise PlanGrantError("invalid_expiry")
        until = _as_utc(expires_at)
        if not now + _MIN_LEAD <= until <= now + timedelta(days=MAX_GRANT_DAYS):
            raise PlanGrantError("invalid_expiry")
        return until

    def grant(
        self,
        *,
        plan: str,
        note: str,
        granted_by_actor_id: uuid.UUID,
        actor_id: uuid.UUID | None = None,
        nickname: str | None = None,
        days: int | None = None,
        expires_at: datetime | None = None,
    ) -> dict:
        """An admin sets a member's staff plan; replaces any open grant.

        Giving the same member a new plan or a new end date is the way to
        change or extend a grant: the old row is closed in the same
        transaction, so exactly one grant counts afterwards.
        """

        if plan not in GRANTABLE_PLANS:
            raise PlanGrantError("invalid_plan")
        clean_note = _clean_note(note)
        now = self._now()
        until = self._expiry(now, days, expires_at)
        with self._repository.transaction() as session:
            granter = self._require_admin(session, granted_by_actor_id)
            target = self._target(session, actor_id=actor_id, nickname=nickname, lock=True)
            if target is None:
                raise PlanGrantError("account_not_found", 404)
            replaced = False
            for row in session.scalars(
                select(PlanGrant).where(
                    PlanGrant.account_id == target.id, PlanGrant.revoked_at.is_(None)
                )
            ):
                replaced = replaced or _counts(row, now)
                row.revoked_at = now
                row.revoked_by_account_id = granter.id
                row.revoke_note = _REPLACED_NOTE
            grant = PlanGrant(
                account_id=target.id,
                plan=plan,
                granted_at=now,
                expires_at=until,
                note=clean_note,
                granted_by_account_id=granter.id,
            )
            session.add(grant)
            session.flush()
            return {
                "actor_id": str(target.community_actor_id),
                "nickname": target.nickname,
                "replaced": replaced,
                **self._grant_payload(session, grant, now),
            }

    def revoke(
        self,
        *,
        note: str,
        revoked_by_actor_id: uuid.UUID,
        actor_id: uuid.UUID | None = None,
        nickname: str | None = None,
    ) -> dict:
        """An admin ends a member's staff grant now. Idempotent."""

        clean_note = _clean_note(note)
        now = self._now()
        with self._repository.transaction() as session:
            revoker = self._require_admin(session, revoked_by_actor_id)
            target = self._target(session, actor_id=actor_id, nickname=nickname, lock=True)
            if target is None:
                raise PlanGrantError("account_not_found", 404)
            revoked = False
            plan = None
            for row in session.scalars(
                select(PlanGrant).where(
                    PlanGrant.account_id == target.id, PlanGrant.revoked_at.is_(None)
                )
            ):
                if _counts(row, now):
                    revoked = True
                    plan = row.plan
                row.revoked_at = now
                row.revoked_by_account_id = revoker.id
                row.revoke_note = clean_note
            return {
                "actor_id": str(target.community_actor_id),
                "nickname": target.nickname,
                "revoked": revoked,
                "plan": plan,
            }


__all__ = [
    "GRANTABLE_PLANS",
    "MAX_GRANT_DAYS",
    "PLAN_RANK",
    "PlanGrantError",
    "PlanGrantService",
    "active_plan_grant",
    "stronger_plan",
]
