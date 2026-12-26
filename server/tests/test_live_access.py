"""Who may use live scan is a server setting, and the apps learn it from capabilities."""

import json
import logging
import os
from pathlib import Path
from uuid import uuid4

import pytest

import config
import live_confirm
import main
import routes_live
from tests.test_admin_ops import _auth
from tests.test_live_manifest import distribution  # noqa: F401 - used as a fixture
from tests.test_live_pass import (
    CONFIRM,
    IDENTIFY,
    _frames,
    _install_authority,
    _install_plantnet,
    _pass,
    _wide,
)

ROUTES = [("GET", "/api/live/manifest"), ("GET", "/api/live/model"), ("POST", CONFIRM), ("POST", IDENTIFY)]
GUEST_ADDRESS = ("203.0.113.9", 1)


def _call(client, method, path, headers=None):
    # A form route answers 422 without its upload, which would hide the guard.
    files = _wide() if path == IDENTIFY else None
    return client.request(method, path, files=files, headers=headers)


@pytest.fixture
def opened(monkeypatch):
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", "all")


@pytest.mark.parametrize("value,access,warns", [
    (None, "admin", False), ("admin", "admin", False), ("all", "all", False), (" ALL ", "all", False),
    ("", "admin", True), ("everyone", "admin", True), ("true", "admin", True),
])
def test_only_the_word_all_opens_live_scan(monkeypatch, caplog, value, access, warns):
    monkeypatch.setattr(config, "_FILE_DATA", {})
    monkeypatch.delenv("LIVE_SCAN_ACCESS", raising=False)
    if value is not None:
        monkeypatch.setenv("LIVE_SCAN_ACCESS", value)
    with caplog.at_level(logging.WARNING, logger="plantdiseases"):
        assert main._live_scan_access() == access
    assert bool(caplog.records) is warns


@pytest.mark.parametrize("value,temperature,warns", [
    (None, 1.0, False), ("1.7", 1.7, False), ("0.5", 0.5, False), ("5", 5.0, False),
    ("0.49", 1.0, True), ("5.01", 1.0, True), ("nan", 1.0, True), ("-1", 1.0, True), ("warm", 1.0, True),
])
def test_the_track_temperature_stays_in_its_range(monkeypatch, caplog, value, temperature, warns):
    monkeypatch.setattr(config, "_FILE_DATA", {})
    monkeypatch.delenv("LIVE_TRACK_TEMPERATURE", raising=False)
    if value is not None:
        monkeypatch.setenv("LIVE_TRACK_TEMPERATURE", value)
    with caplog.at_level(logging.WARNING):
        assert main._live_track_temperature() == temperature
    assert bool(caplog.records) is warns


def test_production_stays_closed_unless_the_host_says_otherwise():
    compose = (Path(__file__).resolve().parents[2] / "deploy/compose.yml").read_text(encoding="utf-8")
    assert "\n      LIVE_SCAN_ACCESS: ${PROD_LIVE_SCAN_ACCESS-admin}\n" in compose
    assert "\n      LIVE_TRACK_TEMPERATURE: ${PROD_LIVE_TRACK_TEMPERATURE:-1.0}\n" in compose
    assert "\n      LIVE_DAILY_QUOTA: ${PROD_LIVE_DAILY_QUOTA:-60}\n" in compose


@pytest.mark.parametrize("method,path", ROUTES)
def test_opening_lets_guests_and_members_in_and_closing_shuts_them_out(
    client, monkeypatch, method, path,
):
    _install_authority(monkeypatch)
    monkeypatch.setattr(live_confirm, "_ready", lambda m, manifest: False)
    assert _call(client, method, path).status_code == 401
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", "all")
    for headers in (None, _auth("member"), _auth("admin")):
        response = _call(client, method, path, headers)
        assert response.status_code == 200 and response.json() == {"available": False}
    # A broken session is told to sign in again, never quietly served as a guest.
    broken = _call(client, method, path, {"Authorization": "Bearer test.broken.token"})
    assert broken.status_code == 401
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", "admin")
    assert _call(client, method, path).status_code == 401
    assert _call(client, method, path, _auth("member")).status_code == 403


def test_a_guest_gets_one_pass_a_day_for_an_address(client, opened, monkeypatch):
    authority = _install_authority(monkeypatch)
    lookups = _install_plantnet(monkeypatch)
    monkeypatch.setattr(client._transport, "client", GUEST_ADDRESS)
    guest = {"X-Idempotency-Key": str(uuid4())}
    for _ in range(2):
        assert client.post(CONFIRM, files=_frames(200), headers=guest).status_code == 200
        assert client.post(IDENTIFY, files=_wide(), headers=guest).status_code == 200
    second = client.post(CONFIRM, files=_frames(200), headers={"X-Idempotency-Key": str(uuid4())})
    assert second.status_code == 429 and second.json()["detail"] == "quota_exhausted"
    assert second.headers["x-quota-limit"] == "1"
    assert lookups == ["auto"]
    # A member at the same address has an account's allowance.
    assert client.post(CONFIRM, files=_frames(200), headers=_auth("member")).status_code == 200
    assert authority.used == 1 and len(authority.consumes) == 1


def test_refused_guests_do_not_use_up_the_address_they_share(client, opened, monkeypatch):
    authority = _install_authority(monkeypatch)
    monkeypatch.setattr(main._live_quota, "limit", 2)
    monkeypatch.setattr(client._transport, "client", GUEST_ADDRESS)
    guests = [client.post(CONFIRM, files=_frames(200)).status_code for _ in range(4)]
    assert guests == [200, 429, 429, 429]
    # The two passes that were paid for are the address's day.
    member = [client.post(CONFIRM, files=_frames(200), headers=_auth("member")) for _ in range(2)]
    assert [answer.status_code for answer in member] == [200, 429]
    assert member[1].json()["detail"].startswith("Daily limit reached")
    assert authority.used == 1


def test_an_api_key_pays_for_its_own_passes(client, opened, monkeypatch):
    authority = _install_authority(monkeypatch)
    monkeypatch.setattr(main, "REQUIRE_API_KEY", True)
    monkeypatch.setattr(main, "API_KEYS", {"partner-key": {"quota_daily": 1}})
    assert client.post(CONFIRM, files=_frames(200)).status_code == 401
    key = {"Authorization": "Bearer partner-key", "X-Idempotency-Key": str(uuid4())}
    for _ in range(2):
        assert client.post(CONFIRM, files=_frames(200), headers=key).status_code == 200
    spent = client.post(CONFIRM, files=_frames(200), headers=key | {"X-Idempotency-Key": str(uuid4())})
    assert spent.status_code == 429
    assert client.post(CONFIRM, files=_frames(200), headers=_pass()).status_code == 200
    assert authority.used == 1


def test_capabilities_say_whether_live_scan_runs_and_for_whom(
    client, distribution, monkeypatch,  # noqa: F811
):
    def entry():
        return client.get("/api/capabilities").json()["live_scan"]

    assert entry() == {"available": True, "access": "admin", "coreml": False}
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", "all")
    assert entry() == {"available": True, "access": "all", "coreml": False}
    monkeypatch.setattr(main, "ACCOUNT_BETA_SYNTHETIC_PIPELINE", True)
    assert entry() == {"available": False, "access": "all", "coreml": False}
    monkeypatch.setattr(main, "ACCOUNT_BETA_SYNTHETIC_PIPELINE", False)
    monkeypatch.setattr(main.pipeline.classifier, "model_family", "frontier", raising=False)
    assert entry()["available"] is False
    monkeypatch.setattr(main.pipeline.classifier, "model_family", "gamma", raising=False)
    (distribution / "detector_640.tflite").unlink()
    assert entry() == {"available": False, "access": "all", "coreml": False}


def test_the_graphs_are_hashed_again_only_when_a_file_changes(
    client, distribution, monkeypatch,  # noqa: F811
):
    verify = routes_live.bundle.verify_live_profile
    hashed = []

    def count(*args, **kwargs):
        hashed.append(1)
        return verify(*args, **kwargs)

    monkeypatch.setattr(routes_live.bundle, "verify_live_profile", count)
    for _ in range(3):
        assert client.get("/api/capabilities").json()["live_scan"]["available"] is True
        assert client.get("/api/live/manifest", headers=_auth("admin")).json()["available"] is True
    assert len(hashed) == 1
    graph = distribution / "detector_320.tflite"
    stat = graph.stat()
    # Same size and time as before: a change of content alone is still seen.
    graph.write_bytes(b"321")
    os.utime(graph, ns=(stat.st_atime_ns, stat.st_mtime_ns))
    for _ in range(2):
        assert client.get("/api/capabilities").json()["live_scan"]["available"] is False
    assert len(hashed) == 2


def test_the_manifest_carries_the_tuning_beside_the_bound_payload(
    client, distribution, monkeypatch,  # noqa: F811
):
    monkeypatch.setattr(main, "LIVE_TRACK_TEMPERATURE", 1.6)
    for _ in range(2):
        payload = client.get("/api/live/manifest", headers=_auth("admin")).json()
        assert payload.pop("tuning") == {"track_temperature": 1.6, "views": 3}
        assert payload == json.loads((distribution / "live_manifest.json").read_text())
    # The verified payload the server keeps is not the one it adds the tuning to.
    assert "tuning" not in routes_live.live_manifest_payload(distribution)
    (distribution / "classes.json").unlink()
    assert client.get("/api/live/manifest", headers=_auth("admin")).json() == {"available": False}
