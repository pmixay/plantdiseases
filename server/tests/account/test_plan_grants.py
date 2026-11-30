"""Plus and Pro plans an admin grants by hand (``plan_grants``)."""

from __future__ import annotations

import uuid
from datetime import UTC, datetime, timedelta

from app.billing.rustore import RuStorePurchaseNotFound
from app.db.models import CommunityRole, PlanGrant, Subscription
from app.services.entitlements import DEFAULT_FREE_LIMITS, DEFAULT_PRO_LIMITS
from app.services.plan_grants import PlanGrantError, PlanGrantService
from sqlalchemy import func, select

from tests.account import test_account_api
from tests.account.test_account_api import ApiHarness
from tests.account.test_community_roles import _account as _api_account
from tests.account.test_community_roles import _internal
from tests.account.test_entitlements import (
    MONTHLY,
    PLUS_YEARLY,
    _buy,
    _RuStore,
    _service,
)
from tests.account.test_entitlements import _account as _service_account

api = test_account_api.api

_PATHS = (
    ("/v1/internal/plan-grants/lookup", {"nickname": "Anyone"}),
    ("/v1/internal/plan-grants/list", {}),
    (
        "/v1/internal/plan-grants/grant",
        {"nickname": "Anyone", "plan": "pro", "days": 3, "note": "x", "by_actor_id": str(uuid.uuid4())},
    ),
    (
        "/v1/internal/plan-grants/revoke",
        {"nickname": "Anyone", "note": "x", "by_actor_id": str(uuid.uuid4())},
    ),
)


def _post(api: ApiHarness, path: str, body: dict):
    return api.client.post(path, json=body, headers=_internal(api))


def _admin(api: ApiHarness, nickname: str) -> dict:
    account = _api_account(api, nickname)
    api.client.app.state.community_role_service.grant_by_operator(nickname=nickname, role="admin")
    return account


def test_plan_grant_routes_require_the_service_secret_and_stay_out_of_openapi(api: ApiHarness):
    for path, body in _PATHS:
        assert api.client.post(path, json=body).status_code == 401, path
    schema_paths = api.client.app.openapi()["paths"]
    assert not any("plan-grants" in path for path in schema_paths)


def test_only_an_admin_grants_and_the_grant_drives_quotas_and_entitlements(api: ApiHarness):
    admin = _admin(api, "GrantAdmin")
    member = _api_account(api, "GiftedLeaf")
    moderator = _api_account(api, "PlainMod")
    grant = {
        "nickname": "giftedleaf",  # matched case-insensitively, like sign-up
        "plan": "pro",
        "days": 30,
        "note": "Beta tester thank-you",
        "by_actor_id": moderator["actor_id"],
    }
    refused = _post(api, "/v1/internal/plan-grants/grant", grant)
    assert refused.status_code == 403
    assert refused.json()["error"]["code"] == "admin_required"

    granted = _post(api, "/v1/internal/plan-grants/grant", {**grant, "by_actor_id": admin["actor_id"]})
    assert granted.status_code == 200, granted.text
    body = granted.json()
    assert body["actor_id"] == member["actor_id"]
    assert body["plan"] == "pro" and body["active"] is True and body["replaced"] is False
    assert body["granted_by_nickname"] == "GrantAdmin"
    assert body["note"] == "Beta tester thank-you"

    lookup = _post(api, "/v1/internal/plan-grants/lookup", {"actor_id": member["actor_id"]}).json()
    assert (lookup["plan"], lookup["source"]) == ("pro", "staff_grant")
    assert lookup["purchase"] == {"plan": "free", "status": "none", "valid_until": None}
    assert lookup["valid_until"] == body["expires_at"]
    assert len(lookup["history"]) == 1

    pro_limits = api.client.app.state.entitlement_service.quota_policy.limits_for("pro")
    decision = _post(
        api,
        "/v1/internal/entitlements/consume",
        {"actor_id": member["actor_id"], "feature": "gamma_analysis", "request_id": str(uuid.uuid4())},
    ).json()
    assert decision["allowed"] is True
    assert decision["plan"] == "pro"
    assert decision["limit"] == pro_limits["gamma_analysis"]

    entitlements = api.client.get("/v1/entitlements", headers=api.headers(member["access_token"]))
    assert entitlements.status_code == 200, entitlements.text
    shown = entitlements.json()
    assert (shown["plan"], shown["status"], shown["auto_renewing"]) == ("pro", "active", False)
    assert shown["valid_until"] is not None

    items = _post(api, "/v1/internal/plan-grants/list", {}).json()["items"]
    assert [(item["nickname"], item["plan"], item["granted_by_nickname"]) for item in items] == [
        ("GiftedLeaf", "pro", "GrantAdmin")
    ]


def test_a_new_grant_replaces_the_open_one_and_revoke_ends_it(api: ApiHarness):
    admin = _admin(api, "ChangeAdmin")
    member = _api_account(api, "ChangedLeaf")
    by = admin["actor_id"]
    first = _post(
        api,
        "/v1/internal/plan-grants/grant",
        {"actor_id": member["actor_id"], "plan": "pro", "days": 7, "note": "Trial", "by_actor_id": by},
    )
    assert first.status_code == 200, first.text
    until = (datetime.now(UTC) + timedelta(days=60)).replace(microsecond=0)
    second = _post(
        api,
        "/v1/internal/plan-grants/grant",
        {
            "actor_id": member["actor_id"],
            "plan": "plus",
            "expires_at": until.isoformat(),
            "note": "Moved to Plus",
            "by_actor_id": by,
        },
    )
    assert second.status_code == 200, second.text
    assert second.json()["replaced"] is True
    assert datetime.fromisoformat(second.json()["expires_at"]) == until
    with api.engine.connect() as connection:
        open_rows = connection.execute(
            select(func.count()).select_from(PlanGrant).where(PlanGrant.revoked_at.is_(None))
        ).scalar_one()
    assert open_rows == 1
    lookup = _post(api, "/v1/internal/plan-grants/lookup", {"actor_id": member["actor_id"]}).json()
    assert (lookup["plan"], lookup["source"]) == ("plus", "staff_grant")
    assert [item["plan"] for item in lookup["history"]] == ["plus", "pro"]
    assert lookup["history"][1]["revoked_by_nickname"] == "ChangeAdmin"

    revoked = _post(
        api,
        "/v1/internal/plan-grants/revoke",
        {"actor_id": member["actor_id"], "note": "Asked to stop", "by_actor_id": by},
    )
    assert revoked.json() == {
        "actor_id": member["actor_id"],
        "nickname": "ChangedLeaf",
        "revoked": True,
        "plan": "plus",
    }
    again = _post(
        api,
        "/v1/internal/plan-grants/revoke",
        {"actor_id": member["actor_id"], "note": "Asked to stop", "by_actor_id": by},
    )
    assert again.json()["revoked"] is False
    lookup = _post(api, "/v1/internal/plan-grants/lookup", {"actor_id": member["actor_id"]}).json()
    assert (lookup["plan"], lookup["source"], lookup["grant"]) == ("free", "free", None)
    assert lookup["history"][0]["revoke_note"] == "Asked to stop"
    assert _post(api, "/v1/internal/plan-grants/list", {}).json()["items"] == []
    decision = _post(
        api,
        "/v1/internal/entitlements/consume",
        {"actor_id": member["actor_id"], "feature": "gamma_analysis", "request_id": str(uuid.uuid4())},
    ).json()
    assert decision["plan"] == "free"


def test_grant_requests_are_validated(api: ApiHarness):
    admin = _admin(api, "CheckAdmin")
    member = _api_account(api, "CheckedLeaf")
    base = {"actor_id": member["actor_id"], "plan": "pro", "note": "Why", "by_actor_id": admin["actor_id"]}
    past = (datetime.now(UTC) - timedelta(days=1)).isoformat()
    far = (datetime.now(UTC) + timedelta(days=800)).isoformat()
    for body, code in (
        ({**base}, "invalid_expiry"),  # neither days nor a date
        ({**base, "days": 3, "expires_at": far}, "invalid_expiry"),
        ({**base, "expires_at": past}, "invalid_expiry"),
        ({**base, "expires_at": far}, "invalid_expiry"),
        ({**base, "days": 3, "note": "   "}, "note_required"),
    ):
        response = _post(api, "/v1/internal/plan-grants/grant", body)
        assert response.status_code == 422, (body, response.text)
        assert response.json()["error"]["code"] == code, body
    for body in (
        {**base, "days": 731},
        {**base, "days": 3, "plan": "free"},
        {**base, "days": 3, "note": ""},
        {**base, "days": 3, "expires_at": "2027-01-01T00:00:00"},  # no time zone
    ):
        assert _post(api, "/v1/internal/plan-grants/grant", body).status_code == 422, body
    both = {**base, "days": 3, "nickname": "CheckedLeaf"}
    assert _post(api, "/v1/internal/plan-grants/grant", both).json()["error"]["code"] == "invalid_target"
    unknown = {**base, "days": 3, "actor_id": str(uuid.uuid4())}
    assert _post(api, "/v1/internal/plan-grants/grant", unknown).status_code == 404
    assert _post(api, "/v1/internal/plan-grants/lookup", {}).status_code == 422
    assert _post(api, "/v1/internal/plan-grants/lookup", {"nickname": "Nobody"}).status_code == 404


def _grant_service(repository, entitlements, clock) -> PlanGrantService:
    return PlanGrantService(repository=repository, entitlements=entitlements, clock=lambda: clock[0])


def _make_admin(repository, current, now) -> None:
    with repository.transaction() as transaction:
        transaction.add(CommunityRole(account_id=current.account_id, role="admin", scope="*", granted_at=now))


def test_a_grant_counts_until_it_expires_without_any_job(db_engine):
    now = datetime(2026, 8, 26, 12, tzinfo=UTC)
    clock = [now]
    repository, entitlements = _service(db_engine, now=now)
    entitlements.clock = lambda: clock[0]
    admin = _service_account(repository, "ExpiryAdmin")
    member = _service_account(repository, "ExpiryFern")
    _make_admin(repository, admin, now)
    grants = _grant_service(repository, entitlements, clock)

    grants.grant(
        actor_id=member.community_actor_id,
        plan="pro",
        days=1,
        note="One day",
        granted_by_actor_id=admin.community_actor_id,
    )
    assert entitlements.plan_for(member.account_id) == "pro"
    limits = {item["feature"]: item["daily_limit"] for item in entitlements.get_entitlements(member)["quotas"]}
    assert limits == dict(DEFAULT_PRO_LIMITS)

    clock[0] = now + timedelta(days=1, seconds=1)
    assert entitlements.plan_for(member.account_id) == "free"
    after = entitlements.get_entitlements(member)
    assert (after["plan"], after["status"]) == ("free", "none")
    decision = entitlements.consume(
        actor_id=member.community_actor_id, feature="gamma_analysis", request_id=uuid.uuid4()
    )
    assert (decision["plan"], decision["limit"]) == ("free", DEFAULT_FREE_LIMITS["gamma_analysis"])
    assert grants.active_grants() == []
    assert grants.lookup(actor_id=member.community_actor_id)["history"][0]["active"] is False


def test_only_an_admin_can_change_a_grant_at_the_service(db_engine):
    now = datetime(2026, 8, 26, 12, tzinfo=UTC)
    repository, entitlements = _service(db_engine, now=now)
    member = _service_account(repository, "ServiceFern")
    other = _service_account(repository, "ServiceOther")
    grants = _grant_service(repository, entitlements, [now])
    for call in (
        lambda: grants.grant(
            actor_id=member.community_actor_id,
            plan="plus",
            days=5,
            note="Nope",
            granted_by_actor_id=other.community_actor_id,
        ),
        lambda: grants.revoke(
            actor_id=member.community_actor_id, note="Nope", revoked_by_actor_id=other.community_actor_id
        ),
    ):
        try:
            call()
        except PlanGrantError as error:
            assert (error.code, error.status_code) == ("admin_required", 403)
        else:
            raise AssertionError("a non-admin changed a grant")


def test_rustore_reconcile_leaves_a_staff_grant_alone(db_engine):
    now = datetime(2026, 8, 26, 12, tzinfo=UTC)
    clock = [now]
    rustore = _RuStore()
    repository, entitlements = _service(db_engine, now=now, rustore=rustore)
    entitlements.clock = lambda: clock[0]
    admin = _service_account(repository, "ReconcileAdmin")
    member = _service_account(repository, "GrantedFern")
    _make_admin(repository, admin, now)
    grants = _grant_service(repository, entitlements, clock)

    # A paid Plus purchase, and a staff Pro grant above it.
    assert _buy(entitlements, rustore, member, now=now, product_id=PLUS_YEARLY)["plan"] == "plus"
    granted = grants.grant(
        actor_id=member.community_actor_id,
        plan="pro",
        days=90,
        note="Partner",
        granted_by_actor_id=admin.community_actor_id,
    )
    lookup = grants.lookup(actor_id=member.community_actor_id)
    assert (lookup["plan"], lookup["source"]) == ("pro", "staff_grant")
    assert lookup["purchase"]["plan"] == "plus"

    class _Missing:
        def validate_subscription(self, **_kwargs):
            raise RuStorePurchaseNotFound

    entitlements.rustore_client = _Missing()
    clock[0] = now + timedelta(hours=7)
    outcome = entitlements.reconcile_due_subscriptions()

    # The purchase was revoked; the grant row was not touched and still decides.
    assert outcome["missing"] == 1
    with repository.transaction() as transaction:
        assert transaction.scalar(select(Subscription.status)) == "expired"
        row = transaction.scalar(select(PlanGrant))
        assert row.revoked_at is None
        assert row.expires_at.replace(tzinfo=UTC).isoformat() == granted["expires_at"]
    assert entitlements.plan_for(member.account_id) == "pro"
    decision = entitlements.consume(
        actor_id=member.community_actor_id, feature="frontier_analysis", request_id=uuid.uuid4()
    )
    assert (decision["plan"], decision["limit"]) == ("pro", DEFAULT_PRO_LIMITS["frontier_analysis"])
    lookup = grants.lookup(actor_id=member.community_actor_id)
    assert lookup["purchase"]["plan"] == "free"
    assert lookup["source"] == "staff_grant"


def test_a_stronger_purchase_still_wins_over_a_weaker_grant(db_engine):
    now = datetime(2026, 8, 26, 12, tzinfo=UTC)
    rustore = _RuStore()
    repository, entitlements = _service(db_engine, now=now, rustore=rustore)
    admin = _service_account(repository, "MixAdmin")
    member = _service_account(repository, "MixFern")
    _make_admin(repository, admin, now)
    grants = _grant_service(repository, entitlements, [now])

    _buy(entitlements, rustore, member, now=now, product_id=MONTHLY)
    grants.grant(
        actor_id=member.community_actor_id,
        plan="plus",
        days=10,
        note="Small thanks",
        granted_by_actor_id=admin.community_actor_id,
    )
    shown = entitlements.get_entitlements(member)
    assert (shown["plan"], shown["auto_renewing"]) == ("pro", True)
    lookup = grants.lookup(actor_id=member.community_actor_id)
    assert (lookup["plan"], lookup["source"]) == ("pro", "rustore")
    assert lookup["grant"]["plan"] == "plus"
