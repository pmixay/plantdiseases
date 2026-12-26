"""The permanent holdout's invariants, exercised against the notebook's own source.

``make_holdout`` lives in ``train_notebook.ipynb`` §2 and cannot be imported, so
these tests LIFT the real block out of the notebook and run it against a
synthetic tree. That is deliberate: a copy of the logic in the test would drift
from the notebook silently, and the one property that matters here is exactly
the kind that breaks silently.

**Membership must be stable as the corpus grows.** A ratio draw
(``make_group_split``) reshuffles when the image list changes, so "the holdout"
would be a different set of images every release and cross-run comparisons on it
would be meaningless — while still *looking* fine. The hash bucket is what makes
a row's verdict a property of the row. If someone swaps it back to a seeded
shuffle, ``test_membership_is_stable_as_the_corpus_grows`` is what says so.
"""
from __future__ import annotations

import hashlib
import json
import random
import re
import shutil
from pathlib import Path

import pytest

NOTEBOOK = Path(__file__).resolve().parents[1] / "train_notebook.ipynb"
CLASSES = ["healthy", "leaf_spot", "not_a_plant"]


def _load_block(tmp_path: Path) -> dict:
    """Exec the notebook's holdout block with a synthetic environment."""
    if not NOTEBOOK.exists():
        pytest.skip("train_notebook.ipynb not present")
    nb = json.loads(NOTEBOOK.read_text())
    src = next((s for s in ("".join(c["source"]) for c in nb["cells"])
                if "HOLDOUT_PERMILLE" in s and "def make_holdout" in s), None)
    if src is None:
        pytest.fail("holdout block not found in the notebook — was it renamed?")
    block = src[src.index("HOLDOUT_PERMILLE ="):src.index("def make_val_realworld(")]

    train_root, holdout = tmp_path / "train", tmp_path / "holdout"

    def iter_images(root):
        return (p for p in sorted(Path(root).rglob("*")) if p.suffix == ".jpg")

    def read_sidecar(p):
        q = p.with_suffix(".json")
        return json.loads(q.read_text()) if q.exists() else None

    def count_images(root):
        return sum(1 for _ in iter_images(root)) if Path(root).exists() else 0

    ns = {"CLASSES": CLASSES, "TRAIN_ROOT": train_root, "HOLDOUT": holdout,
          "iter_images": iter_images, "read_sidecar": read_sidecar,
          "count_images": count_images, "hashlib": hashlib, "shutil": shutil,
          "random": random, "Path": Path}
    exec(compile(block, "<notebook holdout block>", "exec"), ns)
    ns["_train_root"], ns["_holdout"] = train_root, holdout
    ns["_iter_images"] = iter_images
    return ns


def _build(train_root: Path, n_per_class: int) -> None:
    """Half supplement rows, half plantdoc, so source filtering is exercised."""
    for cls in CLASSES:
        (train_root / cls).mkdir(parents=True, exist_ok=True)
        for k in range(n_per_class):
            supp = k % 2 == 0
            stem = f"{'supp' if supp else 'pd'}_{cls}_{k:04d}"
            p = train_root / cls / f"{stem}.jpg"
            p.write_bytes(b"x")
            p.with_suffix(".json").write_text(json.dumps({
                "source": "supplement" if supp else "plantdoc",
                "plant_id": stem, "subject_domain": "houseplant"}))


def _held(ns) -> set[str]:
    return {p.name for p in ns["_iter_images"](ns["_holdout"])}


def test_draws_only_from_holdout_sources(tmp_path):
    ns = _load_block(tmp_path)
    _build(ns["_train_root"], 120)
    ns["make_holdout"]()
    held = _held(ns)
    assert held, "nothing was held out"
    assert all(h.startswith("supp_") for h in held), (
        "a non-supplement source leaked into the holdout — HOLDOUT_SOURCES is not "
        "being honoured, and the ship gate just lost rows it needs")


def test_sidecars_travel_with_the_image(tmp_path):
    # Without the sidecar the row loses source / subject_domain, so the per-domain
    # holdout report silently reads 'unspecified' for everything.
    ns = _load_block(tmp_path)
    _build(ns["_train_root"], 60)
    ns["make_holdout"]()
    imgs = list(ns["_iter_images"](ns["_holdout"]))
    assert imgs
    assert all(p.with_suffix(".json").exists() for p in imgs)


def test_membership_is_stable_as_the_corpus_grows(tmp_path):
    """The property a ratio draw does not have, and the reason for the bucket."""
    ns = _load_block(tmp_path)
    _build(ns["_train_root"], 100)
    ns["make_holdout"]()
    small = _held(ns)
    assert small

    shutil.rmtree(tmp_path / "train")
    shutil.rmtree(tmp_path / "holdout")
    ns2 = _load_block(tmp_path)
    _build(ns2["_train_root"], 300)          # corpus tripled
    ns2["make_holdout"]()
    large = _held(ns2)

    assert small <= large, (
        "rows left the holdout when the corpus grew. Membership must be a property "
        "of the image, not of the draw order — otherwise every cross-run comparison "
        "on this split is comparing different images.")
    assert len(large) > len(small), "a tripled corpus should hold out more rows"


def test_rerun_is_idempotent(tmp_path):
    ns = _load_block(tmp_path)
    _build(ns["_train_root"], 80)
    ns["make_holdout"]()
    first = _held(ns)
    ns["make_holdout"]()
    assert _held(ns) == first


def test_bucket_is_not_process_salted(tmp_path):
    """sha1, not hash(). Python salts str hashes per process, which would
    reshuffle the holdout on every kernel restart — the exact failure the bucket
    exists to prevent, and one that leaves no trace in the run log."""
    ns = _load_block(tmp_path)
    got = ns["_holdout_bucket"]("supplement", "supp_healthy_0001")
    want = int.from_bytes(hashlib.sha1(b"supplement|supp_healthy_0001").digest()[:4],
                          "big") % 1000
    assert got == want
    assert 0 <= got < 1000


def _cells() -> dict[int, str]:
    if not NOTEBOOK.exists():
        pytest.skip("train_notebook.ipynb not present")
    nb = json.loads(NOTEBOOK.read_text())
    return {i: "".join(c["source"]) for i, c in enumerate(nb["cells"])
            if c["cell_type"] == "code"}


def test_every_code_cell_parses():
    """The cheapest possible guard against shipping a SyntaxError to a paid GPU run
    that only reaches §6 after an hour of training."""
    import ast
    for i, src in _cells().items():
        try:
            ast.parse(src)
        except SyntaxError as e:
            pytest.fail(f"cell {i} does not parse: {e}")


def test_holdout_is_drawn_before_the_ratio_splits():
    """Order is the guarantee. A holdout populated after val_realworld /
    val_indomain / the two calibration splits is a holdout of whatever they did
    not want, and its rows would already have leaked into calibration."""
    cells = _cells()
    c6 = next(s for s in cells.values() if "def make_holdout(" in s)
    assert c6.index("make_holdout()") < c6.index("make_val_realworld();")
    c2 = next(s for s in cells.values() if "SPLIT_ROOTS = (" in s)
    # In SPLIT_ROOTS so §3's dedup / exact-leak / pHash-leak guards cover it too.
    roots = c2[c2.index("SPLIT_ROOTS = ("):c2.index("SPLIT_ROOTS = (") + 200]
    assert "HOLDOUT" in roots


def test_benchmark_contaminated_sources_are_denied():
    """`aditisalvi04`'s Hibiscus folders re-publish the OOD benchmark's own
    photographs (60/60 sampled at pHash Hamming <= 6). Training on them would
    destroy the only never-trained eval set, and nothing downstream would notice
    — the numbers would simply improve."""
    c6 = next(s for s in _cells().values() if "KAGGLE_DENY_FOLDERS = {" in s)
    start = c6.index("KAGGLE_DENY_FOLDERS = {")
    block = c6[start:c6.index("    return True", start) + len("    return True")]
    ns: dict = {}
    exec(compile(block, "<deny-list>", "exec"), ns)
    allowed = ns["_assert_source_allowed"]

    assert allowed("itselif/ornamental-plant-diseases-master-dataset", "rose_healthy")
    assert allowed("aditisalvi04/indoor-plant-disease-dataset", "aloe_sunburn")
    for slug, folder in [
        ("shuvokumarbasak4004/flower-leaf-diseases-dataset-new-and-update", ""),
        ("aditisalvi04/indoor-plant-disease-dataset", "hibiscus_scorch"),
        ("aditisalvi04/indoor-plant-disease-dataset", "hibiscus_healthy"),
    ]:
        with pytest.raises(RuntimeError, match="BENCHMARK CONTAMINATION"):
            allowed(slug, folder)
    # And it must sit at the CHOKE POINT, not in one fetcher. There are six
    # `_kaggle_download(slug)` call sites; checking inside that function is what
    # makes a contaminated slug unusable rather than merely un-wired.
    dl = c6.index("def _kaggle_download(slug):")
    body = c6[dl:c6.index("\ndef ", dl + 1)]
    assert "_assert_source_allowed(slug)" in body, (
        "the slug deny-list is not inside _kaggle_download — a contaminated slug "
        "added to any other fetcher would be pulled with no check")
    # Folder-level hits must EXCLUDE the folder, not kill the dataset: the rest
    # of aditisalvi04 is clean supply and the error message says so itself.
    fn = c6.index("def _orn_map_folder(")
    fn_body = c6[fn:c6.index("\ndef ", fn + 1)]
    assert "return None" in fn_body and "except RuntimeError" in fn_body
    # …and matched against the relative path, so `Hibiscus/Scorch/` (leaf name
    # 'scorch') cannot slip past a deny entry written as 'hibiscus_scorch'.
    assert "rel_norm" in fn_body


def test_class_logit_bias_folds_before_calibration():
    """A bias applied after temperature/conformal are fitted leaves the
    prediction sets claiming a coverage guarantee they no longer have. It must
    land in the head's bias vector before the export, so everything downstream
    is fitted on the biased logits."""
    cells = _cells()
    shared, c14 = cells[12], cells[14]
    fold = shared.index("CLASS_LOGIT_BIAS_APPLIED = {}")
    assert fold < shared.index("torch.onnx.export(")
    assert c14.index("_export_teacher(") < c14.index("eval_sess = ")          # temperature + conformal read this
    assert shared.count("_final.bias[CLASS_NAMES.index(_cname)] +=") == 1
    # classes.json must record it as provenance, never as an instruction to
    # re-apply at serving time (that would double the shift).
    assert "Recorded for traceability only" in c14


def test_stage1_audit_and_end_to_end_eval_run_in_every_mode():
    """The audit is the thing that would have caught the detector lottery, and
    the end-to-end eval is the only number that scores what users get. Both
    run in every mode — `combined` is the mode that ships — off ONE bounded
    served pass: no second runtime, no second decode, pools released first."""
    c14 = next(s for s in _cells().values() if "RUN_DETECTOR_CROP_EVAL =" in s)
    assert re.search(r"^RUN_DETECTOR_CROP_EVAL = True\b", c14, re.M), (
        "the end-to-end eval must be ON in every mode")
    assert "TRAIN_MODE != 'combined'" not in c14
    # One runtime: the shipped detector.onnx through the served mirrors.
    assert "_YOLO" not in c14 and ".predict(" not in c14, "Ultralytics is back in §6"
    tail = c14[c14.index("STAGE1_MISS_RATIO_WARN ="):]
    assert tail.count("_served_pass(") == 1, "the audit and the eval must share one pass"
    assert tail.index("_release_host_memory()") < tail.index("_served_pass(")
    # The audit reads the pass's detector confidences; it is not gated on the eval.
    audit = tail[tail.index("# ── Readout 1"):tail.index("# ── Readout 2")]
    assert "_best_conf < STAGE1_AUDIT_CONF" in audit
    assert "RUN_DETECTOR_CROP_EVAL" not in audit


def test_whole_group_moves_together(tmp_path):
    """Group-awareness: one photo's crops can span classes, and splitting them
    across train/holdout is the leak every other split in §2 guards against."""
    ns = _load_block(tmp_path)
    train_root = ns["_train_root"]
    for cls in CLASSES:
        (train_root / cls).mkdir(parents=True, exist_ok=True)
    # One group_id, three files, three different classes.
    shared = "supp_shared_0001"
    for cls in CLASSES:
        p = train_root / cls / f"{shared}_{cls}.jpg"
        p.write_bytes(b"x")
        p.with_suffix(".json").write_text(json.dumps(
            {"source": "supplement", "plant_id": shared, "subject_domain": "houseplant"}))
    ns["make_holdout"](permille=1000)        # take everything, then check co-location
    assert len(_held(ns)) == len(CLASSES)
    assert not list(ns["_iter_images"](train_root))


# ── Superseded 2.7.3 research narrative ────────────────────────────────────

def _section_source(marker: str) -> str:
    """Source of the notebook cell containing ``marker``.

    Located by content rather than by index: cell numbers shift whenever a cell
    is added, and a test that silently reads the wrong cell passes for the wrong
    reason.
    """
    if not NOTEBOOK.exists():
        pytest.skip("train_notebook.ipynb not present")
    nb = json.loads(NOTEBOOK.read_text())
    for cell in nb["cells"]:
        src = "".join(cell["source"])
        if marker in src:
            return src
    pytest.fail(f"no notebook cell contains {marker!r} — was it renamed?")

def test_untrusted_historical_levers_are_not_release_evidence():
    """Do not encode decisions from the audit-invalid private instrument.

    A future independent v9 experiment may revisit a sampler or calibration
    design. This regression test pins only the evidence warning, never a claim
    that a lever is permanently falsified by the old 31-row artifact.
    """
    setup = _section_source("MODEL_VERSION =")
    assert "SUPERSEDED 2.7.3 ARCHIVE NARRATIVE" in setup
    assert "DO NOT USE AS EVIDENCE" in setup
    assert "docs/ROADMAP.md" in setup


def test_temperature_is_not_claimed_to_move_predictions():
    """argmax(z/T) == argmax(z) for every T > 0. Guard the comment that says so,
    because "recalibrate temperature to fix recall" is the plausible-sounding
    wrong answer this project has to keep not taking."""
    assert "argmax(z / T) == argmax(z)" in _section_source("MODEL_VERSION =")


def test_group_split_does_not_depend_on_directory_walk_order(tmp_path):
    """Same seed, same corpus, same split — whatever order the filesystem lists it in.

    ``make_group_split`` shuffles each class's group ids with a seeded RNG. The
    ids used to arrive in directory-walk order, which differs between machines
    and between two builds on one machine, so the seed alone did not pin the
    split. Feed the same tree through two opposite walk orders and require the
    identical held-out set."""
    src = _section_source("def make_group_split(")
    block = src[src.index("def make_group_split("):src.index("# ── Content-hash memo")]

    def run(tag: str, reverse: bool) -> set[str]:
        train, dest = tmp_path / tag / "train", tmp_path / tag / "val"
        _build(train, n_per_class=40)

        def iter_images(root):
            return iter(sorted((p for p in Path(root).rglob("*") if p.suffix == ".jpg"),
                               reverse=reverse))

        def read_sidecar(p):
            q = p.with_suffix(".json")
            return json.loads(q.read_text()) if q.exists() else None

        ns = {"CLASSES": CLASSES, "TRAIN_ROOT": train, "iter_images": iter_images,
              "read_sidecar": read_sidecar, "random": random, "shutil": shutil, "Path": Path}
        exec(compile(block, "<notebook make_group_split>", "exec"), ns)  # noqa: S102
        ns["make_group_split"](dest, 0.25, 3, "probe")
        return {p.name for p in dest.rglob("*.jpg")}

    forward, backward = run("forward", reverse=False), run("backward", reverse=True)
    assert forward and forward == backward
