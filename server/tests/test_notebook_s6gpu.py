"""Execute §6 dispatch and its isolated worker with stub providers and synthetic images."""
import json
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock

import numpy as np
import pytest
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture(scope="module")
def cells(tmp_path_factory):
    out = tmp_path_factory.mktemp("gpu")
    tool = ROOT / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
    subprocess.run([sys.executable, tool, "dump", out], cwd=ROOT, check=True)
    return (out / "cell02_s1.py").read_text(), (out / "cell14_s6.py").read_text()


class _Session:
    def __init__(self):
        self.batches = []
        self.info = {"provider": "CUDAExecutionProvider"}
        self.close = Mock()

    def get_inputs(self):
        return [SimpleNamespace(name="x")]

    def get_outputs(self):
        return ["logits", "embedding"]

    def run(self, names, feed):
        x = feed["x"]
        self.batches.append(x.copy())
        z = x.mean(axis=(2, 3))
        return [z, z[:, :2]]


class _Dataset:
    samples = [(i, i % 3) for i in range(50)]

    def __len__(self):
        return len(self.samples)

    def __getitem__(self, i):
        return np.full((3, 8, 8), i, np.float32)


@pytest.fixture
def ns(cells):
    setup, src = cells
    env = dict(np=np, PILImage=Image, TTA_MODE="hflip", USE_TTA_HFLIP=True, Path=Path,
               IMG=8, EVAL_RESIZE_RATIO=1.05, NORM_MEAN=(0.,) * 3, NORM_STD=(1.,) * 3,
               TRAIN_MODE="frontier", BACKBONE_LOADER="torch_hub", int8_shipped=False,
               SERVE_VOTE={"rule": "area_weighted_mean", "frame_weight": 1.},
               eval_sess_path="selected", fp32_onnx="selected", torch=Mock(),
               _s6_pass=lambda *a, **kw: nullcontext(),
               _served_workers=3, DETECTOR_OUTPUT_LAYOUT="yolo_cxcywh_v1",
               _ort_session=Mock(return_value="det"), subprocess=subprocess, json=json,
               ort=SimpleNamespace(__version__="1.32.0"), CLASS_NAMES=["a", "b", "c"], EMBED_DIM=2)
    exec(setup[setup.index("SERVED_PASS_WORKERS = "):setup.index("IMG_EXTS = ")], env)
    exec(src[src.index("def _ort_forward("):src.index("disease_idx = ")], env)
    exec(src[src.index("SERVED_GATE_CROP = {"):src.index("def _cuda_passes(")], env)
    env.update(temp_cal_dl=SimpleNamespace(dataset=_Dataset(), batch_size=32,
               collate_fn=lambda rows: (SimpleNamespace(numpy=lambda: np.stack(rows)), None)),
               _served_load=lambda i: Image.new("RGB", (96, 96), (i, 80, 90)),
               _served_detect=Mock(return_value=([dict(x=20, y=10, width=48, height=48, confidence=.9)], .9)))
    return env


def test_default_and_precision_barriers(ns, cells):
    setup, src = cells
    cpu = _Session()
    ns["_S6CudaSession"] = Mock()
    assert ns["S6_EVAL_PROVIDER"] == "cpu"
    assert ns["_s6_select"](cpu)[0] is cpu
    with pytest.raises(ValueError, match="S6_EVAL_PROVIDER"):
        knobs = setup[setup.index("S6_EVAL_PROVIDER = "):setup.index("def _served_worker_count")]
        exec(knobs.replace("'cpu'", "'bad'", 1), {})
    ns["S6_EVAL_PROVIDER"] = "cuda_fp32"
    for key, value in (("int8_shipped", True), ("eval_sess_path", "other"), ("TRAIN_MODE", "unknown"),
                       ("BACKBONE_LOADER", "timm"), ("SERVE_VOTE", None)):
        old, ns[key] = ns[key], value
        chosen, evidence = ns["_s6_select"](cpu)
        assert chosen is cpu and evidence["effective"] == "cpu" and evidence["reason"]
        ns[key] = old
    ns["_S6CudaSession"].assert_not_called()
    assert src.index("_ship_fp32 = ") < src.index("eval_sess, _s6_evidence = ") < src.index("_gate_cache = None")
    assert "_s6_evidence" in src[src.index("model_card = {"):src.index("model_card['ood_benchmark']")]
    ns["_served_worker_count"] = lambda _: 1
    exec(src[src.index("_served_workers = "):src.index("_trial = {}")], ns)
    assert ns["_s6_fast"] and ns["_served_workers"] == 1


@pytest.mark.parametrize("failure", [None, "no_ep", "logits", "embeddings", "nan", "class", "probs", "no_crop"])
def test_both_passes_before_admission(ns, failure):
    cpu, gpu = _Session(), _Session()
    ns.update(S6_EVAL_PROVIDER="cuda_fp32", _S6CudaSession=Mock(return_value=gpu))
    if failure == "no_ep":
        ns["_S6CudaSession"].side_effect = RuntimeError("unavailable")
    if failure == "no_crop":
        ns["_served_detect"].return_value = ([], .1)
    forward = gpu.run

    def perturb(names, feed):
        logits, emb = forward(names, feed)
        if failure is None:
            emb += .0001
        if len(logits) == 32 and failure == "class":  # break a tie well inside absolute limits
            logits[:, 1] += .00001
        if len(logits) < 32:
            if failure == "logits":
                logits += .01
            if failure == "embeddings":
                emb += .01
            if failure == "nan":
                emb[0, 0] = np.nan
            if failure == "probs":
                logits[:, 2] += .0009
        return logits, emb

    gpu.run = perturb
    chosen, evidence = ns["_s6_select"](cpu)
    json.dumps(evidence, allow_nan=False)
    ns["_S6CudaSession"].assert_called_once_with(cpu, "selected")
    if failure:
        assert chosen is cpu and evidence["effective"] == "cpu" and evidence["reason"]
        if failure != "no_ep":
            gpu.close.assert_called_once()
        if failure == "class":
            assert evidence["bulk"]["argmax"]["agreement"] < 1
        if failure == "probs":
            assert evidence["served"]["max_abs_diff"]["probabilities"] > 1e-4
        return
    assert chosen is gpu and evidence["effective"] == "cuda_fp32"
    assert evidence["served"]["crops"] == 16
    assert evidence["served"]["vote_argmax"]["matches"] == 16
    assert evidence["served"]["argmax"]["rows"] == 32
    assert evidence["bulk"]["argmax"]["matches"] == 32
    assert 0 < evidence["bulk"]["max_abs_diff"]["embeddings"] < 1e-3
    assert set(evidence["served"]["max_abs_diff"]) == {"logits", "embeddings", "probabilities", "vote"}
    assert [len(x) for x in gpu.batches] == [32, 32] + [4] * 16
    for a, b in zip(cpu.batches, gpu.batches, strict=True):
        np.testing.assert_array_equal(a, b)
    ns["_ort_session"].assert_called_once_with(Path("models/detector.onnx"))
    assert ns["_s6_select"](cpu)[1] == evidence
    gpu.close.assert_not_called()


def test_voted_winner_must_match_even_when_member_winners_do(ns):
    cpu, gpu = _Session(), _Session()
    ns.update(S6_EVAL_PROVIDER="cuda_fp32", _S6CudaSession=Mock(return_value=gpu),
              _vote_weights=lambda *_: np.ones(2))

    def classify(sess, members, tx):
        z = np.array([[1., 0.], [0., 1.]], np.float32)
        if sess is gpu:
            z[1, 1] += .0001
        return z, np.ones((2, 2))

    ns["_served_classify"] = classify
    chosen, evidence = ns["_s6_select"](cpu)
    stats = evidence["served"]
    assert stats["argmax"]["agreement"] == 1 and stats["vote_argmax"]["agreement"] == 0
    assert stats["max_abs_diff"]["vote"] < 1e-4
    assert chosen is cpu and "served parity" in evidence["reason"]


# Run the actual isolated child loop over pipes without importing ORT or torch.
_STUB = """
from types import SimpleNamespace as Obj
class Fake:
    def __init__(self, path, sess_options, providers):
        assert path == 'selected' and providers[0][1]['use_tf32'] == '0'
    def disable_fallback(self): self.disabled = True
    def get_providers(self): return ['CUDAExecutionProvider']
    def get_provider_options(self): return {'CUDAExecutionProvider': {'use_tf32': '0'}}
    def get_inputs(self): return [Obj(name='x', type='tensor(float)')]
    def get_outputs(self): return [Obj(name=n, type='tensor(float)') for n in ('logits','embedding')]
    def run(self, names, feed):
        assert self.disabled
        x = feed['x']
        return [x, x[:, :2]]
runtime = Obj(__version__='1.32.0', get_available_providers=lambda: ['CUDAExecutionProvider'],
              preload_dlls=lambda: None, GraphOptimizationLevel=Obj(ORT_ENABLE_ALL=1),
              SessionOptions=Obj, InferenceSession=Fake)
md = Obj(version=lambda _: runtime.__version__, distributions=lambda: [])
"""


@pytest.mark.parametrize("mode", ["ok", "silent_cpu", "tf32", "mixed", "version", "died"])
def test_worker_transport_and_effective_provider(ns, mode):
    stub = _STUB
    if mode == "silent_cpu":
        stub = stub.replace("return ['CUDAExecutionProvider']", "return ['CPUExecutionProvider']")
    if mode == "tf32":
        stub = stub.replace("'use_tf32': '0'", "'use_tf32': '1'")
    if mode == "mixed":
        stub = stub.replace("distributions=lambda: []", "distributions=lambda: [Obj(metadata={'Name':'onnxruntime'})]")
    if mode == "version":
        ns["ort"].__version__ = "1.31.1"
    script = ns["_S6_WORKER"].replace("import onnxruntime as runtime", "pass")
    ns.update(S6_GPU_PYTHON=sys.executable, _S6_WORKER=script.replace("def serve(", stub + "\ndef serve("))
    if mode not in ("ok", "died"):
        with pytest.raises(RuntimeError, match="CUDA EP|TF32|Conflicting|versions differ"):
            ns["_S6CudaSession"](_Session(), "selected")
        return
    worker = ns["_S6CudaSession"](_Session(), "selected")
    try:
        def score(i):
            x = np.full((i, 3), i, np.float32)
            z, e = worker.run(None, {"x": x})
            np.testing.assert_array_equal(z, x)
            np.testing.assert_array_equal(e, x[:, :2])

        with ThreadPoolExecutor(max_workers=3) as pool:
            list(pool.map(score, [1, 20000, 5, 6, 8, 2]))
        if mode == "died":
            worker.process.kill()
            worker.process.wait()
        with pytest.raises(ns["_S6WorkerError"], match="Rerun §6"):
            worker.run(None, {"x": np.full((2, 3), np.nan, np.float32)})
    finally:
        worker.close()
    assert worker.process.poll() is not None


@pytest.mark.parametrize("mode", ["combined", "gamma", "frontier"])
def test_selected_fp32_only_with_parity(ns, mode):
    cpu, gpu = _Session(), _Session()
    ns.update(TRAIN_MODE=mode, S6_EVAL_PROVIDER="cuda_fp32", _S6CudaSession=Mock(return_value=gpu))
    chosen, evidence = ns["_s6_select"](cpu)
    assert chosen is gpu and evidence["served"]["vote_argmax"]["matches"] == 16


@pytest.mark.parametrize("mode", ["default", "bounded_cpu", "cuda_detector"])
@pytest.mark.parametrize("error", ["none", "shift", "floor", "conf", "empty", "logits"])
def test_served_backend_dispatch(ns, mode, error):
    cpu, candidate, gpu = _Session(), _Session(), _Session()
    ort = Mock(side_effect=["det", "bounded", candidate])
    ns.update(S6_SERVED_BACKEND=mode, _ort_session=ort, _served_cpu_budget=lambda: 12,
              _S6CudaSession=Mock(return_value=gpu))

    def detect(det, pil):
        alt = det != "det"
        if error == "empty":
            return [], 0.
        x = 20 + int(alt and error == "shift")
        conf = .39999 if error == "floor" else .85
        if alt:
            conf += .001 if error == "conf" else .00002 if error == "floor" or mode == "cuda_detector" else 0
        return [dict(x=x, y=10, width=48, height=48, confidence=conf)], conf

    ns["_served_detect"] = detect
    if error == "logits":
        base = candidate.run
        candidate.run = lambda *a: [o + .00001 for o in base(*a)]
    evidence = dict(effective="cpu")
    det, cls = ns["_s6_served_sessions"](cpu, evidence)
    stats = evidence["served_backend"]
    json.dumps(evidence, allow_nan=False)
    if mode == "default":
        assert det == "det" and cls is cpu and len(cpu.batches) == 0
        assert ort.call_count == 1
        ns["_S6CudaSession"].assert_not_called()
    elif error == "none" or (mode == "cuda_detector" and error == "logits"):
        assert stats["effective"] == mode and stats["crops"] == 16
        if mode == "bounded_cpu":
            assert det == "bounded" and cls is candidate
            assert [c.kwargs for c in ort.call_args_list] == [{}, {"threads": 3}, {"threads": 8}]
            assert len(cpu.batches) == len(candidate.batches) == 16
        else:
            assert det is gpu and cls is cpu and evidence["detector_worker"] == gpu.info
            gpu.close.assert_not_called()
    else:
        assert stats["effective"] == "default" and stats["reason"]
        assert det == "det" and cls is cpu
        if mode == "cuda_detector":
            gpu.close.assert_called_once()


def test_detector_worker_pipe(ns):
    stub = _STUB.replace("('logits','embedding')", "('boxes',)").replace("return [x, x[:, :2]]", "return [x]")
    script = ns["_S6_WORKER"].replace("import onnxruntime as runtime", "pass")
    ns.update(S6_GPU_PYTHON=sys.executable, _S6_WORKER=script.replace("def serve(", stub + "\ndef serve("))
    cpu = _Session()
    cpu.get_outputs = lambda: [SimpleNamespace(shape=[1, 5, 8])]
    worker = ns["_S6CudaSession"](cpu, "selected", detector=True)
    try:
        x = np.arange(40, dtype=np.float32).reshape(1, 5, 8)
        out, = worker.run(None, {"x": x})
        np.testing.assert_array_equal(x, out)
        with pytest.raises(ns["_S6WorkerError"]):
            worker.run(None, {"x": x[:, :, :4]})
    finally:
        worker.close()
