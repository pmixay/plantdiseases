"""Run §2 on synthetic files, including its real splitters and final gates."""
from __future__ import annotations

import errno
import hashlib
import json
import linecache
import os
import pathlib
import random
import re
import shutil
import subprocess
import sys
import threading
import time
import zipfile
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from pathlib import Path, PurePosixPath
from types import SimpleNamespace
from unittest.mock import Mock

import pytest
import requests

REPO = Path(__file__).resolve().parents[2]
NBTOOL = REPO / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"


@pytest.fixture(scope="module")
def cells(tmp_path_factory):
    dump = tmp_path_factory.mktemp("cells")
    subprocess.run([sys.executable, NBTOOL, "dump", dump], cwd=REPO, check=True)
    return {int(p.name[4:6]): p.read_text() for p in dump.glob("*.py")}


def _block(src, start, end):
    return src[src.index(start):src.index(end, src.index(start))]


@pytest.mark.parametrize("provider", ["linecache", "kernel", "history", "incomplete"])
def test_executed_section_source(cells, provider, monkeypatch):
    source = cells[6]
    filename = "<ipython-input-3-snapshot>"
    ns = {"hashlib": hashlib}
    if provider == "linecache":
        # IPython's cached cells have no file mtime. checkcache must preserve them.
        entry = (len(source), None, source.splitlines(keepends=True), filename)
        monkeypatch.setitem(linecache.cache, filename, entry)
    elif provider == "history":
        shell = SimpleNamespace(execution_count=3, history_manager=SimpleNamespace(
            input_hist_raw=["", "", "", source.rstrip("\n")]))
        ns["get_ipython"] = lambda: shell
    else:
        code = source.rstrip("\n") if provider == "kernel" else source.split("# End of §2")[0]
        kernel = SimpleNamespace(get_parent=lambda: {"content": {"code": code}})
        ns["get_ipython"] = lambda: SimpleNamespace(kernel=kernel)
    block = _block(source, "def _section2_sha256(", "def _snapshot_recipe(")
    exec(compile(block, filename, "exec"), ns)
    if provider == "incomplete":
        with pytest.raises(RuntimeError, match="Cannot hash"):
            ns["_section2_sha256"]()
    else:
        assert ns["_section2_sha256"]() == hashlib.sha256(source.encode()).hexdigest()


def _setup(cells, work, monkeypatch, mode="off", **overrides):
    work.mkdir(exist_ok=True)
    monkeypatch.chdir(work)
    ns = dict(os=os, shutil=shutil, hashlib=hashlib, json=json, time=time, re=re,
              pathlib=pathlib, Path=Path, PurePosixPath=PurePosixPath, requests=requests,
              random=random, ThreadPoolExecutor=ThreadPoolExecutor, zipfile=zipfile,
              RUN_ID=work.name, MODEL_VERSION="2.7.6", EVAL_WORKERS=2, log_run=Mock())
    s1 = cells[2]
    exec(_block(s1, "SEED = 0", "# Single source"), ns)
    assert ns["CORPUS_SNAPSHOT_MODE"] == "off" and ns["CORPUS_SNAPSHOT_DIR"] == ""
    if mode != "off":
        ns.update(CORPUS_SNAPSHOT_MODE=mode, CORPUS_SNAPSHOT_DIR=work.parent / "snapshot")
    ns.update(overrides)
    exec(_block(s1, "def read_sidecar(", "# ── Eval helpers"), ns)
    exec(_block(s1, "IMG_EXTS =", "def _seed_worker("), ns)
    ns["CLASSES"] = ["healthy"]
    # Compile with real cell source available, as in IPython or a file runner.
    src = cells[6]
    filename = work / "section2.py"
    filename.write_text(src)
    exec(compile(src[:src.index("CORPUS_SNAPSHOT = {")], str(filename), "exec"), ns)
    return ns


def _fresh(ns, monkeypatch):
    # No credentials or network. A synthetic producer replaces only the fetchers.
    pre = Path("preflight.csv")
    pre.write_text("row\n" * 3001)
    monkeypatch.setitem(sys.modules, "kagglehub", SimpleNamespace(dataset_download=Mock(return_value=pre)))
    monkeypatch.setattr(Path, "home", lambda: Path.cwd())
    ns["_try_fetch"] = Mock()

    def populate(**kwargs):
        ns["_HF_RESOLVED_REVISIONS"]["agyaatcoder/PlantDoc"] = {"resolved_commit": "a" * 40, "loads": {}}
        ns["_KAGGLE_RESOLVED_REVISIONS"]["dataset"] = {"kaggle_version": "17"}
        ns["_SUPPLEMENT_PROVENANCE_FALLBACKS"]["creator"] = 3
        ns["_SUPPLEMENT_PROVENANCE_RESOLVED"]["duplicate"] = 1
        for key in ("_COCO_LICENSE_TALLY", "_INAT_LICENSE_TALLY", "_OI_LICENSE_TALLY",
                    "_SUPPLEMENT_LICENSE_TALLY"):
            ns[key]["unknown"] = 42
        ns["SUPPLEMENT_BOXES_INDEX"].write_text('{"healthy/000.jpg":{"boxes":[]}}')
        ns["_SUPPLEMENT_NEXT"] = {"columns": ["filename"], "has_hint": True, "has_conf": False,
                                  "rows": [("healthy/000.jpg", {"_disk_stem": "000", "filename": "healthy/000.jpg"})]}
        sources = ("supplement_boundary supplement_train_only plantdoc plantvillage inat inat_pest "
                   "doctorp doctorp_pepper coco inat_animalia openimages_indoor coco_hard_partial_plant "
                   "inat_hard_greentexture kaggle_houseplant kaggle_ornamental inat_physiological mpld").split()
        for i, source in enumerate(sources + ["supplement"] * 60):
            image = ns["TRAIN_ROOT"] / "healthy" / f"{i:03}.jpg"
            image.write_bytes(f"photo {i}".encode())
            image.with_suffix(".json").write_text(json.dumps({"plant_id": str(i), "source": source}))
    ns["fetch_kaggle_supplement"] = populate
    ns["_phash_file"] = lambda p: int(p.stem) * 10  # synthetic distinct hashes


def _run(cells, ns, monkeypatch, *, drop=None):
    if ns["CORPUS_SNAPSHOT_MODE"] in ("off", "write"):
        _fresh(ns, monkeypatch)
    else:
        def forbidden(*a, **kw):
            pytest.fail("reader attempted acquisition or redrew a split")
        monkeypatch.setitem(sys.modules, "kagglehub", SimpleNamespace(dataset_download=forbidden))
        for key in ("kaggle_credentials_present", "prompt_for_token", "_try_fetch", "fetch_kaggle_supplement",
                    "_dedup_train_in_place", "make_holdout", "make_group_split"):
            ns[key] = forbidden
        exec(cells[4], ns)
    src = cells[6]
    exec(_block(src, "CORPUS_SNAPSHOT = {", "def report_class_counts("), ns)
    if ns["CORPUS_SNAPSHOT_MODE"] in ("off", "write"):
        sys.modules["kagglehub"].dataset_download.assert_called_once_with(
            ns["KAGGLE_SUPPLEMENT_SLUG"], path="manifest.csv")
    # Represent high-volume sources by repeated observations just for counting,
    # keeping real floor constants, gates and sidecar parsing in the executed code.
    images, sidecar = ns["iter_images"], ns["read_sidecar"]
    ns["read_sidecar"] = lru_cache(None)(sidecar)

    def counting_images(root):
        for p in images(root):
            source = ns["read_sidecar"](p)["source"]
            if source != drop:
                yield from [p] * (1 if source == "supplement" else 2000)
    ns["iter_images"] = counting_images
    exec(src[src.index("def report_class_counts("):], ns)
    ns["iter_images"] = images


def _tree(root):
    return {p.relative_to(root): p.read_bytes() if p.is_file() else None for p in root.rglob("*")}


@pytest.fixture
def writer(cells, tmp_path, monkeypatch):
    ns = _setup(cells, tmp_path / "writer", monkeypatch, "write")
    _run(cells, ns, monkeypatch)
    return ns


def _evidence(cells, ns):
    s3, s6 = cells[8], cells[14]
    exec(_block(s3, "def sha256_file(", "def dedup_directory("), ns)
    exec(_block(s3, "_dataset_hasher =", "# ── Stage 1"), ns)
    ns.update(sys=sys, torch=SimpleNamespace(cuda=SimpleNamespace(get_device_name=lambda _: "test")),
              RUN_STARTED_AT="", TRAIN_MODE="gamma", _EXPORT_FAMILY="gamma", PACKAGE_RESOLUTION_POLICY="",
              _recipe_environment_sha256="", _runtime_environment={}, DINOV2_REPO_REF="",
              _s6_evidence={"effective": "cpu"}, _quant_details={},  # {} = INT8_RECIPE 'dynamic'
              BACKBONE_LOADER="torch_hub", DETECTOR_ARCH="yolov8n",
              TRAINING_OBJECTIVE={"version": "logit_adjusted_ce_v1"}, TRAINING_EXECUTION={},
              YOLO_BASE_WEIGHT_IDENTITY={}, TRAIN_AUGMENTATION_PROFILE="", DETERMINISM_AT_TRAINING={},
              DETERMINISM_WARNINGS={}, _overlaps={}, S3_RECORD={"origin": "trained"})
    exec(_block(s6, "_run_manifest_payload = {", "_bound = {"), ns)
    for name in ("run", "data"):
        manifest = json.loads(Path(f"models/{name}_manifest.json").read_text())
        assert manifest["corpus_snapshot"] == ns["CORPUS_SNAPSHOT"]
        if name == "run":
            assert manifest["s6_eval_provider"] == ns["_s6_evidence"]
            assert manifest["section3"] == ns["S3_RECORD"]
            assert "int8_candidate" not in manifest
    return ns["DATA_MANIFEST"]["classification_sha256"]


@pytest.mark.parametrize("cross_device", [False, True])
def test_round_trip(cells, writer, tmp_path, monkeypatch, cross_device):
    snapshot = tmp_path / "snapshot"
    frozen = _tree(snapshot)
    before = _tree(Path("data_v2"))
    next_csv = writer["SUPPLEMENT_NEXT_MANIFEST"].read_bytes()
    classification = _evidence(cells, writer)
    ns = _setup(cells, tmp_path / "reader", monkeypatch, "read")
    (ns["TRAIN_ROOT"] / "stale.jpg").touch()
    ns["SUPPLEMENT_NEXT_MANIFEST"].parent.mkdir()
    ns["SUPPLEMENT_NEXT_MANIFEST"].write_text("stale")
    if cross_device:
        monkeypatch.setattr(os, "link", Mock(side_effect=OSError(errno.EXDEV, "cross device")))
    _run(cells, ns, monkeypatch)
    assert before == _tree(Path("data_v2"))
    assert next_csv == ns["SUPPLEMENT_NEXT_MANIFEST"].read_bytes()
    for key in ("SOURCE_INVENTORY", "_HF_RESOLVED_REVISIONS", "_KAGGLE_RESOLVED_REVISIONS",
                "_SUPPLEMENT_PROVENANCE_FALLBACKS", "_SUPPLEMENT_PROVENANCE_RESOLVED",
                "_per_source", "_supp_n", "_n_stamped", "_n_added", "SOURCE_LICENSE_POLICY"):
        assert ns[key] == writer[key]
    assert ns["_hf_resolve_dataset_revision"]("agyaatcoder/PlantDoc") == "a" * 40
    record = writer["CORPUS_SNAPSHOT"]
    assert record["mode"] == "write" and record["written_by_run"] == "writer"
    assert re.fullmatch("[a-f0-9]{64}", record["digest"])
    spec = json.loads((snapshot / "manifest.json").read_text())
    assert spec["recipe"]["section2_sha256"] == hashlib.sha256(cells[6].encode()).hexdigest()
    assert spec["recipe"]["splits"]["make_val_realworld"] == {"ratio": 0.15, "seed": 2}
    assert spec["sources"] == sorted(ns["_per_source"])
    assert ns["CORPUS_SNAPSHOT"] == {**record, "mode": "read"}
    assert _evidence(cells, ns) == classification
    img = ns["TRAIN_ROOT"] / "healthy/000.jpg"
    assert img.samefile(snapshot / "corpus/classification/train/healthy/000.jpg") != cross_device
    exec(_block(cells[8], "def _link_or_copy(", "DETECTOR_SUPPLEMENT_VAL_PERMILLE ="), ns)
    ns["_link_or_copy"](img, Path("detector.jpg"))
    Path("detector.jpg").write_bytes(b"repaired")
    img.rename(img.with_suffix(".moved"))
    img.with_suffix(".json").unlink()
    ns["SUPPLEMENT_BOXES_INDEX"].write_text("{}")
    ns["SUPPLEMENT_NEXT_MANIFEST"].write_text("changed")
    assert _tree(snapshot) == frozen


def test_default_fetch_and_caches(cells, tmp_path, monkeypatch):
    monkeypatch.delenv("PLANTVISION_SHARED_CACHE", raising=False)
    assert "CORPUS_SNAPSHOT_MODE = 'off'" in cells[2]
    ns = _setup(cells, tmp_path / "normal", monkeypatch)
    ns["TRAIN_ROOT"].joinpath("stale.jpg").touch()
    _run(cells, ns, monkeypatch)
    assert ns["_try_fetch"].called
    assert not (ns["TRAIN_ROOT"] / "stale.jpg").exists()
    assert ns["CORPUS_SNAPSHOT"] == {"mode": "off", "digest": None, "written_by_run": None}
    assert [ns[k] for k in ("COCO_CACHE", "OI_CACHE", "ABIOTIC_CACHE")] == [
        Path("data_v2") / d for d in ("cache_coco_val2017", "cache_openimages_v7", "_abiotic_cache")]
    _evidence(cells, ns)


def test_refuse_recipe_mismatch(cells, writer, tmp_path, monkeypatch):
    for key, value in (("SEED", 42), ("MODEL_VERSION", "other"), ("HOLDOUT_PERMILLE", 75),
                       ("splits", (0.25, 2)), ("splits", (0.15, 11)), ("section2_sha256", None)):
        edited = dict(cells)
        if key == "section2_sha256":
            edited[6] = edited[6].replace("NET_WORKERS = 16", "NET_WORKERS = 15")
        ns = _setup(edited, tmp_path / f"reader-{key}-{value}", monkeypatch, "read")
        if key == "splits":
            ns["make_val_realworld"].__defaults__ = value
        else:
            ns[key] = value
        with pytest.raises(RuntimeError, match=key):
            _run(edited, ns, monkeypatch)


def test_corrupt_copy_cannot_replace_run(cells, writer, tmp_path, monkeypatch):
    ns = _setup(cells, tmp_path / "reader", monkeypatch, "read")
    sentinel = ns["TRAIN_ROOT"] / "still_here.jpg"
    sentinel.touch()
    link = os.link

    def broken_copy(src, dst):
        if Path(src).name == "000.jpg":
            Path(dst).write_bytes(b"damaged")
        else:
            link(src, dst)

    monkeypatch.setattr(os, "link", broken_copy)
    with pytest.raises(RuntimeError, match="snapshot file mismatch"):
        _run(cells, ns, monkeypatch)
    assert sentinel.exists()


@pytest.mark.parametrize("damage", ["size", "sha", "missing", "extra", "metadata", "symlink"])
def test_refuse_damaged_snapshot(cells, writer, tmp_path, monkeypatch, damage):
    snapshot = tmp_path / "snapshot"
    tree = snapshot / "corpus"
    if damage == "size":
        (tree / "supplement_manifest_next.csv").unlink()
        (tree / "supplement_manifest_next.csv").touch()
    elif damage == "sha":
        p = tree / "classification/train/healthy/000.jpg"
        p.chmod(0o600)
        p.write_bytes(b"photo X")
    elif damage == "missing":
        (tree / "_supplement_boxes.json").unlink()
    elif damage == "extra":
        (tree / "unexpected").touch()
    elif damage == "metadata":
        p = snapshot / "manifest.json"
        p.write_text(p.read_text().replace('"writer"', '"imposter"'))
    else:
        (tree / "redirect").symlink_to(tmp_path)
    ns = _setup(cells, tmp_path / "reader", monkeypatch, "read")
    sentinel = ns["TRAIN_ROOT"] / "still_here.jpg"
    sentinel.touch()
    with pytest.raises(RuntimeError, match="snapshot"):
        _run(cells, ns, monkeypatch)
    assert sentinel.exists()


def test_no_fallback_or_overwrite_and_same_gates(cells, writer, tmp_path, monkeypatch):
    for mode in ("read", "write"):
        ns = _setup(cells, tmp_path / mode, monkeypatch, mode)
        if mode == "write":
            ns["CORPUS_SNAPSHOT_DIR"] = tmp_path / "rejected"
        with pytest.raises(RuntimeError, match="plantdoc"):
            _run(cells, ns, monkeypatch, drop="plantdoc")
    assert not (tmp_path / "rejected").exists()
    ns = _setup(cells, tmp_path / "again", monkeypatch, "write")
    ns["CORPUS_SNAPSHOT_DIR"] = tmp_path / "snapshot"
    with pytest.raises(FileExistsError):
        _run(cells, ns, monkeypatch)
    ns = _setup(cells, tmp_path / "absent", monkeypatch, "read")
    ns["CORPUS_SNAPSHOT_DIR"] = tmp_path / "missing"
    with pytest.raises(RuntimeError, match="snapshot"):
        _run(cells, ns, monkeypatch)


def test_shared_cache_publication(cells, tmp_path, monkeypatch):
    cache = tmp_path / "cache"
    monkeypatch.setenv("PLANTVISION_SHARED_CACHE", str(cache))
    ns = _setup(cells, tmp_path / "run", monkeypatch)
    assert [ns[k] for k in ("COCO_CACHE", "OI_CACHE", "ABIOTIC_CACHE")] == [
        cache / d for d in ("cache_coco_val2017", "cache_openimages_v7", "_abiotic_cache")]
    barrier = threading.Barrier(2, timeout=5)
    csv = ns["OI_CACHE"] / "labels.csv"

    class Response:
        status_code = 200

        def __init__(self, value):
            self.value = value

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            pass

        def raise_for_status(self):
            pass

        def iter_content(self, size):
            yield self.value * size
            assert not csv.exists()
            barrier.wait()
            yield self.value

    ns["_SESSION"].get = lambda url, **kw: Response(url)
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda value: ns["http_download"](value, csv, retries=1), (b"a", b"b")))
    assert csv.read_bytes() in (b"a" * (2**20 + 1), b"b" * (2**20 + 1))
    assert list(csv.parent.iterdir()) == [csv]

    # An interrupted transfer leaves no hit and no temp files.
    dest = ns["ABIOTIC_CACHE"] / "mpld.zip"
    ns["time"] = SimpleNamespace(sleep=lambda _: None)

    def interrupted(self, _size):
        yield b"partial"
        raise OSError("interrupted")
    monkeypatch.setattr(Response, "iter_content", interrupted)
    with pytest.raises(OSError, match="interrupted"):
        ns["http_download"](b"failed", dest, retries=1)
    assert not list(dest.parent.iterdir())

    archive = ns["COCO_CACHE"] / "val2017.zip"
    archive.parent.mkdir()
    with zipfile.ZipFile(archive, "w") as z:
        z.writestr("val2017/a.jpg", b"a")
        z.writestr("val2017/b.jpg", b"b")
    target = archive.parent / "val2017"

    def overlap(self, tmp):
        self.extract("val2017/a.jpg", tmp)
        assert not target.exists()
        barrier.wait()
        self.extract("val2017/b.jpg", tmp)
    monkeypatch.setattr(zipfile.ZipFile, "extractall", overlap)
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda _: ns["_extract_coco"](archive, "val2017"), range(2)))
    assert _tree(target) == {Path("a.jpg"): b"a", Path("b.jpg"): b"b"}
    assert set(archive.parent.iterdir()) == {archive, target}


def test_interrupted_mirror_copy_leaves_canonical_download_a_cache_miss(cells, tmp_path, monkeypatch):
    ns = _setup(cells, tmp_path / "run", monkeypatch)
    ns["_hf_resolve_dataset_revision"] = lambda _: "a" * 40
    monkeypatch.setitem(sys.modules, "huggingface_hub", SimpleNamespace(hf_hub_download=Mock()))
    dest = ns["COCO_CACHE"] / "val2017.zip"
    dest.parent.mkdir(parents=True)

    def interrupted(src, tmp):
        Path(tmp).write_bytes(b"partial")
        raise OSError("copy failed")

    def canonical(url, target):
        assert not target.exists()
        target.write_bytes(b"complete")
        return target

    monkeypatch.setattr(shutil, "copyfile", interrupted)
    ns["http_download"] = canonical
    assert ns["_coco_download"]("canonical", dest.name, dest).read_bytes() == b"complete"
    assert list(dest.parent.iterdir()) == [dest]


def test_merged_defaults_match_integrated_base(cells, tmp_path, monkeypatch):
    """Check clean §2, the ordinary §4 step and the §6 gate input together."""
    from textwrap import dedent

    import numpy as np
    from PIL import Image

    from tests.test_notebook_crop import assert_default_step
    from tests.test_notebook_s6speed import _same

    # Digests from this synthetic off-mode fixture on the integrated 38aec423
    # recipe, before PlantDoc cleanup. The snapshot recipe hash itself changes.
    ns = _setup(cells, tmp_path, monkeypatch)
    _run(cells, ns, monkeypatch)
    assert _evidence(cells, ns) == "5aac53bca19abfdf46db5ea6be9b21f65cc472f693bad1954d7fc9f81e2b4fdd"
    assert ns["DATA_MANIFEST"]["source_inventory_sha256"] == (
        "15b8292ea0a5daac7608a22badf7ca16997f5faca90fe0151a7828f7b11b8dcf")
    assert_default_step()  # Original objective, one forward call, unchanged RNG.

    setup, src = cells[2], cells[14]
    exec(_block(setup, "SERVE_VOTE = ", "# ── Training modes"), ns)
    # 2.7.6 made the area vote the default. This test pins the equal-vote call
    # site of the integrated base; test_notebook_vote covers the area rule.
    assert ns["SERVE_VOTE"] == {"rule": "area_weighted_mean", "frame_weight": 1.0}
    ns["SERVE_VOTE"] = None
    exec(_block(setup, "SERVED_PASS_WORKERS = ", "IMG_EXTS = "), ns)
    exec(_block(src, "_served_workers = ", "_trial = {}"), ns)
    ns.update(np=np, PILImage=Image, DETECTOR_OUTPUT_LAYOUT="yolo_cxcywh_v1")
    exec(_block(src, "SERVED_GATE_CROP = {", "# End served mirror"), ns)
    exec(_block(src, "_vote_fields = {}", "# ── Temperature scaling"), ns)
    assert ns["SERVE_VOTE"] is None and ns["_vote_fields"] == {}
    assert ns["SERVED_CONTEXT_MARGIN"] == 0 and "context_margin" not in ns["SERVED_GATE_CROP"]
    assert ns["_served_workers"] == 1 and not ns["_s6_fast"]

    # Exercise the actual call site. A small crop and a frame disagree, so area
    # weighting, a different temperature path or a missing member changes the result.
    frame = Image.new("RGB", (200, 200))
    box = dict(x=50, y=50, width=50, height=50, confidence=.8)
    logits = np.array([[6, 0, -2], [0, 3, 1]], dtype=np.float32)
    tx = object()

    def classify(sess, members, transform):
        assert transform is tx and [m.size for m in members] == [(60, 60), (200, 200)]
        return logits, None

    ns.update(_served_load=lambda _: frame, _served_detect=lambda *_: ([box], .8),
              _served_classify=classify, _det_sess=None, eval_sess=None, _srv_tx=tx,
              T_val=1.35, _bn_srv=None, _PLANT_LOGIT_COLS=[0, 1], NAP_CLASS_IDX=2)
    exec(dedent(_block(src, "        def _served_stats(", "        _sp = _served_stats(")), ns)
    row, = ns["_served_stats"]([("photo", 0)])
    z = logits / ns["T_val"]
    p = np.exp(z - z.max(axis=1, keepdims=True))
    expected = (p / p.sum(axis=1, keepdims=True)).mean(axis=0)
    _same(row[3], float(expected[2]))
    assert row == (.8, None, 6., float(expected[2]), int(expected.argmax()), 2)
