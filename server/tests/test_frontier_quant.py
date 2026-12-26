"""Synthetic opset-17 Frontier export, constructed without torch or model files."""

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
import onnx
import onnxruntime as ort
import pytest
from onnx import TensorProto, helper, numpy_helper
from onnxruntime.quantization import QuantType, quantize_dynamic
from PIL import Image

from classifier import DiseaseClassifier
from tests.bundle_fixtures import record, write_bundle, write_manifest
from tools import verify_bundle

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / ".claude/skills/houseplant-disease-ml/scripts"
RECIPES = ("dynamic", "mlp", "trunk", "smooth", "smooth-trunk", "smooth-mixed", "weight", "packed", "qdq")


def section(n):
    return subprocess.check_output(
        [sys.executable, SCRIPTS / "nbtool.py", "section", str(n)], cwd=ROOT, text=True
    )


def tiny_graph(path, side=336, classes=2):
    # Pool into tokens, then use the exact legacy exporter projection names.
    rng = np.random.default_rng(42)
    nodes, initializers = [], []

    def weight(name, value):
        initializers.append(numpy_helper.from_array(np.asarray(value), name))
        return name

    def info(name, shape):
        return helper.make_tensor_value_info(name, TensorProto.FLOAT, shape)

    make = helper.make_node
    nodes.extend(
        [
            make("AveragePool", ["input"], ["patch"], kernel_shape=[side // 2] * 2, strides=[side // 2] * 2),
            make("Reshape", ["patch", weight("shape", [-1, 3, 4])], ["tokens"]),
            make("Concat", ["tokens"] * 16, ["x0"], axis=2),
        ]
    )

    def projection(i, role, x, k, n):
        name = f"/backbone/blocks.{i}/{role}/MatMul"
        w = rng.normal(0, 0.04, (k, n)).astype("f")
        nodes.append(make("MatMul", [x, weight(name + "_w", w)], [name], name=name))
        return name

    for i in range(12):
        # One attention head and two residuals. The attention products have
        # variable RHS and must stay outside the positive quantization list.
        p = f"block{i}_"
        qkv = projection(i, "attn/qkv", f"x{i}", 64, 192)
        q, k, v = [p + x for x in "qkv"]
        nodes.extend(
            [
                make("Split", [qkv], [q, k, v], axis=2),
                make("Transpose", [k], [p + "kt"], perm=[0, 2, 1]),
                make("MatMul", [q, p + "kt"], [p + "scores"], name=p + "dot"),
                make("Softmax", [p + "scores"], [p + "attn"], axis=-1),
                make("MatMul", [p + "attn", v], [p + "context"], name=p + "mix"),
            ]
        )
        proj = projection(i, "attn/proj", p + "context", 64, 64)
        nodes.append(make("Add", [proj, f"x{i}"], [p + "residual"]))
        fc1 = projection(i, "mlp/fc1", p + "residual", 64, 128)
        nodes.append(make("Relu", [fc1], [p + "hidden"]))
        fc2 = projection(i, "mlp/fc2", p + "hidden", 128, 64)
        nodes.append(make("Add", [fc2, p + "residual"], [f"x{i + 1}"]))
    nodes.extend(
        [
            make("ReduceMean", ["x12"], ["embedding"], axes=[1], keepdims=0),
            make(
                "Gemm",
                ["embedding", weight("head", rng.normal(size=(64, classes)).astype("f"))],
                ["logits"],
                name="/head/Gemm",
            ),
        ]
    )
    graph = helper.make_graph(
        nodes,
        "tiny",
        [info("input", ["N", 3, side, side])],
        [info("logits", ["N", classes]), info("embedding", ["N", 64])],
        initializers,
    )
    onnx.save(helper.make_model(graph, opset_imports=[helper.make_opsetid("", 17)], ir_version=9), path)


@pytest.fixture(scope="module")
def construction():
    src = section(6)
    return (
        src[src.index("def _ort_session") : src.index("def _ort_logits")]
        + src[src.index("def _frontier_candidate") : src.index("Path(raw_path).unlink")]
    )


@pytest.mark.parametrize("recipe", [*RECIPES, "activation", "fp16"])
def test_s6_candidate_and_server(tmp_path, recipe, construction, monkeypatch, capsys):
    monkeypatch.setenv("ONNX_INTRA_OP_THREADS", "1")
    src = tmp_path / "source.onnx"
    tiny_graph(src)
    root = tmp_path / "models"
    manifest = write_bundle(root)
    dst = root / "classifier_int8.onnx"
    meta = root / "classes.json"
    classes = json.loads(meta.read_text())
    manifest.update(train_mode="frontier", model_family="frontier")
    manifest["serving_contract"]["classifier"]["img_size"] = 336
    run = root / "run_manifest.json"
    payload = json.loads(run.read_text())
    payload.update(train_mode="frontier", model_family="frontier")
    run.write_text(json.dumps(payload))
    manifest["artifacts"]["run_manifest"] = record(run)
    classes["model_family"] = "frontier"
    classes["training"]["img_size"] = 336
    classes["inference"]["tta"] = "hflip"
    meta.write_text(json.dumps(classes))
    cal = [(np.random.default_rng(99).normal(size=(3, 336, 336)).astype("f"), 0)] * 64
    scope = dict(
        np=np,
        onnx=onnx,
        ort=ort,
        Path=Path,
        QuantType=QuantType,
        quantize_dynamic=quantize_dynamic,
        fp32_onnx=str(src),
        int8_onnx=str(dst),
        INT8_RECIPE=recipe,
        temp_cal_ds=cal,
        USE_TTA_HFLIP=True,
    )
    if recipe in RECIPES:
        exec(construction, scope)
    else:
        exec(construction.split("# One construction")[0], scope)
        scope["_frontier_candidate"](src, dst, recipe, None, True)
    ops = [n.op_type for n in onnx.load(dst).graph.node]
    if recipe == "weight":
        assert ops.count("MatMulNBits") == 48
    elif recipe == "qdq":
        assert ops.count("QuantizeLinear") == 48
    elif recipe == "smooth-mixed":
        kept = scope["_quant_details"]["fp32_kept"]
        assert ops.count("MatMulInteger") == 48 - len(kept) >= 36
    elif recipe in ("mlp", "smooth", "smooth-trunk", "trunk"):
        assert ops.count("MatMulInteger") == (24 if recipe in ("mlp", "smooth") else 48)
    elif recipe == "dynamic":
        assert ops.count("MatMulInteger") == 49
    if recipe in RECIPES:
        manifest["artifacts"].update(classes=record(meta), classifier=record(dst))
        write_manifest(root, manifest)
        capsys.readouterr()
        assert verify_bundle.main([str(root)]) == 0
        assert json.loads(capsys.readouterr().out)["classifier"] == dst.name
    clf = DiseaseClassifier(dst, exact_model_path=True)
    results = clf.classify_batch([Image.new("RGB", (380, 260), (99, 202, 11))] * 5)
    assert len(results) == 5
    for result in results:
        assert sum(result["all_probs"].values()) == pytest.approx(1)
        assert np.isfinite(result["embedding"]).all()


def test_mixed_keeps_outlier_projection_in_fp32(tmp_path, construction):
    src, dst = tmp_path / "source.onnx", tmp_path / "int8.onnx"
    tiny_graph(src)
    model = onnx.load(src)
    outlier = "/backbone/blocks.3/mlp/fc2/MatMul"
    weight = next(w for w in model.graph.initializer if w.name == "/backbone/blocks.3/mlp/fc1/MatMul_w")
    values = numpy_helper.to_array(weight).copy()
    values[:, 7] = np.abs(values[:, 7]) * 500  # one hidden channel far above the others
    weight.CopyFrom(numpy_helper.from_array(values, weight.name))
    onnx.save(model, src)
    cal = [(np.abs(np.random.default_rng(i).normal(size=(3, 336, 336))).astype("f"), 0) for i in range(64)]
    scope = dict(np=np, onnx=onnx, ort=ort, Path=Path, QuantType=QuantType, quantize_dynamic=quantize_dynamic)
    exec(construction.split("# One construction")[0], scope)
    details = scope["_frontier_candidate"](src, dst, "smooth-mixed", cal, True)
    assert outlier in details["fp32_kept"]
    nodes = {n.name: n.op_type for n in onnx.load(dst).graph.node}
    assert nodes[outlier] == "MatMul" and outlier + "_quant" not in nodes
    assert sum(op == "MatMulInteger" for op in nodes.values()) == 48 - len(details["fp32_kept"])


def test_recipe_knob_closed_by_default():
    src = section(1)
    block = src[src.index("INT8_RECIPE = ") : src.index("# Optional DINOv2 FP32 evaluation")]
    assert block.startswith("INT8_RECIPE = 'dynamic'")
    for recipe in RECIPES:
        exec(block.replace("'dynamic'", repr(recipe), 1), {"TRAIN_MODE": "frontier"})
    for mode, recipe in [("frontier", "fp16"), ("frontier", "activation"), ("gamma", "weight")]:
        with pytest.raises(ValueError):
            exec(block.replace("'dynamic'", repr(recipe), 1), {"TRAIN_MODE": mode})


def test_sweep_gate(monkeypatch):
    from sklearn.metrics import f1_score

    monkeypatch.syspath_prepend(str(SCRIPTS))
    import int8_sweep as sweep

    names = ["healthy", "a", "b", "not_a_plant", "absent"]
    nb = sweep.notebook(names, 7)
    y = np.tile([0, 1, 2, 3], 100)
    pred = y.copy()
    pred[:20] = 1
    assert nb._disease_f1(y, pred) == f1_score(y, pred, labels=[1, 2, 4], average="macro", zero_division=0)
    result = sweep.compare(nb, y, pred, y)
    assert 0 < result["drift"] < 0.05 and result["rule"] == "FAIL"
    assert result["paired_bootstrap"]["diff_ci_high"] < 0
    assert sweep.check_replay({"fp32": {"f1": 0.9}}, {"f1_fp32": 0.899998}) == "FP32 mismatch"


def toy_run(tmp_path):
    root = tmp_path / "models"
    manifest = write_bundle(root)
    src = root / "classifier.onnx"
    (root / "classifier_int8.onnx").rename(src)
    tiny_graph(src, 336, 3)
    # Force the same prediction in both controls, to make the card analytic.
    model = onnx.load(src)
    model.graph.initializer.append(numpy_helper.from_array(np.array([0, 1e4, 0], "f"), "bias"))
    model.graph.node[-1].input.append("bias")
    onnx.save(model, src)
    info = helper.make_tensor_value_info
    det = helper.make_graph(
        [],
        "det",
        [info("im", TensorProto.FLOAT, [1, 3, 640, 640])],
        [info("boxes", TensorProto.FLOAT, [1, 5, 1])],
        [numpy_helper.from_array(np.array([320, 320, 480, 480, 0.95], "f").reshape(1, 5, 1), "boxes")],
    )
    onnx.save(
        helper.make_model(det, opset_imports=[helper.make_opsetid("", 17)], ir_version=9),
        root / "detector.onnx",
    )
    names = ["healthy", "leaf_spot", "not_a_plant"]
    manifest.update(train_mode="frontier", model_family="frontier")
    manifest["classifier_selection"].update(path=src.name, calibration_source="fp32_fallback")
    manifest["serving_contract"]["classifier"].update(path=src.name, img_size=336)
    manifest["artifacts"]["classifier"] = record(src)
    manifest["artifacts"]["detector"] = record(root / "detector.onnx")
    for role, fields in [
        ("classes", dict(class_names=names, model_family="frontier")),
        ("run_manifest", dict(train_mode="frontier", model_family="frontier")),
        ("temperature", dict(source="fp32_fallback")),
        ("conformal", dict(fit_source="fp32_fallback")),
    ]:
        path = root / (role + ".json")
        payload = json.loads(path.read_text())
        payload.update(fields)
        if role == "classes":
            payload["training"]["img_size"] = 336
            payload["inference"]["tta"] = "hflip"
        path.write_text(json.dumps(payload))
        manifest["artifacts"][role] = record(path)
    write_manifest(root, manifest)
    card = dict(
        run_id=manifest["run_id"],
        model_family="frontier",
        classes=names,
        img_size=336,
        seed=2,
        val_realworld_counts={"leaf_spot": 6},
        temperature_cal_counts={"leaf_spot": 64},
        int8=dict(
            shipped=False,
            quant_mode="dynamic",
            tta="hflip",
            warn_drift=0.02,
            fail_drift=0.05,
            f1_fp32=1,
            f1_int8=1,
            paired_bootstrap=dict(
                n=6, n_boot=5000, significant=False, diff_point=0, diff_ci_low=0, diff_ci_high=0
            ),
        ),
    )
    (root / "model_card.json").write_text(json.dumps(card))
    rng = np.random.default_rng(42)
    val = tmp_path / "classification/val"
    for split, n in [("realworld", 6), ("temperature_cal", 64)]:
        folder = val / split / "leaf_spot"
        folder.mkdir(parents=True)
        for i in range(n):
            Image.fromarray(rng.integers(0, 256, (87, 99, 3), dtype=np.uint8)).save(folder / f"{i}.png")
    return root, val


def test_sweep_cli(tmp_path, monkeypatch):
    monkeypatch.syspath_prepend(str(SCRIPTS))
    import int8_sweep as sweep

    root, val = toy_run(tmp_path)
    out = tmp_path / "private"
    job = tmp_path / "job"
    (job / "server").mkdir(parents=True)
    for name in sweep.MODULES:
        shutil.copyfile(ROOT / "server" / f"{name}.py", job / "server" / f"{name}.py")
    shutil.copyfile(SCRIPTS / "int8_sweep.py", job / "int8_sweep.py")
    shutil.copyfile(SCRIPTS / "fquant_colab.sh", job / "run.sh")
    (job / "section6.py").write_text(sweep.notebook_source())
    env = dict(os.environ, FQUANT_PYTHON=sys.executable, BUNDLE=str(root), VAL=str(val), OUT=str(out))
    for stage in ("screen", "full", "full"):
        subprocess.run(
            ["bash", job / "run.sh", stage, "--only", "weight", "--repeats", "1", "--served", "2"],
            check=True,
            env=env,
        )
    state = json.loads((out / "results.json").read_text())
    assert state["replay"] == "matched"
    row = state["full"]["weight"]
    assert row["verdict"] == "PASS" and row["served"]["with_detection"] == 2
    assert row["served"]["top1"] == 1 and len(row["median_ms"]) == 4
    assert "subset PASS" in (out / "results.md").read_text()


def test_snapshot_pruning_and_overlap(tmp_path, monkeypatch):
    from types import SimpleNamespace

    monkeypatch.syspath_prepend(str(SCRIPTS))
    import int8_sweep as sweep

    root, val = toy_run(tmp_path / "corpus")
    card = root / "model_card.json"
    data = sweep.read(card)
    data["data_manifest"] = {"corpus_snapshot": {"digest": "abcd"}}
    sweep.write(card, data)
    sweep.write(tmp_path / "manifest.json", {"digest": "abcd"})
    train = val.parent / "train/healthy"
    train.mkdir(parents=True)
    cal = val / "temperature_cal/leaf_spot"
    real = val / "realworld/leaf_spot"
    extra = real / "train.png"
    Image.new("RGB", (55, 55), "orange").save(extra)
    (train / "match.png").write_bytes(extra.read_bytes())
    (cal / "dupe.png").write_bytes((cal / "2.png").read_bytes())
    args = SimpleNamespace(val=val, bundle=root, repeats=1, served=2)
    info, *_ = sweep.prepare(args)
    assert info["n"] == 6 and info["calibration_n"] == 64 and extra.exists()
    (real / "0.png").write_bytes((cal / "1.png").read_bytes())
    with pytest.raises(ValueError, match="Calibration overlap"):
        sweep.prepare(args)


def test_resume_preserves_original_tail(tmp_path, monkeypatch):
    from types import SimpleNamespace

    monkeypatch.syspath_prepend(str(SCRIPTS))
    import int8_sweep as sweep

    nb = sweep.notebook(["a", "b"], 11)
    calls = []

    def forward(outputs, feed):
        x = feed["input"]
        calls.append(x.copy())
        return [np.tile([1.0, 0.0], (len(x), 1))]

    sess = SimpleNamespace(
        get_outputs=lambda: [SimpleNamespace(name=n) for n in ("logits", "embedding")],
        get_inputs=lambda: [SimpleNamespace(name="input")],
        run=forward,
    )
    nb._ort_session = lambda *args, **kw: sess
    monkeypatch.setattr(sweep, "transform", lambda path, meta: np.array([path, path + 1]))
    cache = tmp_path / "pred.json"
    sweep.write(cache, [0] * 128)
    actual = sweep.predict(nb, None, [(p, 0) for p in range(131)], {"class_names": ["a", "b"]}, cache)
    assert len(actual) == 131 and len(calls) == 2
    assert calls[0].shape == (3, 2) and calls[0][0, 0] == 128
    np.testing.assert_array_equal(calls[0][:, ::-1], calls[1])
