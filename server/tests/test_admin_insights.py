"""Admin-only operations data: /api/admin/training, /limits and /subscriptions.

Roles come from ``FakeRoles`` on ``main.community_roles``; the account
service's ops summary from a fake on ``account_ops.ops_summary_client``.
"""

from __future__ import annotations

import io
import json
import re
import time
import uuid
from datetime import UTC, datetime, timedelta

import pytest
from PIL import Image

import account_ops
import ai_services
import training_store
from tests.conftest import _test_access_token
from tests.test_community_moderation import FakeRoles

_REAL_CALL_LLM = ai_services._call_llm
PATHS = ("/api/admin/training", "/api/admin/limits", "/api/admin/subscriptions")
_UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", re.I)
_LIMIT_KEYS = {
    "key", "service", "name", "kind", "window", "limit", "used", "remaining", "unit",
    "resets_at", "state", "source", "updated_at", "details",
}


def _auth(label: str) -> dict:
    return {"Authorization": f"Bearer {_test_access_token(label, label.title())}"}


def _days(count: int) -> list[str]:
    today = datetime.now(UTC).date()
    return [(today - timedelta(days=offset)).isoformat() for offset in range(count - 1, -1, -1)]


def _summary(**overrides) -> dict:
    payload = {
        "generated_at": 1_900_000_000,
        "subscriptions": {
            "billing_enabled": False,
            "total": 3,
            "by_state": [{"state": "active", "n": 1}, {"state": "expired", "n": 2}],
            "by_plan": [{"plan": "plantdiseases_pro_monthly", "n": 3}],
            "new_by_day": [{"day": day, "n": 0} for day in _days(30)],
        },
        "plantnet_budget": {
            "usage_date": _days(1)[0],
            "attempts_used": 45,
            "attempt_limit": 50,
            "cost_exposure_micros": 90_000,
            "cost_limit_micros": 1_000_000,
            "configured": True,
            "history": [
                {"day": day, "attempts_used": 0, "cost_exposure_micros": 0} for day in _days(30)
            ],
        },
        "feature_limits": [
            {"feature": "gamma_analysis", "plan": "free", "daily_limit": 15},
            {"feature": "gamma_analysis", "plan": "pro", "daily_limit": 30},
            {"feature": "ai_doctor", "plan": "free", "daily_limit": 15},
            {"feature": "ai_doctor", "plan": "pro", "daily_limit": 15},
        ],
        "feature_usage_today": [
            {"feature": "gamma_analysis", "used": 12, "accounts": 4, "denied": 1},
            {"feature": "ai_doctor", "used": 0, "accounts": 0, "denied": 0},
        ],
    }
    payload.update(overrides)
    return payload


class FakeOps:
    def __init__(self, payload: dict | None = None, *, fail: bool = False):
        self.payload = payload or _summary()
        self.fail = fail
        self.calls = 0

    def summary(self) -> dict:
        self.calls += 1
        if self.fail:
            raise account_ops.OpsSummaryUnavailable
        return json.loads(json.dumps(self.payload))


@pytest.fixture
def staff(monkeypatch, community_store):
    import main

    roles = FakeRoles({"admin": [("admin", "*")], "globalmod": [("moderator", "*")]})
    monkeypatch.setattr(main, "community_roles", roles)
    return roles


@pytest.fixture
def ops(monkeypatch):
    fake = FakeOps()
    monkeypatch.setattr(account_ops, "ops_summary_client", fake)
    return fake


@pytest.fixture
def store(tmp_path, monkeypatch):
    monkeypatch.setattr(training_store, "TRAINING_DB_PATH", tmp_path / "training.db")
    monkeypatch.setattr(training_store, "TRAINING_IMAGE_DIR", tmp_path / "images")
    monkeypatch.setattr(training_store, "_initialised", False)
    training_store.init_db()
    return training_store


@pytest.fixture(autouse=True)
def _forbid_paid_and_mutating_calls(monkeypatch):
    """Nothing here may reserve PlantNet budget, consume a quota or call the LLM."""
    import requests

    import account_entitlements
    import plantnet

    class _Refuse:
        def __getattr__(self, name):
            raise AssertionError(f"admin insights must not call {name}()")

    def _no_network(*_args, **_kwargs):
        raise AssertionError("admin insights must not make an upstream request")

    monkeypatch.setattr(plantnet, "plantnet_budget_client", _Refuse())
    monkeypatch.setattr(account_entitlements, "account_entitlement_client", _Refuse())
    monkeypatch.setattr(requests, "post", _no_network)
    monkeypatch.setattr(requests, "get", _no_network)
    monkeypatch.setattr(ai_services, "_call_llm", _no_network)


# ── auth ───────────────────────────────────────────────────────────────


@pytest.mark.parametrize("path", PATHS)
def test_routes_require_an_account(client, staff, ops, path):
    response = client.get(path)
    assert response.status_code == 401


@pytest.mark.parametrize("path", PATHS)
def test_routes_refuse_non_admins_before_validation(client, staff, ops, path):
    for label in ("member", "globalmod"):
        response = client.get(path, headers=_auth(label), params={"days": 0})
        assert response.status_code == 403
        assert response.json()["detail"] == "admin_required"
    assert ops.calls == 0


@pytest.mark.parametrize("path", PATHS)
def test_routes_fail_closed_without_the_role_service(client, community_store, monkeypatch, ops, path):
    import main

    monkeypatch.setattr(main, "community_roles", None)
    response = client.get(path, headers=_auth("admin"))
    assert response.status_code == 503
    assert response.json()["detail"] == "roles_unavailable"


def test_days_is_validated_for_admins(client, staff, store):
    for days in (0, 91):
        response = client.get("/api/admin/training", params={"days": days}, headers=_auth("admin"))
        assert response.status_code == 422


# ── /api/admin/training ────────────────────────────────────────────────


def _sample(store, colour, **overrides):
    image = store.sanitize_training_image(Image.new("RGB", (180, 140), colour))
    values = {
        "source": "consented_scan",
        "model_family": "gamma",
        "model_version": "2.6.9",
        "predicted_class": "leaf_spot",
        "predicted_confidence": 0.8,
        "top_k": [{"class": "leaf_spot", "confidence": 0.8}],
        "conformal_set": ["leaf_spot"],
        "warnings": [],
        "blur_bucket": "sharp",
        "detector_region_count": 1,
        "bbox_area_buckets": ["large"],
        "severity": "medium",
        "review_status": "pending",
        "consent_version": "model-improvement-v1",
    }
    values.update(overrides)
    return store.store_sample(image, **values)


def test_training_empty_store_is_zero_filled(client, staff, store):
    response = client.get("/api/admin/training", params={"days": 7}, headers=_auth("admin"))
    assert response.status_code == 200, response.text
    assert response.headers["cache-control"] == "no-store"
    body = response.json()
    assert set(body) == {
        "capture_enabled", "consent_version", "retention_days", "max_images",
        "healthy_keep_rate", "daily_cap_per_class", "totals", "by_day", "by_class",
        "by_family", "by_model_version", "by_blur", "by_severity", "feedback", "receipts",
    }
    assert body["totals"] == {
        "samples": 0, "images": 0, "by_source": [], "by_review_status": [],
        "by_export_status": [],
    }
    assert body["by_day"] == [
        {"day": day, "consented_scan": 0, "feedback_upload": 0} for day in _days(7)
    ]
    assert body["feedback"] == {"correct": 0, "incorrect": 0, "out_of_head": 0, "corrections": []}
    assert body["receipts"] == {
        "pending": 0, "available": 0, "no_sample": 0, "updated": 0, "consumed": 0,
    }
    assert isinstance(body["capture_enabled"], bool)
    assert isinstance(body["healthy_keep_rate"], float)
    assert client.get("/api/admin/training", headers=_auth("admin")).json()["by_day"][0][
        "day"
    ] == _days(30)[0]


def test_training_counts_seeded_samples_without_identifiers(client, staff, store):
    days = _days(3)
    _sample(store, (10, 160, 40), created_day=days[-1])
    _sample(store, (20, 150, 60), created_day=days[-1], predicted_class="healthy",
            review_status="auto_yes", blur_bucket="borderline", severity="low")
    _sample(store, (30, 140, 80), created_day=days[0], source="feedback_upload",
            user_correct=False, corrected_class="pests", out_of_head=False,
            correction_reason="wrong_class", label_provenance="model+user")
    _sample(store, (40, 130, 90), created_day=days[0], user_correct=True,
            label_provenance="model+user", model_family="aqua", model_version="1.2.0")
    # Outside a 3-day window: counted in totals only.
    _sample(store, (50, 120, 100), created_day=_days(10)[0], predicted_class="pests")
    store.issue_feedback_receipt(capture_pending=True)
    store.issue_feedback_receipt(capture_pending=False)
    store.issue_feedback_receipt(capture_pending=False)

    response = client.get("/api/admin/training", params={"days": 3}, headers=_auth("admin"))
    assert response.status_code == 200, response.text
    body = response.json()
    totals = body["totals"]
    assert totals["samples"] == 5
    assert totals["images"] == 5
    assert totals["by_source"] == [
        {"source": "consented_scan", "n": 4}, {"source": "feedback_upload", "n": 1},
    ]
    assert totals["by_review_status"] == [
        {"status": "pending", "n": 4}, {"status": "auto_yes", "n": 1},
    ]
    assert totals["by_export_status"] == [{"status": "pending", "n": 5}]
    assert body["by_day"] == [
        {"day": days[0], "consented_scan": 1, "feedback_upload": 1},
        {"day": days[1], "consented_scan": 0, "feedback_upload": 0},
        {"day": days[2], "consented_scan": 2, "feedback_upload": 0},
    ]
    assert body["by_class"] == [
        {"predicted_class": "leaf_spot", "n": 3}, {"predicted_class": "healthy", "n": 1},
    ]
    assert body["by_family"] == [{"model_family": "gamma", "n": 3}, {"model_family": "aqua", "n": 1}]
    assert body["by_model_version"] == [
        {"model_version": "2.6.9", "n": 3}, {"model_version": "1.2.0", "n": 1},
    ]
    assert body["by_blur"] == [{"bucket": "sharp", "n": 3}, {"bucket": "borderline", "n": 1}]
    assert body["by_severity"] == [{"severity": "medium", "n": 3}, {"severity": "low", "n": 1}]
    assert body["feedback"] == {
        "correct": 1, "incorrect": 1, "out_of_head": 0,
        "corrections": [{"predicted_class": "leaf_spot", "corrected_class": "pests", "n": 1}],
    }
    assert body["receipts"] == {
        "pending": 1, "available": 0, "no_sample": 2, "updated": 0, "consumed": 0,
    }
    text = response.text
    assert _UUID.search(text) is None
    assert "wrong_class" not in text
    assert re.search(r"[0-9a-f]{64}", text) is None  # no image hash or key


# ── /api/admin/limits ──────────────────────────────────────────────────


def _limits(client) -> dict:
    response = client.get("/api/admin/limits", headers=_auth("admin"))
    assert response.status_code == 200, response.text
    assert response.headers["cache-control"] == "no-store"
    return response.json()


def test_limits_registry_has_every_source_with_the_contract_shape(client, staff, ops):
    body = _limits(client)
    assert isinstance(body["generated_at"], int)
    items = {item["key"]: item for item in body["items"]}
    assert len(items) == len(body["items"])
    for item in body["items"]:
        assert set(item) == _LIMIT_KEYS
        assert item["kind"] in {
            "budget", "quota", "rate", "cap", "concurrency", "status", "usage",
        }
        assert item["window"] in {
            "day", "second", "request", "concurrent", "session", "now", "5h", "week",
            "month", "total",
        }
        assert item["state"] in {"ok", "warning", "exhausted", "unknown", "disabled", "down"}
        assert item["source"] in {
            "config", "live", "account_service", "upstream_headers", "gateway",
        }
        for value in item["details"].values():
            assert value is None or isinstance(value, (str, int, float, bool))
    for key in (
        "plantnet_attempts", "plantnet_cost", "llm_upstream", "moderation_ai_daily",
        "wikimedia_identity", "wikimedia_api", "wikimedia_media",
        "ip_daily_analyze",
        "ip_daily_identify", "ip_daily_plantnet", "ip_daily_chat", "ip_daily_care_plan",
        "ip_daily_species_ai", "rate_limit", "abuse_ban", "inference_admission",
        "daily_write_telemetry", "daily_write_community_scan", "daily_write_feedback",
        "guest_gamma_analysis", "guest_ai_doctor", "chat_session_turns",
        "chat_session_tokens", "chat_sessions", "account_gamma_analysis", "account_ai_doctor",
    ):
        assert key in items, key

    attempts = items["plantnet_attempts"]
    assert attempts["service"] == "PlantNet"
    assert (attempts["limit"], attempts["used"], attempts["remaining"]) == (50, 45, 5)
    assert attempts["state"] == "warning"
    assert attempts["source"] == "account_service"
    assert attempts["updated_at"] == 1_900_000_000
    assert items["plantnet_cost"]["state"] == "ok"

    gamma = items["account_gamma_analysis"]
    assert gamma["used"] == 12 and gamma["limit"] is None
    assert gamma["details"]["free_daily_limit"] == 15
    assert gamma["details"]["pro_daily_limit"] == 30
    assert gamma["details"]["accounts_today"] == 4
    assert gamma["details"]["denied_today"] == 1

    analyze = items["ip_daily_analyze"]
    assert analyze["used"] is None and analyze["state"] == "unknown"
    assert analyze["service"] == "PlantDiseases API"
    assert analyze["details"]["max_keys"] > 0
    assert items["inference_admission"]["used"] == 0
    assert items["inference_admission"]["source"] == "live"

    llm = items["llm_upstream"]
    assert llm["service"] == "codex-lb" and llm["name"] == "LLM backend"
    assert "api_key_set" in llm["details"] and "base_url_set" in llm["details"]
    assert ops.calls == 1
    text = json.dumps(body)
    assert _UUID.search(text) is None
    assert "testclient" not in text


def test_limits_reflect_live_counters_without_identities(client, staff, ops):
    import main

    with main._admission_lock:
        main._inference_inflight = 3
        main._inference_inflight_by_ip["203.0.113.9"] = 3
    main._analyze_quota.try_consume("198.51.100.7")
    main._analyze_quota.try_consume("198.51.100.7")
    main._consume_daily_write("feedback", "198.51.100.8", 200)
    try:
        items = {item["key"]: item for item in _limits(client)["items"]}
    finally:
        with main._admission_lock:
            main._inference_inflight = 0
            main._inference_inflight_by_ip.clear()
        main._daily_write_counts.clear()
    admission = items["inference_admission"]
    assert admission["used"] == 3
    assert admission["details"]["clients_inflight"] == 1
    assert items["ip_daily_analyze"]["details"]["tracked_keys"] == 1
    assert items["ip_daily_analyze"]["details"]["requests_today"] == 2
    assert items["daily_write_feedback"]["details"]["tracked_keys"] == 1
    text = json.dumps(items)
    for address in ("203.0.113.9", "198.51.100.7", "198.51.100.8"):
        assert address not in text


def test_limits_mark_account_sections_unavailable_when_unconfigured(client, staff, monkeypatch):
    monkeypatch.setattr(account_ops, "ops_summary_client", None)
    items = {item["key"]: item for item in _limits(client)["items"]}
    for key in ("plantnet_attempts", "plantnet_cost", "account_features"):
        assert items[key]["state"] == "unknown"
        assert items[key]["details"]["reason"] == "account_service_unconfigured"
    assert "rate_limit" in items


def test_limits_mark_account_sections_unavailable_when_unreachable(client, staff, monkeypatch):
    monkeypatch.setattr(account_ops, "ops_summary_client", FakeOps(fail=True))
    items = {item["key"]: item for item in _limits(client)["items"]}
    assert items["plantnet_attempts"]["details"]["reason"] == "account_service_unavailable"


def test_limits_disabled_plantnet_budget(client, staff, monkeypatch):
    summary = _summary()
    summary["plantnet_budget"].update(configured=False, attempt_limit=None, cost_limit_micros=None)
    monkeypatch.setattr(account_ops, "ops_summary_client", FakeOps(summary))
    items = {item["key"]: item for item in _limits(client)["items"]}
    assert items["plantnet_attempts"]["state"] == "disabled"
    assert items["plantnet_attempts"]["limit"] is None


def test_llm_item_unknown_until_a_reply_is_seen(client, staff, ops, monkeypatch):
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "http://llm.test/v1")
    monkeypatch.setattr(ai_services, "_upstream_limits", {})
    llm = {item["key"]: item for item in _limits(client)["items"]}["llm_upstream"]
    assert llm["state"] == "unknown"
    assert llm["details"]["mode"] == "idle"
    assert llm["kind"] == "status" and llm["window"] == "now"
    assert "note" in llm["details"]
    assert llm["details"]["base_url_set"] is True
    # The stubbed usage read answered 404: not a codex-lb, nothing to show.
    assert llm["details"]["usage_endpoint"] == "not served (HTTP 404)"


def test_llm_item_disabled_when_unconfigured(client, staff, ops, monkeypatch):
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "")
    llm = {item["key"]: item for item in _limits(client)["items"]}["llm_upstream"]
    assert llm["state"] == "disabled"


class _JsonResponse:
    def __init__(self, status_code: int, body, headers: dict | None = None):
        self.status_code = status_code
        self._body = body
        self.headers = headers or {}

    def json(self):
        if isinstance(self._body, Exception):
            raise self._body
        return self._body


_CODEX_USAGE = {
    "request_count": 3, "total_tokens": 10, "cached_input_tokens": 0, "total_cost_usd": 0.0,
    "limits": [],
    "upstream_limits": [
        {"limit_type": "credits", "limit_window": "5h", "max_value": 1000,
         "current_value": 960, "remaining_value": 40, "model_filter": None,
         "reset_at": "2026-11-30T20:00:00Z", "source": "aggregate"},
        {"limit_type": "credits", "limit_window": "7d", "max_value": 5000,
         "current_value": 1000, "remaining_value": 4000, "model_filter": None,
         "reset_at": "2026-12-03T00:00:00Z", "source": "aggregate"},
    ],
    "account_pool_usage": {"primary": 4.0, "secondary": 80.0},
}


def _use_gateway(monkeypatch, reply):
    import requests

    seen = []

    def fake_get(url, headers=None, timeout=None):
        seen.append({"url": url, "headers": headers})
        if isinstance(reply, Exception):
            raise reply
        return reply

    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "http://llm.test/v1")
    monkeypatch.setattr(ai_services, "LLM_API_KEY", "sk-clb-test")
    monkeypatch.setattr(ai_services, "_fetch_gateway_usage", ai_services._real_fetch_gateway_usage)
    monkeypatch.setattr(requests, "get", fake_get)
    return seen


def test_gateway_usage_is_read_with_the_chat_key_and_kept_as_numbers(monkeypatch):
    seen = _use_gateway(monkeypatch, _JsonResponse(200, _CODEX_USAGE))
    usage = ai_services.refresh_gateway_usage()
    assert seen == [{"url": "http://llm.test/v1/usage", "headers": {
        "Accept": "application/json", "Authorization": "Bearer sk-clb-test",
    }}]
    assert usage["supported"] is True and usage["reachable"] is True
    assert usage["pool_primary_remaining_percent"] == 4.0
    assert usage["pool_secondary_remaining_percent"] == 80.0
    assert [w["window"] for w in usage["windows"]] == ["5h", "7d"]
    assert usage["windows"][0]["reset_at"] == 1796068800
    # Cached: a second read within the window makes no request.
    ai_services.refresh_gateway_usage()
    assert len(seen) == 1
    assert "sk-clb" not in json.dumps(ai_services.gateway_usage_snapshot())


def test_gateway_mode_low_then_exhausted_by_figures(client, staff, ops, monkeypatch):
    _use_gateway(monkeypatch, _JsonResponse(200, _CODEX_USAGE))
    items = {item["key"]: item for item in _limits(client)["items"]}
    llm = items["llm_upstream"]
    assert llm["details"]["mode"] == "low" and llm["state"] == "warning"
    assert llm["details"]["lowest_remaining_percent"] == 4.0
    primary = items["llm_pool_primary"]
    assert (primary["limit"], primary["used"], primary["remaining"]) == (100, 96.0, 4.0)
    assert primary["window"] == "5h" and primary["resets_at"] == 1796068800
    assert items["llm_pool_secondary"]["state"] == "ok"

    empty = json.loads(json.dumps(_CODEX_USAGE))
    empty["account_pool_usage"] = {"primary": 0.0, "secondary": 80.0}
    _use_gateway(monkeypatch, _JsonResponse(200, empty))
    ai_services.refresh_gateway_usage(force=True)
    import main
    import routes_admin_ops

    component = next(
        c
        for c in routes_admin_ops._integration_components(main, {"key": "prompt_cache"})
        if c["key"] == "llm"
    )
    assert component["state"] == "degraded" and component["details"]["mode"] == "exhausted"
    assert "No account has limits left" in component["summary"]


def test_key_usage_shows_figures_that_move_with_every_call(client, staff, ops, monkeypatch):
    """The key's lifetime totals and its own limits are rows of their own: a
    backend in use always has a figure, whatever the pool section shows."""
    body = json.loads(json.dumps(_CODEX_USAGE))
    body["request_count"], body["total_tokens"] = 1234, 5_600_000
    body["cached_input_tokens"], body["total_cost_usd"] = 4_000_000, 12.3456789
    body["limits"] = [
        {"limit_type": "total_tokens", "limit_window": "daily", "max_value": 1_000_000,
         "current_value": 250_000, "remaining_value": 750_000, "model_filter": None,
         "reset_at": "2026-12-01T00:00:00Z", "source": "api_key_limit"},
        {"limit_type": "cost_usd", "limit_window": "monthly", "max_value": 50_000_000,
         "current_value": 45_000_000, "remaining_value": 5_000_000,
         "model_filter": "gpt-6.2-terra", "reset_at": "2027-01-01T00:00:00Z",
         "source": "api_key_limit"},
    ]
    _use_gateway(monkeypatch, _JsonResponse(200, body))
    items = {item["key"]: item for item in _limits(client)["items"]}
    requests_row = items["llm_key_requests"]
    assert (requests_row["used"], requests_row["limit"]) == (1234, None)
    assert requests_row["kind"] == "usage" and requests_row["window"] == "total"
    tokens = items["llm_key_tokens"]
    assert tokens["used"] == 5_600_000
    assert tokens["details"] == {"cached_input_tokens": 4_000_000, "cost_usd": 12.3457}
    daily = items["llm_key_limit_0"]
    assert (daily["limit"], daily["used"], daily["remaining"]) == (1_000_000, 250_000, 750_000)
    assert daily["window"] == "day" and daily["unit"] == "tokens" and daily["state"] == "ok"
    monthly = items["llm_key_limit_1"]
    # Cost limits are microdollars on the wire, dollars on the page.
    assert (monthly["limit"], monthly["used"]) == (50.0, 45.0)
    assert monthly["window"] == "month" and monthly["state"] == "warning"
    assert "gpt-6.2-terra" in monthly["name"]
    assert items["llm_upstream"]["details"]["usage_note"] is None
    assert items["llm_upstream"]["details"]["limit_figures"] is True


def test_pool_rows_come_from_the_aggregate_windows_when_the_pool_share_is_hidden(
    client, staff, ops, monkeypatch,
):
    body = json.loads(json.dumps(_CODEX_USAGE))
    body["account_pool_usage"] = None
    # codex-lb repeats the pool's windows in ``limits`` for a key with no limits
    # of its own: they are the pool rows, not key limits.
    body["limits"] = body["upstream_limits"]
    _use_gateway(monkeypatch, _JsonResponse(200, body))
    items = {item["key"]: item for item in _limits(client)["items"]}
    primary = items["llm_pool_primary"]
    assert (primary["limit"], primary["used"], primary["remaining"]) == (100, 96.0, 4.0)
    assert primary["resets_at"] == 1796068800
    assert items["llm_pool_secondary"]["used"] == 20.0
    assert not [key for key in items if key.startswith("llm_key_limit_")]
    assert items["llm_upstream"]["details"]["mode"] == "low"


def test_pool_rows_fall_back_to_the_chat_reply_headers(client, staff, ops, monkeypatch):
    """The usage route refuses the key (codex-lb needs a valid key there even
    with key auth off), yet every chat reply carries the pool's used share."""
    _use_gateway(monkeypatch, _JsonResponse(401, {"error": {"code": "invalid_api_key"}}))
    monkeypatch.setattr(ai_services, "_upstream_limits", {})
    reset_at = int(time.time()) + 3600
    ai_services._record_upstream_limits(_JsonResponse(200, {}, {
        "x-codex-primary-used-percent": "93.5",
        "x-codex-primary-window-minutes": "300",
        "x-codex-primary-reset-at": str(reset_at),
        "x-codex-secondary-used-percent": "20.0",
    }))
    items = {item["key"]: item for item in _limits(client)["items"]}
    primary = items["llm_pool_primary"]
    assert (primary["used"], primary["remaining"]) == (93.5, 6.5)
    assert primary["source"] == "upstream_headers" and primary["resets_at"] == reset_at
    assert primary["state"] == "warning"
    assert items["llm_pool_secondary"]["remaining"] == 80.0
    llm = items["llm_upstream"]
    assert llm["details"]["mode"] == "low"
    assert llm["details"]["usage_endpoint"] == "not served (HTTP 401)"
    assert "needs a valid codex-lb API key" in llm["details"]["usage_note"]


def test_usage_note_explains_a_reply_without_figures(client, staff, ops, monkeypatch):
    _use_gateway(monkeypatch, _JsonResponse(200, {
        "limits": [], "upstream_limits": [], "account_pool_usage": None,
    }))
    llm = {item["key"]: item for item in _limits(client)["items"]}["llm_upstream"]
    assert "usage sections may be hidden" in llm["details"]["usage_note"]
    # The status row is told it stands alone, so the page can say so in the row.
    assert llm["details"]["limit_figures"] is False


def test_wikimedia_rows_show_identity_and_a_throttle_in_progress(client, staff, ops, monkeypatch):
    import wikimedia_http

    monkeypatch.delenv("SPECIES_INFO_CONTACT", raising=False)
    monkeypatch.delenv("ACCOUNT_ISSUER", raising=False)
    items = {item["key"]: item for item in _limits(client)["items"]}
    identity = items["wikimedia_identity"]
    assert identity["details"]["mode"] == "anonymous" and identity["state"] == "warning"
    assert items["wikimedia_media"]["details"]["mode"] == "idle"

    monkeypatch.setenv("SPECIES_INFO_CONTACT", "ops@example.org")
    wikimedia_http.note_ok("https://en.wikipedia.org/api/rest_v1/page/summary/Rosa")
    wikimedia_http.note_throttled("https://upload.wikimedia.org/a.jpg", 60)
    items = {item["key"]: item for item in _limits(client)["items"]}
    assert items["wikimedia_identity"]["details"]["mode"] == "identified"
    assert items["wikimedia_identity"]["state"] == "ok"
    api = items["wikimedia_api"]
    assert api["details"]["mode"] == "serving" and api["state"] == "ok" and api["used"] == 1
    media = items["wikimedia_media"]
    assert media["details"]["mode"] == "throttled" and media["state"] == "exhausted"
    assert media["resets_at"] > media["updated_at"]
    assert media["details"]["throttled_since_start"] == 1
    # Counts only: no URL, file or species name leaves the process.
    assert "a.jpg" not in json.dumps(items) and "Rosa" not in json.dumps(items)


def test_gateway_mode_stays_exhausted_after_no_accounts_until_a_reply_works(monkeypatch):
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "http://llm.test/v1")
    ai_services._record_upstream_limits(_JsonResponse(200, {}))
    assert ai_services.gateway_status()["mode"] == "serving"
    ai_services._record_upstream_limits(_JsonResponse(503, {"error": {
        "message": "No active accounts available", "type": "server_error",
        "code": "no_accounts",
    }}))
    gateway = ai_services.gateway_status()
    assert gateway["mode"] == "exhausted" and gateway["state"] == "degraded"
    assert "no_accounts" in gateway["summary"]
    assert ai_services.upstream_limits_snapshot()["last_error_code"] == "no_accounts"
    # Still exhausted later, with no traffic in between...
    assert ai_services.gateway_status(time.time() + 600)["mode"] == "exhausted"
    # ...until a reply works again.
    ai_services._record_upstream_limits(_JsonResponse(200, {}))
    assert ai_services.gateway_status()["mode"] == "serving"


def test_gateway_mode_clears_when_the_usage_read_shows_capacity(monkeypatch):
    _use_gateway(monkeypatch, _JsonResponse(200, _CODEX_USAGE))
    ai_services._record_upstream_limits(_JsonResponse(429, {"error": {
        "code": "usage_limit_reached", "type": "usage_limit_reached", "message": "x",
    }}))
    assert ai_services.gateway_status()["mode"] == "exhausted"
    ai_services.refresh_gateway_usage(force=True)
    assert ai_services.gateway_status()["mode"] == "low"


def test_gateway_mode_unreachable_and_rejecting(monkeypatch):
    import requests

    _use_gateway(monkeypatch, requests.ConnectionError("refused"))
    ai_services.refresh_gateway_usage()
    gateway = ai_services.gateway_status()
    assert gateway["mode"] == "unreachable" and gateway["state"] == "down"
    with ai_services._gateway_lock:
        ai_services._gateway_usage.clear()
    ai_services._record_upstream_limits(_JsonResponse(401, {"error": {"code": "invalid_api_key"}}))
    gateway = ai_services.gateway_status()
    assert gateway["mode"] == "rejecting" and "invalid_api_key" in gateway["summary"]
    # Junk codes are never stored verbatim.
    ai_services._record_upstream_limits(_JsonResponse(400, {"error": {"code": "<b>x</b>"}}))
    assert ai_services.upstream_limits_snapshot()["last_error_code"] is None
    ai_services._record_upstream_limits(_JsonResponse(500, ValueError("html")))
    assert ai_services.gateway_status()["summary"] == "The last call was refused (HTTP 500)."


class _HeaderResponse:
    def __init__(self, status_code: int, headers: dict):
        self.status_code = status_code
        self.headers = headers


def test_call_llm_records_upstream_rate_limit_headers(monkeypatch):
    monkeypatch.setattr(ai_services, "_upstream_limits", {})
    before = time.time()
    ai_services._record_upstream_limits(_HeaderResponse(200, {
        "x-ratelimit-limit-requests": "100",
        "x-ratelimit-remaining-requests": "15",
        "x-ratelimit-reset-requests": "6m0s",
        "x-ratelimit-limit-tokens": "40000",
        "x-ratelimit-remaining-tokens": "39000",
        "x-ratelimit-reset-tokens": "250ms",
        "authorization": "Bearer secret",
    }))
    snapshot = ai_services.upstream_limits_snapshot()
    assert snapshot["headers"] == {
        "limit_requests": 100, "remaining_requests": 15, "reset_requests": 360.0,
        "limit_tokens": 40000, "remaining_tokens": 39000, "reset_tokens": 0.25,
    }
    assert snapshot["last_status"] == 200
    assert snapshot["headers_at"] >= before
    assert "last_429_at" not in snapshot
    ai_services._record_upstream_limits(_HeaderResponse(429, {"retry-after": "7"}))
    snapshot = ai_services.upstream_limits_snapshot()
    assert snapshot["last_status"] == 429 and snapshot["count_429"] == 1
    assert snapshot["headers"] == {"retry_after": 7.0}
    # Junk and header-less replies record nothing harmful and never raise.
    ai_services._record_upstream_limits(_HeaderResponse(200, {"x-ratelimit-limit-requests": "lots"}))
    ai_services._record_upstream_limits(object())


def test_call_llm_feeds_the_snapshot_from_its_own_replies(monkeypatch):
    import requests

    class _Resp:
        status_code = 200
        headers = {"x-ratelimit-limit-requests": "60", "x-ratelimit-remaining-requests": "59"}

        def raise_for_status(self):
            pass

        def json(self):
            return {"choices": [{"message": {"content": "ok"}, "finish_reason": "stop"}],
                    "usage": {"prompt_tokens": 1, "completion_tokens": 1}}

    calls = []
    monkeypatch.setattr(ai_services, "_upstream_limits", {})
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "http://llm.test/v1")
    monkeypatch.setattr(requests, "post", lambda *a, **k: calls.append(1) or _Resp())
    # The autouse guard replaced ``_call_llm``; this test runs the real one.
    text, *_rest = _REAL_CALL_LLM("sys", [{"role": "user", "content": "hi"}])
    assert text == "ok" and len(calls) == 1
    assert ai_services.upstream_limits_snapshot()["headers"] == {
        "limit_requests": 60, "remaining_requests": 59,
    }


def test_llm_item_from_captured_headers(client, staff, ops, monkeypatch):
    monkeypatch.setattr(ai_services, "LLM_BASE_URL", "http://llm.test/v1")
    monkeypatch.setattr(ai_services, "_upstream_limits", {})
    ai_services._record_upstream_limits(_HeaderResponse(200, {
        "x-ratelimit-limit-requests": "100",
        "x-ratelimit-remaining-requests": "10",
        "x-ratelimit-reset-requests": "30s",
    }))
    llm = {item["key"]: item for item in _limits(client)["items"]}["llm_upstream"]
    assert (llm["limit"], llm["used"], llm["remaining"]) == (100, 90, 10)
    assert llm["state"] == "warning"
    assert llm["source"] == "upstream_headers"
    assert isinstance(llm["resets_at"], int) and isinstance(llm["updated_at"], int)
    assert "llm.test" not in json.dumps(llm)


# ── /api/admin/subscriptions ───────────────────────────────────────────


def test_subscriptions_pass_the_account_summary_through(client, staff, ops):
    response = client.get("/api/admin/subscriptions", headers=_auth("admin"))
    assert response.status_code == 200, response.text
    assert response.headers["cache-control"] == "no-store"
    expected = _summary()["subscriptions"]
    assert response.json() == {"available": True, **expected}


@pytest.mark.parametrize("client_value", [None, FakeOps(fail=True)])
def test_subscriptions_unavailable(client, staff, monkeypatch, client_value):
    monkeypatch.setattr(account_ops, "ops_summary_client", client_value)
    response = client.get("/api/admin/subscriptions", headers=_auth("admin"))
    assert response.status_code == 200
    assert response.json() == {
        "available": False, "billing_enabled": False, "total": 0,
        "by_state": [], "by_plan": [], "new_by_day": [],
    }


# ── account_ops client ─────────────────────────────────────────────────


class _UrlResponse(io.BytesIO):
    def __init__(self, body: bytes, *, status: int = 200):
        super().__init__(body)
        self.status = status

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        self.close()


def test_client_sends_the_service_token_caches_and_strips_unknown_fields(monkeypatch):
    captured = []
    payload = _summary()
    payload["subscriptions"]["by_plan"][0]["account_id"] = str(uuid.uuid4())
    payload["extra_ids"] = [str(uuid.uuid4())]

    def _open(request, *, timeout):
        captured.append((request, timeout))
        return _UrlResponse(json.dumps(payload).encode())

    monkeypatch.setattr(account_ops, "_open_no_redirect", _open)
    client = account_ops.AccountOpsClient(base_url="http://account-api:8000", service_token="s" * 64)
    first = client.summary()
    second = client.summary()
    assert len(captured) == 1
    request, timeout = captured[0]
    assert request.full_url == "http://account-api:8000/v1/internal/ops/summary"
    assert request.get_method() == "GET"
    assert request.get_header("X-internal-service-token") == "s" * 64
    assert timeout == 3.0
    assert first == second
    assert "extra_ids" not in first
    assert _UUID.search(json.dumps(first)) is None


def test_client_fails_closed(monkeypatch):
    client = account_ops.AccountOpsClient(base_url="http://account-api:8000", service_token="s" * 64)

    def _broken(request, *, timeout):
        raise OSError("down")

    monkeypatch.setattr(account_ops, "_open_no_redirect", _broken)
    with pytest.raises(account_ops.OpsSummaryUnavailable):
        client.summary()
    for body in (b"not json", json.dumps({"generated_at": 1}).encode(),
                 json.dumps(_summary(generated_at="soon")).encode()):
        monkeypatch.setattr(account_ops, "_open_no_redirect",
                            lambda request, *, timeout, body=body: _UrlResponse(body))
        with pytest.raises(account_ops.OpsSummaryUnavailable):
            client.summary()


def test_client_is_unconfigured_without_settings(monkeypatch):
    for name in ("ENVIRONMENT", "ACCOUNT_ISSUER", "INTERNAL_SERVICE_TOKEN_FILE"):
        monkeypatch.delenv(name, raising=False)
    assert account_ops.AccountOpsClient.from_env() is None
