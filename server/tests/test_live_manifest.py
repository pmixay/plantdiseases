"""Live download metadata, using opaque byte fixtures and no model inference."""

import hashlib
import json

import pytest

import main
import routes_live
from tests.test_admin_ops import FakeRoles, _auth


@pytest.fixture
def distribution(tmp_path, monkeypatch):
    metadata = {
        "model_family": "live_detector",
        "model_version": "test-version",
        "class_names": ["leaf"],
        "training": {"img_size": 640, "note": "✓"},
        "inference": {
            "layout": "NHWC", "output_semantics": "boxes_cxcywh_score_pixels",
            "normalize_mean": [0.0, 0.0, 0.0], "normalize_std": [1.0, 1.0, 1.0],
        },
    }
    # Exercise HTTP byte integrity independently of graph export, without shipping weights.
    fixtures = {320: "small.bin", 640: "large.bin"}
    for size, name in fixtures.items():
        (tmp_path / name).write_bytes(str(size).encode())
    metadata["graph_sha256"] = {
        str(size): hashlib.sha256(str(size).encode()).hexdigest()
        for size in fixtures
    }
    (tmp_path / "classes.json").write_text(json.dumps(metadata))
    monkeypatch.setattr(routes_live, "MODEL_FILES", fixtures)
    monkeypatch.setattr(main, "LIVE_STATIC_DIR", tmp_path)
    monkeypatch.setattr(main, "community_roles", FakeRoles({"admin": [("admin", "*")]}))
    return tmp_path


def test_each_graph_binds_its_own_input_size_and_download(client, distribution):
    headers = _auth("admin")
    manifest = client.get("/api/live/manifest", headers=headers).json()
    assert manifest["available"]
    assert manifest["default_input_size"] == 320
    for field in ("classes", "classes_sha256", "bundle_sha256"):
        assert manifest[field] == manifest["models"]["320"][field]
    for size in (320, 640):
        slot = manifest["models"][str(size)]
        response = client.get(f"/api/live/model?size={size}", headers=headers)
        assert response.content == str(size).encode()
        assert slot["size_bytes"] == len(response.content)
        assert slot["classes"]["training"] == {"img_size": size, "note": "✓"}
        canonical = json.dumps(slot["classes"], sort_keys=True, separators=(",", ":"), ensure_ascii=False)
        graph = hashlib.sha256(response.content)
        classes = hashlib.sha256(canonical.encode())
        assert slot["sha256"] == graph.hexdigest()
        assert slot["classes_sha256"] == classes.hexdigest()
        expected = hashlib.sha256(b"plantvision-live-detector-v1\0" + graph.digest() + classes.digest())
        assert slot["bundle_sha256"] == expected.hexdigest()
    assert client.get("/api/live/model?size=480", headers=headers).json() == {"available": False}
    assert json.loads((distribution / "classes.json").read_text())["training"]["img_size"] == 640


def test_identity_graph_download_preserves_exact_length_above_gzip_threshold(client, distribution):
    data = b"graph" * 30_000
    (distribution / "small.bin").write_bytes(data)
    sidecar = distribution / "classes.json"
    classes = json.loads(sidecar.read_text())
    classes["graph_sha256"]["320"] = hashlib.sha256(data).hexdigest()
    sidecar.write_text(json.dumps(classes))

    headers = {**_auth("admin"), "Accept-Encoding": "identity"}
    manifest = client.get("/api/live/manifest", headers=headers).json()
    response = client.get("/api/live/model?size=320", headers=headers)
    assert response.status_code == 200
    assert response.headers["content-type"] == "application/octet-stream"
    assert "content-encoding" not in response.headers
    assert int(response.headers["content-length"]) == manifest["models"]["320"]["size_bytes"]
    assert response.content == data


@pytest.mark.parametrize("name", ["small.bin", "large.bin", "classes.json"])
def test_missing_or_empty_file_disables_whole_distribution(distribution, name):
    path = distribution / name
    path.write_bytes(b"")
    assert routes_live.live_manifest_payload(distribution) == {"available": False}
    path.unlink()
    assert routes_live.live_manifest_payload(distribution) == {"available": False}


@pytest.mark.parametrize("update", [
    {"training": {"img_size": 321}}, {"_classes_sha256": "reserved"},
    {"class_names": ["leaf", "leaf"]}, {"extra": float("nan")},
    {"graph_sha256": {"320": "0" * 64}},
])
def test_bad_sidecar_has_no_available_graphs(distribution, update):
    path = distribution / "classes.json"
    path.write_text(json.dumps(json.loads(path.read_text()) | update))
    assert routes_live.live_manifest_payload(distribution) == {"available": False}
