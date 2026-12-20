"""Pure contract checks for the offline live-detector exporter."""

from __future__ import annotations

import hashlib
import json
import math
import os
import random
import shutil
import sys
import time
from contextlib import contextmanager
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest

from tools import export_live_detector as exporter

DIGEST_320 = "a" * 64
DIGEST_640 = "b" * 64


def test_bundle_digest_matches_server_contract():
    model = hashlib.sha256(b"model").hexdigest()
    classes = hashlib.sha256(b"classes").hexdigest()
    expected = hashlib.sha256(
        b"plantvision-live-detector-v1\0" + bytes.fromhex(model) + bytes.fromhex(classes)
    ).hexdigest()
    assert exporter.bundle_sha256(model, classes) == expected


def test_canonical_output_accepts_both_yolo_axes():
    rows = np.array([[0.1, 0.2, 0.8, 0.9, 0.7], [0.2, 0.3, 0.7, 0.8, 0.4]], dtype=np.float32)
    assert np.array_equal(exporter._canonical_output(rows, name="rows"), rows)
    assert np.array_equal(exporter._canonical_output(rows[None], name="batched"), rows)
    assert np.array_equal(exporter._canonical_output(rows.T[None], name="channels"), rows)


@pytest.mark.parametrize(
    "value",
    [np.zeros((2, 4), dtype=np.float32), np.zeros((1, 4, 6), dtype=np.float32)],
)
def test_canonical_output_rejects_non_single_class_shape(value):
    with pytest.raises(exporter.ExportError, match="width 5"):
        exporter._canonical_output(value, name="bad")


def test_canonical_output_rejects_more_rows_than_android_contract():
    with pytest.raises(exporter.ExportError, match="16384"):
        exporter._canonical_output(
            np.zeros((exporter.MAX_OUTPUT_ROWS + 1, 5), dtype=np.float32),
            name="too_many",
        )


def test_build_classes_is_complete_and_uses_graph_hashes():
    classes = exporter.build_classes("7.0.0", {"320": DIGEST_320, "640": DIGEST_640})
    assert classes["model_family"] == "live_detector"
    assert classes["class_names"] == ["plant_leaf"]
    assert classes["training"]["img_size"] == 640
    assert classes["inference"]["layout"] == "NHWC"
    assert classes["inference"]["output_semantics"] == "boxes_cxcywh_score_pixels"
    assert classes["graph_sha256"] == {"320": DIGEST_320, "640": DIGEST_640}


def test_build_classes_normalizes_digest_case():
    classes = exporter.build_classes("7.0.0", {"320": DIGEST_320.upper(), "640": DIGEST_640})
    assert classes["graph_sha256"]["320"] == DIGEST_320


@pytest.mark.parametrize(
    "names",
    [[], [" leaf"], ["leaf", "leaf"]],
)
def test_build_classes_rejects_unsafe_names(names):
    with pytest.raises(exporter.ExportError, match="class names"):
        exporter.build_classes("7.0.0", {"320": DIGEST_320, "640": DIGEST_640}, class_names=names)


def test_manifest_binds_each_graph_to_size_specific_sidecar(tmp_path):
    classes = exporter.build_classes(
        "7.0.0",
        {"320": hashlib.sha256(b"320").hexdigest(), "640": hashlib.sha256(b"640").hexdigest()},
    )
    (tmp_path / "detector_320.tflite").write_bytes(b"320")
    (tmp_path / "detector_640.tflite").write_bytes(b"640")
    manifest = exporter.build_manifest(tmp_path, classes)
    assert manifest["available"] is True
    assert manifest["models"]["320"]["classes"]["training"]["img_size"] == 320
    assert manifest["models"]["640"]["classes"]["training"]["img_size"] == 640
    assert manifest["classes"] == manifest["models"]["320"]["classes"]
    assert manifest["classes_sha256"] == manifest["models"]["320"]["classes_sha256"]
    assert manifest["bundle_sha256"] == manifest["models"]["320"]["bundle_sha256"]
    json.dumps(manifest, allow_nan=False)


def test_manifest_refuses_graph_hash_mismatch(tmp_path):
    classes = exporter.build_classes("7.0.0", {"320": DIGEST_320, "640": DIGEST_640})
    (tmp_path / "detector_320.tflite").write_bytes(b"wrong")
    (tmp_path / "detector_640.tflite").write_bytes(b"640")
    with pytest.raises(exporter.ExportError, match="graph_sha256 mismatch"):
        exporter.build_manifest(tmp_path, classes)


def test_dynamic_signature_rejected_even_when_tensor_allocated_at_fixed_size():
    with pytest.raises(exporter.ExportError, match="static"):
        exporter._output_shape_from_details({"shape": [1, 320, 320, 3], "shape_signature": [-1, 320, 320, 3]})


@pytest.mark.parametrize("size,n", [(320, 2100), (640, 8400)])
def test_single_class_source_gets_one_output_transpose(tmp_path, monkeypatch, size, n):
    # Inspect the requested graph edit using records only. No ONNX runtime or files needed.
    output = SimpleNamespace(name="output0")
    output.CopyFrom = lambda info: vars(output).update(info)
    graph = SimpleNamespace(node=[], output=[output])
    helper = SimpleNamespace(
        make_node=lambda op, **args: SimpleNamespace(op=op, **args),
        make_tensor_value_info=lambda name, dtype, shape: dict(name=name, shape=shape),
    )
    monkeypatch.setitem(sys.modules, "onnx", SimpleNamespace(
        helper=helper, TensorProto=SimpleNamespace(FLOAT=1),
        checker=SimpleNamespace(check_model=lambda model: None), save=lambda model, path: None,
    ))
    spec = exporter.GraphSpec(size, tmp_path / "source.onnx", "NCHW", "channels_first", (1, 5, n))
    exporter._canonicalize_output(SimpleNamespace(graph=graph), spec, tmp_path / "copy.onnx")
    node, = graph.node
    assert node.op == "Transpose" and node.perm == [0, 2, 1]
    assert node.inputs == ["output0"] and node.outputs == [output.name]
    assert output.shape == [1, n, 5]


@pytest.mark.parametrize("names,ok", [
    (["run_float32_float32.tflite", "run_float32_float16.tflite"], True),
    (["run_float32_float16.tflite"], False),
    (["a_float32.tflite", "b_float32.tflite"], False),
])
def test_converter_requires_one_float32_suffix(tmp_path, monkeypatch, names, ok):
    dest = tmp_path / "out"

    def run(cmd, **kwargs):
        assert "output_dynamic_range_quantized_tflite=False" in cmd[2]
        assert kwargs["env"]["CUDA_VISIBLE_DEVICES"] == ""
        for name in names:
            (dest / name).touch()
        return SimpleNamespace(returncode=0)

    monkeypatch.setattr(exporter.subprocess, "run", run)
    args = (tmp_path / "run_float32.onnx", dest, Path(sys.executable))
    if ok:
        assert exporter.convert_onnx_to_tflite(*args) == dest / names[0]
    else:
        with pytest.raises(exporter.ExportError, match="exactly one FLOAT32"):
            exporter.convert_onnx_to_tflite(*args)


def test_converter_runs_onnx2tf_offline_with_a_seeded_sample_file(tmp_path, monkeypatch):
    # onnx2tf 1.28.8 downloads this file for static 4-D image inputs from a
    # GitHub release that now answers 404; it must find a valid local copy.
    import numpy as np

    dest = tmp_path / "out"
    seen = {}

    def run(cmd, **kwargs):
        cwd = Path(kwargs["cwd"])
        sample = np.load(cwd / exporter.ONNX2TF_SAMPLE_NAME, allow_pickle=False)
        seen.update(shape=sample.shape, dtype=sample.dtype, lo=float(sample.min()),
                    hi=float(sample.max()), cwd=cwd, first=float(sample.flat[0]))
        (dest / "run_float32.tflite").touch()
        return SimpleNamespace(returncode=0)

    monkeypatch.setattr(exporter.subprocess, "run", run)
    exporter.convert_onnx_to_tflite(tmp_path / "run.onnx", dest, Path(sys.executable))
    assert seen["shape"] == (20, 128, 128, 3) and seen["dtype"] == np.float32
    assert 0.0 <= seen["lo"] and seen["hi"] < 1.0
    assert seen["cwd"] != dest and not seen["cwd"].exists()  # removed afterwards
    assert sorted(p.name for p in dest.iterdir()) == ["run_float32.tflite"]
    again = exporter.write_onnx2tf_sample(tmp_path)
    assert float(np.load(again).flat[0]) == seen["first"]  # seeded, reproducible


@pytest.mark.parametrize("size,reference,score,error", [
    (320, 0.351, 0.351, None),
    (640, 0.35, 0.35, None),
    (320, 0.35, 0.349, "threshold crossings"),
    (320, 0.349, 0.35, "threshold crossings"),
    (320, 0.351, 0.1, "divergence"),
    (320, -0.001, 0, "ONNX graph emitted scores"),
    (320, 1, 1.001, "TFLite graph emitted scores"),
    (640, 0.35, 0.35, "Android detector output"),
])
def test_probe_compares_original_channels_first_graph_to_android_rows(
    tmp_path, monkeypatch, size, reference, score, error,
):

    source = tmp_path / "source.onnx"
    n = {320: 2100, 640: 8400}[size]
    spec = exporter.GraphSpec(size, source, "NCHW", "channels_first", (1, 5, n))
    original = np.zeros(spec.output_shape, dtype=np.float32)
    original[0, :, -1] = [160, 160, 200, 200, reference]
    rows = original.transpose(0, 2, 1).copy()
    rows[0, -1, 4] = score
    calls = []

    class Session:
        def __init__(self, path, providers):
            assert path == str(source)

        def get_inputs(self):
            return [SimpleNamespace(name="images", shape=[1, 3, size, size])]

        def get_outputs(self):
            return [object()]

        def run(self, names, feed):
            calls.append(feed["images"])
            return [original]

    class Interpreter:
        def get_input_details(self):
            return [dict(index=1, dtype=np.float32, shape=[1, size, size, 3])]

        def get_output_details(self):
            shape = original.shape if error == "Android detector output" else rows.shape
            return [dict(index=2, dtype=np.float32, shape=shape)]

        def set_tensor(self, index, image):
            assert index == 1
            np.testing.assert_array_equal(image.transpose(0, 3, 1, 2), calls[-1])

        def invoke(self):
            pass

        def get_tensor(self, index):
            assert index == 2
            return rows

    monkeypatch.setitem(sys.modules, "onnxruntime", SimpleNamespace(InferenceSession=Session))
    monkeypatch.setattr(exporter, "_load_tflite_interpreter", lambda path: Interpreter())
    if error is not None:
        with pytest.raises(exporter.ExportError, match=error):
            exporter.verify_tflite_parity(tmp_path / "graph.tflite", spec)
    else:
        metrics = exporter.verify_tflite_parity(tmp_path / "graph.tflite", spec)
        assert len(calls) == metrics["probes"] == 3
        assert metrics["max_abs"] == 0


@pytest.fixture(scope="module")
def live_blocks():
    """Execute only the opt-in blocks, with stand-ins for every model and process."""
    notebook = Path(__file__).parents[1] / "train_notebook.ipynb"
    cells = ["".join(c["source"]) for c in json.loads(notebook.read_text())["cells"]]
    return SimpleNamespace(
        setup=cells[2][cells[2].index("def _export_live_detector_profile("):],
        validation=cells[8][cells[8].index("def _validate_live_detector("):
                            cells[8].index("def _detector_heldout_plantdoc_ids(")],
        stage=cells[8][cells[8].index("# A reuse hit still copies"):cells[8].index("_probe_start =")],
        persist=cells[14][cells[14].index("if globals().get('LIVE_DETECTOR_EXPORT', False):"):
                           cells[14].index("Path('models/classes.json').write_text")],
    )


def test_disabled_live_blocks_need_no_dependencies_or_state(live_blocks):
    ns = {"LIVE_DETECTOR_EXPORT": False}
    exec(live_blocks.setup + live_blocks.stage + live_blocks.persist, ns)
    assert "LIVE_DETECTOR_VAL" not in ns


@pytest.mark.parametrize("distill,override,fail", [
    (True, False, False),
    (False, False, False),
    (False, True, False),
    (False, True, True),
])
def test_notebook_preflight_is_private_and_forks_rng(
    tmp_path, monkeypatch, live_blocks, distill, override, fail,
):
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("CUDA_VISIBLE_DEVICES", "0")
    tool = tmp_path / "server/tools/export_live_detector.py"
    tool.parent.mkdir(parents=True)
    tool.touch()
    env = tmp_path / "aqua"
    python = tmp_path / "override" if override else env / "bin/python"
    python.parent.mkdir(parents=True, exist_ok=True)
    python.symlink_to(sys.executable)
    calls = []
    py_rng = random.Random(1)
    np_rng = np.random.RandomState(1)

    @contextmanager
    def fork_rng():
        calls.append("fork")
        try:
            yield
        finally:
            calls.append("restored")

    class Base:
        def __init__(self, path):
            self.path = Path(path)
            self.model = SimpleNamespace(yaml={"nc": 80})

        def export(self, **kw):
            os.environ["CUDA_VISIBLE_DEVICES"] = "-1"
            size = kw["imgsz"]
            assert kw == dict(format="onnx", imgsz=size, opset=13, dynamic=False,
                              batch=1, device="cpu", nms=False)
            assert self.path.name == f"detector_{size}.pt" and self.path.read_bytes() == b"single"
            calls.append(size)
            graph = self.path.with_suffix(".onnx")
            graph.touch()
            return graph

    class Single:
        def __init__(self, cfg, nc, verbose):
            assert cfg["nc"] == 80 and nc == 1

        def load(self, base):
            assert base.yaml["nc"] == 80
            py_rng.random()
            np_rng.random()

        def eval(self):
            assert self.names == {0: "plant_leaf"}
            return self

    def run(cmd, cwd, env, **kwargs):
        assert cmd[:2] == [str(python), str(tool)] and cmd[-1] == str(python)
        assert not {"PYTHONPATH", "PYTHONHOME"} & env.keys()
        for size in (320, 640):
            assert Path(cmd[cmd.index(f"--onnx-{size}") + 1]) == cwd / f"detector_{size}.onnx"
        out = Path(cmd[cmd.index("--output-dir") + 1])
        assert not out.exists() and not out.is_relative_to(tmp_path / "models")
        calls.append(out)
        if fail:
            return SimpleNamespace(returncode=2, stderr="parity failed", stdout="")
        out.mkdir()
        for name in ("detector_320.tflite", "detector_640.tflite", "classes.json", "live_manifest.json"):
            (out / name).touch()
        return SimpleNamespace(returncode=0, stderr="")

    monkeypatch.setitem(sys.modules, "ultralytics", SimpleNamespace(YOLO=Base))
    monkeypatch.setitem(sys.modules, "ultralytics.nn.tasks", SimpleNamespace(DetectionModel=Single))
    torch = SimpleNamespace(random=SimpleNamespace(fork_rng=fork_rng), manual_seed=calls.append,
                            save=lambda payload, path: path.write_bytes(b"single"))
    ns = dict(LIVE_DETECTOR_EXPORT=True, LIVE_DETECTOR_CONVERTER_PYTHON=str(python) if override else "",
              AQUA_EXPORT_ENV=env, FAMILY_CONFIG={"distill": distill}, SEED=9, MODEL_VERSION="test",
              provision_aqua_export_env=lambda: calls.append("install"), Path=Path, os=os, shutil=shutil,
              subprocess=SimpleNamespace(run=run), random=py_rng, np=SimpleNamespace(random=np_rng),
              torch=torch, time=time)
    if fail:
        with pytest.raises(RuntimeError, match="preflight failed") as info:
            exec(live_blocks.setup, ns)
        assert "parity failed" in str(info.value.__cause__)
    else:
        exec(live_blocks.setup, ns)
    assert calls[:-2] == ([] if distill or override else ["install"]) + ["fork", 9, 320, 640]
    assert calls[-1] == "restored" and not calls[-2].exists() and not Path("models").exists()
    assert os.environ["CUDA_VISIBLE_DEVICES"] == "0"
    assert py_rng.random() == random.Random(1).random()
    assert np_rng.random() == np.random.RandomState(1).random()


@pytest.mark.parametrize("fail_first", [False, True])
def test_notebook_val_is_report_only_on_staged_checkpoint(live_blocks, fail_first):
    logs, calls = [], []

    @contextmanager
    def state():
        yield
        calls.append("restored")

    class Detector:
        def __init__(self, path):
            assert path == "models/detector.pt"

        def val(self, data, split, imgsz, **kwargs):
            assert data == "plant_leaf.yaml" and split == "val"
            calls.append(imgsz)
            if fail_first and imgsz == 320:
                raise RuntimeError("unavailable")
            return SimpleNamespace(box=SimpleNamespace(mp=0, mr=0, map50=imgsz / 1000, map=0))

    ns = dict(LIVE_DETECTOR_EXPORT=True, DETECTOR_ARCH="yolov8n", _MODEL_STAGE=Path("models"),
              patched=Path("plant_leaf.yaml"), MODEL_VERSION="test", time=time, math=math, YOLO=Detector,
              _det_args={"workers": 2}, log_run=logs.append, _live_detector_state=state,
              _export_live_detector_profile=lambda src, dest: calls.append((src, dest)),
              final_metrics={}, model_card={"metrics_by_split": {}})
    exec(live_blocks.validation + live_blocks.stage + live_blocks.persist, ns)
    assert calls == [(Path("models/detector.pt"), Path("models/live")), 320, 640, "restored"]
    assert ns["LIVE_DETECTOR_EXPORT_SUCCEEDED"]
    assert [r["phase"] for r in logs] == ["live_detector_export", "live_detector_val", "live_detector_val"]
    metrics = ns["final_metrics"]["live_detector_val"]
    assert metrics == ns["model_card"]["metrics_by_split"]["live_detector_val"]
    assert metrics["640"]["map50"] == logs[2]["map50"] == 0.64
    if fail_first:
        assert metrics["320"]["skipped"] and logs[1]["error"] == "RuntimeError"
    else:
        assert metrics["320"]["map50"] == logs[1]["map50"] == 0.32
