"""Only opaque bytes, no trained weights or runtime imports."""

import json
import re
from pathlib import Path
from types import SimpleNamespace

import pytest

import bundle
import main
import routes_live
from tests.bundle_fixtures import add_live_profile, record, write_bundle
from tests.test_admin_ops import FakeRoles, _auth
from tools.export_coreml_live import check_program, pack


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
                                    "class_names": ["one", "two"],
                                    "training": {"img_size": 224, "eval_resize_ratio": 1.05},
                                    "inference": {"layout": "NHWC", "tta": "none", "output_semantics": "logits",
                                                  "normalize_mean": [0, 0, 0], "normalize_std": [1, 1, 1]}})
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
    monkeypatch.setattr(main, "AQUA_STATIC_DIR", aqua)
    for path in set().union(*bundle.COREML_MEMBERS.values()):
        member = tmp_path / path
        member.parent.mkdir(parents=True, exist_ok=True)
        member.write_bytes(json.dumps(package).encode() if path.endswith("Manifest.json") else b"opaque")
    (tmp_path / "aqua.json").write_bytes((aqua / "classes.json").read_bytes())
    (tmp_path / "aqua.f32").write_bytes(bytes(8))
    (tmp_path / "detector.f32").write_bytes(bytes(168000))
    for kind in bundle.COREML_MEMBERS:
        pack(tmp_path, directory, bundle.coreml_release(outer, kind, outer["artifacts"]["detector"]["sha256"]))
    return directory


def test_download(client, distribution):
    headers = _auth("admin")
    result = client.get("/api/live/coreml/manifest", headers=headers)
    assert result.json() == json.loads((distribution / "detector.json").read_text())
    assert result.json()["available"] is True
    assert "aqua" not in result.text
    assert result.headers["cache-control"] == "no-store"
    body = client.get("/api/live/coreml/pack", headers=headers)
    assert body.content == (distribution / "detector.pack").read_bytes()
    assert body.headers["content-type"] == "application/octet-stream"
    assert body.headers["cache-control"] == "no-store"


@pytest.mark.parametrize("change", ["missing", "bytes", "extra", "link", "version", "sources", "size",
                                    "path", "member", "hash", "unbound", "live", "rebound",
                                    "package_path", "too_big", "missing_source"])
def test_invalid_pack(client, distribution, monkeypatch, change):
    path = distribution / "detector.json"
    blob = distribution / "detector.pack"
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
    elif change == "missing_source":
        del main.pipeline.verified_bundle.manifest["artifacts"]["live_classes"]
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
    if change not in ("live", "missing_source"):
        assert client.get("/api/live/manifest", headers=_auth("admin")).json()["available"]


def test_guest_aqua_is_independent(client, distribution):
    (distribution / "detector.pack").unlink()
    manifest = client.get("/api/aqua/coreml/manifest")
    assert manifest.json() == json.loads((distribution / "aqua.json").read_text())
    assert manifest.json()["model"] == "aqua"
    assert "detector" not in manifest.text
    result = client.get("/api/aqua/coreml/pack")
    assert result.content == (distribution / "aqua.pack").read_bytes()
    assert result.headers["cache-control"] == "no-store"
    assert result.headers["content-type"] == "application/octet-stream"


def test_capabilities_say_whether_an_iphone_can_scan(client, distribution, monkeypatch):
    """Both packs are needed. The phones ask on every start, so only a changed file is hashed."""
    verify = bundle.verify_coreml_pack
    hashed = []

    def count(directory, bound, kind, static):
        hashed.append(kind)
        return verify(directory, bound, kind, static)

    def entry():
        return client.get("/api/capabilities").json()["live_scan"]

    monkeypatch.setattr(bundle, "verify_coreml_pack", count)
    monkeypatch.setattr(main.pipeline.classifier, "model_family", "gamma", raising=False)
    for _ in range(3):
        assert entry() == {"available": True, "access": "admin", "coreml": True}
    assert sorted(hashed) == ["aqua", "detector"]
    for kind in ("aqua", "detector"):
        blob = distribution / f"{kind}.pack"
        whole = blob.read_bytes()
        blob.write_bytes(whole[:-1])
        assert entry() == {"available": True, "access": "admin", "coreml": False}
        blob.unlink()
        assert entry()["coreml"] is False
        blob.write_bytes(whole)
        assert entry()["coreml"] is True
    # A new model bundle leaves the old packs without a release they belong to.
    main.pipeline.verified_bundle.manifest["artifacts"]["aqua_onnx"]["sha256"] = "b" * 64
    monkeypatch.setattr(main.pipeline, "verified_bundle",
                        SimpleNamespace(manifest=dict(main.pipeline.verified_bundle.manifest)))
    assert entry() == {"available": True, "access": "admin", "coreml": False}
    monkeypatch.setattr(main, "LIVE_COREML_DIR", "")
    assert entry() == {"available": True, "access": "admin", "coreml": False}


@pytest.mark.parametrize("guide", ["deploy/README.md", "docs/LIVE_DETECTOR_EXPORT.md", "ios/README.md"])
def test_guides_name_the_files_the_server_reads(guide):
    """Under other names in LIVE_COREML_DIR the packs count as missing, and only ``coreml`` says so."""
    text = (Path(__file__).resolve().parents[2] / guide).read_text(encoding="utf-8")
    assert set(routes_live._COREML_FILES) <= set(re.findall(r"`([^`\s]+)`", text))
    assert set(re.findall(r"[\w-]+\.pack\b", text)) == {f"{kind}.pack" for kind in bundle.COREML_MEMBERS}


def test_a_pack_that_could_not_be_read_is_tried_again(client, distribution, monkeypatch):
    def coreml():
        return client.get("/api/capabilities").json()["live_scan"]["coreml"]

    def unreadable(*_args):
        raise OSError

    with monkeypatch.context() as broken:
        broken.setattr(bundle, "verify_coreml_pack", unreadable)
        assert coreml() is False
    assert coreml() is True


@pytest.mark.parametrize("change", ["absent", "swapped", "order", "malformed", "corrupt", "sidecar", "source"])
def test_aqua_fails_closed(client, distribution, change):
    path = distribution / "aqua.json"
    blob = distribution / "aqua.pack"
    payload = json.loads(path.read_text())
    if change == "absent":
        path.unlink()
    elif change == "swapped":
        path.write_bytes((distribution / "detector.json").read_bytes())
        blob.write_bytes((distribution / "detector.pack").read_bytes())
    elif change == "order":
        payload["members"].reverse()
        path.write_text(json.dumps(payload))
    elif change == "malformed":
        path.write_text('{"members": [null]}')
    elif change == "corrupt":
        blob.write_bytes(blob.read_bytes()[:-1] + b"!")
    elif change == "sidecar":
        (main.AQUA_STATIC_DIR / "classes.json").write_text("{}")
    else:
        del main.pipeline.verified_bundle.manifest["artifacts"]["aqua_onnx"]
    for endpoint in ("manifest", "pack"):
        result = client.get("/api/aqua/coreml/" + endpoint)
        assert result.status_code == 200 and result.json() == {"available": False}
    assert client.get("/api/live/coreml/manifest", headers=_auth("admin")).json()["available"]

@pytest.mark.parametrize("kind,route", [("aqua", "aqua"), ("detector", "live")])
def test_bad_header_or_unavailable_directory(client, distribution, monkeypatch, kind, route):
    headers = _auth("admin") if route == "live" else {}
    path = distribution / f"{kind}.json"
    manifest = json.loads(path.read_text())
    manifest["members"][0] = []
    path.write_text(json.dumps(manifest))
    for directory in (distribution, ""):
        monkeypatch.setattr(main, "LIVE_COREML_DIR", directory)
        for endpoint in ("manifest", "pack"):
            reply = client.get(f"/api/{route}/coreml/{endpoint}", headers=headers)
            assert reply.status_code == 200 and reply.json() == {"available": False}

def test_program_rejects_dynamic_shapes_gathers_and_wrong_precision():
    def output(name, dtype):
        tensor = SimpleNamespace(rank=0, dimensions=[], dataType=dtype)
        return SimpleNamespace(name=name, type=SimpleNamespace(tensorType=tensor))

    weights = SimpleNamespace(type="const", blocks=[], outputs=[output("w", 10)])
    argument = SimpleNamespace(arguments=[SimpleNamespace(name="w", HasField=lambda _: False)])
    layer = SimpleNamespace(type="conv", blocks=[], inputs={"weight": argument}, outputs=[output("y", 10)])
    block = SimpleNamespace(operations=[weights, layer])
    program = SimpleNamespace(functions={"main": SimpleNamespace(block_specializations={"ios18": block})})
    check_program(program, 10)
    for dtype in (11, 21):
        weights.outputs[0] = output("w", dtype)
        with pytest.raises(ValueError, match="FP16"):
            check_program(program, 10)
    weights.outputs[0] = output("w", 10)
    for op in ("gather", "gather_along_axis", "non_maximum_suppression", "transpose"):
        layer.type = op
        with pytest.raises(ValueError, match="unexpected"):
            check_program(program, 10)
    layer.type = "reshape"
    layer.inputs = {"shape": argument}
    argument.arguments[0].name = "computed"
    with pytest.raises(ValueError, match="dynamic reshape"):
        check_program(program, 10)
