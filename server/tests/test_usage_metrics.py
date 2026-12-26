"""Anonymous usage totals (usage_metrics.py, routes_meta.py, routes_admin_usage.py).

The daily report endpoint, the scan and identify counters, the offline GeoIP
lookup (a fake reader: no database file is committed), the store's schema and
privacy guarantees, prune, the nightly snapshots, the admin endpoints and the
GeoLite2 fetch helper. No test touches the network.
"""

from __future__ import annotations

import asyncio
import hashlib
import io
import json
import logging
import sqlite3
import tarfile
import threading
import time
from datetime import UTC, date, datetime, timedelta
from pathlib import Path
from types import SimpleNamespace

import pytest

import account_ops
import geoip
import usage_metrics
import usage_snapshot
from tests.conftest import _test_access_token
from tests.test_admin_ops import FakeRoles

CLIENT_IP = "81.2.69.160"
OTHER_IP = "81.2.69.199"  # same /24 as CLIENT_IP
FAR_PAST = "2000-01-01"
FAR_FUTURE = "2100-01-01"
ADMIN_PATHS = (
    "/api/admin/usage",
    "/api/admin/scans",
    "/api/admin/diseases",
    "/api/admin/geo",
    "/api/admin/community",
)


def _today() -> str:
    return datetime.now(UTC).date().isoformat()


def _ago(days: int) -> str:
    return (datetime.now(UTC).date() - timedelta(days=days)).isoformat()


def _auth(label: str) -> dict:
    return {"Authorization": f"Bearer {_test_access_token(label, label.title())}"}


def _rows(*metrics: str) -> list[tuple]:
    return [row for row in usage_metrics.rows(metrics, FAR_PAST, FAR_FUTURE)]


def _total(metric: str, *keys: str) -> int:
    """Sum of ``metric`` over rows whose leading keys equal ``keys``."""
    return sum(
        row[5] for row in _rows(metric)
        if tuple(row[2:2 + len(keys)]) == tuple(keys)
    )


def _report(**overrides) -> dict:
    body = {
        "schema": 1,
        "app_version": "1.9",
        "app_build": 19,
        "android_api": 34,
        "signed_in": True,
        "locale": "ru",
        "first_in_week": True,
        "first_in_month": False,
        "active_days_7": 4,
        "active_days_28": 11,
        "opens_prev_day": 3,
        "install": False,
        "aqua_days": [
            {"day": _ago(1), "scans": 4, "abstained": 1,
             "classes": {"leaf_spot": 1, "healthy": 1}},
        ],
    }
    body.update(overrides)
    return body


class FakeReader:
    """Stands in for a ``maxminddb`` reader over a GeoLite2-City file."""

    def __init__(self, table: dict[str, dict] | None = None):
        self.table = table if table is not None else {
            CLIENT_IP: _record("GB", "England"),
            OTHER_IP: _record("GB", "England"),
        }
        self.lookups = 0
        self.closed = False

    def get(self, address: str):
        self.lookups += 1
        return self.table.get(address)

    def metadata(self):
        return SimpleNamespace(database_type="GeoLite2-City", build_epoch=1_795_000_000)

    def close(self):
        self.closed = True


def _record(country: str, region: str | None) -> dict:
    record: dict = {"country": {"iso_code": country, "names": {"en": "Somewhere"}}}
    if region is not None:
        record["subdivisions"] = [{"iso_code": "X", "names": {"en": region, "ru": "Где-то"}}]
    return record


@pytest.fixture
def usage_store(tmp_path, monkeypatch):
    """A private usage store, empty buffers and per-IP daily caps."""
    import main

    usage_metrics.discard_pending()
    monkeypatch.setattr(usage_metrics, "USAGE_METRICS_DB_PATH", tmp_path / "usage.db")
    with main._daily_write_lock:
        main._daily_write_counts.clear()
    yield usage_metrics
    usage_metrics.discard_pending()


@pytest.fixture
def geo(tmp_path, monkeypatch):
    """A configured GeoIP database answered by :class:`FakeReader`."""
    database = tmp_path / "GeoLite2-City.mmdb"
    database.write_bytes(b"fake mmdb")
    reader = FakeReader()
    opened: list[str] = []

    def _open(path: str):
        opened.append(path)
        return reader

    geoip.reset()
    monkeypatch.setattr(geoip, "GEOIP_DB_PATH", str(database))
    monkeypatch.setattr(geoip, "_open_reader", _open)
    reader.opened = opened
    yield reader
    geoip.reset()


@pytest.fixture
def from_ip(monkeypatch):
    """Every request comes from ``CLIENT_IP`` (as a trusted proxy would say)."""
    import main

    monkeypatch.setattr(main, "_client_ip", lambda request: CLIENT_IP)
    return CLIENT_IP


@pytest.fixture
def staff(monkeypatch, community_store):
    import main

    roles = FakeRoles({"admin": [("admin", "*")], "globalmod": [("moderator", "*")]})
    monkeypatch.setattr(main, "community_roles", roles)
    return roles


# ── §1 X-App-Version ───────────────────────────────────────────────────


@pytest.mark.parametrize(
    ("value", "expected"),
    [
        ("1.9+19", "1.9+19"),
        ("2.0.1-beta_2+123456789", "2.0.1-beta_2+123456789"),
        ("1.9", "unknown"),
        ("+19", "unknown"),
        (".9+19", "unknown"),
        ("1.9+", "unknown"),
        ("1.9+1234567890", "unknown"),
        ("1.9+19 ", "unknown"),
        ("1.9+19\n", "unknown"),
        ("1 9+19", "unknown"),
        ("a" * 25 + "+1", "unknown"),
        ("1.9+19;DROP", "unknown"),
        ("", "unknown"),
        (None, "unknown"),
        (19, "unknown"),
    ],
)
def test_app_version_header_is_parsed_strictly(value, expected):
    assert usage_metrics.parse_app_version(value) == expected


# ── §2 POST /api/usage/daily ───────────────────────────────────────────


def test_daily_report_counts_every_metric(client, usage_store, geo, from_ip):
    response = client.post("/api/usage/daily", json=_report(install=True, first_in_month=True))
    assert response.status_code == 200, response.text
    assert response.json() == {"ok": True, "recorded": True}

    today = _today()
    version = "1.9+19"
    assert _rows("active") == [(today, "active", version, "1", "33-34", 1)]
    assert _rows("active_geo") == [(today, "active_geo", "GB", "England", "", 1)]
    assert _rows("active_locale") == [(today, "active_locale", "ru", "", "", 1)]
    assert _rows("active_week") == [(today, "active_week", version, "1", "", 1)]
    assert _rows("active_month") == [(today, "active_month", version, "1", "", 1)]
    assert _rows("freq7") == [(today, "freq7", "4", "", "", 1)]
    assert _rows("freq28") == [(today, "freq28", "11", "", "", 1)]
    assert _rows("opens_prev_day") == [(today, "opens_prev_day", "2-3", "", "", 1)]
    assert _rows("install") == [(today, "install", version, "GB", "England", 1)]
    # On-device scans land on the day they were made.
    assert sorted(_rows("aqua_scan")) == sorted([
        (_ago(1), "aqua_scan", "abstained", "", version, 1),
        (_ago(1), "aqua_scan", "diagnosed", "healthy", version, 1),
        (_ago(1), "aqua_scan", "diagnosed", "leaf_spot", version, 1),
        (_ago(1), "aqua_scan", "other", "", version, 1),
    ])


def test_daily_report_without_optional_signals(client, usage_store):
    body = _report(
        first_in_week=False, signed_in=False, opens_prev_day=0, aqua_days=[], locale="de-AT",
        android_api=19,
    )
    response = client.post("/api/usage/daily", json=body)
    assert response.json() == {"ok": True, "recorded": True}
    today = _today()
    assert _rows("active") == [(today, "active", "1.9+19", "0", "below-21", 1)]
    # No GeoIP database configured: geo is unknown, never an error.
    assert _rows("active_geo") == [(today, "active_geo", "unknown", "", "", 1)]
    assert _rows("active_locale") == [(today, "active_locale", "other", "", "", 1)]
    assert _rows("active_week", "active_month", "opens_prev_day", "install", "aqua_scan") == []


@pytest.mark.parametrize(
    "change",
    [
        {"schema": 2},
        {"schema": "1"},
        {"device_id": "abc"},
        {"installation_id": "0f8fad5b-d9cb-469f-a165-70867728950e"},
        {"app_version": "1.9 beta"},
        {"app_version": ""},
        {"app_version": "a" * 25},
        {"app_build": -1},
        {"app_build": 1_000_000_000},
        {"app_build": "19"},
        {"android_api": 0},
        {"android_api": 101},
        {"signed_in": "yes"},
        {"signed_in": 1},
        {"locale": ""},
        {"locale": "r u"},
        {"locale": "x" * 17},
        {"active_days_7": 0},
        {"active_days_7": 8},
        {"active_days_28": 29},
        {"active_days_7": 5, "active_days_28": 4},
        {"opens_prev_day": 51},
        {"opens_prev_day": -1},
        {"install": None},
        {"aqua_days": [{"day": _ago(day), "scans": 1, "abstained": 0, "classes": {}}
                       for day in range(1, 9)]},
        {"aqua_days": [{"day": _ago(9), "scans": 1, "abstained": 0, "classes": {}}]},
        {"aqua_days": [{"day": "2999-01-01", "scans": 1, "abstained": 0, "classes": {}}]},
        {"aqua_days": [{"day": "yesterday", "scans": 1, "abstained": 0, "classes": {}}]},
        {"aqua_days": [{"day": _ago(1), "scans": 501, "abstained": 0, "classes": {}}]},
        {"aqua_days": [{"day": _ago(1), "scans": 1, "abstained": -1, "classes": {}}]},
        {"aqua_days": [{"day": _ago(1), "scans": 1, "abstained": 0,
                        "classes": {"Rose Rust!": 1}}]},
        {"aqua_days": [{"day": _ago(1), "scans": 1, "abstained": 0,
                        "classes": {"leaf_spot": 501}}]},
        {"aqua_days": [{"day": _ago(1), "scans": 1, "abstained": 0, "classes": {},
                        "note": "free text"}]},
        {"aqua_days": [{"day": _ago(1), "scans": 1, "abstained": 0, "classes": {}},
                       {"day": _ago(1), "scans": 1, "abstained": 0, "classes": {}}]},
    ],
)
def test_daily_report_rejects_invalid_values(client, usage_store, change):
    response = client.post("/api/usage/daily", json=_report(**change))
    assert response.status_code == 422, (change, response.text)
    assert _rows("active") == []


def test_daily_report_counts_an_unknown_aqua_class_as_other(client, usage_store):
    """The on-device model can ship a class the server head lacks; the day is
    kept and that class is counted as "other" instead of dropping the report."""
    body = _report(aqua_days=[{"day": _ago(1), "scans": 2, "abstained": 0,
                               "classes": {"rose_rust": 1, "leaf_spot": 1}}])
    response = client.post("/api/usage/daily", json=body)
    assert response.status_code == 200 and response.json()["recorded"] is True
    usage_metrics.flush()
    keys = {row[3] for row in _rows("aqua_scan")}
    assert "other" in keys and "leaf_spot" in keys and "rose_rust" not in keys


@pytest.mark.parametrize("missing", ["schema", "signed_in", "aqua_days", "active_days_28"])
def test_daily_report_requires_every_field_but_aqua(client, usage_store, missing):
    body = _report()
    body.pop(missing)
    expected = 200 if missing == "aqua_days" else 422
    assert client.post("/api/usage/daily", json=body).status_code == expected


def test_daily_report_accepts_not_a_plant_and_the_window_edges(client, usage_store):
    body = _report(aqua_days=[
        {"day": _ago(8), "scans": 2, "abstained": 0, "classes": {"not_a_plant": 2}},
        {"day": _ago(7), "scans": 500, "abstained": 500, "classes": {}},
    ])
    assert client.post("/api/usage/daily", json=body).json()["recorded"] is True
    assert _total("aqua_scan", "diagnosed", "not_a_plant") == 2
    assert _total("aqua_scan", "abstained") == 500


def test_daily_report_cap_per_ip_answers_recorded_false(client, usage_store, monkeypatch):
    import main

    monkeypatch.setattr(main, "USAGE_DAILY_CAP_PER_IP", 2)
    answers = [client.post("/api/usage/daily", json=_report()).json() for _ in range(3)]
    assert answers == [
        {"ok": True, "recorded": True},
        {"ok": True, "recorded": True},
        {"ok": True, "recorded": False},
    ]
    assert _total("active") == 2


def test_daily_report_default_cap_is_fifty(usage_store):
    import main

    assert main.USAGE_DAILY_CAP_PER_IP == 50


def test_daily_report_survives_a_failing_store(client, usage_store, monkeypatch):
    def _broken(*_args, **_kwargs):
        raise RuntimeError("disk on fire")

    monkeypatch.setattr(usage_metrics, "daily_report_increments", _broken)
    response = client.post("/api/usage/daily", json=_report())
    assert response.status_code == 200
    assert response.json() == {"ok": True, "recorded": False}


def test_daily_report_needs_no_api_key_like_other_app_routes(client, usage_store, monkeypatch):
    import main

    # With API keys optional, an unknown key is refused like everywhere else.
    bad = client.post("/api/usage/daily", json=_report(), headers={"X-API-Key": "nope"})
    assert bad.status_code == 401
    monkeypatch.setattr(main, "REQUIRE_API_KEY", True)
    monkeypatch.setattr(main, "API_KEYS", {"good-key": {}})
    assert client.post("/api/usage/daily", json=_report()).status_code == 401
    ok = client.post("/api/usage/daily", json=_report(), headers={"X-API-Key": "good-key"})
    assert ok.status_code == 200


def test_daily_route_is_in_the_app_contract():
    from tests import app_contract

    assert app_contract.class_for("POST", "/api/usage/daily") == "UsageDailyResponse"
    assert not app_contract.violations({"ok": True, "recorded": False}, "UsageDailyResponse")
    assert app_contract.violations({"ok": True}, "UsageDailyResponse")


# ── §3 scan and identify counters ──────────────────────────────────────


def _diagnosis(class_name="leaf_spot", confidence=0.9, **extra) -> dict:
    payload = {
        "class_name": class_name,
        "confidence": confidence,
        "all_probs": {class_name: confidence},
        "top_k": [{"class": class_name, "confidence": confidence}],
        "warnings": [],
        "severity": "medium",
        "prediction_set": {"classes": [class_name, "healthy"], "coverage": 0.9},
        "detection": {
            "is_diseased": True, "detector_confidence": 0.8, "regions": [],
            "primary_region": None,
        },
        "elapsed_ms": 1.0,
    }
    payload.update(extra)
    return payload


def _analyze(client, png_bytes, **kwargs):
    return client.post(
        "/api/analyze", files={"image": ("leaf.png", png_bytes, "image/png")}, **kwargs
    )


def test_analyze_diagnosed_counts_every_dimension(
    client, usage_store, geo, from_ip, png_bytes, monkeypatch
):
    import main

    monkeypatch.setattr(main.pipeline, "analyze", lambda img: _diagnosis())
    response = _analyze(client, png_bytes, headers={"X-App-Version": "1.9+19"},
                        params={"locale": "ru"})
    assert response.status_code == 200, response.text
    assert response.json()["abstained"] is False

    assert _total("scan", "diagnosed", "gamma", "guest") == 1
    assert _total("scan_class", "leaf_spot", "gamma", "85-95") == 1
    assert _total("scan_geo", "GB", "England", "diagnosed") == 1
    assert _total("scan_class_geo", "GB", "leaf_spot") == 1
    assert _total("scan_misc", "app_version", "1.9+19") == 1
    assert _total("scan_misc", "locale", "ru") == 1
    assert _total("scan_misc", "cache_hit", "0") == 1
    assert _total("scan_misc", "requested_family", "gamma") == 1
    assert _total("scan_misc", "conformal_size", "2") == 1
    assert _total("scan_misc", "severity", "medium") == 1
    assert _total("scan_misc", "species_resolved", "no") == 1
    assert _total("scan_misc", "latency", "<1s") == 1


def test_analyze_cache_hit_is_flagged(client, usage_store, png_bytes, monkeypatch):
    import main

    monkeypatch.setattr(main.pipeline, "analyze", lambda img: _diagnosis())
    assert _analyze(client, png_bytes).status_code == 200
    assert _analyze(client, png_bytes).json().get("is_repeat") is True
    assert _total("scan", "diagnosed") == 2
    assert _total("scan_misc", "cache_hit", "1") == 1
    assert _total("scan_misc", "cache_hit", "0") == 1
    # Without the header the version is unknown.
    assert _total("scan_misc", "app_version", "unknown") == 2


def test_analyze_abstention_counts_its_reason(client, usage_store, png_bytes, monkeypatch):
    import main

    monkeypatch.setattr(
        main.pipeline, "analyze",
        lambda img: _diagnosis(warnings=["nap_ood_gated"], prediction_set=None),
    )
    body = _analyze(client, png_bytes).json()
    assert body["abstained"] is True
    assert _total("scan", "abstained") == 1
    assert _total("scan_misc", "abstention_reason", body["abstention_reason"]) == 1
    assert _rows("scan_class") == []


def test_analyze_upload_rejection_and_error(client, usage_store, monkeypatch, png_bytes):
    import main

    bad = client.post(
        "/api/analyze", files={"image": ("leaf.png", b"not an image", "image/png")}
    )
    assert bad.status_code == 400
    assert _total("scan", "rejected_upload") == 1

    def _explode(img):
        raise RuntimeError("boom")

    monkeypatch.setattr(main.pipeline, "analyze", _explode)
    assert _analyze(client, png_bytes).status_code == 500
    assert _total("scan", "error") == 1


def test_analyze_timeout(client, usage_store, monkeypatch, png_bytes):
    import main

    def _slow(img):
        time.sleep(0.3)
        return _diagnosis()

    monkeypatch.setattr(main.pipeline, "analyze", _slow)
    monkeypatch.setattr(main, "INFERENCE_TIMEOUT", 0.01)
    assert _analyze(client, png_bytes).status_code == 504
    assert _total("scan", "timeout") == 1


def test_flush_during_first_init_does_not_deadlock(usage_store, monkeypatch):
    """The startup prune creates the table while a request flushes its counts."""
    monkeypatch.setattr(usage_store, "_write_lock", threading.RLock())
    flusher = threading.Thread(target=usage_store.flush, daemon=True)

    class HookedPath(type(Path())):
        def mkdir(self, *args, **kwargs):
            # Inside the pruner's init_db: let the flush run until it holds the
            # write lock, or for 0.5 s when init_db already holds it.
            if flusher.ident is None:
                flusher.start()
                deadline = time.monotonic() + 0.5
                while time.monotonic() < deadline and usage_store._write_lock.acquire(blocking=False):
                    usage_store._write_lock.release()
                    time.sleep(0.01)
            super().mkdir(*args, **kwargs)

    monkeypatch.setattr(
        usage_store, "USAGE_METRICS_DB_PATH", HookedPath(usage_store.USAGE_METRICS_DB_PATH))
    usage_store.add([("scan", "ok", 1)])
    pruner = threading.Thread(target=usage_store.prune_older_than, args=(30,), daemon=True)
    pruner.start()
    pruner.join(5)
    assert flusher.ident is not None
    flusher.join(5)
    assert not pruner.is_alive() and not flusher.is_alive()
    assert _total("scan", "ok") == 1


def test_analyze_busy_and_quota(client, usage_store, monkeypatch, png_bytes):
    import main

    monkeypatch.setattr(main, "INFER_MAX_INFLIGHT", 1)
    monkeypatch.setattr(main, "_inference_inflight", 0)
    monkeypatch.setattr(main, "_inference_inflight_by_ip", {})
    assert main._try_admit_inference("someone-else")
    assert _analyze(client, png_bytes).status_code == 503
    main._release_inference("someone-else")
    assert _total("scan", "busy") == 1

    monkeypatch.setattr(main._analyze_quota, "limit", 1)
    assert _analyze(client, png_bytes).status_code == 200
    assert _analyze(client, png_bytes).status_code == 429
    assert _total("scan", "quota") == 1


def test_analyze_pipeline_starting_is_an_error_not_busy(client, usage_store, monkeypatch, png_bytes):
    import main

    monkeypatch.setattr(main, "pipeline", None)
    assert _analyze(client, png_bytes).status_code == 503
    assert _total("scan", "error") == 1
    assert _total("scan", "busy") == 0


def test_analyze_api_key_and_account_callers():
    from starlette.requests import Request

    import analysis

    def request(headers: dict, principal=None) -> Request:
        scope = {
            "type": "http", "method": "POST", "path": "/api/analyze",
            "headers": [(k.lower().encode(), v.encode()) for k, v in headers.items()],
        }
        built = Request(scope)
        if principal is not None:
            built.state.legacy_api_key_principal = principal
        return built

    assert analysis.usage_caller(request({})) == "guest"
    assert analysis.usage_caller(request({"Authorization": "Bearer a.b.c"})) == "account"
    assert analysis.usage_caller(request({"Authorization": "Bearer opaque"})) == "guest"
    assert analysis.usage_caller(request({}, ("principal", 10))) == "api_key"


def test_counting_never_breaks_a_scan(client, usage_store, monkeypatch, png_bytes):
    import main

    def _broken(*_args, **_kwargs):
        raise RuntimeError("buffer gone")

    monkeypatch.setattr(main.pipeline, "analyze", lambda img: _diagnosis())
    monkeypatch.setattr(usage_metrics, "add", _broken)
    monkeypatch.setattr(geoip, "lookup", _broken)
    assert _analyze(client, png_bytes).status_code == 200


def test_identify_outcomes(client, usage_store, monkeypatch, png_bytes):
    import main
    import plantnet

    files = {"image": ("leaf.png", png_bytes, "image/png")}
    monkeypatch.setattr(plantnet, "PLANTNET_API_KEY", "")
    response = client.post("/api/identify", files=files, params={"organ": "flower"},
                           headers={"X-App-Version": "2.0+20"})
    assert response.status_code == 200, response.text
    assert _total("identify", "not_configured", "flower", "guest") == 1
    assert _total("identify_misc", "app_version", "2.0+20") == 1
    assert _total("identify_misc", "country", "unknown") == 1

    monkeypatch.setattr(main._identify_quota, "limit", 1)
    assert client.post("/api/identify", files=files).status_code == 429
    assert _total("identify", "quota") == 1


def test_identify_not_a_plant_and_matches(client, usage_store, monkeypatch, png_bytes):
    import main
    import plantnet

    files = {"image": ("leaf.png", png_bytes, "image/png")}
    monkeypatch.setattr(main.pipeline, "analyze", lambda img: _diagnosis("not_a_plant"))
    client.post("/api/identify", files=files)
    assert _total("identify", "not_a_plant") == 1

    monkeypatch.setattr(main.pipeline, "analyze", lambda img: _diagnosis())
    monkeypatch.setattr(plantnet, "plantnet_cache_lookup", lambda *a, **k: None)
    monkeypatch.setattr(plantnet, "plantnet_configured", lambda: False)
    for results in ([{"scientific_name": "Ficus elastica", "score": 0.9}], []):
        monkeypatch.setattr(
            plantnet, "identify_species",
            lambda *a, results=results, **k: {
                "available": True, "results": results, "source": "plantnet",
            },
        )
        assert client.post("/api/identify", files=files).status_code == 200
    assert _total("identify", "identified") == 1
    assert _total("identify", "no_match") == 1


# ── §4 GeoIP ───────────────────────────────────────────────────────────


def test_geo_lookup_reads_country_and_first_subdivision(geo):
    assert geoip.lookup(CLIENT_IP) == ("GB", "England")
    assert geo.opened and geo.lookups == 1


def test_geo_lookup_caches_by_prefix_never_by_address(geo):
    geoip.lookup(CLIENT_IP)
    geoip.lookup(OTHER_IP)
    assert geo.lookups == 1  # same /24
    assert list(geoip._cache) == ["81.2.69.0/24"]
    assert all(CLIENT_IP not in key for key in geoip._cache)

    geo.table["2a02:c7f:1234:5678::1"] = _record("GB", "Scotland")
    assert geoip.lookup("2a02:c7f:1234:5678::1") == ("GB", "Scotland")
    assert geoip.lookup("2a02:c7f:1234:ffff::2") == ("GB", "Scotland")
    assert "2a02:c7f:1234::/48" in geoip._cache


def test_geo_lookup_cache_is_bounded(geo, monkeypatch):
    monkeypatch.setattr(geoip, "CACHE_MAX_ENTRIES", 3)
    for third in range(10):
        geoip.lookup(f"81.2.{third}.1")
    assert len(geoip._cache) == 3


@pytest.mark.parametrize(
    ("address", "record", "expected"),
    [
        ("10.0.0.1", _record("GB", "England"), ("unknown", "")),
        ("127.0.0.1", _record("GB", "England"), ("unknown", "")),
        ("testclient", _record("GB", "England"), ("unknown", "")),
        ("", _record("GB", "England"), ("unknown", "")),
        (None, _record("GB", "England"), ("unknown", "")),
        ("81.2.69.1", None, ("unknown", "")),
        ("81.2.69.1", {"country": {"iso_code": "GBR"}}, ("unknown", "")),
        ("81.2.69.1", {"continent": {"code": "EU"}}, ("unknown", "")),
        ("81.2.69.1", _record("de", None), ("DE", "")),
        ("::ffff:81.2.69.1", _record("GB", "Wales"), ("GB", "Wales")),
    ],
)
def test_geo_lookup_edge_cases(geo, address, record, expected):
    geo.table.clear()
    if record is not None:
        geo.table["81.2.69.1"] = record
    assert geoip.lookup(address) == expected


def test_geo_unset_or_unreadable_is_unknown(tmp_path, monkeypatch):
    geoip.reset()
    monkeypatch.setattr(geoip, "GEOIP_DB_PATH", "")
    assert geoip.lookup(CLIENT_IP) == ("unknown", "")
    assert geoip.status() == {"state": "disabled", "configured": False}

    monkeypatch.setattr(geoip, "GEOIP_DB_PATH", str(tmp_path / "missing.mmdb"))
    geoip.reset()
    assert geoip.lookup(CLIENT_IP) == ("unknown", "")
    assert geoip.status() == {"state": "degraded", "configured": True}

    broken = tmp_path / "broken.mmdb"
    broken.write_bytes(b"not an mmdb at all")
    monkeypatch.setattr(geoip, "GEOIP_DB_PATH", str(broken))
    geoip.reset()
    assert geoip.lookup(CLIENT_IP) == ("unknown", "")  # the real maxminddb refuses it
    assert geoip.status()["state"] == "degraded"
    geoip.reset()


def test_geo_reader_is_reopened_when_the_file_is_replaced(geo, monkeypatch):
    geoip.lookup(CLIENT_IP)
    assert len(geo.opened) == 1
    monkeypatch.setattr(geoip, "RECHECK_SECONDS", 0.0)
    Path(geoip.GEOIP_DB_PATH).write_bytes(b"a newer fake mmdb")
    geoip.lookup(CLIENT_IP)
    assert len(geo.opened) == 2


def test_geo_status_up_reports_type_and_build_date(geo):
    assert geoip.status() == {
        "state": "up", "configured": True, "database_type": "GeoLite2-City",
        "build_date": time.strftime("%Y-%m-%d", time.gmtime(1_795_000_000)),
    }


def test_geo_attribution_is_the_eula_text():
    assert geoip.ATTRIBUTION == (
        "This product includes GeoLite2 data created by MaxMind, "
        "available from https://www.maxmind.com"
    )


def _status_geoip(client) -> dict:
    response = client.get("/api/admin/status", headers=_auth("admin"))
    assert response.status_code == 200, response.text
    keys = [c["key"] for c in response.json()["components"]]
    groups = {c["key"]: c["group"] for c in response.json()["components"]}
    assert groups["geoip"] == "integrations"
    assert keys.index("geoip") > keys.index("llm")
    assert keys.index("db_usage") == keys.index("db_telemetry") + 1
    return {c["key"]: c for c in response.json()["components"]}


def test_status_geoip_component_states(client, staff, tmp_path, monkeypatch, geo):
    up = _status_geoip(client)["geoip"]
    assert up["state"] == "up"
    assert up["group"] == "integrations"
    assert up["details"]["database_type"] == "GeoLite2-City"
    assert up["details"]["build_date"]
    assert str(tmp_path) not in json.dumps(up)

    monkeypatch.setattr(geoip, "GEOIP_DB_PATH", str(tmp_path / "gone.mmdb"))
    geoip.reset()
    assert _status_geoip(client)["geoip"]["state"] == "degraded"

    monkeypatch.setattr(geoip, "GEOIP_DB_PATH", "")
    geoip.reset()
    assert _status_geoip(client)["geoip"]["state"] == "disabled"


def test_status_usage_store_component(client, staff, usage_store):
    usage_metrics.init_db()
    component = _status_geoip(client)["db_usage"]
    assert component["group"] == "storage"
    assert component["state"] == "up"


# ── §5 the store ───────────────────────────────────────────────────────


def test_store_holds_only_the_documented_schema(usage_store):
    usage_metrics.add([("active", "1.9+19", "1", "34", 1)])
    usage_metrics.flush()
    connection = sqlite3.connect(usage_metrics.USAGE_METRICS_DB_PATH)
    try:
        tables = [row[0] for row in connection.execute(
            "SELECT name FROM sqlite_master WHERE type = 'table'"
        )]
        columns = [row[1] for row in connection.execute("PRAGMA table_info(daily_counts)")]
        journal = connection.execute("PRAGMA journal_mode").fetchone()[0]
    finally:
        connection.close()
    assert tables == ["daily_counts"]
    assert columns == ["day", "metric", "k1", "k2", "k3", "n"]
    assert journal == "wal"


def test_store_refuses_ip_keys_and_bad_metrics(usage_store):
    usage_metrics.add([
        ("active", CLIENT_IP, "1", "", 1),
        ("active", "2a02:c7f::1", "1", "", 1),
        ("Bad-Metric", "x", 1),
        ("active", "x", 0),
        ("active", "x", True),
        ("active", "x" * 200, 2),
    ])
    rows = _rows("active")
    assert ("invalid", "1") in [(row[2], row[3]) for row in rows]
    assert all(CLIENT_IP not in str(row) for row in rows)
    assert max(len(row[2]) for row in rows) == usage_metrics.KEY_MAX_LENGTH
    assert _rows("Bad-Metric") == []


def test_store_adds_and_snapshot_sets(usage_store):
    for _ in range(3):
        usage_metrics.add([("freq7", "2", 1)])
    usage_metrics.add([("freq7", "2", 4)])
    assert _total("freq7", "2") == 7
    for _ in range(2):
        usage_metrics.replace_day(_today(), ["accounts_active"], [("accounts_active", "7", 9)])
    assert _total("accounts_active", "7") == 9


def test_prune_drops_totals_past_retention(usage_store):
    now = datetime(2030, 6, 1, 12, tzinfo=UTC)
    for day in ("2029-02-20", "2029-02-21", "2029-02-22", "2030-06-01"):
        usage_metrics.add([("active", "1.9+19", "1", "34", 1)], day=day)
    usage_metrics.flush()
    # 2029-02-21 is exactly 465 days before 2030-06-01: still kept.
    removed = usage_metrics.prune_older_than(465, now=now)
    assert removed == 1
    assert sorted({row[0] for row in _rows("active")}) == [
        "2029-02-21", "2029-02-22", "2030-06-01",
    ]


def test_prune_loop_prunes_usage_and_runs_snapshots(monkeypatch):
    import main

    calls: list[str] = []
    monkeypatch.setattr(
        usage_metrics, "prune_older_than",
        lambda days: calls.append(f"prune:{days}") or 0,
    )
    monkeypatch.setattr(usage_snapshot, "run", lambda: calls.append("snapshot") or {})
    monkeypatch.setattr(main, "PRUNE_INTERVAL_SECONDS", 3600)

    async def one_pass():
        task = asyncio.create_task(main._prune_loop())
        deadline = time.monotonic() + 10
        while "snapshot" not in calls and time.monotonic() < deadline:
            await asyncio.sleep(0.01)
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task

    asyncio.run(one_pass())
    assert calls == [f"prune:{main.USAGE_METRICS_RETENTION_DAYS}", "snapshot"]
    assert main.USAGE_METRICS_RETENTION_DAYS == 465


def test_no_ip_or_hash_reaches_the_store_or_logs(
    client, usage_store, geo, from_ip, png_bytes, monkeypatch
):
    import main

    captured: list[str] = []

    class Capture(logging.Handler):
        def emit(self, record):
            captured.append(self.format(record) + repr(record.args))

    handler = Capture(level=logging.DEBUG)
    loggers = [logging.getLogger(), logging.getLogger("plantdiseases")]
    for logger in loggers:
        logger.addHandler(handler)
    previous = [logger.level for logger in loggers]
    for logger in loggers:
        logger.setLevel(logging.DEBUG)
    try:
        monkeypatch.setattr(main.pipeline, "analyze", lambda img: _diagnosis())
        assert client.post("/api/usage/daily", json=_report(install=True)).status_code == 200
        assert _analyze(client, png_bytes).status_code == 200
        client.post("/api/analyze", files={"image": ("x.png", b"junk", "image/png")})
        client.post("/api/identify", files={"image": ("leaf.png", png_bytes, "image/png")})
        usage_metrics.flush()
    finally:
        for logger, level in zip(loggers, previous, strict=True):
            logger.removeHandler(handler)
            logger.setLevel(level)

    assert _total("active_geo", "GB", "England") == 1
    path = usage_metrics.USAGE_METRICS_DB_PATH
    blob = b"".join(
        candidate.read_bytes()
        for candidate in (path, path.with_name(path.name + "-wal"))
        if candidate.exists()
    )
    needles = [
        CLIENT_IP,
        "81.2.69",
        hashlib.sha256(CLIENT_IP.encode()).hexdigest(),
        hashlib.sha256(CLIENT_IP.encode()).hexdigest()[:16],
        hashlib.md5(CLIENT_IP.encode()).hexdigest(),  # noqa: S324 - a needle, not a hash use
    ]
    for needle in needles:
        assert needle.encode() not in blob, needle
        assert not any(needle in line for line in captured), needle
    # Every stored key is a documented dimension value, never an address.
    for row in _rows(*_ALL_METRICS):
        for key in row[2:5]:
            assert CLIENT_IP not in key and "81.2.69" not in key


_ALL_METRICS = (
    "active", "active_geo", "active_locale", "active_week", "active_month", "freq7",
    "freq28", "opens_prev_day", "install", "aqua_scan", "scan", "scan_class", "scan_geo",
    "scan_class_geo", "scan_species", "scan_misc", "identify", "identify_misc",
)


# ── §5 nightly snapshots ───────────────────────────────────────────────


class FakeOps:
    def __init__(self, summary: dict | None = None, *, fail: bool = False):
        self.payload = summary
        self.fail = fail

    def summary(self) -> dict:
        if self.fail:
            raise account_ops.OpsSummaryUnavailable
        return json.loads(json.dumps(self.payload))


def _account_summary(today: date) -> dict:
    days = [(today - timedelta(days=offset)).isoformat() for offset in range(29, -1, -1)]
    return {
        "active_accounts": {"d1": 3, "d7": 8, "d30": 21},
        "signups_by_day": [
            {"day": day, "n": 2 if day == days[-2] else 0} for day in days
        ],
        "deletions_by_day": [
            {"day": day, "n": 1 if day == days[-1] else 0} for day in days
        ],
    }


def test_account_snapshot_is_idempotent(usage_store, monkeypatch):
    today = datetime.now(UTC).date()
    monkeypatch.setattr(account_ops, "ops_summary_client", FakeOps(_account_summary(today)))
    first = usage_snapshot.run()
    snapshot = sorted(_rows(*usage_snapshot.ACCOUNT_METRICS))
    second = usage_snapshot.run()
    assert first["accounts"] is True and second["accounts"] is True
    assert sorted(_rows(*usage_snapshot.ACCOUNT_METRICS)) == snapshot
    iso = today.isoformat()
    assert [row for row in snapshot if row[1] == "accounts_active"] == [
        (iso, "accounts_active", "1", "", "", 3),
        (iso, "accounts_active", "30", "", "", 21),
        (iso, "accounts_active", "7", "", "", 8),
    ]
    assert _total("accounts_signup") == 2
    assert _total("accounts_deleted") == 1


def test_account_snapshot_fails_soft(usage_store, monkeypatch):
    monkeypatch.setattr(account_ops, "ops_summary_client", None)
    assert usage_snapshot.run()["accounts"] is False
    monkeypatch.setattr(account_ops, "ops_summary_client", FakeOps(fail=True))
    assert usage_snapshot.run()["accounts"] is False
    # An account service that predates the counts.
    monkeypatch.setattr(account_ops, "ops_summary_client", FakeOps({
        "active_accounts": None, "signups_by_day": None, "deletions_by_day": None,
    }))
    assert usage_snapshot.run()["accounts"] is False
    assert _rows(*usage_snapshot.ACCOUNT_METRICS) == []


def _seed_forum(community_store, today: date) -> None:
    import community_moderation

    community_moderation.init_db() if hasattr(community_moderation, "init_db") else None
    start = int(datetime.combine(today, datetime.min.time(), tzinfo=UTC).timestamp())
    yesterday = start - 86_400
    with community_store._connect() as connection:
        for index, (space, kind, created, author) in enumerate([
            ("general", "question", start + 10, "actor-a"),
            ("general", "scan", start + 20, "actor-b"),
            ("ficus", "tip", yesterday + 5, "actor-a"),
        ]):
            connection.execute(
                "INSERT INTO forum_posts (public_id, author_actor_id, author_token, kind, "
                "space, plant_group, created_at, last_activity_at) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                (f"p{index}", author, f"t{index}", kind, space, f"g{index}", created, created),
            )
        post_id = connection.execute("SELECT id FROM forum_posts WHERE public_id='p0'").fetchone()[0]
        connection.execute(
            "INSERT INTO forum_answers (public_id, post_id, author_actor_id, is_ai, created_at) "
            "VALUES ('a0', ?, 'actor-c', 0, ?), ('a1', ?, NULL, 1, ?)",
            (post_id, start + 30, post_id, start + 31),
        )
        connection.execute(
            "INSERT INTO forum_post_likes (post_id, actor_id, created_at) VALUES (?, 'actor-c', ?)",
            (post_id, start + 40),
        )
        connection.execute(
            "INSERT INTO forum_space_follows (actor_id, slug, created_at) "
            "VALUES ('actor-c', 'ficus', ?)",
            (start + 50,),
        )
        connection.execute(
            "INSERT INTO forum_reports (reporter_actor_id, target_type, post_id, reason, created_at) "
            "VALUES ('actor-c', 'post', ?, 'spam', ?)",
            (post_id, start + 60),
        )


def test_community_snapshot_counts_per_day_and_is_idempotent(usage_store, community_store):
    today = datetime.now(UTC).date()
    community_store.init_db()
    _seed_forum(community_store, today)
    usage_snapshot.run()
    first = sorted(_rows(*usage_snapshot.COMMUNITY_METRICS))
    usage_snapshot.run()
    assert sorted(_rows(*usage_snapshot.COMMUNITY_METRICS)) == first
    iso, before = today.isoformat(), (today - timedelta(days=1)).isoformat()
    assert (iso, "community_posts", "general", "question", "", 1) in first
    assert (iso, "community_posts", "general", "scan", "", 1) in first
    assert (before, "community_posts", "ficus", "tip", "", 1) in first
    assert (iso, "community_answers", "general", "", "", 1) in first  # the AI one is not counted
    assert (iso, "community_likes", "", "", "", 1) in first
    assert (iso, "community_follows", "", "", "", 1) in first
    assert (iso, "community_reports", "", "", "", 1) in first
    assert (iso, "community_active_authors", "", "", "", 3) in first
    stored = json.dumps(first)
    for identifier in ("actor-a", "actor-b", "actor-c", "spam", "t0", "p0"):
        assert identifier not in stored


def test_snapshot_backfills_a_missed_day_once(usage_store, community_store, monkeypatch):
    today = datetime.now(UTC).date()
    community_store.init_db()
    _seed_forum(community_store, today)
    old = today - timedelta(days=5)
    assert old.isoformat() not in usage_metrics.days_with(
        "snapshot_done", "community", FAR_PAST, FAR_FUTURE
    )
    usage_snapshot.run()
    assert old.isoformat() in usage_metrics.days_with(
        "snapshot_done", "community", FAR_PAST, FAR_FUTURE
    )
    # A later change to an old day's source rows does not rewrite that history.
    usage_metrics.replace_day(old.isoformat(), ["community_likes"], [("community_likes", 7)])
    usage_snapshot.run()
    assert sum(row[5] for row in _rows("community_likes") if row[0] == old.isoformat()) == 7


# ── §6 admin endpoints ─────────────────────────────────────────────────


@pytest.mark.parametrize("path", ADMIN_PATHS)
def test_admin_usage_routes_require_an_admin(client, staff, monkeypatch, path):
    import main

    assert client.get(path).status_code == 401
    for label in ("member", "globalmod"):
        response = client.get(path, headers=_auth(label), params={"days": 0})
        assert response.status_code == 403
        assert response.json()["detail"] == "admin_required"
    monkeypatch.setattr(main, "community_roles", None)
    response = client.get(path, headers=_auth("admin"))
    assert response.status_code == 503
    assert response.json()["detail"] == "roles_unavailable"


@pytest.mark.parametrize("path", ADMIN_PATHS)
def test_admin_usage_routes_validate_days(client, staff, usage_store, path):
    for days in (0, 466, "x"):
        assert client.get(path, params={"days": days}, headers=_auth("admin")).status_code == 422
    for days in (1, 465):
        response = client.get(path, params={"days": days}, headers=_auth("admin"))
        assert response.status_code == 200, response.text
        assert response.headers["Cache-Control"] == "no-store"
        assert response.json()["days"] == days


def _seed_usage() -> None:
    today, yesterday = _today(), _ago(1)
    usage_metrics.add([
        ("active", "1.9+19", "1", "34", 6),
        ("active", "1.8+18", "0", "29-30", 4),
        ("active_geo", "GB", "England", 7),
        ("active_geo", "DE", "Bavaria", 2),
        ("active_geo", "unknown", "", 1),
        ("active_locale", "ru", 10),
        ("active_week", "1.9+19", "1", 3),
        ("active_month", "1.9+19", "1", 5),
        ("freq7", "3", 10),
        ("freq28", "11", 10),
        ("opens_prev_day", "2-3", 4),
        ("install", "1.9+19", "GB", "England", 5),
        ("install", "1.9+19", "DE", "Bavaria", 1),
        ("scan", "diagnosed", "gamma", "guest", 6),
        ("scan", "abstained", "gamma", "account", 2),
        ("scan", "busy", "gamma", "guest", 1),
        ("scan_class", "leaf_spot", "gamma", "85-95", 6),
        ("scan_geo", "GB", "England", "diagnosed", 9),
        ("scan_geo", "DE", "Bavaria", "diagnosed", 3),
        ("scan_class_geo", "GB", "leaf_spot", 6),
        ("scan_class_geo", "DE", "leaf_spot", 3),
        ("scan_species", "Ficus elastica", "leaf_spot", 2),
        ("scan_misc", "cache_hit", "1", 2),
        ("scan_misc", "cache_hit", "0", 6),
        ("scan_misc", "species_resolved", "yes", 3),
        ("scan_misc", "species_resolved", "no", 3),
        ("scan_misc", "abstention_reason", "out_of_distribution", 2),
        ("scan_misc", "latency", "1-2s", 9),
        ("scan_misc", "app_version", "1.9+19", 9),
        ("identify", "identified", "leaf", "guest", 2),
        ("accounts_active", "1", 3),
        ("accounts_active", "7", 8),
        ("accounts_active", "30", 21),
        ("accounts_signup", 2),
        ("community_posts", "general", "question", 4),
        ("community_answers", "general", 3),
        ("community_mod_action", "hide", 1),
        ("community_shared_scans", 2),
    ], day=today)
    usage_metrics.add([
        ("aqua_scan", "diagnosed", "leaf_spot", "1.9+19", 4),
        ("aqua_scan", "abstained", "", "1.9+19", 1),
        ("active", "1.9+19", "1", "34", 2),
    ], day=yesterday)
    usage_metrics.flush()


def _get(client, path: str, days: int = 7) -> dict:
    response = client.get(path, params={"days": days}, headers=_auth("admin"))
    assert response.status_code == 200, response.text
    assert response.headers["Cache-Control"] == "no-store"
    return response.json()


def test_admin_usage_shape(client, staff, usage_store):
    _seed_usage()
    body = _get(client, "/api/admin/usage")
    assert set(body) == {
        "days", "by_day", "wau", "mau", "versions", "versions_by_day", "android_api",
        "freq7", "freq28", "opens_prev_day", "installs_by_version", "locale",
        "accounts_active", "signups_by_day",
    }
    assert [item["day"] for item in body["by_day"]] == [_ago(d) for d in range(6, -1, -1)]
    assert body["by_day"][-1] == {
        "day": _today(), "active": 10, "guests": 4, "accounts": 6,
        "account_share": 0.6, "installs": 6,
    }
    assert body["by_day"][0]["active"] == 0
    assert sum(item["active"] for item in body["wau"]) == 3
    assert sum(item["active"] for item in body["mau"]) == 5
    assert body["versions"][0] == {"app_version": "1.9+19", "active": 8, "share": 0.6667}
    assert body["versions_by_day"][-1] == {
        "day": _today(), "versions": {"1.8+18": 4, "1.9+19": 6},
    }
    assert [item["days_active"] for item in body["freq7"]] == list(range(1, 8))
    assert len(body["freq28"]) == 28
    assert body["freq7"][2] == {"days_active": 3, "n": 10}
    assert [item["bucket"] for item in body["opens_prev_day"]] == list(usage_metrics.OPENS_BUCKETS)
    assert body["installs_by_version"] == [{"app_version": "1.9+19", "n": 6}]
    assert body["locale"] == [
        {"locale": "en", "n": 0}, {"locale": "ru", "n": 10}, {"locale": "other", "n": 0},
    ]
    assert {k: body["accounts_active"][k] for k in ("d1", "d7", "d30")} == {
        "d1": 3, "d7": 8, "d30": 21,
    }
    assert body["accounts_active"]["history"][-1] == {"day": _today(), "d1": 3, "d7": 8, "d30": 21}
    assert len(body["signups_by_day"]) == 7 and body["signups_by_day"][-1]["n"] == 2


def test_admin_scans_shape(client, staff, usage_store):
    _seed_usage()
    body = _get(client, "/api/admin/scans")
    assert set(body) == {
        "days", "by_day", "outcomes", "abstention_reasons", "families", "fallbacks",
        "callers", "confidence", "latency", "cache_hit_rate", "species_resolved_rate",
        "conformal_sizes", "versions", "identify",
    }
    assert body["by_day"][-1] == {
        "day": _today(), "server": 9, "aqua": 0, "diagnosed": 6, "abstained": 2, "failed": 1,
    }
    assert body["by_day"][-2] == {
        "day": _ago(1), "server": 0, "aqua": 5, "diagnosed": 4, "abstained": 1, "failed": 0,
    }
    assert [item["outcome"] for item in body["outcomes"]][:7] == [
        "diagnosed", "abstained", "rejected_upload", "quota", "busy", "timeout", "error",
    ]
    assert body["cache_hit_rate"] == 0.25
    assert body["species_resolved_rate"] == 0.5
    assert body["abstention_reasons"] == [{"reason": "out_of_distribution", "n": 2}]
    assert {item["size"] for item in body["conformal_sizes"]} == {"1", "2", "3+"}
    assert set(body["identify"]) == {"by_day", "outcomes", "organs"}
    assert body["identify"]["by_day"][-1] == {"day": _today(), "n": 2}


def test_admin_diseases_shape_and_small_cells(client, staff, usage_store):
    _seed_usage()
    body = _get(client, "/api/admin/diseases")
    assert set(body) == {
        "days", "classes", "by_day", "by_family", "confidence_by_class", "by_country",
        "top_species",
    }
    assert body["classes"] == [
        {"class": "leaf_spot", "server": 6, "aqua": 4, "total": 10, "share": 1.0},
    ]
    assert {item["family"] for item in body["by_family"]} == {"aqua", "gamma"}
    assert body["confidence_by_class"][0]["buckets"]["85-95"] == 6
    # DE has 3 leaf_spot scans: under 5, hidden.
    assert body["by_country"] == [{"country": "GB", "top": [{"class": "leaf_spot", "n": 6}]}]
    assert body["top_species"] == [{"species": "Ficus elastica", "class": "leaf_spot", "n": 2}]


def test_admin_geo_shape_and_small_cells(client, staff, usage_store, geo):
    _seed_usage()
    body = _get(client, "/api/admin/geo")
    assert set(body) == {
        "days", "available", "attribution", "countries", "regions", "unknown_share",
    }
    assert body["available"] is True
    assert body["attribution"] == geoip.ATTRIBUTION
    countries = {item["country"]: item for item in body["countries"]}
    assert countries["GB"] == {
        "country": "GB", "active": 7, "installs": 5, "scans": 9, "share": 0.7, "hidden": False,
    }
    assert countries["DE"] == {
        "country": "DE", "active": None, "installs": None, "scans": None, "share": None,
        "hidden": True,
    }
    assert "unknown" not in countries
    regions = {(item["country"], item["region"]): item for item in body["regions"]}
    assert regions[("DE", "Bavaria")]["hidden"] is True
    assert regions[("DE", "Bavaria")]["active"] is None
    assert regions[("GB", "England")]["active"] == 7
    assert body["unknown_share"] == 0.1


def test_admin_geo_without_a_database(client, staff, usage_store):
    body = _get(client, "/api/admin/geo")
    assert body["available"] is False
    assert body["countries"] == [] and body["regions"] == []
    assert body["unknown_share"] == 0.0


def test_admin_community_shape(client, staff, usage_store):
    _seed_usage()
    body = _get(client, "/api/admin/community")
    assert set(body) == {"days", "by_day", "totals", "by_space", "by_kind", "mod_actions"}
    fields = {
        "posts", "answers", "likes", "reactions", "reports", "follows", "shared_scans",
        "active_authors",
    }
    assert all(set(item) == fields | {"day"} for item in body["by_day"])
    assert set(body["totals"]) == fields
    assert body["totals"]["posts"] == 4 and body["totals"]["shared_scans"] == 2
    assert body["by_space"] == [{"space": "general", "posts": 4, "answers": 3}]
    assert body["by_kind"][0] == {"kind": "question", "n": 4}
    assert body["mod_actions"] == [{"action": "hide", "n": 1}]


def test_admin_empty_store_is_zero_filled(client, staff, usage_store):
    body = _get(client, "/api/admin/usage", days=3)
    assert [item["active"] for item in body["by_day"]] == [0, 0, 0]
    assert body["accounts_active"]["d30"] == 0
    scans = _get(client, "/api/admin/scans", days=3)
    assert scans["cache_hit_rate"] == 0.0 and len(scans["by_day"]) == 3


# ── account ops summary: the new counts are sanitized ──────────────────


def test_ops_summary_counts_are_sanitized():
    from tests.test_admin_insights import _summary

    payload = _summary(
        active_accounts={"d1": 1, "d7": 2, "d30": 3, "account_ids": ["x"]},
        signups_by_day=[{"day": "2030-01-01", "n": 4, "account_id": "y"}],
        deletions_by_day=[],
    )
    clean = account_ops.sanitize_summary(payload)
    assert clean["active_accounts"] == {"d1": 1, "d7": 2, "d30": 3}
    assert clean["signups_by_day"] == [{"day": "2030-01-01", "n": 4}]
    assert clean["deletions_by_day"] == []
    older = account_ops.sanitize_summary(_summary())
    assert older["active_accounts"] is None and older["signups_by_day"] is None
    with pytest.raises(ValueError):
        account_ops.sanitize_summary(_summary(active_accounts={"d1": "many", "d7": 1, "d30": 1}))


def test_ops_summary_push_figures_are_sanitized():
    from tests.test_admin_insights import _summary

    clean = account_ops.sanitize_summary(
        _summary(
            push={
                "state": "configured",
                "devices": 7,
                "queued": 2,
                "retrying": 1,
                "oldest_queued_seconds": 90,
                "errors": [{"code": "fcm_unavailable", "n": 1, "token": "private"}],
                "tokens": ["private-device-token"],
            }
        )
    )
    assert clean["push"] == {
        "state": "configured",
        "devices": 7,
        "queued": 2,
        "retrying": 1,
        "oldest_queued_seconds": 90,
        "errors": [{"code": "fcm_unavailable", "n": 1}],
    }
    # An account service that predates push still serves the rest.
    assert account_ops.sanitize_summary(_summary())["push"] is None
    with pytest.raises(ValueError):
        account_ops.sanitize_summary(
            _summary(push={"state": "a state with spaces", "devices": 0, "queued": 0,
                           "retrying": 0, "oldest_queued_seconds": None, "errors": []})
        )


# ── tools/fetch_geoip.py ───────────────────────────────────────────────


def _load_fetch_tool():
    import importlib.util

    path = Path(__file__).resolve().parents[1] / "tools" / "fetch_geoip.py"
    spec = importlib.util.spec_from_file_location("fetch_geoip_under_test", path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def _tarball(members: list[tuple[str, bytes | None, str]]) -> bytes:
    """``(name, data, kind)`` with kind ``file``, ``symlink``, ``hardlink`` or ``dir``."""
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as bundle:
        for name, data, kind in members:
            info = tarfile.TarInfo(name)
            if kind == "file":
                info.size = len(data or b"")
                bundle.addfile(info, io.BytesIO(data or b""))
                continue
            if kind == "symlink":
                info.type, info.linkname = tarfile.SYMTYPE, "/etc/passwd"
            elif kind == "hardlink":
                info.type, info.linkname = tarfile.LNKTYPE, "/etc/passwd"
            else:
                info.type = tarfile.DIRTYPE
            bundle.addfile(info)
    return buffer.getvalue()


def test_fetch_extracts_only_the_database_member(tmp_path):
    tool = _load_fetch_tool()
    archive = _tarball([
        ("GeoLite2-City_20261124", None, "dir"),
        ("GeoLite2-City_20261124/COPYRIGHT.txt", b"(c) MaxMind", "file"),
        ("GeoLite2-City_20261124/LICENSE.txt", b"EULA", "file"),
        ("GeoLite2-City_20261124/GeoLite2-City.mmdb", b"REAL-DATABASE", "file"),
    ])
    assert tool.extract_database(archive) == b"REAL-DATABASE"


@pytest.mark.parametrize(
    "members",
    [
        [("../GeoLite2-City.mmdb", b"evil", "file")],
        [("/tmp/GeoLite2-City.mmdb", b"evil", "file")],
        [("GeoLite2-City_1/../../GeoLite2-City.mmdb", b"evil", "file")],
        [("GeoLite2-City_1/GeoLite2-City.mmdb", None, "symlink")],
        [("GeoLite2-City_1/GeoLite2-City.mmdb", None, "hardlink")],
        [("a/b/GeoLite2-City.mmdb", b"too deep", "file")],
        [("GeoLite2-City_1/GeoLite2-Country.mmdb", b"wrong", "file")],
        [("GeoLite2-City_1/GeoLite2-City.mmdb", b"one", "file"),
         ("GeoLite2-City_2/GeoLite2-City.mmdb", b"two", "file")],
    ],
)
def test_fetch_refuses_unsafe_or_ambiguous_archives(tmp_path, monkeypatch, members):
    tool = _load_fetch_tool()
    monkeypatch.chdir(tmp_path)
    with pytest.raises(tool.FetchError):
        tool.extract_database(_tarball(members))
    assert list(tmp_path.iterdir()) == []


def test_fetch_refuses_a_non_tarball():
    tool = _load_fetch_tool()
    with pytest.raises(tool.FetchError):
        tool.extract_database(b"<html>login</html>")


def test_fetch_installs_atomically_after_verifying(tmp_path, monkeypatch):
    tool = _load_fetch_tool()
    target = tmp_path / "geo" / "GeoLite2-City.mmdb"
    target.parent.mkdir()
    target.write_bytes(b"OLD")
    monkeypatch.setattr(tool, "verify", lambda path: "GeoLite2-City")
    assert tool.install(b"NEW", target) == "GeoLite2-City"
    assert target.read_bytes() == b"NEW"
    assert sorted(p.name for p in target.parent.iterdir()) == ["GeoLite2-City.mmdb"]

    def _refuse(path):
        raise tool.FetchError("not a database")

    monkeypatch.setattr(tool, "verify", _refuse)
    with pytest.raises(tool.FetchError):
        tool.install(b"BROKEN", target)
    assert target.read_bytes() == b"NEW"
    assert sorted(p.name for p in target.parent.iterdir()) == ["GeoLite2-City.mmdb"]


def test_fetch_verify_rejects_a_file_that_is_not_an_mmdb(tmp_path):
    tool = _load_fetch_tool()
    path = tmp_path / "x.mmdb"
    path.write_bytes(b"definitely not an mmdb")
    with pytest.raises(tool.FetchError):
        tool.verify(path)


def test_fetch_credentials_come_from_the_environment_only(tmp_path, monkeypatch, capsys):
    tool = _load_fetch_tool()
    with pytest.raises(tool.FetchError):
        tool.credentials({})
    with pytest.raises(tool.FetchError):
        tool.credentials({"MAXMIND_ACCOUNT_ID": "123"})
    assert tool.credentials(
        {"MAXMIND_ACCOUNT_ID": " 123 ", "MAXMIND_LICENSE_KEY": "secret-key"}
    ) == ("123", "secret-key")

    sent = {}

    class _Response(io.BytesIO):
        def __enter__(self):
            return self

        def __exit__(self, *_args):
            self.close()

    def _urlopen(request, timeout):
        sent["url"] = request.full_url
        sent["auth"] = request.unredirected_hdrs.get("Authorization")
        sent["headers"] = dict(request.headers)
        return _Response(_tarball([("GeoLite2-City_1/GeoLite2-City.mmdb", b"DB", "file")]))

    monkeypatch.setattr(tool.urllib.request, "urlopen", _urlopen)
    monkeypatch.setattr(tool, "verify", lambda path: "GeoLite2-City")
    monkeypatch.setenv("MAXMIND_ACCOUNT_ID", "123")
    monkeypatch.setenv("MAXMIND_LICENSE_KEY", "secret-key")
    target = tmp_path / "GeoLite2-City.mmdb"
    assert tool.main([str(target)]) == 0
    assert target.read_bytes() == b"DB"
    assert sent["url"] == tool.DOWNLOAD_URL
    assert sent["auth"].startswith("Basic ")
    assert "Authorization" not in sent["headers"]  # never forwarded on a redirect
    output = capsys.readouterr()
    assert "secret-key" not in output.out + output.err


def test_fetch_tool_is_never_imported_by_the_server():
    import re

    pattern = re.compile(r"^\s*(?:from|import)\s+(?:tools\b|\S*fetch_geoip)", re.MULTILINE)
    root = Path(__file__).resolve().parents[1]
    for source in root.glob("*.py"):
        assert pattern.search(source.read_text(encoding="utf-8")) is None, source.name
