from __future__ import annotations

import os
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from datetime import UTC, datetime, timedelta
from pathlib import Path
from threading import Barrier

import pytest
from alembic import command
from alembic.config import Config
from app.billing.yookassa import OFFERS, Offer, VerifiedPayment, VerifiedRefund, YooKassaProviderUnavailable
from app.config import Settings
from app.db.database import Database
from app.db.models import (
    Account,
    BillingCustomer,
    FeatureUsage,
    PlanGrant,
    Subscription,
    YooKassaOrder,
    YooKassaRefund,
)
from app.db.repository import AccountRepository
from app.main import create_app
from app.services.yookassa_checkout import YooKassaCheckout
from fastapi.testclient import TestClient
from sqlalchemy import func, inspect, select
from sqlalchemy.engine import make_url

from account_plans import sanitize_lookup
from tests.account.test_entitlements import MONTHLY, PLUS_YEARLY

PAYMENTS = "/v1/billing/yookassa/payments"
HOOK = "/v1/billing/yookassa/notifications"


class _Sandbox:
    merchant_id = "sandbox-test"

    def __init__(self):
        self.payments = {}
        self.refunds = {}
        self.create_calls = 0

    def create_payment(self, *, order_id: uuid.UUID, offer: Offer) -> uuid.UUID:
        self.create_calls += 1
        payment_id = uuid.uuid5(uuid.NAMESPACE_OID, str(order_id))
        self.payments.setdefault(
            payment_id,
            VerifiedPayment(
                payment_id,
                order_id,
                self.merchant_id,
                True,
                "pending",
                False,
                offer.amount_minor,
                offer.currency,
                0,
                "https://yoomoney.ru/checkout",
            ),
        )
        return payment_id

    def get_payment(self, payment_id: uuid.UUID) -> VerifiedPayment:
        return self.payments[payment_id]

    def reconcile_payment(self, *, order_id: uuid.UUID, payment_id: uuid.UUID | None) -> VerifiedPayment | None:
        return next((payment for payment in self.payments.values() if payment.order_id == order_id), None)

    def get_refund(self, refund_id: uuid.UUID) -> VerifiedRefund:
        return self.refunds[refund_id]


def _sign_up(client: TestClient, nickname: str, token: str = "mock-yandex-new") -> dict[str, str]:
    installation = str(uuid.uuid4())
    exchange = client.post(
        "/v1/auth/yandex/exchange",
        json={"provider_access_token": token, "installation_id": installation},
    )
    proof = {
        "pending_signup_token": exchange.json()["pending_signup_token"],
        "completion_id": str(uuid.uuid4()),
        "installation_id": installation,
    }
    completion = client.post("/v1/auth/signup/complete", json={**proof, "nickname": nickname})
    assert completion.status_code == 201, completion.text
    assert client.post("/v1/auth/signup/confirm", json=proof).status_code == 204
    return {"Authorization": f"Bearer {completion.json()['access_token']}"}


def _request(period: str = "month", plan: str = "pro") -> dict[str, str]:
    return {"plan": plan, "period": period, "request_id": str(uuid.uuid4())}


def _notify(client: TestClient, event: str, object_id: uuid.UUID, **payload):
    return client.post(
        HOOK, json={"type": "notification", "event": event, "object": {"id": str(object_id), **payload}}
    )


@pytest.fixture
def sandbox(db_engine):
    settings = replace(Settings.from_env(), yookassa_sandbox_enabled=True)
    database = Database(settings.database_url, engine=db_engine)
    provider = _Sandbox()
    application = create_app(settings, database=database, yookassa_sandbox_provider=provider)
    with TestClient(application) as client:
        yield client, provider, application.state


def test_off_and_production_refuse_checkout_without_provider_io(db_engine, monkeypatch):
    monkeypatch.setenv("YOOKASSA_MODE", "production")
    settings = Settings.from_env()
    assert settings.yookassa_sandbox_enabled is False
    monkeypatch.setenv("YOOKASSA_MODE", "sandbox")
    settings = Settings.from_env()
    assert settings.yookassa_sandbox_enabled is True
    database = Database(settings.database_url, engine=db_engine)
    application = create_app(settings, database=database)
    with TestClient(application) as client:
        assert client.post(PAYMENTS, json=_request()).status_code == 401
        headers = _sign_up(client, "DisabledFern")
        response = client.post(PAYMENTS, headers=headers, json=_request())
        assert response.status_code == 503
        assert response.json()["error"]["code"] == "yookassa_unavailable"
        assert _notify(client, "payment.succeeded", uuid.uuid4()).status_code == 503
        assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"

    provider = _Sandbox()
    # Even explicit test injection cannot turn checkout on in production.
    with pytest.MonkeyPatch.context() as patch:
        patch.setattr("app.main.load_internal_service_token", lambda _: None)
        patch.setattr("app.main.build_account_service", lambda *args, **kwargs: None)
        production = create_app(
            replace(settings, environment="production"),
            providers=application.state.providers,
            database=database,
            yookassa_sandbox_provider=provider,
        )
    assert production.state.yookassa_checkout is None
    assert provider.create_calls == 0


def test_canonical_status_only_owner_and_idempotency(sandbox):
    client, provider, state = sandbox
    headers = _sign_up(client, "PayingFern")
    request = _request()
    assert client.post(PAYMENTS, headers=headers, json={**request, "amount_minor": 1}).status_code == 422
    assert client.post(PAYMENTS, headers=headers, json={**request, "plan": "free"}).status_code == 422
    assert client.post(PAYMENTS, headers=headers, json={**request, "period": "week"}).status_code == 422

    started = client.post(PAYMENTS, headers=headers, json=request)
    assert started.status_code == 200, started.text
    checkout = started.json()
    assert checkout["status"] == "pending"
    assert checkout["confirmation_url"] == "https://yoomoney.ru/checkout"
    assert checkout["amount_minor"] == OFFERS["pro", "month"].amount_minor
    assert (checkout["currency"], checkout["plan"], checkout["period"]) == ("RUB", "pro", "month")
    order_url = f"{PAYMENTS}/{checkout['order_id']}"
    assert client.post(PAYMENTS, headers=headers, json=_request()).json() == checkout
    assert client.post(PAYMENTS, headers=headers, json=_request("year")).status_code == 409
    assert provider.create_calls == 1
    assert client.get(order_url).status_code == 401
    assert client.get(order_url, headers=headers).status_code == 200
    assert client.get(order_url, headers=headers).json()["status"] == "pending"

    payment_id, payment = next(iter(provider.payments.items()))
    assert payment.amount_minor == OFFERS["pro", "month"].amount_minor
    assert _notify(client, "payment.succeeded", payment_id, status="succeeded", paid=True).status_code == 200
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"
    provider.payments[payment_id] = replace(payment, status="waiting_for_capture", paid=True)
    assert client.get(order_url, headers=headers).json()["status"] == "waiting_for_capture"
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"

    provider.payments[payment_id] = replace(payment, status="succeeded", paid=True)
    assert _notify(client, "payment.succeeded", payment_id).status_code == 200
    after = client.get("/v1/entitlements", headers=headers).json()
    assert after["plan"] == "pro"
    assert after["rustore_active"] is False
    assert after["auto_renewing"] is False
    assert after["billing_available"] is False
    assert after["quotas"][0]["daily_limit"] == 60
    assert _notify(client, "payment.succeeded", payment_id).status_code == 200
    assert client.get(order_url, headers=headers).json()["confirmation_url"] is None
    assert client.get("/v1/entitlements", headers=headers).json()["valid_until"] == after["valid_until"]
    assert client.post(PAYMENTS, headers=headers, json=_request()).status_code == 409
    with state.entitlement_service.repository.transaction() as transaction:
        assert transaction.scalar(select(func.count()).select_from(YooKassaOrder)) == 1

    # A different real signed account receives the same response as for a missing order.
    second = _sign_up(client, "OtherFern", "mock-yandex-existing")
    assert client.get(order_url, headers=second).status_code == 404


def test_settled_order_reads_from_the_ledger_while_the_provider_is_down(sandbox, monkeypatch):
    client, provider, _state = sandbox
    headers = _sign_up(client, "OutageFern")
    request = _request()
    order_url = f"{PAYMENTS}/{client.post(PAYMENTS, headers=headers, json=request).json()['order_id']}"
    payment_id, payment = next(iter(provider.payments.items()))

    def unavailable(_payment_id):
        raise YooKassaProviderUnavailable

    # An open order cannot be answered without the provider.
    with monkeypatch.context() as outage:
        outage.setattr(provider, "get_payment", unavailable)
        pending = client.get(order_url, headers=headers)
        assert pending.status_code == 503
        assert pending.json()["error"]["code"] == "payment_provider_unavailable"

    provider.payments[payment_id] = replace(payment, status="succeeded", paid=True)
    assert _notify(client, "payment.succeeded", payment_id).status_code == 200
    monkeypatch.setattr(provider, "get_payment", unavailable)
    settled = client.get(order_url, headers=headers)
    assert settled.status_code == 200, settled.text
    assert (settled.json()["status"], settled.json()["confirmation_url"]) == ("succeeded", None)
    # The same request replayed is answered the same way, and access is unchanged.
    assert client.post(PAYMENTS, headers=headers, json=request).json() == settled.json()
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "pro"


def test_stale_reservation_with_no_payment_is_closed_before_new_offer(sandbox, monkeypatch):
    client, provider, state = sandbox
    headers = _sign_up(client, "RetryFern")
    now = datetime(2026, 8, 26, tzinfo=UTC)
    state.yookassa_checkout.clock = lambda: now
    first_request = _request()
    def unavailable(**kwargs):
        raise YooKassaProviderUnavailable

    with monkeypatch.context() as patch:
        patch.setattr(provider, "create_payment", unavailable)
        assert client.post(PAYMENTS, headers=headers, json=first_request).status_code == 503
    reserved = client.get(f"{PAYMENTS}/current", headers=headers).json()
    assert reserved["status"] == "pending"
    now += timedelta(hours=23)
    replacement = client.post(PAYMENTS, headers=headers, json=_request("year", "plus")).json()
    assert replacement["order_id"] != reserved["order_id"]
    assert replacement["period"] == "year"
    assert client.post(PAYMENTS, headers=headers, json=first_request).json()["status"] == "canceled"
    assert provider.create_calls == len(provider.payments) == 1


def test_unacknowledged_payment_is_recovered_without_new_submission(sandbox, monkeypatch):
    client, provider, state = sandbox
    headers = _sign_up(client, "RecoverFern")
    other = _sign_up(client, "SeparateFern", "mock-yandex-existing")
    now = datetime(2026, 8, 26, tzinfo=UTC)
    state.yookassa_checkout.clock = lambda: now
    state.entitlement_service.clock = lambda: now
    create = provider.create_payment

    def lose_reply(**kwargs):
        create(**kwargs)
        raise YooKassaProviderUnavailable

    with monkeypatch.context() as patch:
        patch.setattr(provider, "create_payment", lose_reply)
        assert client.post(PAYMENTS, headers=headers, json=_request()).status_code == 503
    now += timedelta(hours=23)
    assert client.get(f"{PAYMENTS}/current", headers=other).json() is None
    recovered = client.get(f"{PAYMENTS}/current", headers=headers).json()
    assert recovered["status"] == "pending"
    assert recovered["confirmation_url"]
    assert client.post(PAYMENTS, headers=headers, json=_request("year")).status_code == 409
    payment_id, payment = next(iter(provider.payments.items()))
    provider.payments[payment_id] = replace(payment, status="succeeded", paid=True)
    assert client.get(f"{PAYMENTS}/current", headers=headers).json()["status"] == "succeeded"
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "pro"
    assert provider.create_calls == len(provider.payments) == 1


def test_inconclusive_reconciliation_keeps_order_until_a_terminal_provider_result(sandbox, monkeypatch):
    client, provider, state = sandbox
    headers = _sign_up(client, "VerifyFern")
    now = datetime(2026, 8, 26, tzinfo=UTC)
    state.yookassa_checkout.clock = lambda: now
    assert client.post(PAYMENTS, headers=headers, json=_request()).status_code == 200
    now += timedelta(hours=23)

    def inconclusive(**kwargs):
        raise YooKassaProviderUnavailable

    with monkeypatch.context() as patch:
        patch.setattr(provider, "reconcile_payment", inconclusive)
        response = client.post(PAYMENTS, headers=headers, json=_request("year"))
        assert response.status_code == 503
        assert response.json()["error"]["code"] == "payment_reconciliation_required"
        assert provider.create_calls == 1

    payment_id, payment = next(iter(provider.payments.items()))
    provider.payments[payment_id] = replace(payment, status="canceled")
    assert client.post(PAYMENTS, headers=headers, json=_request("year")).json()["period"] == "year"
    assert sum(item.status in {"pending", "waiting_for_capture"} for item in provider.payments.values()) == 1


@pytest.mark.parametrize(
    "changes",
    [
        {"amount_minor": 1},
        {"currency": "USD"},
        {"test": False},
        {"merchant_id": "different"},
        {"order_id": uuid.UUID(int=0)},
        {"paid": False},
    ],
)
def test_mismatched_canonical_confirmation_never_grants_access(sandbox, changes):
    client, provider, _state = sandbox
    headers = _sign_up(client, "MismatchFern")
    order = client.post(PAYMENTS, headers=headers, json=_request("year")).json()
    payment_id, payment = next(iter(provider.payments.items()))
    provider.payments[payment_id] = replace(payment, **({"status": "succeeded", "paid": True} | changes))
    result = client.get(f"{PAYMENTS}/{order['order_id']}", headers=headers)
    assert result.status_code == 503, result.text
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"


def test_refund_and_expiry_keep_counters_and_do_not_affect_rustore(sandbox):
    client, provider, state = sandbox
    headers = _sign_up(client, "RefundFern")
    signed = state.account_service.authenticate(headers["Authorization"].split()[1])
    service = state.entitlement_service
    first = service.consume(
        actor_id=signed.community_actor_id, feature="gamma_analysis", request_id=uuid.uuid4()
    )
    assert first["remaining"] == 14
    assert client.post(PAYMENTS, headers=headers, json=_request()).status_code == 200
    payment_id, payment = next(iter(provider.payments.items()))
    provider.payments[payment_id] = replace(payment, status="succeeded", paid=True)
    assert _notify(client, "payment.succeeded", payment_id).status_code == 200
    purchased = client.get("/v1/entitlements", headers=headers).json()
    assert purchased["quotas"][0]["remaining"] == 59
    clock = service.clock
    service.clock = lambda: datetime.fromisoformat(purchased["valid_until"])
    assert service.get_entitlements(signed)["plan"] == "free"
    service.clock = clock

    with service.repository.transaction() as transaction:
        customer = transaction.scalar(
            select(BillingCustomer).where(BillingCustomer.account_id == signed.account_id)
        )
        now = service.clock()
        transaction.add(
            Subscription(
                billing_customer_id=customer.id,
                product_id=MONTHLY,
                purchase_id=uuid.uuid4(),
                sandbox=False,
                start_at=now - timedelta(days=1),
                expires_at=now + timedelta(days=12),
                auto_renewing=True,
                payment_state=1,
                acknowledgement_state="ACKNOWLEDGED",
                order_id="legacy",
                price_currency_code="RUB",
                price_amount_micros=399_000_000,
                status="active",
                verified_at=now,
                reconcile_attempted_at=now,
            )
        )

    for amount in (100, payment.amount_minor - 100):
        refund_id = uuid.uuid4()
        provider.refunds[refund_id] = VerifiedRefund(refund_id, payment_id, True, "succeeded", amount, "RUB")
        assert _notify(client, "refund.succeeded", refund_id).status_code == 200
        assert _notify(client, "refund.succeeded", refund_id).status_code == 200
        plan = client.get("/v1/entitlements", headers=headers).json()
        assert plan["plan"] == "pro"
        assert plan["auto_renewing"] is (amount != 100)
    assert plan["quotas"][0]["remaining"] == 59
    with service.repository.transaction() as transaction:
        assert transaction.scalar(select(func.count()).select_from(YooKassaRefund)) == 2

    # The refunded order is closed, and a RuStore subscription does not gate a new checkout.
    assert client.post(PAYMENTS, headers=headers, json=_request()).status_code == 200
    plan = client.get("/v1/entitlements", headers=headers).json()
    assert plan["plan"] == "pro" and plan["auto_renewing"] is True
    service.clock = lambda: now + timedelta(days=13)
    assert service.get_entitlements(signed)["plan"] == "free"


def test_cancel_from_canonical_provider_allows_new_order(sandbox):
    client, provider, _state = sandbox
    headers = _sign_up(client, "CanceledFern")
    checkout = client.post(PAYMENTS, headers=headers, json=_request()).json()
    payment_id, payment = next(iter(provider.payments.items()))
    provider.payments[payment_id] = replace(payment, status="canceled")
    assert _notify(client, "payment.canceled", payment_id).status_code == 200
    assert client.get(f"{PAYMENTS}/{checkout['order_id']}", headers=headers).json()["status"] == "canceled"
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"
    assert (
        client.post(PAYMENTS, headers=headers, json=_request("year")).json()["order_id"]
        != checkout["order_id"]
    )


def test_paid_periods_use_calendar_months_and_years():
    start = datetime(2028, 1, 31, 12, tzinfo=UTC)
    leap_day = datetime(2028, 2, 29, 12, tzinfo=UTC)
    assert OFFERS["plus", "month"].access_until(start) == leap_day
    assert OFFERS["pro", "year"].access_until(leap_day) == datetime(2029, 2, 28, 12, tzinfo=UTC)


def _settle(client, provider, headers, plan: str, period: str = "month") -> VerifiedPayment:
    response = client.post(PAYMENTS, headers=headers, json=_request(period, plan))
    assert response.status_code == 200, response.text
    order_id = uuid.UUID(response.json()["order_id"])
    payment = next(payment for payment in provider.payments.values() if payment.order_id == order_id)
    assert payment.amount_minor == OFFERS[plan, period].amount_minor
    payment = replace(payment, status="succeeded", paid=True)
    provider.payments[payment.id] = payment
    assert _notify(client, "payment.succeeded", payment.id).status_code == 200
    return payment


def _full_refund(client, provider, payment: VerifiedPayment) -> None:
    refund_id = uuid.uuid4()
    provider.refunds[refund_id] = VerifiedRefund(
        refund_id, payment.id, True, "succeeded", payment.amount_minor, payment.currency
    )
    assert _notify(client, "refund.succeeded", refund_id).status_code == 200
    assert _notify(client, "refund.succeeded", refund_id).status_code == 200


@pytest.mark.parametrize(
    ("plan", "period"), [("plus", "month"), ("plus", "year"), ("pro", "month"), ("pro", "year")]
)
def test_free_can_receive_each_of_the_four_sandbox_offers(sandbox, plan, period):
    client, provider, state = sandbox
    headers = _sign_up(client, "FourOffersLeaf")
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"
    _settle(client, provider, headers, plan, period)
    actual = client.get("/v1/entitlements", headers=headers).json()
    assert actual["plan"] == plan
    assert actual["quota_policy_version"] == "launch-2026-12-v4"
    assert [row["daily_limit"] for row in actual["quotas"]] == (
        [30, 10, 60, 30, 60, 7] if plan == "plus" else [60, 20, 120, 60, 120, 15]
    )
    actor = state.account_service.authenticate(headers["Authorization"].split()[1])
    assert state.entitlement_service.plan_for(actor.account_id) == plan


def test_paid_plus_upgrades_to_pro_and_falls_back_after_refund(sandbox):
    client, provider, state = sandbox
    headers = _sign_up(client, "UpgradeLeaf")
    member = state.account_service.authenticate(headers["Authorization"].split()[1])
    plus = _settle(client, provider, headers, "plus", "year")
    before = client.get("/v1/entitlements", headers=headers).json()
    pro = _settle(client, provider, headers, "pro")
    assert client.post(PAYMENTS, headers=headers, json=_request("month", "plus")).status_code == 409
    assert state.entitlement_service.plan_for(member.account_id) == "pro"
    _full_refund(client, provider, pro)
    assert client.get("/v1/entitlements", headers=headers).json()["valid_until"] == before["valid_until"]
    assert state.entitlement_service.plan_for(member.account_id) == "plus"
    _full_refund(client, provider, plus)
    assert state.entitlement_service.plan_for(member.account_id) == "free"


def test_grants_and_refunds_each_leave_independent_access(sandbox):
    client, provider, state = sandbox
    headers = _sign_up(client, "GrantAndPurchaseLeaf")
    admin_headers = _sign_up(client, "PaymentAdminLeaf", "mock-yandex-existing")
    admin = state.account_service.authenticate(admin_headers["Authorization"].split()[1])
    member = state.account_service.authenticate(headers["Authorization"].split()[1])
    state.community_role_service.grant_by_operator(nickname="PaymentAdminLeaf", role="admin")
    grants = state.plan_grant_service
    target = {"actor_id": member.community_actor_id}

    def grant(plan, days):
        return grants.grant(
            **target, plan=plan, days=days, note="fixture", granted_by_actor_id=admin.community_actor_id
        )

    def revoke():
        grants.revoke(**target, note="fixture", revoked_by_actor_id=admin.community_actor_id)

    grant("plus", 5)
    pro = _settle(client, provider, headers, "pro")
    assert sanitize_lookup(grants.lookup(**target))["source"] == "yookassa"
    _full_refund(client, provider, pro)
    assert state.entitlement_service.plan_for(member.account_id) == "plus"
    assert grants.lookup(**target)["source"] == "staff_grant"
    revoke()
    assert state.entitlement_service.plan_for(member.account_id) == "free"

    _settle(client, provider, headers, "plus", "year")
    staff = grant("pro", 2)
    lookup = sanitize_lookup(grants.lookup(**target))
    assert (lookup["plan"], lookup["source"], lookup["purchase"]["plan"]) == ("pro", "staff_grant", "plus")
    clock = state.entitlement_service.clock
    state.entitlement_service.clock = lambda: datetime.fromisoformat(staff["expires_at"])
    assert state.entitlement_service.plan_for(member.account_id) == "plus"
    state.entitlement_service.clock = clock
    revoke()
    assert state.entitlement_service.plan_for(member.account_id) == "plus"
    assert all(row["revoked_at"] for row in grants.lookup(**target)["history"])


def test_postgresql_migration_and_competing_checkouts(monkeypatch):
    raw_url = os.environ.get("YOOKASSA_TEST_POSTGRES_URL")
    if not raw_url:
        pytest.skip("needs a disposable loopback PostgreSQL database")
    url = make_url(raw_url)
    if (
        url.host != "127.0.0.1"
        or url.database != "pd_yookassa_test"
        or url.drivername != "postgresql+psycopg"
    ):
        pytest.fail("configure a disposable PostgreSQL database named pd_yookassa_test on loopback")

    monkeypatch.setenv("ACCOUNT_DATABASE_URL", raw_url)
    monkeypatch.setenv("ACCOUNT_DATABASE_LOCAL", "true")
    root = Path(__file__).resolve().parents[3] / "account-server"
    config = Config(str(root / "alembic.ini"))
    database = Database(raw_url)
    repository = AccountRepository(database.session_factory)
    account_id = uuid.uuid4()
    legacy_id = uuid.uuid4()
    customer_id = uuid.uuid4()
    grant_id = uuid.uuid4()
    usage_id = uuid.uuid4()
    now = datetime.now(UTC)
    try:
        assert inspect(database.engine).get_table_names() == []
        command.upgrade(config, "0015_plan_grants")
        with repository.transaction() as transaction:
            transaction.add(
                Account(
                    id=account_id,
                    community_actor_id=uuid.uuid4(),
                    nickname="ConcurrentFern",
                    normalized_nickname="concurrentfern",
                    primary_provider="yandex",
                    primary_provider_display_name="Synthetic",
                    authorization_version=1,
                    state="active",
                )
            )
            transaction.add(
                Account(
                    id=legacy_id,
                    community_actor_id=uuid.uuid4(),
                    nickname="LegacyFern",
                    normalized_nickname="legacyfern",
                    primary_provider="yandex",
                    primary_provider_display_name="Synthetic",
                    authorization_version=1,
                    state="active",
                )
            )
            transaction.flush()
            transaction.add(BillingCustomer(id=customer_id, account_id=legacy_id))
            transaction.add(
                PlanGrant(
                    id=grant_id,
                    account_id=account_id,
                    plan="plus",
                    granted_at=now,
                    expires_at=now + timedelta(days=3),
                    note="existing grant",
                )
            )
            transaction.add(
                FeatureUsage(
                    id=usage_id,
                    account_id=account_id,
                    feature="gamma_analysis",
                    usage_date=now.date(),
                    used=4,
                )
            )
            transaction.flush()
            transaction.add(
                Subscription(
                    billing_customer_id=customer_id,
                    product_id=PLUS_YEARLY,
                    purchase_id=uuid.uuid4(),
                    sandbox=False,
                    start_at=now - timedelta(days=1),
                    expires_at=now + timedelta(days=30),
                    auto_renewing=True,
                    payment_state=1,
                    acknowledgement_state="ACKNOWLEDGED",
                    order_id="legacy",
                    price_currency_code="RUB",
                    price_amount_micros=1290_000_000,
                    status="active",
                    verified_at=now,
                    reconcile_attempted_at=now,
                )
            )
        command.upgrade(config, "head")
        with repository.transaction() as transaction:
            assert transaction.get(PlanGrant, grant_id).plan == "plus"
            assert transaction.get(FeatureUsage, usage_id).used == 4
            assert transaction.scalar(select(Subscription.product_id)) == PLUS_YEARLY

        barrier = Barrier(2)

        provider = _Sandbox()
        checkout = YooKassaCheckout(repository, provider, clock=lambda: now)

        def start_new_request(_worker):
            barrier.wait(timeout=10)
            return checkout.start(account_id, plan="pro", period="month", request_id=uuid.uuid4())

        with ThreadPoolExecutor(max_workers=2) as pool:
            first, second = list(pool.map(start_new_request, range(2)))
        assert first == second
        assert provider.create_calls == 1 and len(provider.payments) == 1
        payment_id, payment = next(iter(provider.payments.items()))
        provider.payments[payment_id] = replace(payment, status="canceled")
        now += timedelta(hours=23)
        with ThreadPoolExecutor(max_workers=2) as pool:
            replacement, concurrent = list(pool.map(start_new_request, range(2)))
        assert replacement == concurrent and replacement["order_id"] != first["order_id"]
        assert provider.create_calls == len(provider.payments) == 2
        payment_id, payment = next(
            (payment_id, payment) for payment_id, payment in provider.payments.items() if payment.status == "pending"
        )
        provider.payments[payment_id] = replace(payment, paid=True, status="succeeded")
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(lambda _: checkout.notify("payment.succeeded", payment_id), range(2)))
        with repository.transaction() as transaction:
            records = list(transaction.scalars(select(YooKassaOrder).where(YooKassaOrder.status == "succeeded")))
            assert [record.access_until for record in records] == [OFFERS["pro", "month"].access_until(now)]

        command.downgrade(config, "0015_plan_grants")
        tables = set(inspect(database.engine).get_table_names())
        assert {"subscriptions", "feature_usage", "plan_grants"} <= tables
        assert not {"yookassa_orders", "yookassa_refunds"} & tables
        with repository.transaction() as transaction:
            assert transaction.get(Account, account_id) is not None
            assert transaction.get(PlanGrant, grant_id).revoked_at is None
            assert transaction.get(FeatureUsage, usage_id).used == 4
            assert transaction.scalar(select(Subscription.product_id)) == PLUS_YEARLY
    finally:
        database.close()
