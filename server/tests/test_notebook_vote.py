"""Run §6 calibration on controlled member outputs and boot its declarations."""

import json
import subprocess
import sys
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock

import numpy as np
import pytest
from PIL import Image

import pipeline
from bundle import BundleLoadError, Vote, verify_bundle
from tests.bundle_fixtures import record, write_bundle, write_manifest

ROOT = Path(__file__).resolve().parents[2]
NBTOOL = ROOT / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
AREA = {"rule": "area_weighted_mean", "frame_weight": 1.0}


def _section(number):
    return subprocess.check_output(
        [sys.executable, NBTOOL, "section", str(number)], cwd=ROOT, text=True)


@pytest.fixture(scope="module")
def setup():
    source = _section(1)
    ns = {"sys": sys}
    exec(source[source.index("SERVE_VOTE = "):source.index("# ── Training modes")], ns)
    assert ns["SERVE_VOTE"] == AREA
    exec(source[source.index("SERVED_PASS_WORKERS = "):source.index("IMG_EXTS = ")], ns)
    assert ns["SERVED_PASS_WORKERS"] == 1
    return ns


@pytest.mark.parametrize("raw", [
    None, "area", {}, [], AREA, {"rule": "equal_mean_probabilities"},
    {"rule": "frame_weighted_mean", "frame_weight": 3},
    {"rule": "equal_mean_probabilities", "frame_weight": 1.0},
    {"rule": "area_weighted_mean"}, {**AREA, "extra": 1}, {**AREA, "rule": "unknown"},
    *[{**AREA, "frame_weight": w} for w in [0, -1, True, "2", 0.125, 10**400, np.nan, np.inf]],
])
def test_parser_matches_bundle(setup, raw):
    parse = setup["_parse_serve_vote"]
    try:
        expected = Vote.parse(raw)
    except BundleLoadError:
        with pytest.raises(ValueError, match="vote"):
            parse(raw)
    else:
        assert Vote.parse(parse(raw)) == expected


def test_temperature_optimizes_voted_probability_per_photo():
    src = _section(6)
    ns = {"np": np, "PILImage": Image, "DETECTOR_OUTPUT_LAYOUT": "yolo_cxcywh_v1"}
    exec(src[src.index("SERVED_GATE_CROP ="):src.index("# End served mirror")], ns)
    # Different member counts. A per-member objective gives the wrong optimum.
    rows = [
        {"raw": np.array([[.99, .01], [.20, .80]]), "weights": np.array([.25, 1.]), "y": 1},
        {"raw": np.array([[.80, .20]]), "weights": np.ones(1), "y": 1},
        {"raw": np.array([[.04, .96]]), "weights": np.ones(1), "y": 1},
    ]
    t = ns["_vote_temperature"](rows)

    def loss(temp):
        total = 0.
        for r in rows:
            p = [pipeline._apply_temperature(dict(enumerate(x)), temp)[r["y"]] for x in r["raw"]]
            total -= np.log(np.average(p, weights=r["weights"]))
        return total

    assert 0.05 < t < 10
    assert loss(t) <= min(loss(x) for x in np.geomspace(.05, 10, 201)) + 1e-9


@pytest.mark.parametrize("vote", [None, AREA])
@pytest.mark.parametrize("workers", [1, 2])
def test_calibrated_bundle_serves_declared_vote(setup, tmp_path, monkeypatch, vote, workers):
    src = _section(6)
    monkeypatch.chdir(tmp_path)
    root = Path("models")
    manifest = write_bundle(root)
    contract = manifest["serving_contract"]
    names = ["healthy", "leaf_spot", "not_a_plant"]
    box = dict(x=0, y=0, width=50, height=50, confidence=.8)
    img = Image.new("RGB", (200, 200))
    logits = np.array([[4, 0, -8], [0, 3, -8]], np.float32)
    raw = np.exp(logits - logits.max(axis=1, keepdims=True))
    raw /= raw.sum(axis=1, keepdims=True)
    # Simulate ImageFolder with a missing class, so labels require remapping.
    def loader(n):
        return SimpleNamespace(dataset=SimpleNamespace(
            samples=[(f"plant{i}", 0) for i in range(3 * n)] + [(f"nap{i}", 1) for i in range(n)],
            target_transform=[1, 2].__getitem__))

    torch = MagicMock()
    torch.tensor().detach().exp().clamp.return_value = 1.2
    torch.from_numpy().max().values.numpy.return_value = logits
    torch.softmax().numpy.return_value = raw
    collected = (logits, np.array([0, 1]))
    collect = MagicMock(return_value=collected if workers == 1 else (*collected, np.ones((2, 4))))
    det_root = tmp_path / "detector"
    train = det_root / "images" / "train"
    train.mkdir(parents=True)
    (train / "plantdoc_train_7.jpg").touch()
    cal_dl = loader(2)
    cal_dl.dataset.samples.extend([("crop1", 0), ("crop2", 0), ("unseen", 0)])

    def sidecar(path):
        if path.name.startswith("crop"):
            return {"source": "plantdoc", "plant_id": "plantdoc_train_7"}
        return {"source": "plantdoc", "plant_id": "plantdoc_train_8"}

    ns = dict(np=np, PILImage=Image, Path=Path, DETECTOR_OUTPUT_LAYOUT="yolo_cxcywh_v1",
              SERVE_VOTE=setup["_parse_serve_vote"](vote) if vote else None,
              TTA_MODE="hflip", QUANT_FIT_SOURCE="int8", CLASS_NAMES=names, SEED=0,
              IMG=224, EVAL_RESIZE_RATIO=1.05, CLASS_LOGIT_BIAS_APPLIED={},
              NORM_MEAN=contract["classifier"]["normalize_mean"],
              NORM_STD=contract["classifier"]["normalize_std"],
              temp_cal_dl=loader(10), cal_dl=cal_dl, eval_sess=object(), int8_shipped=True,
              _s6_pass=lambda *a, **kw: nullcontext(), _s6_memory=MagicMock(), _s6_end=MagicMock(),
              DETECTOR_DATA_ROOT=det_root, yaml_path=det_root / "data.yaml", read_sidecar=sidecar,
              _ort_session=lambda path: object(), torch=torch, _collect_logits=collect)
    parents = _section(3)
    exec(parents[parents.index("def _s3_parents("):parents.index("def _s3_rng(")], ns)
    ns.update(_snapshot_hash=tuple, S3_RECORD={"parents_sha256": ("plantdoc_train_7",)})
    ns.update(S6_SERVED_BACKEND="default", S6_EVAL_PROVIDER=setup["S6_EVAL_PROVIDER"], log_run=lambda _: None,
              SERVED_PASS_WORKERS=workers, _served_worker_count=setup["_served_worker_count"],
              _s6_loader=MagicMock(side_effect=lambda dl: dl))
    exec(src[src.index("_served_workers = "):src.index("_trial = {}")], ns)
    exec(src[src.index("SERVED_GATE_CROP ="):src.index("def _cuda_passes(")], ns)
    ns["_accepted"] = None
    ns.update(_served_load=lambda _: img, _served_detect=lambda *_: ([box], .8),
              _served_classify=lambda *_: (logits, None))
    exec(src[src.index("_vote_fields = {}"):src.index("# ── MaxLogit OOD floor")], ns)
    if vote:
        collect.assert_not_called()
        assert ns["y_cal_np"].tolist() == [1] * 6 + [2] * 2 + [1]
        assert ns["cfg"]["calibration_n"] == 9
        assert ns["cfg"]["excluded_detector_train_n"] == 2
        extra = train / "plantdoc_train_8.jpg"
        extra.touch()
        with pytest.raises(RuntimeError, match="parents changed"):
            ns["_vote_cal_rows"](cal_dl, None, 1.0, conformal=True)
        extra.unlink()
        # RAPS excludes two crops. The standalone embedding passes still use
        # all eleven calibration rows, even with batch reuse enabled.
        def embeddings(sess, dl):
            labels = np.array([dl.dataset.target_transform(y) for _, y in dl.dataset.samples])
            return np.ones((len(labels), 2)), labels

        ns["_collect_embeddings"] = embeddings
        exec(src[src.index("EMBEDDING_OOD, ood_bank_ship ="):src.index("if (_emb_bank is not None")], ns)
        assert ns["_y_bank"].tolist() == [1] * 6 + [2] * 2 + [1] * 3
        assert ns["_y_thr"].tolist() == [1] * 30 + [2] * 10
    else:
        assert [c.args[1] for c in collect.call_args_list] == [ns["temp_cal_dl"], ns["cal_dl"]]
        torch.optim.LBFGS().step.assert_called_once_with(ns["closure"])
        np.testing.assert_array_equal(ns["probs_cal"], raw)
        assert "excluded_detector_train_n" not in ns["cfg"]
        if workers != 1:
            assert all(c.kwargs == {"with_embeddings": True} for c in collect.call_args_list)
            exec(src[src.index("EMBEDDING_OOD, ood_bank_ship ="):src.index("if (_emb_bank is not None")], ns)
            assert ns["_y_bank"] is ns["y_cal_np"] and ns["_y_thr"] is ns["y_temp_np"]
    assert ns["_s6_loader"].call_count == (0 if workers == 1 and vote is None else 2)

    ns.update(T=MagicMock(), NORM=None, ML_FLOOR_PERSISTED=1., EMBEDDING_OOD=None,
              ood_bank_ship=None, TARGET_PLANT_FPR=.05, NAP_CLASS_IDX=2,
              MAXLOGIT_SCOPE="plant_only", _PLANT_LOGIT_COLS=[0, 1], log_run=lambda _: None)
    exec(src[src.index("NAP_HEAD_MASS_FLOOR ="):src.index("# ── Compose payloads")], ns)
    gate = ns["SERVED_GATE"]
    assert gate["max_logit_floor"] == 4.
    classes = json.loads((root / "classes.json").read_text())
    classes["class_names"] = names
    # Evaluate the actual inference and manifest crop literals from §6.
    inference = src[src.index("    'inference': {"):src.index("    'ood': {", src.index("classes_payload ="))]
    crop = src[src.index("        'crop': {\n            **SERVED_GATE_CROP"):src.index(
        "        'classifier': {", src.index("    'serving_contract': {"))]
    exec("metadata = {\n" + inference + crop + "}", ns)
    classes["inference"] = ns["metadata"]["inference"]
    classes["ood"]["served_gate"] = gate
    contract["crop"] = ns["metadata"]["crop"]
    contract["ood"].update(served_gate_enabled=True, served_gate=gate)
    for part in (classes["inference"], gate, ns["temperature_payload"], ns["cfg"]):
        if vote:
            assert part["vote"] == vote
        else:
            assert "vote" not in part
        assert "context_margin" not in part
    for role, payload in (("classes", classes), ("temperature", ns["temperature_payload"]),
                          ("conformal", ns["cfg"])):
        path = root / f"{role}.json"
        path.write_text(json.dumps(payload))
        manifest["artifacts"][role] = record(path)
    write_manifest(root, manifest)
    verified = verify_bundle(root)

    detector = SimpleNamespace(class_name="plant_leaf", output_layout="yolo_cxcywh_v1",
                               detect=lambda _: {"detections": [box], "confidence": .8},
                               **contract["detector"])
    clf = SimpleNamespace(meta=json.loads((root / "classes.json").read_text()),
                          CLASS_NAMES=names, backend="test", tta="hflip", img_size=224,
                          eval_resize_ratio=1.05, norm_mean=np.array(ns["NORM_MEAN"]),
                          norm_std=np.array(ns["NORM_STD"]), classify_batch=lambda _: [
                              {"all_probs": dict(zip(names, p)), "max_logit": 4.} for p in raw])
    monkeypatch.setattr(pipeline, "LeafDetector", lambda _: detector)
    monkeypatch.setattr(pipeline, "DiseaseClassifier", lambda *a, **kw: clf)
    monkeypatch.setattr(pipeline, "_variance_of_laplacian", lambda _: 100.)
    pipe = pipeline._RealPipelineForTests(verified.detector_path, verified.classifier_path,
                                          require_bundle_manifest=True)
    assert pipe._secondary_ood_gate_enabled
    assert pipe.conformal.q_hat == ns["cfg"]["q_hat"]
    result = pipe.analyze(img)
    assert result["class_name"] == ("leaf_spot" if vote else "healthy")
    if vote:
        np.testing.assert_allclose(list(result["all_probs"].values()), ns["probs_cal"][0])
        assert ns["_hn_p"][0] == pytest.approx(result["all_probs"]["not_a_plant"])


@pytest.mark.parametrize("mode", ["gamma", "combined", "frontier"])
def test_gate_reuses_only_matched_temperature_outputs(mode):
    from textwrap import dedent

    src = _section(6)
    samples = [("a", 0), ("b", 1), ("c", 1)]
    dl = SimpleNamespace(dataset=SimpleNamespace(samples=samples, target_transform=[1, 2].__getitem__))
    ns = dict(np=np, PILImage=Image, DETECTOR_OUTPUT_LAYOUT="yolo_cxcywh_v1",
              SERVE_VOTE=AREA, _served_workers=1, _s6_fast=True, TTA_MODE="hflip",
              _s6_pass=lambda *a, **kw: nullcontext(),
              TRAIN_MODE=mode, log_run=lambda _: None, _served_detector=object(), _served_cls=object(), IMG=336, temp_cal_dl=dl, Path=Path, _ort_session=MagicMock(),
              eval_sess=object(), _srv_tx=None, _det_sess=object(),
              _bn_srv=np.eye(2), OOD_KNN_K=1, NAP_CLASS_IDX=2, _PLANT_LOGIT_COLS=[0, 1])
    exec(src[src.index("SERVED_GATE_CROP = {"):src.index("# End served mirror")], ns)
    exec(src[src.index("def _l2n("):src.index("EMBEDDING_OOD, ood_bank_ship =")], ns)
    ids = {p: i for i, (p, _) in enumerate(samples)}
    ns["_served_load"] = lambda path: Image.new("RGB", (200, 200), (ids[path], 0, 0))
    ns["_served_detect"] = lambda _, im, prepared=None: ([], .1) if im.getpixel((0, 0))[0] == 1 else (
        [dict(x=0, y=0, width=50, height=50, confidence=.8)], .8)

    def classify(_, members, tx):
        assert tx is None
        i = members[-1].getpixel((0, 0))[0]
        logits = np.array([[6, 2, 0], [1, i, 3]], np.float32)
        return logits[-len(members):], np.array([[1., 1.], [1., 2.]])[-len(members):]

    ns["_served_classify"] = MagicMock(side_effect=classify)
    exec(src[src.index("_gate_cache = None"):src.index("temperature_payload = {")], ns)
    assert ns["_served_classify"].call_count == 3
    cache = ns["_gate_cache"]
    assert list(cache) == [("a", 1), ("b", 2), ("c", 2)]
    ns["T_val"] = 1.7
    exec(dedent(src[src.index("        def _served_stats("):src.index("        _sp = _served_stats(")]), ns)
    subset = [("c", 2), ("b", 2)]
    cached = ns["_served_stats"](subset, cache)
    assert ns["_served_classify"].call_count == 3
    assert cached == ns["_served_stats"](subset)
    assert ns["_served_classify"].call_count == 5
    assert [row[-1] for row in cached] == [2, 1]
    # A sample the temperature pass did not cache (here a mismatched label) is
    # served live: a miss costs time, never the gate.
    calls = ns["_served_classify"].call_count
    assert ns["_served_stats"]([("a", 2)], cache) == ns["_served_stats"]([("a", 2)])
    assert ns["_served_classify"].call_count == calls + 2
