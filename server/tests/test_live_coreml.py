"""Only opaque bytes, no trained weights or runtime imports."""

import json

import pytest

import bundle
import main
from tests.bundle_fixtures import add_live_profile, record, write_bundle
from tests.test_admin_ops import FakeRoles, _auth
from tools.export_coreml_live import pack


@pytest.fixture
def distribution(client, tmp_path, monkeypatch):
    root = tmp_path / "release"
    outer = write_bundle(root)
    aqua = root / "aqua"
    aqua.mkdir()
    for role, name in (("aqua_classes", "classes.json"), ("aqua_classifier", "aqua_classifier.tflite"),
                       ("aqua_onnx", "aqua_student.onnx")):
        path = aqua / name
        path.write_text(json.dumps({"model_family": "aqua", "model_version": outer["model_version"],
                                    "class_names": ["one", "two"], "training": {"img_size": 224}})
                        if role == "aqua_classes" else role)
        outer["artifacts"][role] = {**record(path), "path": f"aqua/{name}"}
    add_live_profile(root, outer)
    verified = bundle.verify_bundle(root)
    directory = tmp_path / "iphone"
    directory.mkdir()
    monkeypatch.setattr(main.pipeline, "verified_bundle", verified, raising=False)
    monkeypatch.setattr(main, "LIVE_COREML_DIR", directory)
    monkeypatch.setattr(main, "LIVE_STATIC_DIR", root / "live")
    monkeypatch.setattr(main, "community_roles", FakeRoles({"admin": [("admin", "*")]}))
    package = {"itemInfoEntries": {"m": {"path": "com.apple.CoreML/model.mlmodel"},
                                   "w": {"path": "com.apple.CoreML/weights"}}, "rootModelIdentifier": "m"}
    for path in bundle.COREML_MEMBERS:
        member = tmp_path / path
        member.parent.mkdir(parents=True, exist_ok=True)
        member.write_bytes(json.dumps(package).encode() if path.endswith("Manifest.json") else b"opaque")
    (tmp_path / "aqua.json").write_bytes((aqua / "classes.json").read_bytes())
    (tmp_path / "aqua.f32").write_bytes(bytes(8))
    (tmp_path / "detector.f32").write_bytes(bytes(168000))
    pack(tmp_path, directory, bundle.coreml_release(outer, outer["artifacts"]["detector"]["sha256"]))
    return directory


def test_download(client, distribution):
    headers = _auth("admin")
    result = client.get("/api/live/coreml/manifest", headers=headers)
    assert result.json() == json.loads((distribution / "manifest.json").read_text())
    assert result.json()["available"] is True
    assert result.headers["cache-control"] == "no-store"
    body = client.get("/api/live/coreml/pack", headers=headers)
    assert body.content == (distribution / "live.pack").read_bytes()
    assert body.headers["content-type"] == "application/octet-stream"
    assert body.headers["cache-control"] == "no-store"


@pytest.mark.parametrize("change", ["missing", "bytes", "extra", "link", "version", "sources", "size",
                                    "path", "member", "hash", "unbound", "live", "rebound",
                                    "package_path", "too_big", "missing_aqua"])
def test_invalid_pack(client, distribution, monkeypatch, change):
    path = distribution / "manifest.json"
    blob = distribution / "live.pack"
    payload = json.loads(path.read_text())
    if change == "missing":
        blob.unlink()
    elif change == "bytes":
        blob.write_bytes(blob.read_bytes()[:-1] + b"!")
    elif change == "extra":
        blob.write_bytes(blob.read_bytes() + b"!")
    elif change == "link":
        blob.rename(distribution / "other")
        blob.symlink_to("other")
    elif change == "version":
        payload["version"] = "stale"
    elif change == "sources":
        payload["sources"]["live_detector_320"] = "a" * 64
    elif change == "size":
        payload["members"][0]["size_bytes"] = 100000000
    elif change == "path":
        payload["members"][0]["path"] = "../release.json"
    elif change == "member":
        payload["members"][-1]["sha256"] = "a" * 64
    elif change == "hash":
        payload["sha256"] = "a" * 64
    elif change == "rebound":
        main.pipeline.verified_bundle.manifest["bundle_id"] = "b" * 64
    elif change == "missing_aqua":
        del main.pipeline.verified_bundle.manifest["artifacts"]["aqua_onnx"]
    elif change == "package_path":
        # Recompute the outer hashes. Internal references must still be safe.
        work = distribution.parent
        member = work / "detector.mlpackage/Manifest.json"
        package = json.loads(member.read_text())
        package["itemInfoEntries"]["w"]["path"] = "../weights"
        member.write_text(json.dumps(package))
        path.unlink()
        blob.unlink()
        pack(work, distribution, json.loads((work / "release.json").read_text()))
        payload = json.loads(path.read_text())
    elif change == "too_big":
        monkeypatch.setattr(bundle, "COREML_LIMIT", blob.stat().st_size - 1)
    elif change == "unbound":
        monkeypatch.setattr(main.pipeline, "verified_bundle", None)
    else:
        (main.LIVE_STATIC_DIR / "detector_640.tflite").write_bytes(b"other")
    path.write_text(json.dumps(payload))
    for endpoint in ("manifest", "pack"):
        result = client.get("/api/live/coreml/" + endpoint, headers=_auth("admin"))
        assert result.status_code == 200 and result.json() == {"available": False}
    if change != "live":
        assert client.get("/api/live/manifest", headers=_auth("admin")).json()["available"]
