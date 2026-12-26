"""The session report of an admin's finished live scan, kept without photos or account."""

import json
import os
import time
from uuid import uuid4

import pytest

import live_reports
import main
from tests.test_admin_ops import FakeRoles, _auth

PATH = "/api/live/report"
REPORT = {
    "device_model": "SM-A566B", "elapsed_ms": 21000, "frames": 160,
    "tracks": [{"id": 1, "views": 3, "probabilities": {"healthy": 0.9}, "state": "HEALTHY"}],
}


@pytest.fixture
def folder(client, monkeypatch, tmp_path):
    monkeypatch.setattr(main, "community_roles", FakeRoles({"admin": [("admin", "*")], "expert": [("expert", "*")]}))
    monkeypatch.setattr(main, "LIVE_REPORT_DIR", tmp_path / "reports")
    return tmp_path / "reports"


def _send(client, report=REPORT, *, who="admin", pass_id=None, **options):
    headers = {"Content-Type": "application/json", "X-Idempotency-Key": pass_id or str(uuid4())}
    body = report if isinstance(report, (bytes, str)) else json.dumps(report)
    return client.post(PATH, content=body, headers={**headers, **(_auth(who) if who else {})}, **options)


def test_a_report_is_kept_once_per_pass_and_without_the_account(client, folder):
    pass_id = str(uuid4())
    assert _send(client, pass_id=pass_id).json() == {"stored": True}
    second = _send(client, {**REPORT, "frames": 161}, pass_id=pass_id.upper(), params={"platform": "ios"})
    assert second.status_code == 200
    (file,) = folder.iterdir()
    record = json.loads(file.read_text(encoding="utf-8"))
    assert file.name == f"{pass_id}.json"
    assert record.keys() == {"pass_id", "platform", "received_at", "report"}
    assert record["platform"] == "ios" and record["report"]["frames"] == 161


@pytest.mark.parametrize("access", ["admin", "all"])
@pytest.mark.parametrize("who,status", [(None, 401), ("expert", 403), ("member", 403)])
def test_only_admins_may_send_one(client, folder, monkeypatch, access, who, status):
    monkeypatch.setattr(main, "LIVE_SCAN_ACCESS", access)
    assert _send(client, who=who).status_code == status
    assert not folder.exists()


@pytest.mark.parametrize("report,status", [
    (b"", 400), (b"{", 400), ([], 400), ({"frames": 1}, 400), ({**REPORT, "tracks": {}}, 400),
    (json.dumps(REPORT).replace("21000", "NaN"), 400), (b"[" * 20000, 400),
    (json.dumps(REPORT).encode() + b" " * live_reports.MAX_BYTES, 413),
])
def test_anything_else_is_refused(client, folder, report, status):
    assert _send(client, report).status_code == status
    assert not folder.exists()


@pytest.mark.parametrize("pass_id", ["../../etc/passwd", "1"])
def test_only_a_pass_id_names_a_file(client, folder, pass_id):
    assert _send(client, pass_id=pass_id).status_code == 422
    assert not folder.exists()


def test_a_full_disk_is_not_an_error_for_the_phone(client, folder, monkeypatch):
    def full(*_args, **_kwargs):
        raise OSError(28, "No space left on device")

    monkeypatch.setattr(live_reports.os, "replace", full)
    assert _send(client).json() == {"stored": False}
    assert list(folder.iterdir()) == []


def test_old_and_surplus_reports_go(folder, tmp_path, monkeypatch):
    monkeypatch.setattr(live_reports, "MAX_FILES", 2)
    for name in ("a", "b", "c"):
        live_reports.store(folder, name, "android", REPORT)
        os.utime(folder / f"{name}.json", (time.time() - 10 * (ord("d") - ord(name)),) * 2)
    live_reports.store(folder, "d", "android", REPORT)
    assert sorted(path.stem for path in folder.iterdir()) == ["c", "d"]
    os.utime(folder / "c.json", (time.time() - live_reports.KEEP_SECONDS - 60,) * 2)
    live_reports.store(folder, "d", "android", REPORT)
    assert [path.stem for path in folder.iterdir()] == ["d"]
