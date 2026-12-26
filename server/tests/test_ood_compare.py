"""Weight-free checks for the offline OOD comparison."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest
from PIL import Image

from ood import EmbeddingOODConfig, EmbeddingOODScorer
from tools import ood_compare as oc

NAMES = ["healthy", oc.NAP, "pests"]


def write(root, stem, family=None, source="inat", plant="obs", data=b"image"):
    folder = root / "healthy"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / f"{stem}.jpg").write_bytes(data)
    (folder / f"{stem}.json").write_text(
        json.dumps({"source": source, "plant_id": plant, "capture_family_id": family})
    )


@pytest.mark.parametrize("collision", ["family", "plant", "bytes"])
def test_split_leakage(tmp_path, collision):
    write(tmp_path / "a", "a", "f")
    write(
        tmp_path / "b",
        "b",
        "f" if collision == "family" else "g",
        plant="obs" if collision == "plant" else "new",
        data=b"image" if collision == "bytes" else b"b",
    )
    with pytest.raises(ValueError, match="Overlapping"):
        oc.check_splits(fit=oc.read_tree(tmp_path / "a", NAMES), test=oc.read_tree(tmp_path / "b", NAMES))


@pytest.mark.parametrize(
    "source",
    [
        "maxayyt5/plantvision-ood-benchmark",
        "shuvokumarbasak4004/flower-leaf-diseases-dataset-new-and-update",
        "aditisalvi04/indoor-plant-disease-dataset/HiBiScUs",
    ],
)
def test_denylist(tmp_path, source):
    write(tmp_path, "a", source=source)
    with pytest.raises(ValueError, match="Benchmark"):
        oc.check_splits(cal=oc.read_tree(tmp_path, NAMES))


def test_family_required_and_near_labels(tmp_path):
    write(tmp_path, "a")
    (row,) = oc.read_tree(tmp_path, NAMES)
    assert row.family == "inat:obs" and row.fallback
    with pytest.raises(ValueError, match="Unexpected class"):
        oc.read_tree(tmp_path, NAMES, near=True)
    write(tmp_path, "a", source="supplement", plant="")
    with pytest.raises(ValueError, match="Missing"):
        oc.read_tree(tmp_path, NAMES)


def scorer():
    x = np.array([[1.0, 0], [1, 0.2], [0, 1], [0.2, 1]])
    cfg = EmbeddingOODConfig("knn", "cosine", 2, 0.5, 2)
    return oc.Scores(x, ["a", "a", "b", "b"], EmbeddingOODScorer(x, cfg))


def test_member_scores_and_gaussians():
    score = scorer()
    x = np.array([[1.0, 0], [0, -1]])
    z = np.array([[1.0, 9, 2], [-1, 3, 0]])
    a = score.members(x, z, 1)
    b = score.members(4 * x, z, 1)
    for k in a:
        np.testing.assert_allclose(a[k], b[k])
    assert a["knn"].tolist() == [score.bank.score(v) for v in x]
    assert a["maxlogit"].tolist() == [-2.0, 0.0]
    assert a["energy"][0] == pytest.approx(-np.logaddexp(1, 2))
    g = score.conditional
    for i, v in enumerate(x):
        expected = min((v - m) @ g.precision @ (v - m) for m in g.means)
        assert a["maha++"][i] == pytest.approx(expected)
    np.testing.assert_allclose(a["relative"], a["maha++"] - score.background.distance(x))


def test_photo_batch_and_blur(tmp_path, monkeypatch):
    monkeypatch.setattr(oc.runtime, "PlantDiseasePipeline", oc.runtime._RealPipelineForTests)
    sizes = []

    def fake_forward(model, images):
        sizes.append(len(images))
        return len(images)

    monkeypatch.setattr(oc, "forward", fake_forward)
    monkeypatch.setattr(oc.runtime, "_variance_of_laplacian", lambda img: 100)
    box = dict(x=1, y=1, width=90, height=90, confidence=0.6)
    detector = SimpleNamespace(detect=lambda img: dict(detections=[box] * 6, confidence=0.6))
    row = SimpleNamespace(path=tmp_path / "p.png")
    Image.new("RGB", (1100, 900)).save(row.path)
    assert oc.load_image(row.path).size == (1024, 837)
    assert oc.infer(None, detector, row).served == 5
    assert sizes == [1, 5]
    monkeypatch.setattr(oc.runtime, "_variance_of_laplacian", lambda img: 0)
    assert oc.infer(None, None, row).served is None


class Fake:
    CLASS_NAMES = NAMES

    def _format_result_from_logits(self, z):
        return {"all_probs": dict(zip(NAMES, np.exp(z) / np.exp(z).sum(), strict=True))}


def test_gate_veto_and_minimum():
    pair = (np.array([[2.0, 1, 0], [1.0, 1, 0]]), np.array([[1.0, 0], [0, -1]]))
    natural = (np.array([[0.0, 4, 0]]), np.array([[0.0, 1]]))
    veto = (np.array([[4.0, 0, 0]]), np.array([[0.0, 1]]))
    photos = [oc.Photo(None, p, conf) for p, conf in [(pair, 0.39), (pair, 0.4), (natural, 0), (veto, 0)]]
    scores, nat, eligible = oc.summarize(photos, "served", Fake(), scorer(), 1.0, 0.05)
    assert nat.tolist() == [False, False, True, False]
    assert eligible.tolist() == [True, False, False, False]
    assert scores["knn"][0] == scorer().bank.score(pair[1][0])
    assert scores["maxlogit"][0] == -2
    assert scores["head"][0] == pytest.approx(
        np.mean([Fake()._format_result_from_logits(z)["all_probs"][oc.NAP] for z in pair[0]])
    )


def test_cutoffs_are_frozen_and_gate_budget_is_matched():
    cal = {"knn": np.arange(20.0), "head": np.linspace(0.05, 0.95, 20)}
    test = {"knn": np.array([18.0, 20.0, 80.0]), "head": np.array([0.01, 0.01, 0.99])}
    cuts, matched, rejects = oc.decisions(
        cal, test, np.ones(20, bool), np.array([True, False, False]), np.array([False, True, False]), 21.0
    )
    assert cuts["knn"] == pytest.approx(18.05)
    for k, v in matched.items():
        assert sum(cal[k] > v) == 1
    assert rejects["p95/knn"].tolist() == [True, True, False]
    assert rejects["as_shipped"].tolist() == [True, False, False]
    assert oc.matched_cutoff(np.array([1.0, 3.0, 3.0]), 1) == 3.0


def test_pairing_families_ties_and_frozen_fpr():
    rows = [
        oc.Row(Path("."), label, "a", family, ("a", family), False)
        for label, family in zip(["healthy"] * 3 + [oc.NAP] * 2, "aabcd", strict=True)
    ]
    wp = oc.family_weights(rows[:3], 200, 1)
    assert (wp[:, 0] == wp[:, 1]).all()
    assert (wp[:, 0] == 0).any()
    s = np.array([0.0, 0.0, 2.0, 2.0, 3.0])
    summary, draws = oc.evaluate(
        rows, np.zeros(5, bool), {"knn": s, "head": s.copy()}, {"knn": 2.0, "head": 2.0}, {}, 200
    )
    assert summary["held"]["auc"]["knn"]["value"][0] == pytest.approx(11 / 12)
    assert summary["held"]["fpr95"]["knn"]["value"][0] == 0.5
    assert summary["held"]["auc"]["head"]["delta"] == [0.0, 0.0, 0.0]
    assert (
        oc.precision_deltas({"single": draws}, {"single": draws})["single"]["held"]["auc"]["knn"] == [0.0] * 3
    )


def test_ordered_bank_uses_class_counts_and_rejects_mismatch():
    card = {"run_id": "a", "conformal_cal_counts": {"pests": 2, oc.NAP: 17, "healthy": 3}}
    assert oc.bank_labels(card, "a", NAMES, 5) == ["healthy"] * 3 + ["pests"] * 2
    for run, n in [("b", 5), ("a", 4), ("a", 4001)]:
        with pytest.raises(ValueError):
            oc.bank_labels(card, run, NAMES, n)


def test_paired_analysis_counts_blur_once_and_keeps_source_denominators():
    rng = np.random.default_rng(38)
    photos, rows = [], []
    for i in range(24):
        pair = (rng.normal(size=(1, 3)), rng.normal(size=(1, 2)))
        photos.append(oc.Photo(pair, None if i in (0, 10, 23) else pair, 0.1))
        rows.append(oc.Row(Path("."), NAMES[int(i >= 15)], "s" + str(i % 2), str(i), ("a", str(i)), False))
    output, samples = oc.analyze(
        photos, rows[:8], rows[8:], np.arange(16) >= 13, Fake(), scorer(), 1.0, 0.05, 0.6, 100
    )
    assert output["single"]["calibration_plants"]["rows"] == 8
    assert output["served"]["calibration_plants"]["rows"] == 7
    assert output["served"]["stats"]["plants"]["n"]["rows"] == 6
    assert output["served"]["stats"]["near"]["n"]["rows"] == 2
    assert output["served"]["stats"]["source/s0"]["n"]["rows"] == 3
    assert "as_shipped" in samples["served"]["held", "accepted"]
    assert ("held", "accepted") not in samples["single"]
    json.dumps(output, allow_nan=False)


@pytest.fixture(scope="module")
def precision_callbacks(tmp_path_factory):
    repo = Path(__file__).resolve().parents[2]
    tool = repo / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
    dump = tmp_path_factory.mktemp("precision")
    subprocess.run([sys.executable, tool, "dump", dump], cwd=repo, check=True)
    src = (dump / "cell14_s6.py").read_text()
    ns = {}
    exec(src[src.index("def _ood_lab_int8("):src.index("def _collect_logits(")], ns)
    return SimpleNamespace(make_int8=ns["_ood_lab_int8"], temperature=ns["_ood_lab_temperature"])


def test_precision_variants_always_start_from_float(tmp_path, monkeypatch, precision_callbacks):

    fp = tmp_path / "original.onnx"
    fp.write_bytes(b"fp")
    (tmp_path / "classes.json").write_text("{}")
    root = tmp_path / "scratch"
    root.mkdir()
    pipeline = SimpleNamespace(verified_bundle=SimpleNamespace(root=tmp_path))
    calls = []

    def quantize(src, dst, *, weight_type, per_channel):
        assert Path(src) == fp
        assert weight_type == "signed"
        calls.append(per_channel)
        Path(dst).write_bytes(b"int8")

    def classifier(path, *, exact_model_path):
        assert exact_model_path and path.parent == root
        return path.read_bytes()

    graph = SimpleNamespace(node=[])
    monkeypatch.setitem(
        sys.modules, "onnx", SimpleNamespace(load=lambda *a, **kw: SimpleNamespace(graph=graph))
    )
    monkeypatch.setitem(
        sys.modules,
        "onnxruntime.quantization",
        SimpleNamespace(QuantType=SimpleNamespace(QInt8="signed"), quantize_dynamic=quantize),
    )
    monkeypatch.setattr(oc, "DiseaseClassifier", classifier)
    variants = oc.variants(fp, root, pipeline, make_int8=precision_callbacks.make_int8)
    assert [(k, model) for k, model, _ in variants] == [
        ("fp32", b"fp"),
        ("tensor", b"int8"),
        ("channel", b"int8"),
    ]
    assert calls == [False, True]
    graph.node.append(SimpleNamespace(op_type="MatMulInteger"))
    with pytest.raises(ValueError, match="unquantized"):
        list(oc.variants(fp, root, pipeline, make_int8=precision_callbacks.make_int8))


def test_precision_requires_notebook_callbacks():
    with pytest.raises(ValueError, match="§6 notebook callbacks"):
        oc.run(SimpleNamespace(fp32=Path("original.onnx")))


def test_precision_temperature_uses_calibration_nll(precision_callbacks):
    # Three successes in four for a binary logit gap of log(3) gives T = 1.
    logits = np.tile([np.log(3), 0.0], (4, 1))
    assert precision_callbacks.temperature(logits, [0, 0, 0, 1]) == pytest.approx(1.0, abs=1e-5)


def test_precision_pairing_with_no_eligible_calibration_plant():
    a = {"served": {("near", "accepted"): {"p95/knn": np.array([0.3, 0.2, 0.4]), "matched/knn": np.zeros(3)}}}
    b = {"served": {("near", "accepted"): {"p95/knn": np.array([0.4, 0.3, 0.5])}}}
    delta = oc.precision_deltas(a, b)["served"]["near"]["accepted"]
    assert list(delta) == ["p95/knn"]
    np.testing.assert_allclose(delta["p95/knn"], [-0.1] * 3)
