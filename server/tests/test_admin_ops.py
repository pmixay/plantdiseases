"""Staff operations routes: ``/api/admin/status`` and ``/api/admin/errors/*``.

Admin-only (account token + the ``admin`` community role, ``deps.admin_required``),
no-store, read-only, and the status page never calls anything that costs money
or changes state. The role lookup is faked on ``main.community_roles``; the
account service's ``/ready`` probe on ``routes_admin_ops._fetch_account_ready``.
"""

from __future__ import annotations

import re
import uuid
from datetime import UTC, datetime, timedelta

import pytest

import routes_admin_ops
from tests.conftest import _test_access_token

STATUS_KEYS = [
    ("gamma_pipeline", "models"),
    ("detector", "models"),
    ("safety_overlay", "models"),
    ("frontier_pipeline", "models"),
    ("aqua_model", "models"),
    ("plantnet", "integrations"),
    ("llm", "integrations"),
    ("moderation_ai", "integrations"),
    ("prompt_cache", "integrations"),
    ("geoip", "integrations"),
    ("account_service", "accounts"),
    ("account_auth", "accounts"),
    ("entitlements", "accounts"),
    ("community_roles", "accounts"),
    ("push_delivery", "accounts"),
    ("mail_delivery", "accounts"),
    ("db_community", "storage"),
    ("db_training", "storage"),
    ("db_telemetry", "storage"),
    ("db_usage", "storage"),
    ("disk", "storage"),
    ("inference_admission", "runtime"),
    ("rate_limiter", "runtime"),
    ("telemetry_ingest", "runtime"),
    ("training_capture", "runtime"),
    ("background_jobs", "runtime"),
]
ENDPOINTS = [
    "/api/admin/status",
    "/api/admin/errors/summary",
    "/api/admin/errors/groups",
    "/api/admin/errors/reports",
    "/api/admin/errors/filters",
]
BASE_URL = "http://account-api:8000"


def _actor(label: str) -> str:
    return str(uuid.uuid5(uuid.NAMESPACE_URL, f"test-account:{label}"))


def _auth(label: str) -> dict:
    return {"Authorization": f"Bearer {_test_access_token(label, label.title())}"}


class FakeRoles:
    def __init__(self, mapping: dict[str, list[tuple[str, str]]], base_url: str | None = None):
        import account_roles

        self.mapping = {
            _actor(label): [account_roles.Role(r, s) for r, s in roles]
            for label, roles in mapping.items()
        }
        if base_url is not None:
            self.base_url = base_url

    def roles_for(self, actor_id):
        return list(self.mapping.get(actor_id, []))

    def report_achievements(self, *_a, **_k):  # pragma: no cover - must not run
        raise AssertionError("status must not report achievements")


class FailingRoles(FakeRoles):
    def roles_for(self, actor_id):
        import account_roles

        raise account_roles.RolesUnavailable


@pytest.fixture(autouse=True)
def _fresh_probe_caches():
    routes_admin_ops._account_ready_cache.clear()
    routes_admin_ops._sqlite_check_cache.clear()
    yield
    routes_admin_ops._account_ready_cache.clear()
    routes_admin_ops._sqlite_check_cache.clear()


@pytest.fixture
def staff(monkeypatch):
    import main

    roles = FakeRoles({"admin": [("admin", "*")], "mod": [("moderator", "*")]})
    monkeypatch.setattr(main, "community_roles", roles)
    return roles


@pytest.fixture
def ready_calls(monkeypatch):
    """Fake ``/ready`` answers; tests set ``calls["result"]``."""
    calls = {"n": 0, "result": None}

    def fake(_m, base_url):
        assert base_url == BASE_URL
        calls["n"] += 1
        return calls["result"]

    monkeypatch.setattr(routes_admin_ops, "_fetch_account_ready", fake)
    return calls


def _ready(**document):
    return {
        "reachable": True,
        "http_status": 200,
        "document": {"status": "ready", "database": "ok", "providers": ["yandex"], **document},
        "latency_ms": 3.0,
        "checked_at": 1_700_000_000,
    }


def _with_account_base(monkeypatch):
    import main

    monkeypatch.setattr(
        main, "community_roles", FakeRoles({"admin": [("admin", "*")]}, base_url=BASE_URL)
    )


def _wait_first_prune() -> None:
    """Let the lifespan's first prune pass finish so its own store connections
    and maintenance calls cannot land inside a spy below."""
    import time

    import main

    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        if main._prune_last["finished_at"] or main._prune_last["failed_at"]:
            return
        time.sleep(0.02)


def _components(client) -> dict:
    response = client.get("/api/admin/status", headers=_auth("admin"))
    assert response.status_code == 200, response.text
    return {item["key"]: item for item in response.json()["components"]}


# ── auth ────────────────────────────────────────────────────────────────


@pytest.mark.parametrize("path", ENDPOINTS)
def test_requires_account_token(client, staff, path):
    response = client.get(path)
    assert response.status_code == 401
    assert response.json()["detail"] == "auth_required"


@pytest.mark.parametrize("path", ENDPOINTS)
def test_non_admin_is_refused(client, staff, path):
    for label in ("mod", "nobody"):
        response = client.get(path, headers=_auth(label))
        assert response.status_code == 403
        assert response.json()["detail"] == "admin_required"


@pytest.mark.parametrize("path", ENDPOINTS)
def test_roles_unavailable_fails_closed(client, monkeypatch, path):
    import main

    monkeypatch.setattr(main, "community_roles", None)
    response = client.get(path, headers=_auth("admin"))
    assert response.status_code == 503
    assert response.json()["detail"] == "roles_unavailable"

    monkeypatch.setattr(main, "community_roles", FailingRoles({}))
    response = client.get(path, headers=_auth("admin"))
    assert response.status_code == 503
    assert response.json()["detail"] == "roles_unavailable"


@pytest.mark.parametrize("path", ENDPOINTS)
def test_admin_gets_no_store_answer(client, staff, path):
    response = client.get(path, headers=_auth("admin"))
    assert response.status_code == 200, response.text
    assert response.headers["cache-control"] == "no-store"


def test_auth_is_checked_before_query_validation(client, staff):
    assert client.get("/api/admin/errors/summary?days=99").status_code == 401
    assert (
        client.get("/api/admin/errors/summary?stage=nope", headers=_auth("mod")).status_code
        == 403
    )


# ── status ──────────────────────────────────────────────────────────────

_SECRET_LIKE = [
    re.compile(r"https?://", re.I),
    re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b"),
    re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I),
    re.compile(r"\b[0-9a-f]{32,}\b", re.I),
    re.compile(r"bearer|secret|token|password|api[-_]?key", re.I),
    re.compile(r"(^|\s)/[A-Za-z0-9_.-]+/"),
]


def test_status_shape(client, staff):
    response = client.get("/api/admin/status", headers=_auth("admin"))
    assert response.status_code == 200
    body = response.json()
    assert set(body) == {"generated_at", "server", "overall", "components"}
    assert isinstance(body["generated_at"], int)
    assert set(body["server"]) == {"version", "environment", "uptime_seconds"}
    assert isinstance(body["server"]["version"], str)
    assert isinstance(body["server"]["environment"], str)
    assert isinstance(body["server"]["uptime_seconds"], float)
    components = body["components"]
    assert [(c["key"], c["group"]) for c in components] == STATUS_KEYS
    rank = {"up": 0, "degraded": 1, "down": 2}
    counted = [c["state"] for c in components if c["state"] != "disabled"]
    assert body["overall"] == max(counted, key=rank.__getitem__, default="up")
    for component in components:
        assert set(component) == {"key", "group", "name", "state", "summary", "details"}
        assert component["state"] in {"up", "degraded", "down", "disabled"}
        assert component["name"] and component["summary"]
        assert not re.search("[·–—]", component["summary"] + component["name"])
        assert isinstance(component["details"], dict)
        for name, value in component["details"].items():
            assert isinstance(name, str)
            assert value is None or isinstance(value, str | int | float | bool), (name, value)
        texts = [component["summary"]] + [
            v for v in component["details"].values() if isinstance(v, str)
        ]
        for text in texts:
            for pattern in _SECRET_LIKE:
                assert not pattern.search(text), (component["key"], text)


def test_status_has_no_side_effects_or_paid_calls(client, staff, monkeypatch, ready_calls):
    """With every integration configured, the status page still calls none."""
    import account_entitlements
    import ai_services
    import main
    import plantnet
    import plantnet_budget

    def boom(*_args, **_kwargs):
        raise AssertionError("status must not call a paid or state-changing client")

    _wait_first_prune()

    for owner, name in (
        (account_entitlements.AccountEntitlementClient, "consume"),
        (account_entitlements.AccountEntitlementClient, "release"),
        (plantnet_budget.PlantNetBudgetClient, "reserve"),
    ):
        monkeypatch.setattr(owner, name, boom)
    monkeypatch.setattr(plantnet, "identify_species", boom)
    monkeypatch.setattr(ai_services, "_call_llm", boom)
    monkeypatch.setattr(main, "_authorize_metered_feature", boom)
    monkeypatch.setattr(main, "_forum_maintenance", boom)

    entitlement = account_entitlements.AccountEntitlementClient(
        consume_url=f"{BASE_URL}/v1/internal/entitlements/consume",
        service_token="x" * 40,
    )
    monkeypatch.setattr(account_entitlements, "account_entitlement_client", entitlement)
    budget = plantnet_budget.PlantNetBudgetClient(
        reserve_url=f"{BASE_URL}/v1/internal/plantnet/reserve", service_token="x" * 40
    )
    monkeypatch.setattr(plantnet, "plantnet_budget_client", budget)
    monkeypatch.setattr(plantnet, "PLANTNET_API_KEY", "plantnet-secret-value")
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "http://llm.internal:2455/v1")
    ready_calls["result"] = _ready(push_delivery="configured", mail_delivery="configured")

    response = client.get("/api/admin/status", headers=_auth("admin"))
    assert response.status_code == 200
    text = response.text
    assert "plantnet-secret-value" not in text
    assert "llm.internal" not in text
    assert "account-api" not in text
    assert "x" * 40 not in text
    components = {c["key"]: c for c in response.json()["components"]}
    assert components["plantnet"]["state"] == "up"
    assert components["llm"]["state"] == "up"
    assert components["entitlements"]["state"] == "up"
    assert components["account_service"]["state"] == "up"
    assert ready_calls["n"] == 1


def test_status_tracks_admission_and_frontier(client, staff, monkeypatch):
    import main

    monkeypatch.setattr(main, "INFER_MAX_INFLIGHT", 4)
    with main._admission_lock:
        main._inference_inflight = 3
    try:
        assert _components(client)["inference_admission"]["state"] == "degraded"
        with main._admission_lock:
            main._inference_inflight = 4
        assert _components(client)["inference_admission"]["state"] == "down"
    finally:
        with main._admission_lock:
            main._inference_inflight = 0

    monkeypatch.setattr(main, "FRONTIER_ENABLED", False)
    assert _components(client)["frontier_pipeline"]["state"] == "disabled"
    monkeypatch.setattr(main, "FRONTIER_ENABLED", True)
    monkeypatch.setattr(main, "pipeline_frontier", None)
    assert _components(client)["frontier_pipeline"]["state"] == "down"


def test_status_flags_synthetic_pipeline(client, staff, monkeypatch):
    import main
    import synthetic_pipeline

    monkeypatch.setattr(main, "pipeline", synthetic_pipeline.SyntheticPipeline())
    components = _components(client)
    assert components["gamma_pipeline"]["state"] == "degraded"
    assert "synthetic" in components["gamma_pipeline"]["summary"]
    # Missing overlay pieces degrade, never down.
    assert components["safety_overlay"]["state"] == "degraded"


def test_status_reports_missing_store_without_creating_it(client, staff, monkeypatch, tmp_path):
    import training_store

    missing = tmp_path / "gone" / "training.db"
    monkeypatch.setattr(training_store, "TRAINING_DB_PATH", missing)
    components = _components(client)
    assert components["db_training"]["state"] == "down"
    assert components["db_training"]["details"]["exists"] is False
    assert not missing.exists()
    assert components["db_telemetry"]["state"] == "up"
    assert components["db_telemetry"]["details"]["quick_check"] == "ok"


def test_quick_check_is_cached(client, staff, monkeypatch):
    calls = {"n": 0}
    real = routes_admin_ops.sqlite_store.connect

    def counting(*args, **kwargs):
        if kwargs == {"read_only": True, "query_only": True}:
            calls["n"] += 1
        return real(*args, **kwargs)

    _wait_first_prune()

    monkeypatch.setattr(routes_admin_ops.sqlite_store, "connect", counting)
    _components(client)
    first = calls["n"]
    assert first == 4
    _components(client)
    assert calls["n"] == first


def test_background_jobs_report_prune_loop(client, staff, monkeypatch):
    import main

    _wait_first_prune()
    component = _components(client)["background_jobs"]
    assert component["details"]["prune"] == "running"
    assert component["state"] in {"up", "degraded"}
    monkeypatch.setitem(main._prune_last, "finished_at", 100.0)
    monkeypatch.setitem(main._prune_last, "failed_at", 200.0)
    assert _components(client)["background_jobs"]["state"] == "degraded"


# ── account service /ready ──────────────────────────────────────────────


def test_account_ready_is_cached(client, monkeypatch, ready_calls):
    _with_account_base(monkeypatch)
    ready_calls["result"] = _ready(push_delivery="configured", mail_delivery="disabled")
    first = _components(client)
    second = _components(client)
    assert ready_calls["n"] == 1
    assert first["account_service"]["state"] == second["account_service"]["state"] == "up"

    # Past the TTL the probe runs again.
    base, (at, result) = next(iter(routes_admin_ops._account_ready_cache.items()))
    routes_admin_ops._account_ready_cache[base] = (
        at - routes_admin_ops.ACCOUNT_READY_TTL_SECONDS - 1,
        result,
    )
    _components(client)
    assert ready_calls["n"] == 2


@pytest.mark.parametrize(
    ("value", "state"),
    [("configured", "up"), ("disabled", "disabled"), ("unavailable", "degraded"), (None, "down")],
)
def test_delivery_states_follow_ready(client, monkeypatch, ready_calls, value, state):
    _with_account_base(monkeypatch)
    document = {}
    if value is not None:
        document = {"push_delivery": value, "mail_delivery": value}
    ready_calls["result"] = _ready(**document)
    components = _components(client)
    assert components["push_delivery"]["state"] == state
    assert components["mail_delivery"]["state"] == state
    assert components["mail_delivery"]["name"] == "Mail delivery"
    if value is None:
        assert "did not report" in components["mail_delivery"]["summary"]


class _FakeOpsSummary:
    def __init__(self, push: dict | None, *, fail: bool = False) -> None:
        self.push = push
        self.fail = fail

    def summary(self) -> dict:
        import account_ops

        if self.fail:
            raise account_ops.OpsSummaryUnavailable
        return {"push": self.push}


def _push_figures(**overrides) -> dict:
    figures = {
        "state": "configured",
        "devices": 3,
        "queued": 0,
        "retrying": 0,
        "oldest_queued_seconds": None,
        "errors": [],
    }
    figures.update(overrides)
    return figures


def test_push_delivery_row_shows_the_queue(client, monkeypatch, ready_calls):
    import account_ops

    _with_account_base(monkeypatch)
    ready_calls["result"] = _ready(push_delivery="configured", mail_delivery="disabled")
    monkeypatch.setattr(account_ops, "ops_summary_client", _FakeOpsSummary(_push_figures()))

    push = _components(client)["push_delivery"]

    assert push["state"] == "up"
    assert push["summary"] == "Configured, 3 registered devices."
    assert push["details"] == {
        "reported": "configured",
        "devices": 3,
        "queued": 0,
        "retrying": 0,
        "oldest_queued_seconds": None,
        "waiting_on": None,
    }


def test_push_delivery_is_degraded_while_sends_are_failing(client, monkeypatch, ready_calls):
    import account_ops

    _with_account_base(monkeypatch)
    ready_calls["result"] = _ready(push_delivery="configured", mail_delivery="disabled")
    figures = _push_figures(
        queued=5,
        retrying=4,
        oldest_queued_seconds=900,
        errors=[{"code": "fcm_auth_failed", "n": 3}, {"code": "fcm_unavailable", "n": 1}],
    )
    monkeypatch.setattr(account_ops, "ops_summary_client", _FakeOpsSummary(figures))

    push = _components(client)["push_delivery"]

    assert push["state"] == "degraded"
    assert push["summary"] == (
        "Configured, but 4 queued wake-ups are waiting after a failed send."
    )
    assert push["details"]["waiting_on"] == "fcm_auth_failed: 3, fcm_unavailable: 1"
    assert push["details"]["oldest_queued_seconds"] == 900


@pytest.mark.parametrize(
    "ops", [None, _FakeOpsSummary(None), _FakeOpsSummary(None, fail=True)]
)
def test_push_delivery_row_without_figures_follows_ready_alone(
    client, monkeypatch, ready_calls, ops
):
    import account_ops

    _with_account_base(monkeypatch)
    ready_calls["result"] = _ready(push_delivery="configured", mail_delivery="disabled")
    monkeypatch.setattr(account_ops, "ops_summary_client", ops)

    push = _components(client)["push_delivery"]

    assert push["state"] == "up"
    assert push["details"] == {"reported": "configured"}


def test_push_figures_do_not_override_a_push_that_is_off(client, monkeypatch, ready_calls):
    import account_ops

    _with_account_base(monkeypatch)
    ready_calls["result"] = _ready(push_delivery="disabled", mail_delivery="disabled")
    monkeypatch.setattr(
        account_ops, "ops_summary_client", _FakeOpsSummary(_push_figures(retrying=2))
    )

    push = _components(client)["push_delivery"]

    assert push["state"] == "disabled"
    assert push["details"] == {"reported": "disabled"}


def test_unreachable_account_service(client, monkeypatch, ready_calls):
    _with_account_base(monkeypatch)
    ready_calls["result"] = {
        "reachable": False, "http_status": None, "document": None,
        "latency_ms": 2000.0, "checked_at": 1,
    }
    components = _components(client)
    for key in ("account_service", "push_delivery", "mail_delivery"):
        assert components[key]["state"] == "down"
    assert "unreachable" in components["mail_delivery"]["summary"]


def test_not_ready_account_service(client, monkeypatch, ready_calls):
    _with_account_base(monkeypatch)
    ready_calls["result"] = {
        "reachable": True, "http_status": 503, "document": None,
        "latency_ms": 5.0, "checked_at": 1,
    }
    components = _components(client)
    assert components["account_service"]["state"] == "down"
    assert components["push_delivery"]["state"] == "down"


def test_unconfigured_account_service_is_disabled(client, staff, ready_calls):
    components = _components(client)
    for key in ("account_service", "push_delivery", "mail_delivery"):
        assert components[key]["state"] == "disabled"
    assert ready_calls["n"] == 0


def test_fetch_account_ready_parses_and_never_raises(monkeypatch):
    import io
    import urllib.error

    import account_auth

    class FakeResponse(io.BytesIO):
        status = 200

    def ok(request, *, timeout):
        assert request.full_url == f"{BASE_URL}/ready"
        assert request.get_method() == "GET"
        assert timeout == routes_admin_ops.ACCOUNT_READY_TIMEOUT_SECONDS
        assert not any(k.lower().startswith("x-internal") for k in request.headers)
        return FakeResponse(b'{"status":"ready","push_delivery":"configured"}')

    class M:
        pass

    m = M()
    m.account_auth = account_auth
    monkeypatch.setattr(account_auth, "_open_no_redirect", ok)
    result = routes_admin_ops._fetch_account_ready(m, BASE_URL)
    assert result["reachable"] is True
    assert result["document"]["push_delivery"] == "configured"

    def refused(request, *, timeout):
        raise urllib.error.URLError("refused")

    monkeypatch.setattr(account_auth, "_open_no_redirect", refused)
    assert routes_admin_ops._fetch_account_ready(m, BASE_URL)["reachable"] is False

    def unavailable(request, *, timeout):
        raise urllib.error.HTTPError(request.full_url, 503, "x", {}, io.BytesIO(b"{}"))

    monkeypatch.setattr(account_auth, "_open_no_redirect", unavailable)
    result = routes_admin_ops._fetch_account_ready(m, BASE_URL)
    assert result["reachable"] is True and result["http_status"] == 503
    assert result["document"] is None


# ── error reports ───────────────────────────────────────────────────────


def _day(offset: int) -> str:
    return (datetime.now(UTC).date() - timedelta(days=offset)).isoformat()


@pytest.fixture
def seeded(monkeypatch, tmp_path, staff):
    import telemetry

    monkeypatch.setattr(telemetry, "TELEMETRY_DB_PATH", tmp_path / "telemetry.db")
    monkeypatch.setattr(telemetry, "_initialised", False)
    rows = [
        # (days ago, stage, kind, fatal, http, family, version, api)
        (0, "analyze", "timeout", False, "5xx", "gamma", "2.1.0", "33-34"),
        (0, "analyze", "timeout", False, "5xx", "gamma", "2.1.0", "33-34"),
        (0, "crash", "uncaught_exception", True, None, None, "2.1.0", "35-plus"),
        (2, "analyze", "timeout", False, "5xx", "gamma", "2.0.0", "33-34"),
        (2, "aqua_inference", "out_of_memory", True, None, "aqua", "2.0.0", "29-30"),
        (6, "community", "no_network", False, None, None, None, None),
        (10, "analyze", "timeout", False, "5xx", "gamma", "1.9.0", "33-34"),
    ]
    for ago, stage, kind, fatal, http, family, version, api in rows:
        telemetry.record_error(
            stage=stage, kind=kind, fatal=fatal, http_status_bucket=http,
            family=family, app_version=version, android_api_bucket=api,
            breadcrumbs=["scanner_opened", "analyze_started_gamma"],
            created_day=_day(ago),
        )
    return telemetry


def test_summary_zero_fills_days(client, seeded):
    response = client.get("/api/admin/errors/summary", headers=_auth("admin"))
    assert response.status_code == 200
    body = response.json()
    assert body["days"] == 7
    assert body["total"] == 6
    assert body["fatal"] == 2
    assert [item["day"] for item in body["by_day"]] == [_day(6 - i) for i in range(7)]
    by_day = {item["day"]: item for item in body["by_day"]}
    assert by_day[_day(0)] == {"day": _day(0), "total": 3, "fatal": 1}
    assert by_day[_day(1)] == {"day": _day(1), "total": 0, "fatal": 0}
    assert by_day[_day(2)]["total"] == 2
    assert body["by_version"][0] == {"app_version": "2.1.0", "n": 3}
    assert {"app_version": None, "n": 1} in body["by_version"]
    assert body["by_stage_kind"][0] == {"stage": "analyze", "kind": "timeout", "n": 3}
    assert body["by_api"][0] == {"android_api_bucket": "33-34", "n": 3}
    assert body["by_family"][0] == {"family": "gamma", "n": 3}
    for key in ("by_version", "by_stage_kind", "by_api", "by_family"):
        counts = [item["n"] for item in body[key]]
        assert counts == sorted(counts, reverse=True)

    wide = client.get("/api/admin/errors/summary?days=30", headers=_auth("admin")).json()
    assert wide["total"] == 7 and len(wide["by_day"]) == 30
    one = client.get("/api/admin/errors/summary?days=1", headers=_auth("admin")).json()
    assert one["total"] == 3 and len(one["by_day"]) == 1


def test_summary_filters(client, seeded):
    def total(query: str) -> int:
        response = client.get(f"/api/admin/errors/summary?{query}", headers=_auth("admin"))
        assert response.status_code == 200, response.text
        return response.json()["total"]

    assert total("stage=analyze") == 3
    assert total("stage=analyze&kind=timeout&app_version=2.1.0") == 2
    assert total("family=aqua") == 1
    assert total("android_api_bucket=35-plus") == 1
    assert total("fatal=true") == 2
    assert total("fatal=false") == 4
    assert total("days=30&app_version=1.9.0") == 1


@pytest.mark.parametrize(
    ("query", "detail"),
    [
        ("stage=nope", "invalid_stage"),
        ("kind=nope", "invalid_kind"),
        ("family=delta", "invalid_family"),
        ("android_api_bucket=36", "invalid_android_api_bucket"),
        ("app_version=bad%20version", "invalid_app_version"),
    ],
)
def test_unknown_filters_are_422(client, seeded, query, detail):
    for path in ENDPOINTS[1:4]:
        response = client.get(f"{path}?{query}", headers=_auth("admin"))
        assert response.status_code == 422
        assert response.json()["detail"] == detail


@pytest.mark.parametrize("query", ["days=0", "days=31", "fatal=maybe", "limit=0", "limit=201"])
def test_out_of_range_query_is_422(client, seeded, query):
    response = client.get(f"/api/admin/errors/reports?{query}", headers=_auth("admin"))
    assert response.status_code == 422


def test_groups(client, seeded):
    response = client.get("/api/admin/errors/groups", headers=_auth("admin"))
    assert response.status_code == 200
    items = response.json()["items"]
    assert items[0] == {
        "stage": "analyze", "kind": "timeout", "family": "gamma", "app_version": "2.1.0",
        "android_api_bucket": "33-34", "fatal": False, "http_status_bucket": "5xx",
        "n": 2, "first_day": _day(0), "last_day": _day(0),
    }
    assert sum(item["n"] for item in items) == 6
    assert [item["n"] for item in items] == sorted((i["n"] for i in items), reverse=True)
    fatal = client.get("/api/admin/errors/groups?fatal=true", headers=_auth("admin")).json()
    assert {item["stage"] for item in fatal["items"]} == {"crash", "aqua_inference"}


def test_reports_paginate_newest_first(client, seeded):
    seen = []
    url = "/api/admin/errors/reports?limit=4"
    page = client.get(url, headers=_auth("admin")).json()
    assert len(page["items"]) == 4
    seen += page["items"]
    assert page["next_before_id"] == page["items"][-1]["id"]
    page = client.get(
        f"{url}&before_id={page['next_before_id']}", headers=_auth("admin")
    ).json()
    seen += page["items"]
    assert page["next_before_id"] is None
    ids = [item["id"] for item in seen]
    assert len(ids) == 6 and ids == sorted(ids, reverse=True)
    first = seen[-1]
    assert set(first) == {
        "id", "created_day", "stage", "kind", "fatal", "http_status_bucket", "family",
        "app_version", "android_api_bucket", "breadcrumbs",
    }
    assert first["breadcrumbs"] == ["scanner_opened", "analyze_started_gamma"]
    assert isinstance(first["fatal"], bool)
    crash = client.get("/api/admin/errors/reports?stage=crash", headers=_auth("admin")).json()
    assert [item["kind"] for item in crash["items"]] == ["uncaught_exception"]


def test_filters_list_allowlists_and_seen_versions(client, seeded):
    response = client.get("/api/admin/errors/filters", headers=_auth("admin"))
    assert response.status_code == 200
    body = response.json()
    assert body["stages"] == sorted(seeded.ALLOWED_STAGES)
    assert body["kinds"] == sorted(seeded.ALLOWED_KINDS)
    assert body["families"] == sorted(seeded.ALLOWED_FAMILIES)
    assert body["android_api_buckets"] == list(seeded.ANDROID_API_BUCKETS)
    assert set(body["app_versions"]) == {"2.1.0", "2.0.0"}
    wide = client.get("/api/admin/errors/filters?days=30", headers=_auth("admin")).json()
    assert set(wide["app_versions"]) == {"2.1.0", "2.0.0", "1.9.0"}


def test_reports_read_only(client, seeded, monkeypatch):
    """Every report query opens a read-only, query_only connection."""
    opened = []
    real = seeded.sqlite_store.connect

    def spy(path, **kwargs):
        if path == seeded.TELEMETRY_DB_PATH:
            opened.append(kwargs)
        return real(path, **kwargs)

    _wait_first_prune()

    monkeypatch.setattr(seeded.sqlite_store, "connect", spy)
    for path in ENDPOINTS[1:]:
        assert client.get(path, headers=_auth("admin")).status_code == 200
    assert opened
    assert all(k.get("read_only") and k.get("query_only") for k in opened)
