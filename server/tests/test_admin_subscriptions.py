"""Staff plan grants: /api/admin/subscriptions/grants|member|grant|revoke.

Roles come from ``FakeRoles`` on ``main.community_roles``; the account
service's plan grants from ``FakePlans`` on ``account_plans.plan_grants_client``.
"""

from __future__ import annotations

import json
import re
import uuid

import pytest

import account_plans
import community_moderation
from tests.test_community_moderation import FakeRoles, _actor, _auth

_UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I)
_MEMBER = str(uuid.uuid4())
_TOKEN = community_moderation.author_token_for(_MEMBER)
READS = (
    ("/api/admin/subscriptions/grants", {}),
    ("/api/admin/subscriptions/member", {"nickname": "Fern"}),
)
WRITES = (
    ("/api/admin/subscriptions/grant", {"nickname": "Fern", "plan": "pro", "days": 30, "note": "Thanks"}),
    ("/api/admin/subscriptions/revoke", {"nickname": "Fern", "note": "Done"}),
)


def _grant_payload(**overrides) -> dict:
    payload = {
        "plan": "pro",
        "granted_at": "2026-11-30T10:00:00+00:00",
        "expires_at": "2026-12-30T10:00:00+00:00",
        "note": "Thanks",
        "granted_by_actor_id": _actor("admin"),
        "granted_by_nickname": "Admin",
        "revoked_at": None,
        "revoked_by_actor_id": None,
        "revoked_by_nickname": None,
        "revoke_note": None,
        "active": True,
    }
    payload.update(overrides)
    return payload


class FakePlans:
    """Records calls and answers in the account service's documented shapes."""

    def __init__(self, *, fail: bool = False, refuse: tuple[str, int] | None = None):
        self.fail = fail
        self.refuse = refuse
        self.calls: list[tuple[str, dict]] = []

    def _check(self, name: str, kwargs: dict) -> None:
        self.calls.append((name, kwargs))
        if self.fail:
            raise account_plans.PlansUnavailable
        if self.refuse:
            raise account_plans.PlanChangeRefused(*self.refuse)

    def active(self):
        self._check("active", {})
        return account_plans.sanitize_list(
            {
                "items": [
                    {
                        "actor_id": _MEMBER,
                        "nickname": "Fern",
                        "plan": "pro",
                        "granted_at": "2026-11-30T10:00:00+00:00",
                        "expires_at": "2026-12-30T10:00:00+00:00",
                        "note": "Thanks",
                        "granted_by_actor_id": _actor("admin"),
                        "granted_by_nickname": "Admin",
                    }
                ]
            }
        )

    def lookup(self, **kwargs):
        self._check("lookup", kwargs)
        return account_plans.sanitize_lookup(
            {
                "actor_id": _MEMBER,
                "nickname": "Fern",
                "plan": "pro",
                "source": "staff_grant",
                "valid_until": "2026-12-30T10:00:00+00:00",
                "purchase": {"plan": "free", "status": "none", "valid_until": None},
                "grant": _grant_payload(),
                "history": [_grant_payload()],
            }
        )

    def grant(self, **kwargs):
        self._check("grant", kwargs)
        return account_plans.sanitize_grant(
            {"actor_id": _MEMBER, "nickname": "Fern", "replaced": False, **_grant_payload(plan=kwargs["plan"])}
        )

    def revoke(self, **kwargs):
        self._check("revoke", kwargs)
        return account_plans.sanitize_revoke(
            {"actor_id": _MEMBER, "nickname": "Fern", "revoked": True, "plan": "pro"}
        )


@pytest.fixture
def staff(monkeypatch, community_store):
    import main

    roles = FakeRoles({"admin": [("admin", "*")], "globalmod": [("moderator", "*")]})
    monkeypatch.setattr(main, "community_roles", roles)
    community_moderation.init_db()
    return roles


@pytest.fixture
def plans(monkeypatch):
    fake = FakePlans()
    monkeypatch.setattr(account_plans, "plan_grants_client", fake)
    return fake


def _audit() -> list[dict]:
    return community_moderation.audit()["items"]


# ── auth ───────────────────────────────────────────────────────────────


def test_routes_require_an_admin_before_validation(client, staff, plans):
    for path, params in READS:
        assert client.get(path, params=params).status_code == 401, path
        for label in ("member", "globalmod"):
            response = client.get(path, params={"days": 0}, headers=_auth(label))
            assert response.status_code == 403, path
            assert response.json()["detail"] == "admin_required"
    for path, body in WRITES:
        assert client.post(path, json=body).status_code == 401, path
        response = client.post(path, json={"bad": True}, headers=_auth("globalmod"))
        assert response.status_code == 403, path
    assert plans.calls == []


def test_routes_fail_closed_without_the_role_service(client, community_store, monkeypatch, plans):
    import main

    monkeypatch.setattr(main, "community_roles", None)
    for path, params in READS:
        response = client.get(path, params=params, headers=_auth("admin"))
        assert response.status_code == 503
        assert response.json()["detail"] == "roles_unavailable"
    for path, body in WRITES:
        response = client.post(path, json=body, headers=_auth("admin"))
        assert response.status_code == 503
    assert plans.calls == []


# ── the account service ────────────────────────────────────────────────


def test_unconfigured_account_service_answers_available_false(client, staff, monkeypatch):
    monkeypatch.setattr(account_plans, "plan_grants_client", None)
    grants = client.get("/api/admin/subscriptions/grants", headers=_auth("admin"))
    assert grants.status_code == 200
    assert grants.json() == {"available": False, "reason": "account_service_unconfigured", "items": []}
    assert grants.headers["cache-control"] == "no-store"
    member = client.get("/api/admin/subscriptions/member", params={"nickname": "Fern"}, headers=_auth("admin"))
    assert member.json() == {"available": False, "reason": "account_service_unconfigured"}
    for path, body in WRITES:
        response = client.post(path, json=body, headers=_auth("admin"))
        assert response.status_code == 200
        assert response.json() == {"available": False, "ok": False, "reason": "account_service_unconfigured"}
    assert _audit() == []


def test_unreachable_account_service_fails_closed(client, staff, monkeypatch):
    monkeypatch.setattr(account_plans, "plan_grants_client", FakePlans(fail=True))
    grants = client.get("/api/admin/subscriptions/grants", headers=_auth("admin")).json()
    assert grants["available"] is False and grants["reason"] == "account_service_unavailable"
    for path, body in WRITES:
        response = client.post(path, json=body, headers=_auth("admin"))
        assert response.status_code == 503
        assert response.json()["detail"] == "account_service_unavailable"
    assert _audit() == []


def test_refusals_keep_their_code_and_status(client, staff, monkeypatch):
    monkeypatch.setattr(account_plans, "plan_grants_client", FakePlans(refuse=("account_not_found", 404)))
    response = client.post("/api/admin/subscriptions/grant", json=WRITES[0][1], headers=_auth("admin"))
    assert response.status_code == 404
    assert response.json()["detail"] == "account_not_found"
    assert _audit() == []


# ── reads ──────────────────────────────────────────────────────────────


def test_grants_and_member_carry_author_tokens_not_actor_ids(client, staff, plans):
    grants = client.get("/api/admin/subscriptions/grants", headers=_auth("admin"))
    assert grants.status_code == 200
    body = grants.json()
    assert body["available"] is True
    assert body["items"][0]["author_token"] == _TOKEN
    assert body["items"][0]["granted_by"]["nickname"] == "Admin"
    assert not _UUID.search(json.dumps(body))

    member = client.get("/api/admin/subscriptions/member", params={"nickname": "Fern"}, headers=_auth("admin"))
    body = member.json()
    assert (body["plan"], body["source"]) == ("pro", "staff_grant")
    assert body["member"] == {"author_token": _TOKEN, "nickname": "Fern"}
    assert body["grant"]["plan"] == "pro" and len(body["history"]) == 1
    assert not _UUID.search(json.dumps(body))
    assert plans.calls[-1] == ("lookup", {"nickname": "Fern"})


def test_member_by_author_token_resolves_the_actor_here(client, staff, plans, monkeypatch):
    monkeypatch.setattr(
        community_moderation, "actor_for_token", lambda token: _MEMBER if token == _TOKEN else None
    )
    response = client.get("/api/admin/subscriptions/member", params={"author_token": _TOKEN}, headers=_auth("admin"))
    assert response.status_code == 200, response.text
    assert plans.calls[-1] == ("lookup", {"actor_id": _MEMBER})


def test_member_needs_exactly_one_target(client, staff, plans):
    for params in ({}, {"nickname": "Fern", "author_token": _TOKEN}):
        response = client.get("/api/admin/subscriptions/member", params=params, headers=_auth("admin"))
        assert response.status_code == 422
        assert response.json()["detail"] == "invalid_target"
    assert plans.calls == []


# ── writes ─────────────────────────────────────────────────────────────


def test_grant_forwards_the_admin_and_is_audited(client, staff, plans):
    response = client.post(
        "/api/admin/subscriptions/grant",
        json={"nickname": "Fern", "plan": "pro", "days": 30, "note": "Beta thanks"},
        headers=_auth("admin"),
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["ok"] is True and body["member"]["author_token"] == _TOKEN
    assert body["grant"]["plan"] == "pro"
    assert not _UUID.search(json.dumps(body))
    name, kwargs = plans.calls[-1]
    assert name == "grant"
    assert kwargs == {
        "nickname": "Fern",
        "plan": "pro",
        "days": 30,
        "expires_at": None,
        "note": "Beta thanks",
        "by_actor_id": _actor("admin"),
    }
    entry = _audit()[0]
    assert (entry["action"], entry["target_type"], entry["target_token"]) == ("grant_plan", "plan", _TOKEN)
    assert entry["note"] == "Pro until 2026-12-30: Thanks"


def test_grant_until_a_time_passes_an_aware_timestamp(client, staff, plans):
    response = client.post(
        "/api/admin/subscriptions/grant",
        json={"nickname": "Fern", "plan": "plus", "expires_at": "2027-01-31T23:59:59Z", "note": "Until end of January"},
        headers=_auth("admin"),
    )
    assert response.status_code == 200, response.text
    assert plans.calls[-1][1]["expires_at"] == "2027-01-31T23:59:59+00:00"
    assert plans.calls[-1][1]["days"] is None


def test_grant_requests_are_validated(client, staff, plans):
    base = {"nickname": "Fern", "plan": "pro", "note": "Why"}
    for body, detail in (
        ({**base}, "invalid_expiry"),
        ({**base, "days": 3, "expires_at": "2027-01-31T00:00:00Z"}, "invalid_expiry"),
        ({**base, "days": 3, "nickname": None}, "invalid_target"),
        ({**base, "days": 3, "author_token": _TOKEN}, "invalid_target"),
    ):
        response = client.post("/api/admin/subscriptions/grant", json=body, headers=_auth("admin"))
        assert response.status_code == 422, body
        assert response.json()["detail"] == detail, body
    for body in (
        {**base, "days": 0},
        {**base, "days": 731},
        {**base, "days": 3, "plan": "free"},
        {**base, "days": 3, "note": ""},
        {**base, "expires_at": "2027-01-31T00:00:00"},
        {**base, "days": 3, "extra": 1},
    ):
        response = client.post("/api/admin/subscriptions/grant", json=body, headers=_auth("admin"))
        assert response.status_code == 422, body
    assert plans.calls == []


def test_revoke_needs_a_note_and_is_audited(client, staff, plans):
    missing = client.post("/api/admin/subscriptions/revoke", json={"nickname": "Fern"}, headers=_auth("admin"))
    assert missing.status_code == 422
    response = client.post(
        "/api/admin/subscriptions/revoke", json={"nickname": "Fern", "note": "Asked to stop"}, headers=_auth("admin")
    )
    assert response.status_code == 200, response.text
    assert response.json()["revoked"] is True
    assert plans.calls[-1] == ("revoke", {"nickname": "Fern", "note": "Asked to stop", "by_actor_id": _actor("admin")})
    entry = _audit()[0]
    assert (entry["action"], entry["note"]) == ("revoke_plan", "Pro: Asked to stop")


# ── the client's contract ──────────────────────────────────────────────


def test_client_drops_unknown_fields_and_refuses_off_contract_answers():
    clean = account_plans.sanitize_revoke(
        {"actor_id": _MEMBER, "nickname": "Fern", "revoked": False, "plan": None, "email": "x"}
    )
    assert clean == {"actor_id": _MEMBER, "nickname": "Fern", "revoked": False, "plan": None}
    for bad in (
        {"items": [{"actor_id": "not-a-uuid"}]},
        {"items": "nope"},
        [],
    ):
        with pytest.raises((ValueError, KeyError, TypeError)):
            account_plans.sanitize_list(bad)
    with pytest.raises(ValueError):
        account_plans.sanitize_grant(
            {"actor_id": _MEMBER, "nickname": "Fern", "replaced": False, **_grant_payload(plan="free")}
        )


def test_client_is_unconfigured_without_the_account_settings(monkeypatch):
    for name in ("ENVIRONMENT", "ACCOUNT_ISSUER", "INTERNAL_SERVICE_TOKEN_FILE"):
        monkeypatch.delenv(name, raising=False)
    assert account_plans.PlanGrantsClient.from_env() is None
