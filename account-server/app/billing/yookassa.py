"""Account-side contract for verified YooKassa payments in the sandbox."""

from __future__ import annotations

import uuid
from calendar import monthrange
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Literal, Protocol
from urllib.parse import urlsplit

Period = Literal["month", "year"]
PaidPlan = Literal["plus", "pro"]
PaymentStatus = Literal["pending", "waiting_for_capture", "succeeded", "canceled"]
PROVIDER = "yookassa"
STATUSES = ("pending", "waiting_for_capture", "succeeded", "canceled")


@dataclass(frozen=True, slots=True)
class Offer:
    plan: PaidPlan
    period: Period
    amount_minor: int
    currency: str

    def access_until(self, starts_at: datetime) -> datetime:
        n_months = 1 if self.period == "month" else 12
        year, month = divmod(starts_at.year * 12 + starts_at.month - 1 + n_months, 12)
        month += 1
        return starts_at.replace(year=year, month=month, day=min(starts_at.day, monthrange(year, month)[1]))


def _load_offers() -> dict[tuple[str, str], Offer]:
    catalog = Path(__file__).with_name("subscription_catalog.properties")
    values = dict(line.split("=", 1) for line in catalog.read_text(encoding="ascii").splitlines())
    if values["currency"] != "RUB" or values["free"] != "0":
        raise ValueError("Invalid subscription catalog currency or free price")
    periods: tuple[Period, ...] = ("month", "year")
    plans: tuple[PaidPlan, ...] = ("plus", "pro")
    offers: dict[tuple[str, str], Offer] = {
        (plan, period): Offer(plan, period, int(values[f"{plan}.{period}"]), values["currency"])
        for plan in plans
        for period in periods
    }
    if any(not 0 < offer.amount_minor <= 2**31 - 1 for offer in offers.values()):
        raise ValueError("Invalid subscription catalog price")
    return offers


OFFERS = _load_offers()


@dataclass(frozen=True, slots=True)
class VerifiedPayment:
    """Parsed authenticated GET /v3/payments/{id} result, never a webhook object."""

    id: uuid.UUID
    order_id: uuid.UUID
    merchant_id: str
    test: bool
    status: PaymentStatus
    paid: bool
    amount_minor: int
    currency: str
    refunded_minor: int
    confirmation_url: str | None = None


@dataclass(frozen=True, slots=True)
class VerifiedRefund:
    """Parsed authenticated GET /v3/refunds/{id} result."""

    id: uuid.UUID
    payment_id: uuid.UUID
    test: bool
    status: Literal["pending", "succeeded", "canceled"]
    amount_minor: int
    currency: str


class YooKassaProviderUnavailable(Exception):
    """An adapter maps transport and malformed-provider responses to this error."""


class YooKassaProvider(Protocol):
    # Adapters must use a fixed HTTPS API, authenticate each request and never
    # expose credentials, provider payloads, card data or URLs in logs.
    @property
    def merchant_id(self) -> str: ...

    def create_payment(self, *, order_id: uuid.UUID, offer: Offer) -> uuid.UUID:
        """Use order_id as Idempotence-Key and metadata.order_id with capture=true."""
        ...

    def get_payment(self, payment_id: uuid.UUID) -> VerifiedPayment: ...

    def reconcile_payment(
        self, *, order_id: uuid.UUID, payment_id: uuid.UUID | None
    ) -> VerifiedPayment | None:
        """Resolve a stale order without creating a payment.

        Return the canonical payment, or None only when no payment exists and
        an outstanding create for this order can no longer reach the provider.
        An inconclusive lookup must raise YooKassaProviderUnavailable.
        """
        ...

    def get_refund(self, refund_id: uuid.UUID) -> VerifiedRefund: ...


def confirmation_url(value: str | None) -> str | None:
    if not value or len(value) > 4096 or any(ord(character) <= 32 for character in value):
        return None
    try:
        parsed = urlsplit(value)
        if (
            parsed.scheme == "https"
            and parsed.hostname in {"yookassa.ru", "yoomoney.ru"}
            and parsed.username is None
            and parsed.password is None
            and parsed.port in {None, 443}
        ):
            return value
    except ValueError:
        pass
    return None
