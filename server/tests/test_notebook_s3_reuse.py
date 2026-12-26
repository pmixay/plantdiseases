"""Exercise §3's run boundary with tiny files and stand-ins for every model."""
import hashlib
import inspect
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from types import SimpleNamespace as NS
from typing import Optional

import numpy as np
import pytest
import yaml

REPO = Path(__file__).resolve().parents[2]
NBTOOL = REPO / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"


def block(src, start, end):
    return src[src.index(start):src.index(end, src.index(start))]


@pytest.fixture(scope="module")
def cells(tmp_path_factory):
    dump = tmp_path_factory.mktemp("cells")
    subprocess.run([sys.executable, NBTOOL, "dump", dump], cwd=REPO, check=True)
    return {int(p.name[4:6]): p.read_text() for p in dump.glob("*.py")}


class Tensor:
    def __init__(self, value):
        self.data = np.array(value, dtype=np.uint8)
        self.dtype, self.shape = self.data.dtype, self.data.shape

    def detach(self):
        return self

    cpu = contiguous = eval = detach

    def numpy(self):
        return self.data

    def tolist(self):
        return self.data.tolist()

    def state_dict(self):
        return {"weight": self}

    def to(self, device):
        return self


def noop(*args, **kwargs):
    return {}


@pytest.fixture
def worker(tmp_path, monkeypatch, cells):
    calls, versions = [], {}
    defaults = {"seed": 0, "weight_decay": 0.0005}
    monkeypatch.setitem(sys.modules, "ultralytics.utils", NS(DEFAULT_CFG_DICT=defaults))
    s3 = cells[8]
    # Keep both ownership checks and the actual replay / diagnostics. Substitute
    # only the expensive numerical block. Source lookup sees the complete cell.
    path = tmp_path / "section3.py"
    path.write_text(s3)
    body = s3[s3.index("yaml_path = find_detector_yaml()"):]
    body = body.replace(block(body, "    for p in backbone.parameters()", "    Path('models/dinov2_probe"),
                        """    probe_curve, _probe_true, _probe_pred = fake_probe()
    head = train_feats = train_feats_g = train_labels = train_labels_g = None
    val_feats = val_feats_g = val_labels = val_labels_g = None
""")
    guard = block(cells[14], "if S3_RECORD['origin']", "if FAMILY_CONFIG.get('distill')")
    assert "S3_REUSE_DIR = ''" in cells[2]

    def run(name, enabled=True, batch=128):
        work = tmp_path / name
        work.mkdir()
        monkeypatch.chdir(work)
        stage = Path("models")
        stage.mkdir()
        Path("yolov8n.pt").write_bytes(b"base")
        streams = NS(cpu=Tensor([0]), cuda=[Tensor([1]), Tensor([2])])
        py, numpy = random.Random(37), np.random.RandomState(27)
        torch = NS(get_rng_state=lambda: streams.cpu, set_rng_state=lambda t: setattr(streams, "cpu", t),
                   tensor=lambda data, **kw: Tensor(data), uint8="byte", version=NS(cuda="12"),
                   backends=NS(cudnn=NS(version=lambda: 8)),
                   cuda=NS(get_rng_state_all=lambda: streams.cuda, empty_cache=noop,
                           set_rng_state_all=lambda ts: setattr(streams, "cuda", ts),
                           device_count=lambda: 2, get_device_name=lambda i: "fake"))
        logs = {}
        root = Path("data_v2")
        det = root / "detector"
        classes = ["gray_mold_botrytis", "leaf_scorch_underwatering", "nutrient_deficiency"]
        mapping = dict(zip(classes, range(3), strict=True))

        def dataset(root, transform):
            folder = Path(root)
            folder.mkdir(parents=True, exist_ok=True)
            samples = []
            for i in range(2):
                p = folder / f"{i}.jpg"
                p.write_bytes(bytes([i]))
                samples.append((str(p), i))
            return NS(classes=classes, class_to_idx=mapping, root=root, transform=transform,
                      samples=samples, target_transform=None)

        def evaluate(root, size, **kwargs):
            ds = dataset(root, "resize")
            return ds, NS(dataset=ds)

        def build():
            calls.append("build")
            for split in ("train", "val"):
                for sub, ext in (("images", "jpg"), ("labels", "txt")):
                    folder = det / sub / split
                    folder.mkdir(parents=True)
                    (folder / f"plantdoc_{split}_7.{ext}").write_text("0")
            p = det / "data.yaml"
            p.write_text(yaml.safe_dump(dict(path=str(det.resolve()), train="images/train", val="images/val")))
            return p

        class Detector:
            def __init__(self, path):
                self.ckpt_path = path
                self.overrides = {"model": str(Path(path).resolve()), "task": "detect"}

            def train(self, **kw):
                calls.append("train")
                assert kw["epochs"] == 60 and kw["workers"] == 8 and "seed" not in kw
                best = Path(kw["project"]) / kw["name"] / "weights/best.pt"
                best.parent.mkdir(parents=True)
                best.write_bytes(b"checkpoint")
                self.trainer = NS(best=best, args=NS(seed=0), batch_size=batch)

            def export(self, **kw):
                calls.append("export")
                assert kw == dict(format="onnx", opset=13, dynamic=False)
                out = Path(self.ckpt_path).with_suffix(".onnx")
                out.write_bytes(b"graph")
                return out

        def load(*a, **kw):
            py.random()
            numpy.random()
            streams.cpu = Tensor([9])
            return Tensor([3])

        def probe():
            calls.append("probe")
            py.gauss(0, 1)
            numpy.standard_normal()
            streams.cpu, streams.cuda = Tensor([7]), [Tensor([8]), Tensor([9])]
            return ([dict(epoch=i + 1, val_realworld_top1=.5) for i in range(8)],
                    np.array([0, 1]), np.array([0, 0]))

        torch.hub = NS(load=load)
        ns = dict(Path=Path, Optional=Optional, os=os, sys=sys, time=time, tempfile=tempfile,
                  yaml=yaml, json=json, shutil=shutil, hashlib=hashlib, _inspect=inspect,
                  _cv2_probe=NS(__version__="4"), _kernel_md=NS(version=lambda k: versions.get(k, "1")),
                  random=py, np=NS(random=numpy, asarray=np.asarray), torch=torch, device="cuda",
                  _MODEL_STAGE=stage, ROOT=root, RUN_ID=name, SEED=7, WORKER_CEILING=10, EVAL_WORKERS=6,
                  DETECTOR_ARCH="yolov8n", DETECTOR_EXPORT_SUCCEEDED=False, YOLO=Detector,
                  VAL_PRIMARY=root / "val", TRAIN_ROOT=root / "train", TEMP_CAL=None, HOLDOUT=None,
                  _HF_RESOLVED_REVISIONS={"agyaatcoder/PlantDoc": {"resolved_commit": "abc"}},
                  S3_REUSE_DIR=tmp_path / "cache" if enabled else "", CORPUS_SNAPSHOT_MODE="read",
                  _recipe={"section2_sha256": "source"}, DATA_MANIFEST={"classification_sha256": "data"},
                  BACKBONE_LOADER="torch_hub", DINOV2_REPO_REF="pinned", NORM="norm", EVAL_RESIZE_RATIO=1.05,
                  T=NS(Compose=tuple, Resize=int, CenterCrop=int, ToTensor=noop), CLASSES=classes,
                  ImageFolder=dataset, DataLoader=lambda ds, **kw: NS(dataset=ds),
                  _loader_kwargs=noop, make_eval_loader=evaluate, _seed_worker=noop, load_timm_backbone=noop,
                  iter_images=noop, read_sidecar=noop, assert_determinism=noop, determinism_state=noop,
                  DETERMINISM_WARNINGS={}, log_run=lambda r: logs.update({r["phase"]: r}), fake_probe=probe)
        exec(block(cells[2], "def _s3_setup_sha256(", "# ── Credentials"), ns)
        exec(block(cells[6], "def _snapshot_hash(", "def _snapshot_link("), ns)
        exec(block(s3, "def sha256_file(", "def dedup_directory("), ns)
        exec(block(s3, "_s3_started =", "yaml_path = find_detector_yaml()"), ns)
        ns["build_yolo_detection_dataset_from_plantdoc"] = build
        exec(compile(body, str(path), "exec"), ns)
        exec(guard, ns)
        return NS(ns=ns, record=ns["S3_RECORD"], logs=logs, rng=ns["_s3_rng"](), guard=guard)

    return NS(run=run, calls=calls, defaults=defaults, versions=versions, path=path)


def test_same_inputs_replay_and_bind_to_consumer(worker, cells, capsys):
    fresh = worker.run("fresh", enabled=False)
    assert fresh.record["key"] is None
    assert "s3_dataset_build" in fresh.logs and not Path("../cache").exists()
    capsys.readouterr()
    producer = worker.run("producer")
    before = capsys.readouterr().out
    consumer = worker.run("consumer")
    after = capsys.readouterr().out
    assert worker.calls == ["build", "train", "export", "probe"] * 2 + ["build"]
    assert fresh.rng == producer.rng == consumer.rng
    assert producer.record["origin"] == "trained"
    assert consumer.record == {**producer.record, "origin": "reused"}
    assert consumer.record["producer_run_id"] == "producer"
    assert consumer.record["parents_sha256"] == consumer.ns["_snapshot_hash"](["plantdoc_train_7"])
    assert before.split("thin-class probe recall")[1] == after.split("thin-class probe recall")[1]
    assert consumer.logs["dinov2_probe"] == producer.logs["dinov2_probe"]
    assert consumer.logs["s3_probe"]["thin"] == producer.logs["s3_probe"]["thin"]
    for phase in ("s3_detector_train", "s3_export", "s3_probe"):
        assert consumer.logs[phase]["skipped"] and consumer.logs[phase]["seconds"] == 0
    assert not consumer.ns["DETECTOR_EXPORT_SUCCEEDED"]
    for name, digest in producer.record["files"].items():
        p = Path("models") / name
        assert hashlib.sha256(p.read_bytes()).hexdigest() == digest
        assert not p.samefile(producer.ns["_s3_entry"] / name)
    assert "'section3': S3_RECORD," in block(cells[14], "model_card = {", "\n}")
    ns = consumer.ns
    ns["DATA_MANIFEST"]["corpus_snapshot"] = {"mode": "read"}
    ns.update(_quant_details={}, _s6_evidence={}, _overlaps={}, RUN_STARTED_AT="", MODEL_VERSION="test",
              TRAIN_MODE="gamma", _EXPORT_FAMILY="gamma", PACKAGE_RESOLUTION_POLICY="",
              _recipe_environment_sha256="", _runtime_environment={}, _KAGGLE_RESOLVED_REVISIONS={},
              TRAIN_AUGMENTATION_PROFILE="", TRAINING_EXECUTION={}, TRAINING_OBJECTIVE={},
              DETERMINISM_AT_TRAINING={})
    exec(block(cells[14], "_run_manifest_payload = {", "_bound = {"), ns)
    manifest = json.loads(Path("models/run_manifest.json").read_text())
    assert manifest["run_id"] == "consumer" and manifest["section3"] == consumer.record
    Path("models/detector.onnx").write_bytes(b"other")
    with pytest.raises(RuntimeError, match="verified"):
        exec(consumer.guard, consumer.ns)
    with pytest.raises(RuntimeError, match="did not produce"):
        exec(producer.guard, {**producer.ns, "DETECTOR_EXPORT_SUCCEEDED": False})


@pytest.mark.parametrize("damage", ["READY", "stage.json", "detector.pt", "detector.onnx",
                                    "dinov2_probe.json", "parents", "rng", "partial"])
def test_damage_trains_and_repairs(worker, damage):
    entry = worker.run("producer").ns["_s3_entry"]
    if damage in {"parents", "rng"}:
        p = entry / "stage.json"
        stage = json.loads(p.read_bytes())
        if damage == "parents":
            stage["parents"] = []
        else:
            del stage["rng"]["cpu"]
        p.write_text(json.dumps(stage))
        (entry / "READY").write_text(hashlib.sha256(p.read_bytes()).hexdigest())
    elif damage in {"READY", "partial"}:
        (entry / ("detector.pt" if damage == "partial" else damage)).unlink()
    else:
        p = entry / damage
        p.write_bytes(b"x" * p.stat().st_size)
    assert worker.run("retry").record["origin"] == "trained"
    assert worker.calls[-3:] == ["train", "export", "probe"]
    restored = worker.run("reader").record
    assert restored["origin"] == "reused" and restored["producer_run_id"] == "retry"


def test_interrupted_publication_never_exposes_entry(worker, monkeypatch):
    def interrupt(out, dest):
        assert (out / "READY").read_text() == hashlib.sha256((out / "stage.json").read_bytes()).hexdigest()
        assert not dest.exists()
        raise OSError("interrupted")

    with monkeypatch.context() as patch:
        patch.setattr(Path, "rename", interrupt)
        with pytest.raises(OSError, match="interrupted"):
            worker.run("interrupt")
    assert not any(p.is_dir() for p in Path("../cache").iterdir())
    assert worker.run("retry").record["origin"] == "trained"


def test_reduced_batch_does_not_publish(worker):
    result = worker.run("oom", batch=64)
    assert not result.ns["_s3_entry"].exists()


def test_key_tracks_effective_inputs(worker, monkeypatch):
    ns = worker.run("producer").ns
    ns["train_ds_probe"], _, _, ns["val_dl_probe"] = ns["_probe_loaders"]()
    key = ns["_s3_key"]

    def current():
        return ns["_snapshot_hash"](ns["_s3_recipe"]())

    ns["_det_args"].update(project="/other", name="run", data="/new/plant_leaf.yaml")
    ns["spec"]["path"] = "/new"
    assert current() == key
    for target, field in [
        (ns, "SEED"), (ns, "EVAL_WORKERS"), (ns, "DINOV2_REPO_REF"),
        (ns["TRAIN_CLASS_TO_IDX"], "gray_mold_botrytis"), (ns["spec"], "val"),
        (ns["YOLO_BASE_WEIGHT_IDENTITY"], "sha256"), (ns["_det_args"], "workers"),
        (ns["_det_export"], "opset"), (ns["_recipe"], "section2_sha256"),
        (ns["DATA_MANIFEST"], "classification_sha256"), (worker.defaults, "seed"),
        (ns["detector"].overrides, "task"),
        *((worker.versions, k) for k in ("torch", "onnx", "ultralytics")),
    ]:
        with monkeypatch.context() as patch:
            patch.setitem(target, field, "changed")
            assert current() != key, field
    for ds in (ns["train_ds_probe"], ns["val_dl_probe"].dataset):
        for field, value in (("samples", ds.samples[::-1]), ("transform", "changed")):
            with monkeypatch.context() as patch:
                patch.setattr(ds, field, value)
                assert current() != key, field
    for file in Path("data_v2").rglob("*"):
        if file.suffix in {".jpg", ".txt"}:
            data = file.read_bytes()
            file.write_bytes(b"x")
            assert current() != key, file
            file.write_bytes(data)
    with monkeypatch.context() as patch:
        patch.setitem(ns, "_seed_worker", block)
        patch.setitem(ns, "_S3_SETUP_SHA256", ns["_s3_setup_sha256"]())
        assert current() != key
    with monkeypatch.context() as patch:
        patch.setitem(ns, "_probe_backbone", lambda: Tensor([4]))
        assert current() != key
    worker.path.write_text(worker.path.read_text().replace("opset=13", "opset=14"))
    assert current() != key
