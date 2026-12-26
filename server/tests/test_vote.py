"""Bundle-bound voting, diagnostic overrides and grouped selection, without ONNX."""

import json
import sys
from types import SimpleNamespace

import numpy as np
import pytest
from PIL import Image

import classifier
import pipeline
from bundle import BundleLoadError, Vote, verify_bundle
from tests.bundle_fixtures import record, write_bundle, write_manifest
from tools import paired_eval, vote_cv

AREA = {"rule": "area_weighted_mean", "frame_weight": 1.0}
FRAME = {"rule": "frame_weighted_mean", "frame_weight": 6.0}


@pytest.mark.parametrize("bad", [
    None, [], {}, "area", {"rule": "unknown"}, {"rule": "frame_weighted_mean"},
    {**AREA, "extra": 0}, *[{**AREA, "frame_weight": w}
                            for w in (0, -1, True, "2", None, float("inf"), float("nan"))],
])
def test_bad_vote_fails_closed(bad):
    with pytest.raises(BundleLoadError, match="vote"):
        Vote.from_metadata({"vote": bad})


@pytest.mark.parametrize("vote", [AREA, FRAME])
def test_weighted_bundle_requires_matching_contract_and_calibration(tmp_path, vote):
    manifest = write_bundle(tmp_path)
    crop = manifest["serving_contract"]["crop"]
    for role, expected in (("classes", "temperature"), ("temperature", "conformal"),
                           ("conformal", "contract.crop")):
        path = tmp_path / f"{role}.json"
        data = json.loads(path.read_text())
        data.get("inference", data)["vote"] = vote
        path.write_text(json.dumps(data))
        manifest["artifacts"][role] = record(path)
        write_manifest(tmp_path, manifest)
        with pytest.raises(BundleLoadError, match=expected):
            verify_bundle(tmp_path)
    crop.update(vote_aggregation=vote["rule"], whole_frame_vote_weight=vote["frame_weight"])
    write_manifest(tmp_path, manifest)
    verify_bundle(tmp_path)
    crop["fold_whole_frame_vote"] = False
    write_manifest(tmp_path, manifest)
    with pytest.raises(BundleLoadError, match="fold_whole_frame"):
        verify_bundle(tmp_path)
    crop["fold_whole_frame_vote"] = True
    path = tmp_path / "classes.json"
    data = json.loads(path.read_text())
    data["ood"]["served_gate"] = {"embedding_threshold": 0.6}
    path.write_text(json.dumps(data))
    manifest["artifacts"]["classes"] = record(path)
    write_manifest(tmp_path, manifest)
    with pytest.raises(BundleLoadError, match="served_gate vote"):
        verify_bundle(tmp_path)


def _pipeline(monkeypatch, tmp_path, names, members, inference):
    boxes = [{"x": 0, "y": 0, "width": w, "height": h, "confidence": c}
             for w, h, c in ((100, 100, 0.7), (50, 50, 0.8))]
    detector = SimpleNamespace(detect=lambda _: {"detections": boxes, "confidence": 0.8})

    def batch(images):
        assert [im.size for im in images] == [(55, 55), (110, 110), (200, 200)]
        return [{"all_probs": dict(zip(names, probs, strict=True)), "embedding": d,
                 "max_logit": ml, "plant_max_logit": ml - 1}
                for probs, d, ml in zip(members, [0.1, 0.3, 0.6], [3, 9, 2], strict=True)]

    clf = SimpleNamespace(meta={"inference": inference}, backend="recorded",
                          CLASS_NAMES=names, classify_batch=batch)
    monkeypatch.setattr(pipeline, "LeafDetector", lambda _: detector)
    monkeypatch.setattr(pipeline, "DiseaseClassifier", lambda *a, **kw: clf)
    monkeypatch.setattr(pipeline, "_variance_of_laplacian", lambda _: 100)
    monkeypatch.setattr(pipeline, "FOLD_WHOLE_FRAME_VOTE", True)
    pipe = pipeline._RealPipelineForTests(tmp_path / "d", tmp_path / "c")
    pipe.embedding_ood = SimpleNamespace(score=float)
    return pipe, boxes


def test_275_without_vote_preserves_verdict_and_every_probability_bit(tmp_path, monkeypatch):
    # Recorded 2.7.5 members. Keep the original accumulation order even on
    # platforms where sum() uses a compensated floating-point reduction.
    members = [
        [0.9055567, 0.0017183, 0.0229231, 0.039273, 0.002569, 0.0020343, 0.0019745, 0.0078293, 0.0161219],
        [0.9984707, 5.25e-05, 3.64e-05, 0.0002316, 0.0001415, 0.0003904, 8.01e-05, 0.0002067, 0.0003902],
        [0.9990211, 4.6e-05, 2.57e-05, 0.0001666, 7.33e-05, 0.0002614, 5.26e-05, 0.0001286, 0.0002247],
    ]
    names = classifier.DEFAULT_CLASS_NAMES
    temperature = 0.8329854607582092
    (tmp_path / "temperature.json").write_text(json.dumps({"temperature": temperature}))
    pipe, _ = _pipeline(monkeypatch, tmp_path, names, members, {"tta": "hflip"})
    result = pipe.analyze(Image.new("RGB", (200, 200)))
    a, b, c = [pipeline._apply_temperature(dict(zip(names, m, strict=True)), temperature)
               for m in members]
    assert result["class_name"] == "gray_mold_botrytis"
    assert result["warnings"] == [] and not result["abstained"]
    assert result["confidence"].hex() == ((a[names[0]] + b[names[0]] + c[names[0]]) / 3).hex()
    assert [v.hex() for v in result["all_probs"].values()] == [
        ((a[k] + b[k] + c[k]) / 3).hex() for k in names]


@pytest.mark.parametrize(("vote", "weights"), [(AREA, (1/16, 1/4, 1)), (FRAME, (1, 1, 6))])
def test_declared_vote_after_temperature_keeps_ood_members(tmp_path, monkeypatch, vote, weights):
    names = ["healthy", "leaf_spot"]
    members = [[0.99, 0.01], [0.8, 0.2], [0.05, 0.95]]
    pipe, boxes = _pipeline(monkeypatch, tmp_path, names, members, {"vote": vote})
    pipe.temperature = 2.0
    primary, result = pipe._pick_primary(Image.new("RGB", (200, 200)), boxes)
    probs = np.sqrt(members)
    probs /= probs.sum(1, keepdims=True)
    assert list(result["all_probs"].values()) == pytest.approx(np.average(probs, axis=0, weights=weights))
    assert result["class_name"] == "leaf_spot" and primary in boxes
    assert (result["ood_score"], result["max_logit"], result["plant_max_logit"]) == (0.1, 9, 8)
    assert pipe._should_route_to_nap(result, 0.1) is False


def test_paired_override_per_arm_is_diagnostic_and_does_not_change_bundle(tmp_path, monkeypatch):
    root, out = tmp_path / "bundle", tmp_path / "preds.json"
    original = write_bundle(root)
    images = tmp_path / "images"
    (images / "healthy").mkdir(parents=True)
    Image.new("RGB", (100, 50)).save(images / "healthy" / "img.jpg")
    monkeypatch.setattr(classifier, "DiseaseClassifier", lambda *a, **kw: SimpleNamespace(
        CLASS_NAMES=["healthy", "leaf_spot"]))

    class Stub:
        def __init__(self, *args, require_bundle_manifest):
            assert require_bundle_manifest
            self.vote = Vote()

        def analyze(self, image):
            assert image.size == (20, 10)
            return {"class_name": "healthy" if self.vote == Vote.parse(FRAME) else "leaf_spot"}

    monkeypatch.setattr(pipeline, "PlantDiseasePipeline", Stub)
    monkeypatch.setattr(sys, "argv", ["paired_eval", "--bundle-a", str(root), "--bundle-b", str(root),
                                     "--vote-a", json.dumps(FRAME), "--vote-b", json.dumps(AREA),
                                     "--eval-dir", str(images), "--provenance", "", "--served",
                                     "--upload-max-side", "20", "--out", str(out)])
    paired_eval.main()
    payload = json.loads(out.read_text())
    assert payload["diagnostic"] and payload["vote_a"] == FRAME and payload["vote_b"] == AREA
    assert payload["y_pred_a"] == [0] and payload["y_pred_b"] == [1]
    assert payload["bundle_a"] == payload["bundle_b"]
    assert verify_bundle(root).manifest == original


@pytest.mark.parametrize("args", [["--argmax", "--vote-a", json.dumps(AREA)],
                                  ["--vote-b", json.dumps(FRAME)], ["--vote-a", "null"]])
def test_cli_rejects_unusable_vote(monkeypatch, args):
    monkeypatch.setattr(sys, "argv", ["paired_eval", "--bundle-a", ".", "--eval-dir", ".", *args])
    with pytest.raises(SystemExit) as exc:
        paired_eval.main()
    assert exc.value.code == 2


def test_folds_and_selection_guardrails():
    groups = np.repeat(np.arange(20), 2)
    for seed in vote_cv.SEEDS:
        folds = vote_cv.folds(groups, seed)
        assert np.array_equal(folds[::2], folds[1::2])
        assert set(folds) == set(range(5))
    scores = {"accuracy": [[0.6, 0.99, 0.7, 0.7]], "disease5": [[0.5, 0.9, 0.6, 0.7]],
              "fire": [[0.1, 0.2, 0.1, 0.1]], "strong": [[0, 0, 0, 0]],
              "R healthy": [[0.8]*4], "P healthy": [[0.5]*4]}
    assert vote_cv.choose({k: np.array(v) for k, v in scores.items()}, np.ones(4, bool)).item() == 3


def test_cv_does_not_select_on_the_held_family():
    # A single family supplies the only gain. Whenever it is held out the
    # candidates tie on selection and must pick the incumbent, even if a
    # bootstrap draw duplicates that family.
    names = list(classifier.DEFAULT_CLASS_NAMES)
    y = np.tile(np.arange(len(names)), 10)
    rows = SimpleNamespace(n=len(y), names=names, y=y, groups=np.arange(len(y)) // 2)
    perfect = np.eye(len(names))[y]
    base = perfect.copy()
    base[0] = perfect[names.index("leaf_spot")]
    votes = {"w=1": base, "w=6": perfect}
    boot = SimpleNamespace(W=np.array([np.where(rows.groups == 0, 2, 1)]))
    fixed, cv, picks, _ = vote_cv.cross_validate(rows, votes, {}, boot)
    assert picks["joint"].count("w=1") == len(vote_cv.SEEDS)
    np.testing.assert_array_equal(cv["joint"]["accuracy"], fixed["accuracy"][:, :1])
    assert np.all(fixed["accuracy"][:, 1] > fixed["accuracy"][:, 0])
