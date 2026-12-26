"""The read-only ``/v1/internal/ops/summary`` aggregate for the staff panel."""

from __future__ import annotations

import re
import uuid
from datetime import UTC, datetime, timedelta

from app.config import Settings
from app.db.models import (
    Account,
    AccountDeletionJob,
    Base,
    BillingCustomer,
    PushDevice,
    PushNotificationJob,
    Subscription,
    VendorBudgetAuthority,
)
from app.db.models import Session as AccountSession
from app.db.repository import AccountRepository
from app.main import create_app
from app.services.entitlements import EntitlementService, QuotaPolicy
from app.services.ops_summary import OpsSummaryService
from app.services.vendor_budgets import PlantNetBudgetPolicy, VendorBudgetService
from fastapi.testclient import TestClient
from sqlalchemy import select
from sqlalchemy.engine import Engine
from sqlalchemy.orm import Session, sessionmaker

NOW = datetime(2030, 3, 15, 12, 0, tzinfo=UTC)
_UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I)
_SUMMARY = "/v1/internal/ops/summary"


class TestDatabase:
    __test__ = False

    def __init__(self, factory: sessionmaker[Session]):
        self.session_factory = factory

    def ping(self) -> None:
        return None

    def close(self) -> None:
        return None


def _factory(engine: Engine) -> sessionmaker[Session]:
    return sessionmaker(bind=engine, class_=Session, autoflush=False, expire_on_commit=False)


def _settings(**extra: str) -> Settings:
    return Settings.from_env(
        {
            "ENVIRONMENT": "test",
            "AUTH_PROVIDER_MODE": "mock",
            "ACCOUNT_ISSUER": "http://beta-account-api:8000",
            "ACCOUNT_AUDIENCE": "plantdiseases-app",
            "ACCOUNT_DATABASE_URL": (
                "postgresql+psycopg://beta:synthetic-test-only@beta-postgres/plantdisease_beta"
            ),
            "ACCOUNT_ALLOW_EPHEMERAL_KEYS": "true",
            **extra,
        }
    )


def _account(factory: sessionmaker[Session], nickname: str) -> tuple[uuid.UUID, uuid.UUID]:
    account_id, actor_id = uuid.uuid4(), uuid.uuid4()
    with factory.begin() as session:
        session.add(
            Account(
                id=account_id,
                community_actor_id=actor_id,
                nickname=nickname,
                normalized_nickname=nickname.lower(),
                primary_provider="email",
                primary_provider_display_name="Private account",
                authorization_version=1,
                state="active",
            )
        )
    return account_id, actor_id


def _subscription(
    factory: sessionmaker[Session],
    account_id: uuid.UUID,
    *,
    product: str,
    status: str,
    created_at: datetime,
    expires_at: datetime,
) -> tuple[uuid.UUID, uuid.UUID]:
    customer_id, purchase_id = uuid.uuid4(), uuid.uuid4()
    with factory.begin() as session:
        session.add(BillingCustomer(id=customer_id, account_id=account_id))
        session.flush()
        session.add(
            Subscription(
                billing_customer_id=customer_id,
                product_id=product,
                purchase_id=purchase_id,
                sandbox=False,
                start_at=created_at,
                expires_at=expires_at,
                auto_renewing=True,
                payment_state=1,
                acknowledgement_state="ACKNOWLEDGED",
                order_id="private-order-7c1d",
                price_currency_code="RUB",
                price_amount_micros=199_000_000,
                status=status,
                verified_at=created_at,
                reconcile_attempted_at=created_at,
                created_at=created_at,
                updated_at=created_at,
            )
        )
    return customer_id, purchase_id


def _session(
    factory: sessionmaker[Session],
    account_id: uuid.UUID,
    *,
    last_used: datetime,
    revoked: bool = False,
) -> set[str]:
    session_id, installation_id = uuid.uuid4(), uuid.uuid4()
    with factory.begin() as session:
        session.add(
            AccountSession(
                id=session_id,
                account_id=account_id,
                installation_id=installation_id,
                created_at=last_used - timedelta(hours=1),
                last_used_at=last_used,
                idle_expires_at=last_used + timedelta(days=30),
                absolute_expires_at=last_used + timedelta(days=90),
                revoked_at=last_used + timedelta(minutes=5) if revoked else None,
            )
        )
    return {str(session_id), str(installation_id)}


def _snapshot(factory: sessionmaker[Session]) -> dict[str, list[tuple]]:
    with factory() as session:
        return {
            table.name: sorted(
                (tuple(str(value) for value in row) for row in session.execute(select(table))),
            )
            for table in Base.metadata.sorted_tables
        }


def _seeded(engine: Engine):
    factory = _factory(engine)
    repository = AccountRepository(factory)
    with factory.begin() as session:
        session.add(VendorBudgetAuthority(id=uuid.uuid4(), provider="plantnet"))
    first_account, first_actor = _account(factory, "OpsFern")
    second_account, second_actor = _account(factory, "OpsMoss")
    secrets = {str(first_account), str(first_actor), str(second_account), str(second_actor)}
    for account_id, product, status, created, expires in (
        (first_account, "plantdiseases_pro_monthly", "active", NOW - timedelta(days=2),
         NOW + timedelta(days=28)),
        # Stored as active, but lapsed: reported as expired.
        (second_account, "plantdiseases_pro_yearly", "active", NOW - timedelta(days=400),
         NOW - timedelta(days=35)),
    ):
        secrets.update(
            str(value)
            for value in _subscription(
                factory, account_id, product=product, status=status,
                created_at=created, expires_at=expires,
            )
        )
    # Activity: the first account used a session 2 hours ago (and another 20
    # days ago); the second only 5 days ago, on a session since revoked.
    secrets |= _session(factory, first_account, last_used=NOW - timedelta(hours=2))
    secrets |= _session(factory, first_account, last_used=NOW - timedelta(days=20))
    secrets |= _session(factory, second_account, last_used=NOW - timedelta(days=5), revoked=True)
    third_account, third_actor = _account(factory, "OpsIvy")
    secrets |= {str(third_account), str(third_actor)}
    secrets |= _session(factory, third_account, last_used=NOW - timedelta(days=45))
    with factory.begin() as session:
        session.get(Account, third_account).created_at = NOW - timedelta(days=3)
        job = AccountDeletionJob(
            account_id=third_account, community_actor_id=third_actor,
            created_at=NOW - timedelta(days=1),
        )
        session.add(job)
        session.flush()
        secrets.add(str(job.id))
    # Push: two registered devices (one since disabled) and two queued
    # wake-ups, one of them waiting after a failure.
    for account_id, disabled, state, error, age in (
        (first_account, False, "pending", None, timedelta(seconds=40)),
        (second_account, True, "retry", "fcm_unavailable", timedelta(minutes=10)),
    ):
        session_id = uuid.uuid4()
        secrets |= {str(session_id)}
        with factory.begin() as session:
            session.add(
                AccountSession(
                    id=session_id,
                    account_id=account_id,
                    installation_id=uuid.uuid4(),
                    created_at=NOW - timedelta(days=60),
                    last_used_at=NOW - timedelta(days=60),
                    idle_expires_at=NOW,
                    absolute_expires_at=NOW + timedelta(days=90),
                )
            )
            session.flush()
            session.add(
                PushDevice(
                    account_id=account_id,
                    session_id=session_id,
                    token_ciphertext=b"private-device-token-" + session_id.bytes,
                    token_fingerprint=(session_id.bytes * 2),
                    disabled_at=NOW if disabled else None,
                )
            )
            session.add(
                PushNotificationJob(
                    account_id=account_id,
                    kind="forum_activity",
                    state=state,
                    attempt_count=0 if state == "pending" else 3,
                    requested_at=NOW - age,
                    next_attempt_at=NOW,
                    last_error_code=error,
                )
            )
    entitlements = EntitlementService(
        repository=repository,
        rustore_client=None,
        notification_decoder=None,
        allowed_products=("plantdiseases_pro_monthly", "plantdiseases_pro_yearly"),
        allow_sandbox=False,
        quota_policy=QuotaPolicy(
            version="ops-test-v1",
            free={"gamma_analysis": 2, "frontier_analysis": 0, "plant_identification": 4,
                  "ai_doctor": 3, "care_plan": 5, "live_scan": 1},
            pro={"gamma_analysis": 9, "frontier_analysis": 3, "plant_identification": 3,
                 "ai_doctor": 15, "care_plan": 20, "live_scan": 4},
        ),
        clock=lambda: NOW,
    )
    # The first account holds PRO (limit 9); the second is free (limit 2).
    for actor, feature, count in (
        (first_actor, "gamma_analysis", 3),
        (second_actor, "gamma_analysis", 3),  # third one denied
        (second_actor, "frontier_analysis", 1),  # pro_required denial
        (second_actor, "ai_doctor", 1),
    ):
        for _ in range(count):
            request_id = uuid.uuid4()
            secrets.add(str(request_id))
            entitlements.consume(actor_id=actor, feature=feature, request_id=request_id)
    policy = PlantNetBudgetPolicy(
        version="plantnet-ops", daily_attempt_limit=50, attempt_cost_micros=2_000,
        daily_cost_limit_micros=1_000_000,
    )
    budgets = VendorBudgetService(repository=repository, policy=policy, clock=lambda: NOW)
    for _ in range(3):
        request_id = uuid.uuid4()
        secrets.add(str(request_id))
        budgets.reserve_plantnet_attempt(request_id=request_id)
    yesterday = VendorBudgetService(
        repository=repository, policy=policy, clock=lambda: NOW - timedelta(days=1)
    )
    yesterday.reserve_plantnet_attempt(request_id=uuid.uuid4())
    service = OpsSummaryService(
        repository=repository,
        quota_policy=entitlements.quota_policy,
        plantnet_policy=policy,
        billing_enabled=entitlements.billing_available,
        clock=lambda: NOW,
        push_state="configured",
    )
    return factory, service, secrets


def test_route_requires_the_internal_service_token(db_engine: Engine):
    factory, service, _secrets = _seeded(db_engine)
    application = create_app(
        _settings(), database=TestDatabase(factory), ops_summary_service=service
    )
    with TestClient(application) as client:
        missing = client.get(_SUMMARY)
        wrong = client.get(_SUMMARY, headers={"X-Internal-Service-Token": "x" * 40})
        bearer = client.get(_SUMMARY, headers={"Authorization": "Bearer " + "x" * 40})
        high_byte = client.get(_SUMMARY, headers={"X-Internal-Service-Token": b"\xe9" * 40})
    for response in (missing, wrong, bearer, high_byte):
        assert response.status_code == 401
        assert response.json() == {"error": {"code": "auth_required"}}
        assert response.headers["Cache-Control"] == "no-store"


def test_summary_counts_seeded_data_without_identifiers(db_engine: Engine):
    factory, service, secrets = _seeded(db_engine)
    application = create_app(
        _settings(), database=TestDatabase(factory), ops_summary_service=service
    )
    before = _snapshot(factory)
    with TestClient(application) as client:
        headers = {"X-Internal-Service-Token": application.state.internal_service_token}
        response = client.get(_SUMMARY, headers=headers)
        again = client.get(_SUMMARY, headers=headers)
    assert response.status_code == 200, response.text
    assert response.headers["Cache-Control"] == "no-store"
    assert again.json() == response.json()
    # Reading reserved, consumed and wrote nothing.
    assert _snapshot(factory) == before

    body = response.json()
    assert set(body) == {
        "generated_at", "subscriptions", "plantnet_budget", "feature_limits",
        "feature_usage_today", "active_accounts", "signups_by_day", "deletions_by_day",
        "push",
    }
    assert body["generated_at"] == int(NOW.timestamp())
    assert body["push"] == {
        "state": "configured",
        "devices": 1,
        "queued": 2,
        "retrying": 1,
        "oldest_queued_seconds": 600,
        "errors": [{"code": "fcm_unavailable", "n": 1}],
    }

    subscriptions = body["subscriptions"]
    assert subscriptions["billing_enabled"] is False
    assert subscriptions["total"] == 2
    assert subscriptions["by_state"] == [
        {"state": "active", "n": 1}, {"state": "expired", "n": 1},
    ]
    assert subscriptions["by_plan"] == [
        {"plan": "plantdiseases_pro_monthly", "n": 1},
        {"plan": "plantdiseases_pro_yearly", "n": 1},
    ]
    new_by_day = subscriptions["new_by_day"]
    assert len(new_by_day) == 30
    assert new_by_day[0]["day"] == "2030-02-14"
    assert new_by_day[-1]["day"] == "2030-03-15"
    assert {item["day"]: item["n"] for item in new_by_day if item["n"]} == {"2030-03-13": 1}

    budget = body["plantnet_budget"]
    assert {key: value for key, value in budget.items() if key != "history"} == {
        "usage_date": "2030-03-15",
        "attempts_used": 3,
        "attempt_limit": 50,
        "cost_exposure_micros": 6_000,
        "cost_limit_micros": 1_000_000,
        "configured": True,
    }
    assert len(budget["history"]) == 30
    assert budget["history"][-1] == {
        "day": "2030-03-15", "attempts_used": 3, "cost_exposure_micros": 6_000,
    }
    assert budget["history"][-2] == {
        "day": "2030-03-14", "attempts_used": 1, "cost_exposure_micros": 2_000,
    }
    assert sum(item["attempts_used"] for item in budget["history"]) == 4

    limits = {(item["feature"], item["plan"]): item["daily_limit"] for item in body["feature_limits"]}
    assert len(limits) == 12
    assert limits[("gamma_analysis", "free")] == 2
    assert limits[("gamma_analysis", "pro")] == 9
    assert limits[("frontier_analysis", "free")] == 0

    usage = {item["feature"]: item for item in body["feature_usage_today"]}
    assert usage["gamma_analysis"] == {
        "feature": "gamma_analysis", "used": 5, "accounts": 2, "denied": 1,
    }
    assert usage["frontier_analysis"] == {
        "feature": "frontier_analysis", "used": 0, "accounts": 0, "denied": 1,
    }
    assert usage["ai_doctor"] == {"feature": "ai_doctor", "used": 1, "accounts": 1, "denied": 0}
    assert usage["care_plan"] == {"feature": "care_plan", "used": 0, "accounts": 0, "denied": 0}

    # Distinct accounts by last session use; a revoked session still counts.
    assert body["active_accounts"] == {"d1": 1, "d7": 2, "d30": 2}
    signups = body["signups_by_day"]
    deletions = body["deletions_by_day"]
    assert [item["day"] for item in signups] == [item["day"] for item in new_by_day]
    assert [item["day"] for item in deletions] == [item["day"] for item in new_by_day]
    assert all(set(item) == {"day", "n"} for item in signups + deletions)
    assert {item["day"]: item["n"] for item in deletions if item["n"]} == {"2030-03-14": 1}
    assert {item["day"]: item["n"] for item in signups if item["n"]} == {"2030-03-12": 1}

    text = response.text
    assert _UUID.search(text) is None
    for secret in secrets | {"private-order-7c1d", "OpsFern", "OpsMoss", "OpsIvy", "RUB"}:
        assert secret not in text


def test_default_wiring_reports_disabled_budget_and_empty_billing(db_engine: Engine):
    factory = _factory(db_engine)
    application = create_app(_settings(), database=TestDatabase(factory))
    with TestClient(application) as client:
        response = client.get(
            _SUMMARY,
            headers={"X-Internal-Service-Token": application.state.internal_service_token},
        )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["subscriptions"]["total"] == 0
    assert body["subscriptions"]["by_state"] == []
    assert body["subscriptions"]["billing_enabled"] is False
    assert all(item["n"] == 0 for item in body["subscriptions"]["new_by_day"])
    budget = body["plantnet_budget"]
    assert budget["configured"] is False
    assert budget["attempt_limit"] is None and budget["cost_limit_micros"] is None
    assert budget["attempts_used"] == 0 and len(budget["history"]) == 30
    free = {
        item["feature"]: item["daily_limit"]
        for item in body["feature_limits"]
        if item["plan"] == "free"
    }
    assert free == {
        "gamma_analysis": 15, "frontier_analysis": 5, "plant_identification": 30,
        "ai_doctor": 15, "care_plan": 30, "live_scan": 3,
    }
    assert [item["feature"] for item in body["feature_usage_today"]] == [
        "gamma_analysis", "frontier_analysis", "plant_identification", "ai_doctor", "care_plan",
        "live_scan",
    ]
    assert body["push"] == {
        "state": "disabled",
        "devices": 0,
        "queued": 0,
        "retrying": 0,
        "oldest_queued_seconds": None,
        "errors": [],
    }


def test_unreadable_database_is_a_redacted_503(db_engine: Engine):
    factory = _factory(db_engine)
    with db_engine.begin() as connection:
        connection.exec_driver_sql("DROP TABLE vendor_budget_receipts")
        connection.exec_driver_sql("DROP TABLE vendor_budget_daily")
    service = OpsSummaryService(
        repository=AccountRepository(factory),
        quota_policy=QuotaPolicy.default(),
        plantnet_policy=None,
        billing_enabled=False,
    )
    with factory.begin() as session:
        session.add(VendorBudgetAuthority(id=uuid.uuid4(), provider="plantnet"))
    application = create_app(
        _settings(), database=TestDatabase(factory), ops_summary_service=service
    )
    with TestClient(application) as client:
        response = client.get(
            _SUMMARY,
            headers={"X-Internal-Service-Token": application.state.internal_service_token},
        )
    assert response.status_code == 503
    assert response.json() == {"error": {"code": "service_unavailable"}}


def test_route_is_hidden_from_the_public_contract(db_engine: Engine):
    application = create_app(_settings(), database=TestDatabase(_factory(db_engine)))
    assert _SUMMARY not in application.openapi()["paths"]
