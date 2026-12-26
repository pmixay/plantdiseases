"""Execute §6 on tiny CPU graphs. No torch, weights, or training data."""
from __future__ import annotations

import ast
import os
import subprocess
import sys
import threading
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import onnxruntime as ort
import pytest
from onnx import TensorProto, helper, numpy_helper
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture(scope="module")
def cells(tmp_path_factory):
    out = tmp_path_factory.mktemp("cells")
    tool = ROOT / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
    subprocess.run([sys.executable, tool, "dump", out], cwd=ROOT, check=True)
    return [(out / name).read_text() for name in ("cell02_s1.py", "cell14_s6.py")]


@pytest.fixture
def ns(cells):
    setup, src = cells
    env = dict(os=os, _precomputed=None, nullcontext=nullcontext, log_run=lambda _: None, MACHINE={"cpu": 32}, SERVE_VOTE=None, np=np, PILImage=Image, TTA_MODE="hflip", USE_TTA_HFLIP=True,
               DETECTOR_OUTPUT_LAYOUT="yolo_cxcywh_v1", _PLANT_LOGIT_COLS=[0, 2])
    exec(setup[setup.index("SERVED_PASS_WORKERS = "):setup.index("IMG_EXTS = ")], env)
    env.update(_s6_pass=lambda *a, **kw: nullcontext(), _s6_memory=lambda *a: None)
    exec(src[src.index("SERVED_GATE_CROP = {"):src.index("# End served mirror")], env)
    env["SERVED_GATE_DETECTOR"]["img_size"] = 64
    for node in ast.parse(src).body:
        if getattr(node, "name", "") in {
            "_predict_onnx", "_ort_forward", "_ort_logits", "_collect_logits",
            "_collect_embeddings", "_maxlogit_distribution", "_realworld_eval_inputs", "_s6_loader",
        }:
            exec(compile(ast.Module([node], []), "<§6>", "exec"), env)
    return env


def _session(nodes, shape, outputs, **inits):
    def info(name, dims):
        return helper.make_tensor_value_info(name, TensorProto.FLOAT, dims)

    graph = helper.make_graph(nodes, "tiny", [info("x", shape)],
                              [info(k, v) for k, v in outputs.items()],
                              [numpy_helper.from_array(np.asarray(v), k) for k, v in inits.items()])
    model = helper.make_model(graph, opset_imports=[helper.make_opsetid("", 17)], ir_version=9)
    options = ort.SessionOptions()
    options.intra_op_num_threads = options.inter_op_num_threads = 1
    return ort.InferenceSession(model.SerializeToString(), options, providers=["CPUExecutionProvider"])


@pytest.fixture(scope="module")
def detector():
    # Dark frames have no detections. Other frames yield a crop + whole-frame vote.
    node = helper.make_node
    return _session([
        node("ReduceMean", ["x"], ["mean"], axes=[1, 2, 3], keepdims=0),
        node("Reshape", ["mean", "dims"], ["score"]),
        node("Concat", ["box", "score"], ["out"], axis=1),
    ], [1, 3, 64, 64], {"out": [1, 5, 1]}, dims=[1, 1, 1],
        box=np.array([32, 32, 38, 40], dtype="f").reshape(1, 4, 1))


@pytest.fixture(scope="module", params=[False, True], ids=["legacy", "embedding"])
def classifier(request):
    node = helper.make_node
    # Per-tensor activation range makes the outputs sensitive to rebatching.
    return _session([
        node("DynamicQuantizeLinear", ["x"], ["q", "scale", "zp"]),
        node("DequantizeLinear", ["q", "scale", "zp"], ["deq"]),
        node("Flatten", ["deq"], ["emb"]),
        node("Gather", ["emb", "idx"], ["logits"], axis=1),
    ], ["N", 3, 8, 8], {"logits": ["N", 3], **({"emb": ["N", 192]} if request.param else {})},
        idx=[0, 69, 135])


class _Tensor:
    def __init__(self, value):
        self.value = value

    def numpy(self):
        return self.value

    def tolist(self):
        return self.value.tolist()

    def __getitem__(self, key):
        return self.value[key]


def _tx(im):
    return _Tensor(np.asarray(im.resize((8, 8)), dtype=np.float32).transpose(2, 0, 1) / 255)


def _same(a, b):
    if a is None:
        assert b is None
    else:
        a, b = np.asarray(a), np.asarray(b)
        assert a.dtype == b.dtype and a.shape == b.shape and a.tobytes() == b.tobytes()


def test_default_and_auto(ns, monkeypatch, cells):
    assert ns["SERVED_PASS_WORKERS"] == 1
    count = ns["_served_worker_count"]
    monkeypatch.setattr(os, "cpu_count", lambda: 32)
    for cap, expected in [("16", 4), ("8", 2), ("1", 1)]:
        monkeypatch.setenv("OMP_NUM_THREADS", cap)
        assert count(0) == expected
        assert count(1) == 1 and count(3) == 3
    monkeypatch.delenv("OMP_NUM_THREADS")
    ns["MACHINE"]["cpu"] = 12
    assert count(0) == 3
    ns["MACHINE"]["cpu"] = 6
    assert count(0) == 1
    monkeypatch.setattr(os, "cpu_count", lambda: 2)
    assert count(0) == 1
    with pytest.raises(ValueError):
        count(-1)
    src = cells[1]
    calls = []
    ns.update(val_realworld_dl=object(), fp32_onnx="fp", int8_onnx="q",
              _predict_onnx=lambda path, dl: (calls.append((path, dl)), []))
    exec(src[src.index("_served_workers = "):src.index("f1_fp32 = ")], ns)
    assert not ns["_s6_fast"] and ns["_served_workers"] == 1
    assert calls == [(path, ns["val_realworld_dl"]) for path in ("fp", "q")]
    assert ns["_realworld_eval_inputs"]("model", "dl", None) == ("model", "dl")


@pytest.mark.parametrize("tta", ["none", "hflip"])
def test_served_order_bits_and_bounded_work(ns, detector, classifier, tmp_path, tta):
    ns["TTA_MODE"] = tta
    rng = np.random.default_rng(42)
    samples = []
    for i in range(13):
        path = tmp_path / f"{i}.jpg"
        Image.fromarray(rng.integers(0, 1 + 20 * i, (96, 96, 3), dtype="uint8")).save(path)
        samples.append((path, i))
    score = ns["_served_pass"]
    args = detector, classifier, _tx, 1.35
    detect = ns["_served_detect"]
    threads = set()

    def tracked(*a):
        threads.add(threading.get_ident())
        return detect(*a)

    ns["_served_detect"] = tracked
    reference = list(score(samples, *args))
    assert threads == {threading.get_ident()}
    assert {r["n"] for r in reference} == {1, 2}
    assert [r["y"] for r in reference] == list(range(len(samples)))
    for workers in (1, 2, 4):
        threads.clear()
        source = iter(samples)
        stream = score(source, *args, workers=workers, prefetch=4)
        for i, (a, b) in enumerate(zip(reference, stream, strict=True)):
            if not i:
                # The oldest result and at most four prefetched inputs.
                assert source.__length_hint__() >= len(samples) - 5
            assert a.keys() == b.keys()
            for field in a:
                _same(a[field], b[field])
        assert (threading.get_ident() in threads) == (workers == 1)
    with pytest.raises(FileNotFoundError):
        list(score([samples[0], (tmp_path / "missing", 99)], *args, workers=2))


@pytest.mark.parametrize("flip", [True, False])
def test_replay_and_calibration_bits(ns, classifier, flip):
    ns.update(_ort_session=lambda path: classifier, USE_TTA_HFLIP=flip,
              torch=SimpleNamespace(from_numpy=np.asarray, nn=SimpleNamespace(Identity=lambda: "identity")))
    rng = np.random.default_rng(213)
    dl = [(_Tensor(rng.normal(size=(n, 3, 8, 8)).astype("f")), _Tensor(np.arange(n) % 3))
          for n in (5, 5, 2)]
    old = ns["_predict_onnx"]("graph", dl)
    batches = []
    new = ns["_predict_onnx"]("graph", dl, batch_sink=batches)
    for a, b in zip(old, new, strict=True):
        _same(a, b)
    for kw in ({"only_class": 1}, {"exclude_class": 1}):
        f = ns["_maxlogit_distribution"]
        _same(f(classifier, dl, **kw), f(None, None, batches=batches, **kw))

    logits, labels = ns["_collect_logits"](classifier, dl)
    emb, y = ns["_collect_embeddings"](classifier, dl)
    z_fast, labels_fast, emb_fast = ns["_collect_logits"](classifier, dl, with_embeddings=True)
    _same(logits, z_fast)
    _same(labels, labels_fast)
    _same(emb, emb_fast)
    if emb is not None:
        _same(y, labels_fast)
    model, replay = ns["_realworld_eval_inputs"](None, None, batches)
    assert model == "identity"
    z, y = zip(*replay, strict=True)
    assert [len(a) for a in z] == [5, 5, 2]
    _same(logits, np.concatenate(z))
    _same(labels, np.concatenate(y))


def test_short_lived_loader_preserves_dataset_and_batch_sampler(ns):
    original = SimpleNamespace(dataset=object(), batch_sampler=object(), collate_fn=object(), num_workers=6)
    ns.update(DataLoader=lambda ds, **kw: SimpleNamespace(dataset=ds, **kw),
              _loader_kwargs=lambda n, **kw: dict(num_workers=n, **kw))
    dl = ns["_s6_loader"](original)
    for attr in ("dataset", "batch_sampler", "collate_fn"):
        assert getattr(dl, attr) is getattr(original, attr)
    assert dl.num_workers == 2 and dl.prefetch_factor == 1
    assert not dl.persistent_workers and not dl.pin_memory
    original.num_workers = 1
    assert ns["_s6_loader"](original).num_workers == 1


@pytest.mark.parametrize("ship_int8", [True, False])
def test_cache_follows_ship_decision_and_resets_on_rerun(cells, ns, ship_int8):
    src = cells[1]
    choose = src[src.index("_rw_batches = None"):src.index("_accepted = _accept_cuda")]

    def predict(path, dl, *, batch_sink):
        assert dl == "short-lived"
        batch_sink.append(path)
        return [], []

    ns.update(SERVED_PASS_WORKERS=2, val_realworld_dl="original", fp32_onnx="fp", int8_onnx="q",
              int8_shipped=ship_int8, _p_sess=object(), _predict_onnx=predict, _s6_loader=lambda dl: "short-lived")
    exec(src[src.index("_served_workers = "):src.index("f1_fp32 = ")], ns)
    exec(choose, ns)
    assert ns["_rw_batches"] == ["q" if ship_int8 else "fp"]
    assert "_fp_batches" not in ns and "_int_batches" not in ns
    ns["_s6_fast"] = False
    exec(choose, ns)
    assert ns["_rw_batches"] is None


def test_verifier_detects_even_signed_zero(cells):
    import runpy

    tool = ROOT / ".claude/skills/houseplant-disease-ml/scripts/s6speed_verify.py"
    verify = runpy.run_path(str(tool))
    env = verify["environment"](cells[1], {}, new=True)
    assert env["SERVED_GATE_PLANT_CAP"] == 800
    with pytest.raises(AssertionError, match="bit mismatch"):
        verify["check"](np.float32(0.), np.float32(-0.), "logits")
    env.update(_det_sess=None, eval_sess=None, _srv_tx=None, T_val=1.)
    old = dict(env, _served_pass=lambda *a: iter([{"vote": np.array([0.])}]))
    env["_served_pass"] = lambda *a, **kw: iter([{"vote": np.array([-0.])}])
    with pytest.raises(AssertionError, match=r"row=0 bit mismatch .*vote"):
        verify["served_check"](old, env, [[("img", 0)]], [2], stats=False)
