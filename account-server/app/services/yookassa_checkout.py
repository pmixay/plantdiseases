"""Durable checkout transitions. An adapter is injected only in isolated tests."""

from __future__ import annotations

import uuid
from dataclasses import replace
from datetime import UTC, datetime, timedelta

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.api.errors import AccountAPIError
from app.billing.yookassa import (
    OFFERS,
    PROVIDER,
    STATUSES,
    Offer,
    VerifiedPayment,
    VerifiedRefund,
    YooKassaProvider,
    YooKassaProviderUnavailable,
    confirmation_url,
)
from app.db.models import Account, BillingCustomer, Subscription, YooKassaOrder, YooKassaRefund
from app.db.repository import AccountRepository
from app.services.plan_grants import PLAN_RANK

_OPEN = ("pending", "waiting_for_capture")
_CREATE_RETRY_WINDOW = timedelta(hours=23)


def active_order(transaction: Session, account_id: uuid.UUID, now: datetime) -> YooKassaOrder | None:
    orders = transaction.scalars(
        select(YooKassaOrder).where(
            YooKassaOrder.account_id == account_id,
            YooKassaOrder.sandbox.is_(True),
            YooKassaOrder.status == "succeeded",
            YooKassaOrder.refunded_minor < YooKassaOrder.amount_minor,
            YooKassaOrder.access_until > now,
        )
    )
    return max(orders, key=lambda row: (PLAN_RANK[row.plan], row.access_until), default=None)


class YooKassaCheckout:
    def __init__(
        self, repository: AccountRepository, provider: YooKassaProvider, *, clock=lambda: datetime.now(UTC)
    ):
        self.repository = repository
        self.provider = provider
        self.clock = clock

    def start(self, account_id: uuid.UUID, *, plan: str, period: str, request_id: uuid.UUID) -> dict:
        offer = OFFERS.get((plan, period))
        if offer is None:
            raise AccountAPIError("invalid_subscription_offer", status_code=422)
        order = self._reserve(account_id, request_id, offer)
        if order.provider_payment_id is not None:
            return self.status(account_id, order.id)
        if self.clock() - order.created_at.replace(tzinfo=UTC) >= _CREATE_RETRY_WINDOW:
            raise AccountAPIError("payment_reconciliation_required", status_code=409)
        try:
            payment_id = self.provider.create_payment(
                order_id=order.id,
                offer=replace(offer, amount_minor=order.amount_minor, currency=order.currency),
            )
        except YooKassaProviderUnavailable:
            raise AccountAPIError("payment_provider_unavailable", status_code=503) from None
        payment = self._get_payment(payment_id)
        return self._apply(account_id, order.id, payment)

    def status(self, account_id: uuid.UUID, order_id: uuid.UUID) -> dict:
        with self.repository.transaction() as transaction:
            order = self._owned_order(transaction, account_id, order_id)
        if order.provider_payment_id is None:
            return self._payload(order)
        return self._apply(account_id, order_id, self._get_payment(order.provider_payment_id))

    def notify(self, event: str, object_id: uuid.UUID) -> None:
        refund = None
        payment_id = object_id
        if event == "refund.succeeded":
            try:
                refund = self.provider.get_refund(object_id)
            except YooKassaProviderUnavailable:
                raise AccountAPIError("payment_provider_unavailable", status_code=503) from None
            if refund.id != object_id or refund.test is not True or refund.status != "succeeded":
                raise AccountAPIError("payment_provider_mismatch", status_code=503)
            payment_id = refund.payment_id
        payment = self._get_payment(payment_id)
        with self.repository.transaction() as transaction:
            order = transaction.get(YooKassaOrder, payment.order_id)
        if order is not None:
            self._apply(order.account_id, order.id, payment, refund=refund)

    def _reserve(self, account_id: uuid.UUID, request_id: uuid.UUID, offer: Offer) -> YooKassaOrder:
        now = self.clock()
        with self.repository.transaction() as transaction:
            self._lock_account(transaction, account_id)
            existing = transaction.scalar(
                select(YooKassaOrder).where(
                    YooKassaOrder.account_id == account_id, YooKassaOrder.request_id == request_id
                )
            )
            if existing is not None:
                return self._same_offer(existing, offer)
            active = active_order(transaction, account_id, now)
            if self._has_legacy_subscription(transaction, account_id, now) or (
                active is not None and PLAN_RANK[active.plan] >= PLAN_RANK[offer.plan]
            ):
                raise AccountAPIError("subscription_already_active", status_code=409)
            pending = transaction.scalar(
                select(YooKassaOrder).where(
                    YooKassaOrder.account_id == account_id, YooKassaOrder.status.in_(_OPEN)
                )
            )
            if pending is not None:
                return self._same_offer(pending, offer)
            order = YooKassaOrder(
                id=uuid.uuid4(),
                request_id=request_id,
                account_id=account_id,
                sandbox=True,
                provider=PROVIDER,
                plan=offer.plan,
                period=offer.period,
                currency=offer.currency,
                amount_minor=offer.amount_minor,
                status="pending",
                refunded_minor=0,
                created_at=now,
                updated_at=now,
            )
            transaction.add(order)
            return order

    @staticmethod
    def _same_offer(order: YooKassaOrder, offer: Offer) -> YooKassaOrder:
        if (order.plan, order.period) != (offer.plan, offer.period):
            raise AccountAPIError("payment_in_progress", status_code=409)
        return order

    @staticmethod
    def _has_legacy_subscription(transaction: Session, account_id: uuid.UUID, now: datetime) -> bool:
        return (
            transaction.scalar(
                select(Subscription.id)
                .join(BillingCustomer, BillingCustomer.id == Subscription.billing_customer_id)
                .where(
                    BillingCustomer.account_id == account_id,
                    Subscription.sandbox.is_(False),
                    (Subscription.expires_at > now) | Subscription.auto_renewing.is_(True),
                )
                .limit(1)
            )
            is not None
        )

    @staticmethod
    def _lock_account(transaction: Session, account_id: uuid.UUID) -> None:
        if (
            transaction.scalar(
                select(Account.id)
                .where(Account.id == account_id, Account.state == "active")
                .with_for_update()
            )
            is None
        ):
            raise AccountAPIError("auth_required", status_code=401)

    @staticmethod
    def _owned_order(transaction: Session, account_id: uuid.UUID, order_id: uuid.UUID) -> YooKassaOrder:
        order = transaction.scalar(
            select(YooKassaOrder).where(YooKassaOrder.id == order_id, YooKassaOrder.account_id == account_id)
        )
        if order is None:
            raise AccountAPIError("payment_not_found", status_code=404)
        return order

    def _get_payment(self, payment_id: uuid.UUID) -> VerifiedPayment:
        try:
            payment = self.provider.get_payment(payment_id)
        except YooKassaProviderUnavailable:
            raise AccountAPIError("payment_provider_unavailable", status_code=503) from None
        if (
            payment.id != payment_id
            or payment.test is not True
            or payment.merchant_id != self.provider.merchant_id
        ):
            raise AccountAPIError("payment_provider_mismatch", status_code=503)
        return payment

    def _apply(
        self,
        account_id: uuid.UUID,
        order_id: uuid.UUID,
        payment: VerifiedPayment,
        *,
        refund: VerifiedRefund | None = None,
    ) -> dict:
        with self.repository.transaction() as transaction:
            self._lock_account(transaction, account_id)
            order = self._owned_order(transaction, account_id, order_id)
            self._validate(order, payment)
            order.provider_payment_id = payment.id
            order.refunded_minor = max(order.refunded_minor, payment.refunded_minor)
            if refund is not None:
                if payment.status != "succeeded":
                    raise AccountAPIError("payment_provider_mismatch", status_code=503)
                self._record_refund(transaction, order, refund)
            if order.status in _OPEN:
                if order.status == "pending" or payment.status != "pending":
                    order.status = payment.status
                if order.status == "succeeded" and order.refunded_minor < order.amount_minor:
                    order.access_until = OFFERS[order.plan, order.period].access_until(self.clock())
            return self._payload(order, payment.confirmation_url)

    @staticmethod
    def _validate(order: YooKassaOrder, payment: VerifiedPayment) -> None:
        if (
            payment.order_id != order.id
            or order.provider_payment_id not in (None, payment.id)
            or type(payment.amount_minor) is not int
            or payment.amount_minor != order.amount_minor
            or payment.currency != order.currency
            or payment.status not in STATUSES
            or (payment.status == "succeeded" and payment.paid is not True)
            or type(payment.refunded_minor) is not int
            or not 0 <= payment.refunded_minor <= order.amount_minor
            or (payment.refunded_minor > 0 and payment.status != "succeeded")
        ):
            raise AccountAPIError("payment_provider_mismatch", status_code=503)

    def _record_refund(self, transaction: Session, order: YooKassaOrder, refund: VerifiedRefund) -> None:
        if (
            refund.currency != order.currency
            or type(refund.amount_minor) is not int
            or refund.amount_minor <= 0
        ):
            raise AccountAPIError("payment_provider_mismatch", status_code=503)
        existing = transaction.get(YooKassaRefund, refund.id)
        if existing is not None:
            if existing.order_id != order.id or existing.amount_minor != refund.amount_minor:
                raise AccountAPIError("payment_provider_mismatch", status_code=503)
            return
        previous = (
            transaction.scalar(
                select(func.sum(YooKassaRefund.amount_minor)).where(YooKassaRefund.order_id == order.id)
            )
            or 0
        )
        total = previous + refund.amount_minor
        if total > order.amount_minor:
            raise AccountAPIError("payment_provider_mismatch", status_code=503)
        order.refunded_minor = max(order.refunded_minor, total)
        transaction.add(
            YooKassaRefund(
                id=refund.id, order_id=order.id, amount_minor=refund.amount_minor, recorded_at=self.clock()
            )
        )

    @staticmethod
    def _payload(order: YooKassaOrder, url: str | None = None) -> dict:
        return {
            "order_id": order.id,
            "status": order.status,
            "confirmation_url": confirmation_url(url) if order.status == "pending" else None,
        }
