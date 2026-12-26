"""Execute §6 lifetime boundaries with ordered tensor and native session stubs."""
import ctypes
import gc
import weakref
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace as NS
from unittest.mock import Mock

import numpy as np
import pytest

from tests.test_notebook_snapshot import _block
from tests.test_notebook_snapshot import cells as cells


class Loader:
    def __init__(self, dataset, batch_sampler=None, collate_fn=list, **kwargs):
        self.dataset = dataset
        self.batch_sampler = batch_sampler or NS(batch_size=128)
        self.batch_size = None if batch_sampler else 128
        self.collate_fn = collate_fn
        self.num_workers, self.prefetch_factor, self.pin_memory = 4, 2, True
        self.__dict__.update(kwargs)
        self._iterator = None

    def __iter__(self):
        if self.batch_size:
            self._iterator = NS(_shutdown_workers=Mock())
        for batch in self.dataset:
            yield NS(numpy=lambda x=batch: x), np.arange(len(batch)).view(Labels)


class Labels(np.ndarray):
    def numpy(self):
        return np.asarray(self)


@pytest.fixture
def kernel(cells, monkeypatch):
    src = cells[14]
    events, rows, calls, refs = [], [], [], []

    class Session:
        def __init__(self, path, sess_options, providers):
            assert all(ref() is None for ref in refs)
            assert vars(sess_options) == {"graph_optimization_level": 99}
            assert providers == ["CPUExecutionProvider"]
            refs.append(weakref.ref(self))
            weakref.finalize(self, events.append, "drop " + path)
            events.append("open " + path)

        def get_inputs(self):
            return [NS(name="x")]

        def get_outputs(self):
            return ["logits", "embedding"]

        def run(self, names, feed):
            x = feed["x"]
            calls.append(x.tobytes())
            return x, x

    def trim(pad):
        assert pad == 0
        events.append("trim")

    def read(path):
        return {"/proc/meminfo": "MemAvailable: 777 kB\nShmem: 123 kB",
                "/proc/self/status": "VmRSS: 456 kB"}.get(str(path), "")

    env = dict(np=np, Path=Path, _read_text=read, machine_shm_gb=lambda: 2., machine_ram_gb=lambda available: 1.,
               log_run=rows.append, rows=rows, calls=calls, events=events, refs=refs,
               DataLoader=Loader, _loader_kwargs=lambda n, **kw: dict(num_workers=n, **kw),
               ort=NS(InferenceSession=Session, SessionOptions=NS, GraphOptimizationLevel=NS(ORT_ENABLE_ALL=99)),
               TRAIN_MODE="frontier", IMG=336, EMBED_DIM=768, USE_TTA_HFLIP=True,
               torch=NS(cuda=NS(is_available=lambda: False)), FAMILY_CONFIG={}, CLASS_NAMES=["a", "b"])
    exec(_block(src, "from contextlib import contextmanager", "disease_idx ="), env)
    exec(_block(src, "def _s6_loader(", "def _paired_bootstrap_f1("), env)
    exec(_block(src, "def _collect_embeddings(", "def _cuda_passes("), env)
    monkeypatch.setattr(ctypes, "CDLL", lambda lib: NS(malloc_trim=trim))
    monkeypatch.setattr(gc, "collect", lambda *a: events.append("gc"))
    return env


def test_pre_export_shutdown_and_rerun(cells, kernel):
    src = cells[14]
    cleanup = _block(src, "def _s6_retire_training(", "def _s6_loader(")
    assert src.index(cleanup) < src.index("_export_teacher(model,")
    teacher = object()
    loaders = [Loader([]) for _ in range(3)]
    stops = [Mock() for _ in loaders]
    for loader, stop in zip(loaders, stops, strict=True):
        loader._iterator = NS(_shutdown_workers=stop)
    kernel.update(model=teacher, train_ds=[], train_ds_probe=[], _train_loader_ds=[],
                  kd_loader=loaders[0], val_indomain_dl=loaders[1], val_studio_dl=loaders[2],
                  student=object(), best_student_state={}, _val_batches=[object()])
    exec(cleanup, kernel)
    exec(cleanup, kernel)
    assert kernel["model"] is teacher and kernel["val_indomain_dl"] is loaders[1]
    assert all(loader._iterator is None for loader in loaders)
    for stop in stops:
        stop.assert_called_once_with()
    assert [r["pools"] for r in kernel["rows"] if r["edge"] == "end"] == [3, 0]
    assert not {"train_ds", "train_ds_probe", "_train_loader_ds", "kd_loader", "student",
                "best_student_state", "_val_batches"}.intersection(kernel)


def test_drift_then_embeddings_keep_batches_and_release_between_passes(cells, kernel, capsys):
    src = cells[14]
    batches = [np.arange(n * 2, dtype=np.float32).reshape(n, 2) for n in (128, 3)]
    kernel.update(nullcontext=nullcontext, S6_OVERLAP_CUDA_EVAL=False, _precomputed=None,
                  _served_worker_count=lambda n: 3, SERVED_PASS_WORKERS=0, SERVE_VOTE={},
                  fp32_onnx="fp", int8_onnx="q", val_realworld_dl=Loader(batches),
                  cal_dl=Loader(batches), temp_cal_dl=Loader(batches[::-1]),
                  _cuda_outputs={}, _bulk_precision="int8")
    exec(_block(src, "_served_workers = ", "_s6_memory('precision', 'start')"), kernel)
    assert [len(y) for z, y in kernel["_int_batches"]] == [128, 3]
    assert kernel["events"] == ["open fp", "drop fp", "gc", "trim", "open q", "drop q", "gc", "trim"]
    kernel["eval_sess"] = kernel["_served_cls"] = kernel["_ort_session"]("q")
    exec(_block(src, "EMBEDDING_OOD, ood_bank_ship =", "if (_emb_bank is not None"), kernel)
    assert kernel["events"][8:] == ["open q", "drop q", "gc", "trim"] * 2
    assert all(ref() is None for ref in kernel["refs"])
    assert kernel["calls"] == [x.tobytes() for b in batches * 3 + batches[::-1] for x in (b, b[:, ::-1])]
    rows = [r for r in kernel["rows"] if r["phase"] == "s6_memory"]
    assert [(r["step"], r["edge"]) for r in rows] == [
        (step, edge) for step in ("drift_fp32", "drift_int8", "embedding_bank", "embedding_threshold")
        for edge in ("start", "end")]
    for r in rows:
        assert (r["mem_available_kib"], r["kernel_rss_kib"], r["shmem_kib"]) == (777, 456, 123)
        assert isinstance(r["children"], int)
        if r["edge"] == "start":
            assert r["rows"] == 128 and r["estimate_gib"] > 8.31 and "128 rows" in r["warning"]
    assert rows[0]["estimate_gib"] > rows[2]["estimate_gib"]
    assert "frontier/336/int8" in capsys.readouterr().out


def test_bulk_failure_releases_aliases_and_pool(kernel):
    dl = Loader([])
    stop = Mock()
    dl._iterator = NS(_shutdown_workers=stop)
    session = kernel["_ort_session"]("q")
    kernel.update(machine_ram_gb=lambda available: 50., eval_adapter=NS(sess=session))
    with pytest.raises(RuntimeError, match="failed"):
        with kernel["_s6_pass"]("final_studio", dl, session, precision="int8"):
            raise RuntimeError("failed")
    assert kernel["events"] == ["open q", "drop q", "gc", "trim"]
    assert kernel["rows"][-1]["edge"] == "end" and "warning" not in kernel["rows"][0]
    stop.assert_called_once_with()
    assert dl._iterator is None


def test_final_metrics_keep_split_order_and_replay_only_realworld(cells, kernel):
    src = cells[14]
    seen = []
    realworld = [np.full((n, 2), 5, np.float32) for n in (128, 3)]

    def evaluate(model, dl, names, device, tag, logit_sink=None):
        seen.append(tag)
        if logit_sink is not None:
            for z, y in dl:
                logit_sink.append(model(z))
            return {}
        for x, y in dl:
            kernel["_ort_logits"](model.sess, x.numpy())
        return {}

    def split(n):
        return Loader([np.full((k, 2), n, np.float32) for k in (128, 3)])

    kernel["torch"].nn = NS(Identity=lambda: lambda x: x)
    kernel["torch"].from_numpy = np.asarray
    kernel.update(eval_sess=kernel["_ort_session"]("q"), _bulk_precision="int8",
                  evaluate=evaluate, _cuda_outputs={}, val_indomain_dl=split(1), val_realworld_dl=split(2),
                  val_studio_dl=split(3), holdout_dl=split(4), _rw_batches=[(z, np.zeros(len(z))) for z in realworld])
    exec(_block(src, "class _OnnxModelAdapter:", "# These blocks are CLASSIFIER-ONLY"), kernel)
    assert seen == ["final val_indomain", "final val_realworld", "final val_studio", "final holdout"]
    assert kernel["events"] == (["open q", "drop q", "gc", "trim", "gc", "trim"]
                                + ["open q", "drop q", "gc", "trim"] * 2)
    assert kernel["calls"] == [x.tobytes() for i in (1, 3, 4) for x in split(i).dataset for _ in range(2)]
    assert [z.tobytes() for z in kernel["_rw_logits"]] == [z.tobytes() for z in realworld]
    assert [r["step"] for r in kernel["rows"] if "estimate_gib" in r] == [
        "final_indomain", "final_studio", "final_holdout"]
    assert all(kernel[k]._iterator is None for k in ("val_indomain_dl", "val_studio_dl", "holdout_dl"))
