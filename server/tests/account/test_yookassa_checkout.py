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
from app.billing.yookassa import OFFERS, Offer, VerifiedPayment, VerifiedRefund
from app.config import Settings
from app.db.database import Database
from app.db.models import Account, BillingCustomer, Subscription, YooKassaOrder, YooKassaRefund
from app.db.repository import AccountRepository
from app.main import create_app
from app.services.yookassa_checkout import YooKassaCheckout
from fastapi.testclient import TestClient
from sqlalchemy import func, inspect, select
from sqlalchemy.engine import make_url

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


def _request(period: str = "month") -> dict[str, str]:
    return {"plan": "pro", "period": period, "request_id": str(uuid.uuid4())}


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
    assert client.post(PAYMENTS, headers=headers, json={**request, "plan": "plus"}).status_code == 422
    assert client.post(PAYMENTS, headers=headers, json={**request, "period": "week"}).status_code == 422

    started = client.post(PAYMENTS, headers=headers, json=request)
    assert started.status_code == 200, started.text
    checkout = started.json()
    assert checkout["status"] == "pending"
    assert checkout["confirmation_url"] == "https://yoomoney.ru/checkout"
    order_url = f"{PAYMENTS}/{checkout['order_id']}"
    assert client.post(PAYMENTS, headers=headers, json=_request()).json() == checkout
    assert client.post(PAYMENTS, headers=headers, json=_request("year")).status_code == 409
    assert provider.create_calls == 1
    assert client.get(order_url).status_code == 401
    assert client.get(order_url, headers=headers).status_code == 200
    assert client.get(order_url, headers=headers).json()["status"] == "pending"

    payment_id, payment = next(iter(provider.payments.items()))
    assert payment.amount_minor == OFFERS["month"].amount_minor
    assert _notify(client, "payment.succeeded", payment_id, status="succeeded", paid=True).status_code == 200
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"
    provider.payments[payment_id] = replace(payment, status="waiting_for_capture", paid=True)
    assert client.get(order_url, headers=headers).json()["status"] == "waiting_for_capture"
    assert client.get("/v1/entitlements", headers=headers).json()["plan"] == "free"

    provider.payments[payment_id] = replace(payment, status="succeeded", paid=True)
    assert _notify(client, "payment.succeeded", payment_id).status_code == 200
    after = client.get("/v1/entitlements", headers=headers).json()
    assert after["plan"] == "pro"
    assert after["auto_renewing"] is False
    assert after["billing_available"] is False
    assert after["quotas"][0]["daily_limit"] == 30
    assert _notify(client, "payment.succeeded", payment_id).status_code == 200
    assert client.get(order_url, headers=headers).json()["confirmation_url"] is None
    assert client.get("/v1/entitlements", headers=headers).json()["valid_until"] == after["valid_until"]
    assert client.post(PAYMENTS, headers=headers, json=_request()).status_code == 409
    with state.entitlement_service.repository.transaction() as transaction:
        assert transaction.scalar(select(func.count()).select_from(YooKassaOrder)) == 1

    # A different real signed account receives the same response as for a missing order.
    second = _sign_up(client, "OtherFern", "mock-yandex-existing")
    assert client.get(order_url, headers=second).status_code == 404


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
    assert purchased["quotas"][0]["remaining"] == 29
    clock = service.clock
    service.clock = lambda: datetime.fromisoformat(purchased["valid_until"])
    assert service.get_entitlements(signed)["plan"] == "free"
    service.clock = clock

    for amount in (100, payment.amount_minor - 100):
        refund_id = uuid.uuid4()
        provider.refunds[refund_id] = VerifiedRefund(refund_id, payment_id, True, "succeeded", amount, "RUB")
        assert _notify(client, "refund.succeeded", refund_id).status_code == 200
        assert _notify(client, "refund.succeeded", refund_id).status_code == 200
        plan = client.get("/v1/entitlements", headers=headers).json()
        assert plan["plan"] == ("pro" if amount == 100 else "free")
    assert plan["quotas"][0]["remaining"] == 14
    with service.repository.transaction() as transaction:
        assert transaction.scalar(select(func.count()).select_from(YooKassaRefund)) == 2
        customer = transaction.scalar(
            select(BillingCustomer).where(BillingCustomer.account_id == signed.account_id)
        )
        now = service.clock()
        transaction.add(
            Subscription(
                billing_customer_id=customer.id,
                product_id="plantdiseases_pro_monthly",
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

    assert client.post(PAYMENTS, headers=headers, json=_request()).status_code == 409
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
    assert OFFERS["month"].access_until(start) == leap_day
    assert OFFERS["year"].access_until(leap_day) == datetime(2029, 2, 28, 12, tzinfo=UTC)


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
    now = datetime.now(UTC)
    try:
        assert inspect(database.engine).get_table_names() == []
        command.upgrade(config, "0011_community_roles_rewards")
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
        command.upgrade(config, "head")

        barrier = Barrier(2)

        class ParallelSandbox(_Sandbox):
            def create_payment(self, *, order_id: uuid.UUID, offer: Offer) -> uuid.UUID:
                barrier.wait(timeout=10)
                return super().create_payment(order_id=order_id, offer=offer)

        provider = ParallelSandbox()
        checkout = YooKassaCheckout(repository, provider, clock=lambda: now)

        def start_new_request(_worker):
            return checkout.start(account_id, plan="pro", period="month", request_id=uuid.uuid4())

        with ThreadPoolExecutor(max_workers=2) as pool:
            first, second = list(pool.map(start_new_request, range(2)))
        assert first == second
        assert provider.create_calls == 2 and len(provider.payments) == 1
        payment_id, payment = next(iter(provider.payments.items()))
        provider.payments[payment_id] = replace(payment, paid=True, status="succeeded")
        with ThreadPoolExecutor(max_workers=2) as pool:
            list(pool.map(lambda _: checkout.notify("payment.succeeded", payment_id), range(2)))
        with repository.transaction() as transaction:
            records = list(transaction.scalars(select(YooKassaOrder)))
            assert [record.access_until for record in records] == [OFFERS["month"].access_until(now)]

        command.downgrade(config, "0011_community_roles_rewards")
        tables = set(inspect(database.engine).get_table_names())
        assert {"subscriptions", "feature_usage"} <= tables
        assert not {"yookassa_orders", "yookassa_refunds"} & tables
        with repository.transaction() as transaction:
            assert transaction.get(Account, account_id) is not None
    finally:
        database.close()
