"""Serving geometry is immutable within a calibrated bundle."""

import json
from types import SimpleNamespace

import numpy as np
import pytest
from PIL import Image

import pipeline
from bundle import BundleLoadError, context_margin, verify_bundle
from tests.bundle_fixtures import record, write_bundle, write_manifest


@pytest.mark.parametrize("bad", [None, "0.3", True, False, [], {}, -0.01, 1.01, float("inf"), float("nan")])
def test_bad_context_rejected(bad):
    with pytest.raises(BundleLoadError, match="context_margin"):
        context_margin({"context_margin": bad})


def test_context_must_match_every_calibration_and_contract(tmp_path):
    manifest = write_bundle(tmp_path)
    for role, expected in (("classes", "temperature"), ("temperature", "conformal"),
                           ("conformal", "contract.crop")):
        path = tmp_path / f"{role}.json"
        data = json.loads(path.read_text())
        data.get("inference", data)["context_margin"] = .3
        path.write_text(json.dumps(data))
        manifest["artifacts"][role] = record(path)
        write_manifest(tmp_path, manifest)
        with pytest.raises(BundleLoadError, match=expected):
            verify_bundle(tmp_path)
    manifest["serving_contract"]["crop"]["context_margin"] = .3
    write_manifest(tmp_path, manifest)
    verify_bundle(tmp_path)
    path = tmp_path / "classes.json"
    data = json.loads(path.read_text())
    for margin in (0, .15, .3):
        gate = {"embedding_threshold": .5, "crop": {"context_margin": margin}}
        data["ood"]["served_gate"] = manifest["serving_contract"]["ood"]["served_gate"] = gate
        path.write_text(json.dumps(data))
        manifest["artifacts"]["classes"] = record(path)
        write_manifest(tmp_path, manifest)
        if margin != .3:
            with pytest.raises(BundleLoadError, match="served_gate.crop"):
                verify_bundle(tmp_path)
        else:
            verify_bundle(tmp_path)


@pytest.mark.parametrize("inference", [{}, {"context_margin": 0.0}, {"context_margin": .3}])
def test_bound_context_or_legacy_pixels_bit_for_bit(tmp_path, monkeypatch, inference):
    received = []

    def classify(batch):
        received.extend(batch)
        return [{"all_probs": {"healthy": 1.}} for _ in batch]

    clf = SimpleNamespace(meta={"inference": inference}, CLASS_NAMES=["healthy"],
                          classify_batch=classify, backend="test")
    monkeypatch.setattr(pipeline, "LeafDetector", lambda _: None)
    monkeypatch.setattr(pipeline, "DiseaseClassifier", lambda *a, **k: clf)
    real = pipeline._RealPipelineForTests
    pipe = real(tmp_path / "det", tmp_path / "clf")
    img = Image.fromarray(np.random.default_rng(23).integers(256, size=(240, 360, 3), dtype=np.uint8))
    # Integer rounding, opposite clipped edges, long side and interior.
    boxes = [dict(x=x, y=y, width=w, height=h, confidence=.9)
             for x, y, w, h in [(3, 0, 51, 37), (211, 170, 149, 70), (55, 60, 170, 89)]]
    pipe._pick_primary(img, boxes)
    expected = ([(0, 0, 74, 51), (153, 142, 360, 240), (0, 26, 293, 183)]
                if inference.get("context_margin") else
                [(0, 0, 59, 40), (197, 163, 360, 240), (38, 52, 242, 157)])
    assert received.pop() is img
    for got, coords in zip(received, expected, strict=True):
        assert got.tobytes() == img.crop(coords).tobytes()
    assert pipe._extract_crop(img, dict(width=31, height=60), pipe.context_margin) is img
