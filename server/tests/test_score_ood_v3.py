"""No inference. Use synthetic photos, bound placeholder graphs and fake verdicts."""

import csv
import json
import subprocess
import sys
import textwrap
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest
from PIL import Image

from tests.bundle_fixtures import write_bundle
from tools import score_ood_v3 as tool
from tools.score_ood_v3 import HEALTHY, NAP, SCORCH, Row

SPOT = "leaf_spot"
NAMES = [HEALTHY, SCORCH, NAP, SPOT]
ARMS = ["", "", "difficult_plant", "difficult_plant", "necrosis", "necrosis", "non_plant", "non_plant"]


def tree(tmp_path, change=None):
    records = []
    for i, arm in enumerate(ARMS):
        label = tool.ARM_CLASS[arm]
        name = f"{label}/{i}.png"
        path = tmp_path / name
        path.parent.mkdir(exist_ok=True, parents=True)
        Image.new("RGB", (1100, 100), (i, 0, 0)).save(path)
        records.append(
            {
                "class": label,
                "filename": name,
                "arm": arm,
                "capture_family_id": f"id{i}",
                "species": f"sp{i % 2}",
                "negative_kind": "wet" if i == 2 else "",
            }
        )
    if change:
        change(records)
    with (tmp_path / "manifest.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=records[0])
        writer.writeheader()
        writer.writerows(reversed(records))  # the loader order wins over CSV order
    return tmp_path


@pytest.mark.parametrize(
    "change",
    [
        lambda rows: rows[0].update(capture_family_id="id1"),
        lambda rows: rows[0].update(capture_family_id=" "),
        lambda rows: rows[0].update(arm="non_plant"),
        lambda rows: rows[0].update(filename="../healthy/0.png"),
        lambda rows: rows[0].update(filename="healthy/1.png"),
        lambda rows: rows[0].update(filename="healthy/missing.png"),
        lambda rows: rows.pop(),
    ],
)
def test_bad_manifest_fails_even_for_smoke(tmp_path, change):
    with pytest.raises(ValueError):
        tool.read_rows(tree(tmp_path, change), 1)


def test_refuse_partial_benchmark_and_limit_by_arm(tmp_path):
    root = tree(tmp_path)
    with pytest.raises(ValueError, match="published v3 counts"):
        tool.read_rows(root, None)
    rows, _ = tool.read_rows(root, 4)
    assert [r.path.stem for r in rows] == ["4", "0", "6", "2"]


def test_eval_tensor_uses_truncation_then_round_to_even(tmp_path):
    src = Image.fromarray(np.arange(7 * 12 * 3, dtype=np.uint8).reshape(7, 12, 3))
    model = SimpleNamespace(
        img_size=4, eval_resize_ratio=1.3, norm_mean=np.float32(0.5), norm_std=np.float32(0.25)
    )
    # short=5, long=8.57 -> 8. Also exercise a 1.5 px crop origin with long=7.
    for width, long_side in [(12, 8), (10, 7)]:
        image = src.crop((0, 0, width, 7))
        image.save(tmp_path / "a.png")
        crop = image.resize((long_side, 5), Image.Resampling.BILINEAR).crop((2, 0, 6, 4))
        expected = (np.array(crop, dtype=np.float32) / 255 - 0.5) / 0.25
        actual = tool.eval_tensor(tmp_path / "a.png", model)
        assert actual.dtype == np.float32
        np.testing.assert_array_equal(actual, expected.transpose(2, 0, 1))


def test_head_separate_flip_batches_and_logit_argmax(monkeypatch, tmp_path):
    seen = []
    flip = tool.DiseaseClassifier._hflip

    class Session:
        def run(self, outputs, feed):
            x = feed["input"]
            seen.append(x)
            # Unequal margins. The flipped winner is the mean-logit winner.
            return [np.tile([1, 0, 0, 0] if len(seen) % 2 else [0, 4, 0, 0], (len(x), 1))]

    def fake(graph, *, exact_model_path):
        assert exact_model_path and graph.name == "classifier_int8.onnx"
        return SimpleNamespace(
            CLASS_NAMES=NAMES,
            img_size=2,
            eval_resize_ratio=1,
            tta="hflip",
            model_family="gamma",
            meta={"inference": {"vote": {"rule": "area_weighted_mean", "frame_weight": 1.0}}},
            _onnx_session=Session(),
            _onnx_input_name="input",
            _hflip=flip,
        )

    monkeypatch.setattr(tool, "DiseaseClassifier", fake)
    monkeypatch.setattr(tool, "eval_tensor", lambda p, m: np.arange(12).reshape(3, 2, 2))
    preds, info = tool.predict_head(tmp_path / "classifier_int8.onnx", [tmp_path] * 129, "A")
    assert preds == [SCORCH] * 129
    assert info["vote"]["rule"] == "area_weighted_mean"
    assert [len(x) for x in seen] == [128, 128, 1, 1]
    np.testing.assert_array_equal(seen[0][..., ::-1], seen[1])


@pytest.mark.parametrize("family", ["gamma", "frontier"])
def test_head_matches_section_six_on_synthetic_verdicts(tmp_path, family):
    root = Path(__file__).resolve().parents[2]
    nbtool = root / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
    source = subprocess.check_output([sys.executable, nbtool, "section", "6"], cwd=root, text=True)
    rows, _ = tool.read_rows(tree(tmp_path), 8)
    preds = [HEALTHY, NAP, SCORCH, SPOT, SCORCH, HEALTHY, NAP, SPOT]
    ns = dict(
        np=np,
        TRAIN_MODE=family,
        _EXPORT_FAMILY=family,
        CLASS_NAMES=NAMES,
        _ood_y=np.array([NAMES.index(tool.ARM_CLASS[r.arm]) for r in rows]),
        _ood_pred=np.array([NAMES.index(p) for p in preds]),
        _ood_sp=np.array([r.species for r in rows]),
        _ood_arm=np.array([r.arm for r in rows]),
        _ood_kind=np.array([r.kind for r in rows]),
    )
    exec(source[source.index("OOD_BENCHMARK_SLUG = '") : source.index("ood_benchmark = None")], ns)
    exec(
        textwrap.dedent(
            source[source.index("    _sc_i = CLASS_NAMES.index(") : source.index("    ood_benchmark = {")]
        ),
        ns,
    )
    head = tool.summarize(rows, {"head": {"A": (preds, [None] * len(rows))}}, False)["head"]
    assert set(tool.proposals(head, "A")) == {
        f"{arm}.{key}" for arm, keys in ns["OOD_ARM_FLOORS"].items() for key in keys
    } | {"OOD_MAX_HEALTHY_FALSE_FIRE"}
    assert head["healthy_all"]["metrics"]["false_fire"]["A"]["point"] == ns["_ff"] == 0.5
    assert head["healthy_empty"]["metrics"]["false_fire"]["A"]["point"] == 0
    for prefix, section in [
        ("", "_arm_metrics"),
        ("necrosis/species/", "_by_species"),
        ("non_plant/negative_kind/", "_non_plant"),
        ("difficult_plant/negative_kind/", "_difficult"),
    ]:
        for key, metrics in ns[section].items():
            group = head[prefix + key]
            assert group["n"] == metrics["n"]
            for name in metrics.keys() - {"n"}:
                assert group["metrics"][name]["A"]["point"] == metrics[name]


def test_cli_both_instruments_and_incumbent_floors(tmp_path, monkeypatch):
    import pipeline

    root = tree(tmp_path / "v3")
    out = tmp_path / "r.json"
    monkeypatch.setattr(tool, "V3_COUNTS", dict.fromkeys(tool.ARM_CLASS, 2))
    monkeypatch.setenv("ONNX_INTRA_OP_THREADS", "1")
    for label in ("A", "B"):
        write_bundle(tmp_path / label)

    def fake_head(graph, paths, label):
        assert graph == tmp_path / label / "classifier_int8.onnx"
        assert [p.stem for p in paths] == list("01234567")
        if label == "A":
            return [SPOT, HEALTHY, NAP, SCORCH, SCORCH, SPOT, NAP, HEALTHY], dict(class_names=NAMES)
        return [HEALTHY, HEALTHY, NAP, HEALTHY, SCORCH, SCORCH, NAP, NAP], dict(class_names=NAMES[::-1])

    class FakePipeline:
        def __init__(self, detector, graph, *, require_bundle_manifest):
            assert require_bundle_manifest and graph.name == "classifier_int8.onnx"
            assert tool.onnx_intra_op_threads() == 3
            self.responses = iter(
                [
                    {"class_name": SPOT},
                    {"class_name": NAP, "warnings": ["blurry_image"]},
                    {"class_name": SPOT, "warnings": ["nap_ood_gated"]},
                    {"class_name": NAP},
                    {"class_name": SCORCH, "abstained": True},
                    {"class_name": SCORCH},
                    {"class_name": HEALTHY},
                    {"class_name": NAP, "warnings": ["blurry_image"]},
                ]
            )

        def analyze(self, image):
            assert max(image.size) == 1024
            return next(self.responses)

    monkeypatch.setattr(tool, "predict_head", fake_head)
    monkeypatch.setattr(pipeline, "PlantDiseasePipeline", FakePipeline)
    tool.main(
        [
            "--benchmark",
            str(root),
            "--bundle",
            f"A={tmp_path / 'A'}",
            "--bundle",
            f"B={tmp_path / 'B'}",
            "--threads",
            "3",
            "--out",
            str(out),
            "--served",
        ]
    )
    data = json.loads(out.read_text())
    assert data["delta"] == "B minus A"
    head = data["results"]["head"]
    assert head["healthy_empty"]["n"] == 2 and head["healthy_all"]["n"] == 4
    assert head["healthy_all"]["metrics"]["false_fire"]["A"]["point"] == 0.5
    assert head["necrosis/species/sp0"]["metrics"]["recall"]["A"]["point"] == 1
    assert head["necrosis"]["metrics"]["recall"]["delta"]["point"] == 0.5
    assert head["non_plant/negative_kind/unspecified"]["metrics"]["accepted_as_plant"]["A"]["point"] == 0.5
    assert head["difficult_plant/negative_kind/wet"]["metrics"]["false_reject"]["A"]["point"] == 1
    assert head["difficult_plant"]["metrics"]["false_fire"]["A"]["point"] == 0.5
    served = data["results"]["served"]
    np_rates = served["non_plant"]["metrics"]
    assert np_rates["accepted_as_plant"]["A"]["point"] == 0.5
    assert np_rates["other_abstention"]["A"]["point"] == 0.5
    assert np_rates["reason/image_quality"]["A"]["count"] == 1
    assert np_rates["rejected"]["A"]["point"] == 0
    assert np_rates["accepted_as_plant"]["delta"]["ci95"] == [0, 0]
    dp = served["difficult_plant"]["metrics"]
    assert dp["false_reject"]["A"]["count"] == 2
    assert dp["reason/ood"]["A"]["count"] == dp["reason/not_a_plant"]["A"]["count"] == 1
    assert dp["false_fire"]["A"]["count"] == 0
    assert served["necrosis"]["metrics"]["recall"]["A"]["point"] == 0.5
    assert served["necrosis"]["metrics"]["reason/unknown"]["A"]["count"] == 1
    assert served["healthy_all"]["metrics"]["false_fire"]["A"]["point"] == 0.25
    assert len(data["floors"]) == 5
    assert data["floors"]["necrosis.min_recall"] == {"A": 0, "B": 0.45}
    assert data["floors"]["OOD_MAX_HEALTHY_FALSE_FIRE"]["B"] == 0.55
    assert "B minus A" in out.with_suffix(".md").read_text()


def test_smoke_omits_intervals_and_floors_even_if_limit_exceeds_n(tmp_path, monkeypatch):
    write_bundle(tmp_path / "model")
    root = tree(tmp_path / "v3")
    out = tmp_path / "smoke.json"
    monkeypatch.setenv("ONNX_INTRA_OP_THREADS", "1")
    monkeypatch.setattr(tool, "predict_head", lambda g, paths, k: ([NAP] * len(paths), {}))
    monkeypatch.setattr(tool.paired_eval, "predict_served", lambda *a, **k: pytest.fail("served"))
    monkeypatch.setattr(tool.ood_compare, "family_weights", lambda *a: pytest.fail("bootstrap"))
    tool.main(
        [
            "--benchmark",
            str(root),
            "--bundle",
            f"A={tmp_path / 'model'}",
            "--limit",
            "100",
            "--head-only",
            "--out",
            str(out),
        ]
    )
    data = json.loads(out.read_text())
    assert data["smoke"] and list(data["results"]) == ["head"]
    assert not {"floors", "bootstrap", "rules"} & data.keys()
    assert "ci95" not in out.read_text() and "95%" not in out.with_suffix(".md").read_text()


def test_shared_draws_repeat_whole_families():
    rows = [Row(Path(), "necrosis", "a", "", family) for family in ("x", "x", "y")]
    head = {"A": ([SCORCH, HEALTHY, HEALTHY], [None] * 3), "B": ([HEALTHY, SCORCH, HEALTHY], [None] * 3)}
    report = tool.summarize(rows, {"head": head}, False)["head"]["necrosis"]
    assert report["families"] == 2
    assert report["metrics"]["recall"]["A"]["ci95"] == [0, 0.5]
    assert report["metrics"]["recall"]["delta"]["ci95"] == [0, 0]


def test_lenient_rounding_and_clipping():
    head = {}
    for _, arm, stat in tool.LIMITS:
        minimum = stat == "recall"
        head.setdefault(arm, {"metrics": {}})["metrics"][stat] = {
            "A": {"point": 0.04 if minimum else 0.96, "ci95": [0.019, 0.981]},
        }
    limits = tool.proposals(head, "A")
    assert limits.pop("necrosis.min_recall") == {"A": 0.01, "B": 0}
    assert all(v == {"A": 0.99, "B": 1} for v in limits.values())
