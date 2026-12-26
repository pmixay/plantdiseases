"""§6 evaluates the Aqua TFLite at its own input size, not the teacher's."""

import subprocess
import sys
import types
from pathlib import Path
from types import SimpleNamespace

import numpy as np
import pytest

ROOT = Path(__file__).resolve().parents[2]
NBTOOL = ROOT / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"


@pytest.fixture(scope="module")
def block():
    src = subprocess.check_output(
        [sys.executable, NBTOOL, "section", "6"], cwd=ROOT, text=True)
    return src[src.index("aqua_metrics = None"):src.index("# NAP head veto (2.7.2)")]


class _Tx:
    """Records a torchvision transform pipeline as plain tuples."""
    Compose = staticmethod(lambda steps: ("Compose", tuple(steps)))
    Resize = staticmethod(lambda size: ("Resize", size))
    CenterCrop = staticmethod(lambda size: ("CenterCrop", size))
    ToTensor = staticmethod(lambda: ("ToTensor",))
    Normalize = staticmethod(lambda mean, std: ("Normalize", tuple(mean), tuple(std)))


def _run(block, tmp_path, monkeypatch, img, shape):
    aqua = tmp_path / "models" / "aqua"
    aqua.mkdir(parents=True)
    (aqua / "aqua_classifier.tflite").write_bytes(b"graph")
    monkeypatch.chdir(tmp_path)

    class Interpreter:
        def __init__(self, model_path):
            assert model_path == "models/aqua/aqua_classifier.tflite"

        def allocate_tensors(self):
            pass

        def get_input_details(self):
            return [{"index": 0, "shape": np.array(shape), "dtype": np.float32}]

        def get_output_details(self):
            return [{"index": 1}]

    module = types.ModuleType("ai_edge_litert.interpreter")
    module.Interpreter = Interpreter
    monkeypatch.setitem(sys.modules, "ai_edge_litert", types.ModuleType("ai_edge_litert"))
    monkeypatch.setitem(sys.modules, "ai_edge_litert.interpreter", module)

    seen = {}

    def evaluate(model, dl, class_names, device, name):
        seen[name] = dl
        return {"disease_macro_f1": 0.8}

    def loader(name):
        return SimpleNamespace(dataset=SimpleNamespace(name=name, transform=("teacher", img)),
                               batch_size=128)

    loaders = {k: loader(k) for k in ("indomain", "realworld", "studio")}
    ns = dict(
        _release_host_memory=lambda: 0, _s6_end=lambda step: None,
        sys=sys, Path=Path, np=np, log_run=lambda _: None, torch=None, T=_Tx, evaluate=evaluate, IMG=img,
        DataLoader=lambda ds, batch_size, shuffle, **kw: SimpleNamespace(
            dataset=ds, batch_size=batch_size, shuffle=shuffle, kw=kw),
        _loader_kwargs=lambda workers: {"num_workers": workers}, EVAL_WORKERS=3,
        EVAL_RESIZE_RATIO=1.05, IMAGENET_NORM_MEAN=[0.485, 0.456, 0.406],
        IMAGENET_NORM_STD=[0.229, 0.224, 0.225], CLASS_NAMES=["a", "b"],
        FAMILY_CONFIG={"distill": True},
        final_metrics={k: {"disease_macro_f1": 0.9} for k in loaders},
        val_indomain_dl=loaders["indomain"], val_realworld_dl=loaders["realworld"],
        val_studio_dl=loaders["studio"])
    exec(block, ns)
    return ns, seen, loaders


def test_a_larger_teacher_gets_student_sized_loaders(block, tmp_path, monkeypatch):
    ns, seen, loaders = _run(block, tmp_path, monkeypatch, img=336, shape=[1, 224, 224, 3])
    view = ("Compose", (("Resize", 235), ("CenterCrop", 224), ("ToTensor",),
                        ("Normalize", (0.485, 0.456, 0.406), (0.229, 0.224, 0.225))))
    for split in loaders:
        dl = seen[f"aqua val_{split}"]
        assert dl is not loaders[split] and dl.dataset is not loaders[split].dataset
        assert dl.dataset.name == split and dl.dataset.transform == view
        assert dl.batch_size == 128 and dl.shuffle is False and dl.kw == {"num_workers": 3}
        assert loaders[split].dataset.transform == ("teacher", 336)  # the teacher's are untouched
    assert ns["aqua_metrics"]["drift_vs_gamma_disease_macro_f1"] == {
        "indomain": 0.1, "realworld": 0.1, "studio": 0.1}


def test_a_same_size_teacher_shares_its_loaders(block, tmp_path, monkeypatch):
    _, seen, loaders = _run(block, tmp_path, monkeypatch, img=224, shape=[1, 224, 224, 3])
    assert all(seen[f"aqua val_{k}"] is loaders[k] for k in loaders)


@pytest.mark.parametrize("shape", [[1, 224, 200, 3], [2, 224, 224, 3], [1, 3, 224, 224]])
def test_an_unexpected_input_shape_aborts_a_combined_run(block, tmp_path, monkeypatch, shape):
    with pytest.raises(RuntimeError, match="combined run aborted") as err:
        _run(block, tmp_path, monkeypatch, img=336, shape=shape)
    assert "1 x S x S x 3" in str(err.value.__cause__)


def test_exact_adapter_keeps_single_nhwc_inputs(block, tmp_path, monkeypatch):
    ns, _, _ = _run(block, tmp_path, monkeypatch, img=336, shape=[1, 224, 224, 3])
    x = np.arange(2 * 3 * 224**2, dtype=np.float32).reshape(2, 3, 224, 224)
    batch = SimpleNamespace(detach=lambda: SimpleNamespace(cpu=lambda: SimpleNamespace(numpy=lambda: x)))
    rows = []

    def set_tensor(index, a):
        assert index == 0 and a.flags.c_contiguous
        rows.append(a.copy())

    ns.update(torch=SimpleNamespace(from_numpy=np.asarray),
              _aqi=SimpleNamespace(set_tensor=set_tensor, invoke=lambda: None,
                                   get_tensor=lambda i: [[i, len(rows)]]))
    np.testing.assert_array_equal(ns["_aq"](batch), [[1, 1], [1, 2]])
    for i, row in enumerate(rows):
        np.testing.assert_array_equal(row, x[i:i+1].transpose(0, 2, 3, 1))
