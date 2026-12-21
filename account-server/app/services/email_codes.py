"""Mailed single-use codes: sign-up, password reset and adding an address.

Rules shared by every flow:

- A code is six digits, works once, expires after 15 minutes and dies after
  five wrong guesses. Only a keyed digest of it is stored.
- A password-reset code asked for with a token belongs to that token: only a
  confirm presenting it can guess the code, and a later request (anyone's)
  does not retire it, so whoever knows an address cannot void the owner's code.
  Requests from builds that send no token keep the old rules.
- Sending is limited per client IP, per canonical email address from one IP
  (collapsing ``name+tag@domain`` to ``name@domain``), and globally. A request
  from one IP never uses up what another IP may send for the same address, so
  nobody can lock someone else's address out. The global limit protects the
  mailbox's own daily sending limit: past the soft cap only an IP with no send
  in the last 24 hours may still send, up to the hard cap. IPv6 counts by /64.
  Send counters are stored in the database as keyed HMAC fingerprints with
  timestamps so limits survive restarts and records older than 24 hours are
  deleted automatically. Limits are checked before the database is asked
  whether the address exists, so a refusal says nothing about it.
- Guessing is limited per client IP and per address from one IP in process
  memory, plus the five-guess limit per code in the database.
- A request about an address that cannot be used answers exactly like one that
  can. Where a row must exist for later steps to look the same, it holds a
  random digest that no code matches.
"""

from __future__ import annotations

import hashlib
import hmac
import ipaddress
import logging
import secrets
import uuid
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import TYPE_CHECKING

from sqlalchemy import delete, func, or_, select, update
from sqlalchemy.exc import IntegrityError

from app.api.errors import AccountAPIError
from app.db.models import (
    Account,
    EmailCode,
    EmailSendEvent,
    PasswordCredential,
    PendingPasswordCredential,
    PendingSignup,
    ReauthChallenge,
)
from app.db.models import (
    Session as AccountSession,
)
from app.db.repository import AccountRepository
from app.mail import MailMessage
from app.mail_texts import already_registered_message, code_message
from app.rate_limit import InMemoryRateLimiter
from app.security.passwords import (
    canonical_rate_limit_email,
    normalize_email,
    validate_new_password,
)
from app.security.push_crypto import PushTokenProtector
from app.security.tokens import hash_opaque_token, utc_now

if TYPE_CHECKING:
    from app.config import Settings

logger = logging.getLogger("plantdiseases.account")

# How long a verified or OAuth-proven sign-up has to pick a nickname.
PENDING_SIGNUP_TTL = timedelta(minutes=10)
EMAIL_CODE_TTL = timedelta(minutes=15)
EMAIL_CODE_MAX_ATTEMPTS = 5
_EMAIL_CODE_MINUTES = int(EMAIL_CODE_TTL.total_seconds() // 60)

EMAIL_SEND_EVENT_TTL = timedelta(hours=24)
_IP_HOURLY_WINDOW = timedelta(hours=1)
_ADDRESS_SHORT_WINDOW = timedelta(minutes=15)
_DAILY_WINDOW = EMAIL_SEND_EVENT_TTL
_GLOBAL_SEND_LOCK_KEY = int.from_bytes(
    hashlib.sha256(b"email-send-limit-v1").digest()[:8],
    byteorder="big",
    signed=True,
)


def _as_utc(value: datetime) -> datetime:
    if value.tzinfo is None:
        return value.replace(tzinfo=UTC)
    return value.astimezone(UTC)


def rate_limit_ip(client_address: str) -> str:
    """The key one client's email limits count under.

    IPv6 counts by its /64, the block one subscriber usually holds, so walking
    through addresses inside it gains nothing. An IPv4-mapped IPv6 address
    counts as its IPv4 address; anything that does not parse counts as given.
    """

    raw = client_address.strip().lower()
    try:
        ip = ipaddress.ip_address(raw)
    except ValueError:
        return raw
    if isinstance(ip, ipaddress.IPv6Address):
        if ip.ipv4_mapped is not None:
            return str(ip.ipv4_mapped)
        return str(ipaddress.IPv6Network((int(ip) >> 64 << 64, 64)))
    return str(ip)


@dataclass(frozen=True, slots=True)
class EmailSendLimits:
    """Configurable sliding-window limits on sending email verification codes."""

    ip_per_hour: int = 10
    ip_per_day: int = 30
    # Per address *from one IP*: another IP's requests never count here.
    address_per_15m: int = 3
    address_per_day: int = 5
    # Past the soft cap only an IP that sent nothing in 24 hours may send; the
    # hard cap stops everyone. Keep the hard cap below the mailbox's own daily
    # limit (Yandex Mail: 300 over SMTP, then a 24-hour block).
    global_per_day: int = 150
    global_hard_per_day: int = 250

    @classmethod
    def from_settings(cls, settings: Settings) -> EmailSendLimits:
        return cls(
            ip_per_hour=settings.email_code_ip_hourly_limit,
            ip_per_day=settings.email_code_ip_daily_limit,
            address_per_15m=settings.email_code_address_15m_limit,
            address_per_day=settings.email_code_address_daily_limit,
            global_per_day=settings.email_code_global_daily_limit,
            global_hard_per_day=settings.email_code_global_hard_daily_limit,
        )


class EmailAbuseLimits:
    """Database-backed send limits plus in-memory sliding-window guess limits."""

    def __init__(
        self,
        *,
        repository: AccountRepository,
        protector: PushTokenProtector,
        limits: EmailSendLimits | None = None,
        clock: Callable[[], datetime] = utc_now,
        monotonic: Callable[[], float] | None = None,
    ):
        self._repository = repository
        self._protector = protector
        self._limits = limits or EmailSendLimits()
        self._clock = clock

        def limiter(requests: int, window_seconds: int) -> InMemoryRateLimiter:
            options = {} if monotonic is None else {"monotonic": monotonic}
            return InMemoryRateLimiter(
                requests=requests,
                window_seconds=window_seconds,
                max_buckets=50_000,
                **options,
            )

        self._guess_address = limiter(10, 15 * 60)
        self._guess_ip = limiter(30, 15 * 60)

    def check_send(self, *, normalized_email: str, client_address: str) -> None:
        canonical_address = canonical_rate_limit_email(normalized_email)
        ip_fingerprint = self._protector.email_send_ip_fingerprint(
            rate_limit_ip(client_address)
        )
        address_fingerprint = self._protector.email_send_address_fingerprint(
            canonical_address
        )
        now = _as_utc(self._clock())
        day_cutoff = now - _DAILY_WINDOW
        hour_cutoff = now - _IP_HOURLY_WINDOW
        short_cutoff = now - _ADDRESS_SHORT_WINDOW

        with self._repository.transaction() as transaction:
            bind = transaction.get_bind()
            if bind.dialect.name == "postgresql":
                transaction.execute(
                    select(func.pg_advisory_xact_lock(_GLOBAL_SEND_LOCK_KEY))
                )
            transaction.execute(
                delete(EmailSendEvent).where(EmailSendEvent.created_at <= day_cutoff)
            )
            ip_hourly = (
                transaction.scalar(
                    select(func.count(EmailSendEvent.id)).where(
                        EmailSendEvent.ip_fingerprint == ip_fingerprint,
                        EmailSendEvent.created_at > hour_cutoff,
                    )
                )
                or 0
            )
            if ip_hourly >= self._limits.ip_per_hour:
                raise AccountAPIError("rate_limited", status_code=429)

            ip_daily = (
                transaction.scalar(
                    select(func.count(EmailSendEvent.id)).where(
                        EmailSendEvent.ip_fingerprint == ip_fingerprint,
                        EmailSendEvent.created_at > day_cutoff,
                    )
                )
                or 0
            )
            if ip_daily >= self._limits.ip_per_day:
                raise AccountAPIError("rate_limited", status_code=429)

            # The address counts only this IP's requests, so a stranger's
            # requests from elsewhere cannot use up the member's own.
            address_short = (
                transaction.scalar(
                    select(func.count(EmailSendEvent.id)).where(
                        EmailSendEvent.address_fingerprint == address_fingerprint,
                        EmailSendEvent.ip_fingerprint == ip_fingerprint,
                        EmailSendEvent.created_at > short_cutoff,
                    )
                )
                or 0
            )
            if address_short >= self._limits.address_per_15m:
                raise AccountAPIError("rate_limited", status_code=429)

            address_daily = (
                transaction.scalar(
                    select(func.count(EmailSendEvent.id)).where(
                        EmailSendEvent.address_fingerprint == address_fingerprint,
                        EmailSendEvent.ip_fingerprint == ip_fingerprint,
                        EmailSendEvent.created_at > day_cutoff,
                    )
                )
                or 0
            )
            if address_daily >= self._limits.address_per_day:
                raise AccountAPIError("rate_limited", status_code=429)

            global_daily = (
                transaction.scalar(
                    select(func.count(EmailSendEvent.id)).where(
                        EmailSendEvent.created_at > day_cutoff,
                    )
                )
                or 0
            )
            if global_daily >= self._limits.global_hard_per_day:
                logger.warning(
                    "Global email code sending limit reached (%d in 24h)",
                    self._limits.global_hard_per_day,
                )
                raise AccountAPIError("rate_limited", status_code=429)
            # Past the soft cap, whoever filled it cannot keep everyone else
            # out: an IP's first code of the day still goes.
            if global_daily >= self._limits.global_per_day and ip_daily > 0:
                logger.warning(
                    "Global email code soft limit reached (%d in 24h): "
                    "only first requests of the day are sent",
                    self._limits.global_per_day,
                )
                raise AccountAPIError("rate_limited", status_code=429)

            transaction.add(
                EmailSendEvent(
                    ip_fingerprint=ip_fingerprint,
                    address_fingerprint=address_fingerprint,
                    created_at=now,
                )
            )

    def check_guess(self, *, address_key: str, client_address: str) -> None:
        # Per address from one IP, like sending: guesses from elsewhere never
        # lock the member out. The five-guess limit per code still holds for
        # every IP together.
        ip_key = rate_limit_ip(client_address)
        self._guess_ip.check("email-guess-ip", ip_key)
        self._guess_address.check("email-guess", f"{address_key}|{ip_key}")


def _new_code() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"


class EmailCodeFlows:
    """The code-based part of :class:`~app.services.accounts.AccountService`."""

    # Provided by AccountService.
    mail_sender: Callable[[MailMessage], None] | None
    email_limits: EmailAbuseLimits

    @property
    def mail_available(self) -> bool:
        return self.mail_sender is not None

    def _require_mail(self) -> Callable[[MailMessage], None]:
        if self.mail_sender is None:
            raise AccountAPIError("email_auth_unavailable", status_code=503)
        return self.mail_sender

    def _issue_email_code(
        self,
        transaction,
        *,
        purpose: str,
        fingerprint: bytes,
        address: str,
        now: datetime,
        usable: bool,
        pending_signup_id: uuid.UUID | None = None,
        account_id: uuid.UUID | None = None,
        session_id: uuid.UUID | None = None,
        password_hash: str | None = None,
        email_ciphertext: bytes | None = None,
        request_token_hash: bytes | None = None,
    ) -> MailMessage:
        """Store a new code, retiring the previous one, and return its mail.

        With ``usable=False`` no code can ever match and the returned mail is
        the already-registered notice. Send the mail only after the commit.
        A code bound to a request token retires nothing, and nothing but its
        own expiry, success or five wrong guesses with its token retires it.
        """

        # A sign-up belongs to its address. Reset and add belong to an account,
        # so one account can never retire another account's code.
        owner = (
            EmailCode.email_fingerprint == fingerprint
            if account_id is None
            else EmailCode.account_id == account_id
        )
        if request_token_hash is None:
            transaction.execute(
                update(EmailCode)
                .where(
                    EmailCode.purpose == purpose,
                    owner,
                    EmailCode.consumed_at.is_(None),
                    EmailCode.request_token_hash.is_(None),
                )
                .values(consumed_at=now)
            )
        code_id = uuid.uuid4()
        code = _new_code()
        code_mac = (
            self.push_protector.email_code_mac(code, code_id=code_id, purpose=purpose)
            if usable
            else secrets.token_bytes(32)
        )
        transaction.add(
            EmailCode(
                id=code_id,
                purpose=purpose,
                email_fingerprint=fingerprint,
                code_mac=code_mac,
                pending_signup_id=pending_signup_id,
                account_id=account_id,
                session_id=session_id,
                password_hash=password_hash,
                email_ciphertext=email_ciphertext,
                request_token_hash=request_token_hash,
                attempts=0,
                created_at=now,
                expires_at=now + EMAIL_CODE_TTL,
            )
        )
        if not usable:
            return already_registered_message(to=address)
        return code_message(
            purpose=purpose, to=address, code=code, minutes=_EMAIL_CODE_MINUTES
        )

    def _redeem_email_code(
        self, record: EmailCode | None, *, code: str, now: datetime
    ) -> bool:
        """Spend one guess on a locked row. The caller must commit either way."""

        if (
            record is None
            or record.consumed_at is not None
            or record.attempts >= EMAIL_CODE_MAX_ATTEMPTS
            or now >= _as_utc(record.expires_at)
        ):
            return False
        record.attempts += 1
        expected = self.push_protector.email_code_mac(
            code, code_id=record.id, purpose=record.purpose
        )
        if hmac.compare_digest(record.code_mac, expected):
            record.consumed_at = now
            return True
        if record.attempts >= EMAIL_CODE_MAX_ATTEMPTS:
            record.consumed_at = now
        return False

    @staticmethod
    def _live_email_code(transaction, *criteria) -> EmailCode | None:
        return transaction.scalar(
            select(EmailCode)
            .where(EmailCode.consumed_at.is_(None), *criteria)
            .order_by(EmailCode.created_at.desc())
            .limit(1)
            .with_for_update()
        )

    def verify_email_signup(
        self,
        *,
        pending_token: str,
        code: str,
        installation_id: uuid.UUID,
        client_address: str = "unknown",
    ) -> dict:
        """Prove the address of a pending sign-up; nickname selection follows."""

        self._require_mail()
        now = self.clock()
        verified = False
        with self.repository.transaction() as transaction:
            pending = transaction.scalar(
                select(PendingSignup)
                .where(PendingSignup.token_hash == hash_opaque_token(pending_token))
                .with_for_update()
            )
            if (
                pending is None
                or pending.provider != "email"
                or pending.installation_id != installation_id
            ):
                raise AccountAPIError("pending_signup_expired", status_code=401)
            self._require_live_pending(pending, now)
            staged = transaction.scalar(
                select(PendingPasswordCredential)
                .where(PendingPasswordCredential.pending_signup_id == pending.id)
                .with_for_update()
            )
            if staged is None:
                raise AccountAPIError("pending_signup_expired", status_code=401)
            if staged.email_verified_at is not None:
                # A retry after a lost response, from the bearer's own install.
                verified = True
            else:
                self.email_limits.check_guess(
                    address_key=staged.email_fingerprint.hex(),
                    client_address=client_address,
                )
                record = self._live_email_code(
                    transaction,
                    EmailCode.purpose == "signup",
                    EmailCode.pending_signup_id == pending.id,
                )
                if self._redeem_email_code(record, code=code, now=now):
                    staged.email_verified_at = now
                    pending.expires_at = now + PENDING_SIGNUP_TTL
                    verified = True
        if not verified:
            raise AccountAPIError("invalid_code", status_code=400)
        return {
            "status": "profile_required",
            "provider": "email",
            "pending_signup_token": pending_token,
            "expires_in": int(PENDING_SIGNUP_TTL.total_seconds()),
        }

    def request_password_reset(
        self, *, email: str, client_address: str = "unknown", with_token: bool = False
    ) -> dict:
        """Mail a reset code if the address signs in; answer the same if not.

        ``with_token``: the build sends the returned ``reset_token`` back with
        the code, so the code is bound to it. Every such request gets a token,
        registered address or not, so the answer still says nothing.
        """

        send = self._require_mail()
        try:
            address = normalize_email(email)
        except ValueError:
            raise AccountAPIError("invalid_email", status_code=400) from None
        fingerprint = self.push_protector.email_fingerprint(address)
        self.email_limits.check_send(
            normalized_email=address, client_address=client_address
        )
        now = self.clock()
        reset_token = secrets.token_urlsafe(32) if with_token else None
        message: MailMessage | None = None
        with self.repository.transaction() as transaction:
            self._lock_email_fingerprint(transaction, fingerprint)
            account_id = transaction.scalar(
                select(Account.id)
                .join(PasswordCredential, PasswordCredential.account_id == Account.id)
                .where(
                    PasswordCredential.email_fingerprint == fingerprint,
                    Account.state != "deletion_pending",
                )
            )
            if account_id is not None:
                message = self._issue_email_code(
                    transaction,
                    purpose="reset",
                    fingerprint=fingerprint,
                    address=address,
                    account_id=account_id,
                    now=now,
                    usable=True,
                    request_token_hash=(
                        hash_opaque_token(reset_token) if reset_token is not None else None
                    ),
                )
        if message is not None:
            send(message)
        answer: dict = {
            "status": "code_sent_if_registered",
            "expires_in": int(EMAIL_CODE_TTL.total_seconds()),
        }
        if reset_token is not None:
            answer["reset_token"] = reset_token
        return answer

    def confirm_password_reset(
        self,
        *,
        email: str,
        code: str,
        new_password: str,
        client_address: str = "unknown",
        reset_token: str | None = None,
    ) -> None:
        """Set a new password with a mailed code and sign every device out.

        The reset also proves the supplied address, which is how a credential
        stored before addresses were kept becomes usable again. With a
        ``reset_token`` only the code its request mailed is tried; without one,
        only a code requested without a token (builds before the token).
        """

        self._require_mail()
        try:
            address = normalize_email(email)
        except ValueError:
            raise AccountAPIError("invalid_code", status_code=400) from None
        try:
            validate_new_password(new_password)
        except ValueError:
            raise AccountAPIError("invalid_password", status_code=400) from None
        fingerprint = self.push_protector.email_fingerprint(address)
        self.email_limits.check_guess(
            address_key=fingerprint.hex(), client_address=client_address
        )
        # Hashed before any lookup so every address costs the same.
        password_hash = self.password_hash_service.hash_new(new_password)

        now = self.clock()
        changed = False
        with self.repository.transaction() as transaction:
            self._lock_email_fingerprint(transaction, fingerprint)
            account_id = transaction.scalar(
                select(PasswordCredential.account_id).where(
                    PasswordCredential.email_fingerprint == fingerprint
                )
            )
            # Account first, then its rows: the order every writer here uses.
            account = (
                transaction.scalar(
                    select(Account).where(Account.id == account_id).with_for_update()
                )
                if account_id is not None
                else None
            )
            if account is not None and account.state != "deletion_pending":
                credential = transaction.scalar(
                    select(PasswordCredential)
                    .where(
                        PasswordCredential.account_id == account.id,
                        PasswordCredential.email_fingerprint == fingerprint,
                    )
                    .with_for_update()
                )
                record = self._live_email_code(
                    transaction,
                    EmailCode.purpose == "reset",
                    EmailCode.account_id == account.id,
                    EmailCode.email_fingerprint == fingerprint,
                    (
                        EmailCode.request_token_hash == hash_opaque_token(reset_token)
                        if reset_token is not None
                        else EmailCode.request_token_hash.is_(None)
                    ),
                )
                if credential is not None and self._redeem_email_code(
                    record, code=code, now=now
                ):
                    credential.password_hash = password_hash
                    credential.password_changed_at = now
                    credential.email_verified_at = now
                    credential.email_ciphertext = self.push_protector.encrypt_email(address)
                    for account_session in transaction.scalars(
                        select(AccountSession).where(AccountSession.account_id == account.id)
                    ):
                        self._revoke_session(transaction, account_session, now=now)
                    transaction.execute(
                        update(ReauthChallenge)
                        .where(
                            ReauthChallenge.account_id == account.id,
                            ReauthChallenge.consumed_at.is_(None),
                        )
                        .values(consumed_at=now)
                    )
                    changed = True
        if not changed:
            raise AccountAPIError("invalid_code", status_code=400)

    def _refuse_taken_email(self, fingerprint: bytes) -> None:
        """Say plainly that an address already signs in, before any mail limit.

        The owner chose a clear answer over hiding which addresses have
        accounts: a sign-up for a taken address mails nothing and so spends
        none of the shared send budget. A race with a concurrent sign-up is
        still caught under the row lock, where the unusable-code notice remains.
        """

        with self.repository.transaction() as transaction:
            taken = transaction.scalar(
                select(PasswordCredential.id).where(
                    PasswordCredential.email_fingerprint == fingerprint
                )
            )
        if taken is not None:
            raise AccountAPIError("email_already_registered", status_code=409)

    def request_email_link(
        self,
        current,
        *,
        email: str,
        password: str,
        reauth_token: str,
        client_address: str = "unknown",
    ) -> dict:
        """Stage an email sign-in for a signed-in account and mail its code."""

        send = self._require_mail()
        try:
            address = normalize_email(email)
            validate_new_password(password)
        except ValueError:
            raise AccountAPIError("invalid_registration", status_code=400) from None
        fingerprint = self.push_protector.email_fingerprint(address)
        self._refuse_taken_email(fingerprint)
        self.email_limits.check_send(
            normalized_email=address, client_address=client_address
        )
        password_hash = self.password_hash_service.hash_new(password)

        now = self.clock()
        with self.repository.transaction() as transaction:
            self._require_current(transaction, current=current, now=now, for_update=True)
            challenge = self._live_challenge(
                transaction,
                current=current,
                token=reauth_token,
                scope="link_email",
                now=now,
            )
            if self._has_password_credential(transaction, current.account_id):
                raise AccountAPIError("identity_already_linked", status_code=409)
            challenge.consumed_at = now
            self._lock_email_fingerprint(transaction, fingerprint)
            taken = transaction.scalar(
                select(PasswordCredential.id).where(
                    PasswordCredential.email_fingerprint == fingerprint
                )
            )
            message = self._issue_email_code(
                transaction,
                purpose="add",
                fingerprint=fingerprint,
                address=address,
                account_id=current.account_id,
                session_id=current.session_id,
                password_hash=password_hash,
                email_ciphertext=self.push_protector.encrypt_email(address),
                now=now,
                usable=taken is None,
            )
        send(message)
        return {
            "status": "verification_required",
            "provider": "email",
            "expires_in": int(EMAIL_CODE_TTL.total_seconds()),
        }

    def confirm_email_link(
        self, current, *, code: str, client_address: str = "unknown"
    ) -> dict:
        self._require_mail()
        # The address is not part of this request; the account stands in for it.
        self.email_limits.check_guess(
            address_key=f"account:{current.account_id}", client_address=client_address
        )
        now = self.clock()
        linked = False
        try:
            with self.repository.transaction() as transaction:
                self._require_current(transaction, current=current, now=now, for_update=True)
                record = self._live_email_code(
                    transaction,
                    EmailCode.purpose == "add",
                    EmailCode.account_id == current.account_id,
                    EmailCode.session_id == current.session_id,
                )
                if self._redeem_email_code(record, code=code, now=now):
                    if self._has_password_credential(transaction, current.account_id):
                        raise AccountAPIError("identity_already_linked", status_code=409)
                    transaction.add(
                        PasswordCredential(
                            account_id=current.account_id,
                            email_fingerprint=record.email_fingerprint,
                            email_ciphertext=record.email_ciphertext,
                            email_verified_at=now,
                            password_hash=record.password_hash,
                            password_changed_at=now,
                            created_at=now,
                        )
                    )
                    transaction.delete(record)
                    linked = True
        except IntegrityError:
            # Someone else verified the address first. Say no more than that
            # the code did not work.
            raise AccountAPIError("invalid_code", status_code=400) from None
        if not linked:
            raise AccountAPIError("invalid_code", status_code=400)
        return {"status": "linked", "provider": "email"}

    @staticmethod
    def _has_password_credential(transaction, account_id: uuid.UUID) -> bool:
        return (
            transaction.scalar(
                select(PasswordCredential.id).where(
                    PasswordCredential.account_id == account_id
                )
            )
            is not None
        )

    @staticmethod
    def _erase_email_address(transaction, *, account_id: uuid.UUID, now: datetime) -> None:
        """Erase every stored copy of an account's address at deletion request.

        The credential row keeps its fingerprint and hash until the account
        rows are erased after community cleanup; the readable address does not
        wait for that.
        """

        credentials = list(
            transaction.scalars(
                select(PasswordCredential)
                .where(PasswordCredential.account_id == account_id)
                .with_for_update()
            )
        )
        fingerprints = [credential.email_fingerprint for credential in credentials]
        for credential in credentials:
            credential.email_ciphertext = None
        transaction.execute(
            delete(EmailCode).where(
                or_(
                    EmailCode.account_id == account_id,
                    EmailCode.email_fingerprint.in_(fingerprints),
                )
            )
        )
        if not fingerprints:
            return
        # Unfinished sign-ups for the same address hold their own copy.
        pending_ids = select(PendingPasswordCredential.pending_signup_id).where(
            PendingPasswordCredential.email_fingerprint.in_(fingerprints)
        )
        transaction.execute(
            update(PendingSignup)
            .where(
                PendingSignup.id.in_(pending_ids),
                PendingSignup.consumed_at.is_(None),
                PendingSignup.cancelled_at.is_(None),
            )
            .values(cancelled_at=now)
        )
        transaction.execute(
            delete(PendingPasswordCredential).where(
                PendingPasswordCredential.email_fingerprint.in_(fingerprints)
            )
        )
