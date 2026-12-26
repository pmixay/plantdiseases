"""Until live scan is opened, its routes check the role even with no detector available."""

from types import SimpleNamespace

import pytest

import account_roles
import main
from tests.test_admin_ops import FailingRoles, FakeRoles, _auth

pytestmark = pytest.mark.parametrize(
    "method,path",
    [
        ("GET", "/api/live/manifest"),
        ("GET", "/api/live/coreml/manifest"),
        ("GET", "/api/live/coreml/pack"),
        ("GET", "/api/live/model"),
        ("POST", "/api/live/confirm"),
        ("POST", "/api/live/identify"),
    ],
)


class _Client:
    """Send the upload a route's form requires, so 422 never hides the guard."""

    def __init__(self, client):
        self._client = client

    def request(self, method, path, **kwargs):
        if path == "/api/live/identify":
            kwargs["files"] = {"image": ("plant.jpg", b"\xff\xd8\xff", "image/jpeg")}
        return self._client.request(method, path, **kwargs)


@pytest.fixture
def client(client):
    return _Client(client)


@pytest.fixture
def staff(monkeypatch):
    roles = FakeRoles(
        {"admin": [("admin", "*")], "mod": [("moderator", "*")], "expert": [("expert", "*")]}
    )
    monkeypatch.setattr(main, "community_roles", roles)


def test_admin_only(client, staff, method, path):
    response = client.request(method, path)
    assert response.status_code == 401
    assert response.json()["detail"] == "auth_required"
    for label in ("member", "mod", "expert"):
        response = client.request(method, path, headers=_auth(label))
        assert response.status_code == 403
        assert response.json()["detail"] == "admin_required"


def test_roles_must_be_available(client, monkeypatch, method, path):
    for service in (None, FailingRoles({})):
        monkeypatch.setattr(main, "community_roles", service)
        response = client.request(method, path, headers=_auth("admin"))
        assert response.status_code == 503
        assert response.json()["detail"] == "roles_unavailable"


def test_role_lookup_fails_closed_and_expires_at_one_minute(client, monkeypatch, method, path):
    service = account_roles.CommunityRolesClient(base_url="https://account.invalid", service_token="test")
    monkeypatch.setattr(main, "community_roles", service)
    now = 100
    monkeypatch.setattr(account_roles, "time", SimpleNamespace(monotonic=lambda: now))
    replies = iter([
        account_roles.RoleChangeRefused("not_found", 404),
        {"roles": [{"role": "admin", "scope": None}]},
        {"roles": [{"role": "admin", "scope": "space"}]},
        {"roles": [{"role": "admin", "scope": "*"}]},
        {"roles": []},
    ])

    def lookup(*args):
        reply = next(replies)
        if isinstance(reply, Exception):
            raise reply
        return reply

    monkeypatch.setattr(service, "_post", lookup)
    for _ in range(3):
        response = client.request(method, path, headers=_auth("admin"))
        assert response.status_code == 503
        assert response.json()["detail"] == "roles_unavailable"
    assert client.request(method, path, headers=_auth("admin")).status_code == 200
    now += 59
    assert client.request(method, path, headers=_auth("admin")).status_code == 200
    now += 1
    assert client.request(method, path, headers=_auth("admin")).status_code == 403


def test_account_bearer_is_required_even_with_a_legacy_api_key(client, staff, monkeypatch, method, path):
    monkeypatch.setattr(main, "REQUIRE_API_KEY", True)
    monkeypatch.setattr(main, "API_KEYS", {"test-key": {}})
    assert client.request(method, path, headers={"X-API-Key": "test-key"}).status_code == 401
    assert client.request(method, path, headers=_auth("admin")).status_code == 200


def test_admin_gets_explicit_unavailability(client, staff, method, path):
    response = client.request(method, path, headers=_auth("admin"))
    assert response.status_code == 200
    assert response.json() == {"available": False}
    assert response.headers["cache-control"] == "no-store"
    operation = main.app.openapi()["paths"][path][method.lower()]
    assert operation["security"] == [{"HTTPBearer": []}]
    assert ("requestBody" in operation) == (method == "POST")
    if path in ("/api/live/model", "/api/live/coreml/pack"):
        assert set(operation["responses"]["200"]["content"]) == {"application/json", "application/octet-stream"}
    if method == "POST":
        assert "409" in operation["responses"]
        assert any(p["in"] == "header" and p["name"] == "X-Idempotency-Key" for p in operation["parameters"])
