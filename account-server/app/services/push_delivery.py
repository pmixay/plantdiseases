"""Durable delivery of push wake-ups to an account's registered devices.

The app API reports "this community actor has new activity"; this service turns
that into one queued job per account and sends it through the configured
sender. A message is only a signal: the app answers it by fetching its own
activity with its own session, so no post, answer or nickname is stored here or
handed to the push provider. The one identifier in the payload is the random
community actor id, which lets the app drop a message meant for an account that
is no longer signed in on that device.

Delivery rules:

* One job per account and kind. Events that arrive while a job is queued fold
  into it, so a burst is one message.
* A job is claimed by moving its ``next_attempt_at`` forward (a lease), sent
  with no transaction open, then deleted, or kept for a retry with back-off.
  No row lock is held across a network call.
* A device FCM reports as unregistered is disabled; the app registers again
  the next time it starts. Nothing else disables a device.
* A job older than a day is dropped: the app never alerts on older activity,
  and its periodic check has picked the events up by then.
"""

from __future__ import annotations

import logging
import uuid
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta

from sqlalchemy import exists, select, update
from sqlalchemy.exc import IntegrityError

from app.db.models import Account, PushDevice, PushNotificationJob
from app.db.repository import AccountRepository
from app.push_sender import PushOutcome, PushResult, PushSender
from app.security.push_crypto import PushTokenProtector

logger = logging.getLogger("plantdiseases.account.push")

KIND_FORUM_ACTIVITY = "forum_activity"
KINDS = frozenset({KIND_FORUM_ACTIVITY})
MAX_ACTORS_PER_REQUEST = 16
# How long a claimed job stays out of the queue. Longer than the worst case of
# one send per device at the sender's timeout, so two workers never overlap.
LEASE = timedelta(seconds=120)
MAX_JOB_AGE = timedelta(hours=24)
MESSAGE_TTL_SECONDS = 24 * 60 * 60
_FIRST_RETRY_SECONDS = 30
_MAX_RETRY_SECONDS = 3600
_MAX_ROUNDS = 3
# Failures of the sender itself, not of one device: the rest of a batch would
# fail the same way, so it is put back without calling the provider again.
_SENDER_WIDE_ERRORS = frozenset(
    {
        "fcm_auth_failed",
        "fcm_unauthenticated",
        "fcm_permission_denied",
        "fcm_unreachable",
        "fcm_unavailable",
        "fcm_quota_exceeded",
    }
)


def _utc_now() -> datetime:
    return datetime.now(UTC)


def _as_utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=UTC)
    return value.astimezone(UTC)


def retry_delay_seconds(attempt: int, retry_after: int | None = None) -> int:
    """Back-off before attempt ``attempt + 1``: 30 s doubling to an hour, never
    shorter than what the provider asked for."""
    delay = min(_MAX_RETRY_SECONDS, _FIRST_RETRY_SECONDS * (2 ** min(max(attempt, 1) - 1, 10)))
    return min(_MAX_RETRY_SECONDS, max(delay, retry_after or 0))


@dataclass(frozen=True, slots=True)
class _Device:
    id: uuid.UUID
    ciphertext: bytes
    fingerprint: bytes


@dataclass(frozen=True, slots=True)
class _Claim:
    job_id: uuid.UUID
    kind: str
    requested_at: datetime
    attempt: int
    actor_id: uuid.UUID
    devices: tuple[_Device, ...]


class PushDeliveryService:
    def __init__(
        self,
        *,
        repository: AccountRepository,
        protector: PushTokenProtector,
        sender: PushSender,
        clock: Callable[[], datetime] = _utc_now,
    ) -> None:
        self.repository = repository
        self.protector = protector
        self.sender = sender
        self.clock = clock

    # ── queueing ────────────────────────────────────────────────────────

    def request(self, *, community_actor_ids: Sequence[uuid.UUID], kind: str) -> int:
        """Queue a wake-up for every named actor that has a device to wake.

        Returns how many accounts now have a queued job. Unknown actors and
        accounts without a registered device are skipped silently.
        """
        if kind not in KINDS:
            raise ValueError("unsupported push kind")
        actor_ids = list(dict.fromkeys(community_actor_ids))[:MAX_ACTORS_PER_REQUEST]
        if not actor_ids:
            return 0
        now = self.clock()
        with self.repository.transaction() as transaction:
            account_ids = list(
                transaction.scalars(
                    select(Account.id).where(
                        Account.community_actor_id.in_(actor_ids),
                        Account.state == "active",
                        exists().where(
                            PushDevice.account_id == Account.id,
                            PushDevice.disabled_at.is_(None),
                        ),
                    )
                )
            )
        queued = 0
        for account_id in account_ids:
            try:
                with self.repository.transaction() as transaction:
                    if not self._touch(transaction, account_id, kind, now):
                        transaction.add(
                            PushNotificationJob(
                                account_id=account_id,
                                kind=kind,
                                state="pending",
                                attempt_count=0,
                                requested_at=now,
                                next_attempt_at=now,
                                created_at=now,
                                updated_at=now,
                            )
                        )
                queued += 1
            except IntegrityError:
                # Another request queued the same job first, or the account was
                # erased in between. Fold into the winner if it is still there.
                with self.repository.transaction() as transaction:
                    if self._touch(transaction, account_id, kind, now):
                        queued += 1
        return queued

    @staticmethod
    def _touch(transaction, account_id: uuid.UUID, kind: str, now: datetime) -> bool:
        """Fold a new event into the account's queued job, if there is one."""
        job = transaction.scalar(
            select(PushNotificationJob)
            .where(
                PushNotificationJob.account_id == account_id,
                PushNotificationJob.kind == kind,
            )
            .with_for_update()
        )
        if job is None:
            return False
        # Always moves forward, so a worker that is sending this job right now
        # sees that it stands for a newer event and sends once more.
        job.requested_at = max(now, _as_utc(job.requested_at) + timedelta(microseconds=1))
        job.updated_at = now
        return True

    # ── delivery ────────────────────────────────────────────────────────

    def process(self, *, limit: int = 50) -> dict[str, int]:
        """Send every due job. Safe to call from several workers at once."""
        totals = {"sent": 0, "retried": 0, "dropped": 0, "devices_disabled": 0}
        for _ in range(_MAX_ROUNDS):
            claims = self._claim(limit, totals)
            if not claims:
                break
            requeued = self._deliver(claims, totals)
            if not requeued:
                break
        if any(totals.values()):
            logger.info(
                "Push delivery: %d sent, %d retried, %d dropped, %d devices disabled",
                totals["sent"],
                totals["retried"],
                totals["dropped"],
                totals["devices_disabled"],
            )
        return totals

    def _claim(self, limit: int, totals: dict[str, int]) -> list[_Claim]:
        now = self.clock()
        bounded_limit = max(1, min(int(limit), 200))
        claims: list[_Claim] = []
        with self.repository.transaction() as transaction:
            jobs = transaction.scalars(
                select(PushNotificationJob)
                .where(PushNotificationJob.next_attempt_at <= now)
                .order_by(PushNotificationJob.next_attempt_at, PushNotificationJob.created_at)
                .limit(bounded_limit)
                .with_for_update(skip_locked=True)
            ).all()
            for job in jobs:
                requested_at = _as_utc(job.requested_at)
                if now - requested_at > MAX_JOB_AGE:
                    transaction.delete(job)
                    totals["dropped"] += 1
                    continue
                actor_id = transaction.scalar(
                    select(Account.community_actor_id).where(
                        Account.id == job.account_id, Account.state == "active"
                    )
                )
                devices = tuple(
                    _Device(id=row.id, ciphertext=row.token_ciphertext, fingerprint=row.token_fingerprint)
                    for row in transaction.execute(
                        select(
                            PushDevice.id,
                            PushDevice.token_ciphertext,
                            PushDevice.token_fingerprint,
                        ).where(
                            PushDevice.account_id == job.account_id,
                            PushDevice.disabled_at.is_(None),
                        )
                    )
                )
                if actor_id is None or not devices:
                    transaction.delete(job)
                    totals["dropped"] += 1
                    continue
                job.attempt_count += 1
                job.next_attempt_at = now + LEASE
                job.updated_at = now
                claims.append(
                    _Claim(
                        job_id=job.id,
                        kind=job.kind,
                        requested_at=requested_at,
                        attempt=job.attempt_count,
                        actor_id=actor_id,
                        devices=devices,
                    )
                )
        return claims

    def _send(self, claim: _Claim) -> tuple[list[_Device], PushResult | None, int]:
        """Send one claim. Returns ``(dead devices, retry result, sent count)``."""
        data = {"type": claim.kind, "actor": str(claim.actor_id)}
        dead: list[_Device] = []
        retry: PushResult | None = None
        sent = 0
        for device in claim.devices:
            try:
                token = self.protector.decrypt(device.ciphertext)
            except Exception:  # noqa: BLE001 - an unreadable token can never be sent to
                dead.append(device)
                continue
            try:
                result = self.sender.send(
                    token,
                    data,
                    collapse_key=claim.kind,
                    ttl_seconds=MESSAGE_TTL_SECONDS,
                )
            except Exception as exc:  # noqa: BLE001 - never log the exception text
                logger.warning("Push sender failed: %s", type(exc).__name__)
                result = PushResult(PushOutcome.RETRY, "push_sender_error")
            if result.outcome is PushOutcome.SENT:
                sent += 1
            elif result.outcome is PushOutcome.UNREGISTERED:
                dead.append(device)
            elif result.outcome is PushOutcome.RETRY:
                retry = result
                if result.error_code in _SENDER_WIDE_ERRORS:
                    break
            else:
                logger.warning("Push message refused: %s", result.error_code)
        return dead, retry, sent

    def _deliver(self, claims: list[_Claim], totals: dict[str, int]) -> bool:
        """Send the claimed jobs and settle each one. Returns whether any job
        went straight back into the queue (a newer event arrived mid-send)."""
        requeued = False
        sender_down: PushResult | None = None
        for claim in claims:
            if sender_down is not None:
                dead: list[_Device] = []
                retry: PushResult | None = sender_down
                sent = 0
            else:
                dead, retry, sent = self._send(claim)
                if retry is not None and retry.error_code in _SENDER_WIDE_ERRORS:
                    sender_down = retry
            now = self.clock()
            with self.repository.transaction() as transaction:
                for device in dead:
                    # Only if the row still holds the token that was refused: the
                    # app may have registered a new one while this was sending.
                    outcome = transaction.execute(
                        update(PushDevice)
                        .where(
                            PushDevice.id == device.id,
                            PushDevice.token_fingerprint == device.fingerprint,
                            PushDevice.disabled_at.is_(None),
                        )
                        .values(disabled_at=now, updated_at=now)
                    )
                    totals["devices_disabled"] += int(outcome.rowcount or 0)
                job = transaction.scalar(
                    select(PushNotificationJob)
                    .where(PushNotificationJob.id == claim.job_id)
                    .with_for_update()
                )
                if job is None:
                    continue
                if retry is not None:
                    delay = retry_delay_seconds(claim.attempt, retry.retry_after_seconds)
                    job.state = "retry"
                    job.next_attempt_at = now + timedelta(seconds=delay)
                    job.last_error_code = retry.error_code
                    job.updated_at = now
                    totals["retried"] += 1
                    continue
                totals["sent"] += sent
                if _as_utc(job.requested_at) != claim.requested_at:
                    job.state = "pending"
                    job.attempt_count = 0
                    job.next_attempt_at = now
                    job.last_error_code = None
                    job.updated_at = now
                    requeued = True
                    continue
                transaction.delete(job)
        return requeued


__all__ = [
    "KINDS",
    "KIND_FORUM_ACTIVITY",
    "LEASE",
    "MAX_ACTORS_PER_REQUEST",
    "MAX_JOB_AGE",
    "MESSAGE_TTL_SECONDS",
    "PushDeliveryService",
    "retry_delay_seconds",
]
