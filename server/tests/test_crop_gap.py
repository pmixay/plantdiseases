"""Tests for the crop-vs-whole gap diagnostic (``tools/crop_gap.py``).

Two trust surfaces. ``record`` must replay the REAL ``PlantDiseasePipeline.analyze``
over the members it records (one forward pass, no drift between what is
recorded and what is served). ``report`` must split the gap so that the steps
add up, attribute each lost row to one cause, and resample capture families,
not rows. Model-free: the pipeline is allocated with ``__new__`` around stub
detector / classifier objects, as in ``test_pipeline_helpers.py``.
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
import pytest

_SERVER = Path(__file__).resolve().parent.parent
if str(_SERVER) not in sys.path:
    sys.path.insert(0, str(_SERVER))

from tools import crop_gap  # noqa: E402

NAMES = ["gray_mold_botrytis", "healthy", "leaf_scorch_underwatering", "leaf_spot",
         "not_a_plant", "nutrient_deficiency", "pests", "powdery_mildew", "viral_disease"]


def _probs(top: str, p: float = 0.8) -> dict[str, float]:
    rest = (1.0 - p) / (len(NAMES) - 1)
    return {n: (p if n == top else rest) for n in NAMES}


class StubClassifier:
    CLASS_NAMES = NAMES
    img_size = 224
    eval_resize_ratio = 1.0
    tta = "none"

    def __init__(self, by_size: dict[tuple[int, int], str], default: str = "healthy"):
        self.by_size = by_size
        self.default = default
        self.batch_calls = 0
        self.single_calls = 0

    def _one(self, img):
        top = self.by_size.get(img.size, self.default)
        return {"class_name": top, "confidence": 0.8, "all_probs": _probs(top),
                "max_logit": 5.0, "plant_max_logit": 5.0}

    def classify(self, img):
        self.single_calls += 1
        return self._one(img)

    def classify_batch(self, imgs):
        self.batch_calls += 1
        return [self._one(m) for m in imgs]


class StubDetector:
    def __init__(self, boxes):
        self.boxes = boxes
        self.calls = 0

    def detect(self, _img):
        self.calls += 1
        conf = max((b["confidence"] for b in self.boxes), default=0.0)
        return {"detections": list(self.boxes), "confidence": conf}


def _pipe(boxes, by_size, temperature=1.0):
    import pipeline as pl

    real = pl._RealPipelineForTests
    pipe = real.__new__(real)
    pipe.detector = StubDetector(boxes)
    pipe.classifier = StubClassifier(by_size)
    pipe.temperature = temperature
    pipe.conformal = None
    pipe.embedding_ood = None
    pipe._secondary_ood_gate_enabled = False
    pipe._max_logit_key = "max_logit"
    pipe.nap_max_logit_scope = "all_classes"
    return pipe


def _save(tmp_path: Path, size=(400, 300), name="a.jpg", exif_orientation=None) -> Path:
    from PIL import Image

    rng = np.random.default_rng(0)
    img = Image.fromarray(rng.integers(0, 255, (size[1], size[0], 3), dtype=np.uint8))
    p = tmp_path / name
    if exif_orientation:
        ex = Image.Exif()
        ex[0x0112] = exif_orientation
        img.save(p, exif=ex.tobytes())
    else:
        img.save(p)
    return p


def _box(x, y, w, h, conf):
    return {"x": x, "y": y, "width": w, "height": h, "confidence": conf}


# ── record ───────────────────────────────────────────────────────────────────

def test_record_replays_analyze_on_one_forward_pass(tmp_path, monkeypatch):
    import pipeline as pl

    monkeypatch.setattr(pl, "_variance_of_laplacian", lambda _img, max_side=320: 999.0)
    monkeypatch.setattr(pl, "FOLD_WHOLE_FRAME_VOTE", True)
    path = _save(tmp_path, (400, 300))
    big = _box(30, 30, 200, 150, 0.9)       # padded crop 240x180
    small = _box(300, 200, 40, 40, 0.3)     # padded crop 48x48
    # Two crops say nutrient, the frame says healthy: the vote is nutrient.
    pipe = _pipe([big, small], {(240, 180): "nutrient_deficiency",
                                (48, 48): "nutrient_deficiency", (400, 300): "healthy"})
    row = crop_gap.record_photo(pipe, path, upload_max_side=1024)

    kinds = [m["kind"] for m in row["members"]]
    assert kinds == ["crop", "crop", "whole"]
    assert row["members"][-1]["batched"] is True
    assert row["members"][0]["det_conf"] == pytest.approx(0.9)   # confidence-ranked
    assert row["members"][0]["area_frac"] == pytest.approx(200 * 150 / (400 * 300))
    assert row["members"][1]["crop_wh"] == [48, 48]
    assert row["members"][1]["upscale"] == pytest.approx(224 / 48, rel=1e-3)
    assert row["served"]["class_name"] == "nutrient_deficiency"
    assert row["served"]["reason"] is None
    assert row["whole_orig"] is None                     # no resize at 400 px
    # One detector call and one batch: analyze was answered from the recording.
    assert pipe.detector.calls == 1
    assert pipe.classifier.batch_calls == 1
    # The injected methods are gone again.
    assert "detect" not in vars(pipe.detector)
    assert "classify_batch" not in vars(pipe.classifier)


def test_record_keeps_members_when_the_blur_gate_abstains(tmp_path, monkeypatch):
    import pipeline as pl

    monkeypatch.setattr(pl, "_variance_of_laplacian", lambda _img, max_side=320: 1.0)
    path = _save(tmp_path)
    pipe = _pipe([_box(10, 10, 200, 150, 0.9)], {})
    row = crop_gap.record_photo(pipe, path, upload_max_side=1024)
    assert row["served"]["scored"] == "__ABSTAIN__"
    assert row["served"]["reason"] == "image_quality"
    assert [m["kind"] for m in row["members"]][0] == "crop"   # counterfactual vote kept


def test_record_no_detection_uses_the_unbatched_frame(tmp_path, monkeypatch):
    import pipeline as pl

    monkeypatch.setattr(pl, "_variance_of_laplacian", lambda _img, max_side=320: 999.0)
    path = _save(tmp_path)
    pipe = _pipe([], {(400, 300): "leaf_spot"})
    row = crop_gap.record_photo(pipe, path, upload_max_side=1024)
    assert row["members"] == [{"kind": "whole", "batched": False,
                               "probs": row["whole_alone"], "ood": None}]
    assert row["served"]["class_name"] == "leaf_spot"
    assert row["n_detections"] == 0


def test_replay_refuses_a_batch_it_did_not_record(tmp_path, monkeypatch):
    from PIL import Image

    import pipeline as pl

    monkeypatch.setattr(pl, "_variance_of_laplacian", lambda _img, max_side=320: 999.0)
    pipe = _pipe([_box(10, 10, 200, 150, 0.9)], {})
    img = Image.new("RGB", (400, 300))
    stage1 = pipe.detector.detect(img)
    with pytest.raises(RuntimeError, match="differs from recorded"):
        crop_gap.served_with_recorded(pipe, img, stage1, [Image.new("RGB", (5, 5))], [],
                                      pipe.classifier.classify(img))
    assert "classify_batch" not in vars(pipe.classifier)


def test_load_photo_matches_app_upload_and_exif(tmp_path):
    p = _save(tmp_path, (2000, 1001))
    original, upload, orient = crop_gap.load_photo(p, 1024)
    assert original.size == (2000, 1001)
    assert upload.size == (1024, int(1001 * 1024 / 2000))    # floor-rounded
    assert orient == 1
    q = _save(tmp_path, (300, 100), name="r.jpg", exif_orientation=6)
    original, upload, orient = crop_gap.load_photo(q, 1024)
    assert orient == 6
    assert original.size == (100, 300) == upload.size        # turned upright


# ── report ───────────────────────────────────────────────────────────────────

def _vec(top: str, p: float = 0.8) -> list[float]:
    d = _probs(top, p)
    return [d[n] for n in NAMES]


def _row(y, group, crops, whole, *, alone=None, orig=None, served=None, reason=None,
         n_det=None):
    members = [{"kind": "crop", "det_conf": c[2], "area_frac": c[1], "aspect": 1.0,
                "upscale": c[3] if len(c) > 3 else 1.0, "probs": _vec(*c[0])} for c in crops]
    members.append({"kind": "whole", "batched": bool(crops), "probs": _vec(*whole)})
    return {
        "item": f"{y}/{group}.jpg", "y": y, "group": group, "group_from_manifest": True,
        "n_detections": len(crops) if n_det is None else n_det, "size_fallback": False,
        "whole_alone": _vec(*(alone or whole)),
        "whole_orig": _vec(*orig) if orig else None,
        "members": members,
        "served": {"class_name": served, "scored": served if reason is None else "__ABSTAIN__",
                   "reason": reason, "abstained": reason is not None},
    }


def _payload(rows):
    return {"schema": crop_gap.SCHEMA, "bundle": {"model_version": "t"},
            "class_names": NAMES, "temperature": 1.0, "upload_max_side": 1024,
            "fold_whole_frame_vote": True, "max_crops": 4, "resize_target": 224,
            "selection": {"eval_dir": "x", "manifest": "", "split_hint": "", "provenance": "",
                          "eval_through_version": None},
            "rows": rows}


ND, H, LS = "nutrient_deficiency", "healthy", "leaf_spot"


def _rows():
    return [
        # 0 lost: one tiny low-confidence crop outvotes the frame.
        _row(ND, "f0", [((H, 0.95), 0.01, 0.2), ((ND, 0.5), 0.3, 0.9)], (ND, 0.5),
             served=H),
        # 1 lost: one crop right, three wrong at decent size -> dilution.
        _row(ND, "f1", [((H, 0.9), 0.2, 0.9), ((H, 0.9), 0.2, 0.9), ((ND, 0.6), 0.2, 0.9)],
             (ND, 0.5), served=H),
        # 2 lost: every crop wrong, big crops -> context.
        _row(ND, "f2", [((H, 0.9), 0.3, 0.9)], (ND, 0.6), served=H),
        # 3 lost: every crop wrong, upscaled -> lowres.
        _row(ND, "f3", [((H, 0.9), 0.06, 0.9, 3.0)], (ND, 0.6), served=H),
        # 4 won: frame wrong, crops fix it.
        _row(LS, "f4", [((LS, 0.95), 0.2, 0.9), ((LS, 0.95), 0.2, 0.9)], (H, 0.6), served=LS),
        # 5 gate: vote right, blur abstained.
        _row(LS, "f5", [((LS, 0.9), 0.2, 0.9)], (LS, 0.9), served="unknown",
             reason="image_quality"),
        # 6 upload step loses it: original right, upload wrong.
        _row(H, "f6", [((LS, 0.9), 0.2, 0.9)], (LS, 0.9), orig=(H, 0.9), served=LS),
        # 7 no box, all right; same family as 6 (moves with it in the bootstrap).
        _row(H, "f6", [], (H, 0.9), served=H, n_det=0),
    ]


def test_steps_add_up_and_causes_are_attributed():
    rep = crop_gap.build_report(_payload(_rows()), n_boot=200)
    steps = rep["steps"]
    acc = [s["accuracy"][0] for s in steps]
    # S0..S4 correct rows: S0 7/8 (row 6 orig right), S1 6/8, S2 6/8, S3 3/8, S4 2/8.
    assert acc == pytest.approx([7 / 8, 6 / 8, 6 / 8, 3 / 8, 2 / 8])
    assert sum(s["delta_vs_prev"][0] for s in steps[1:]) == pytest.approx(acc[-1] - acc[0])
    assert rep["total_delta"]["all"][0] == pytest.approx(acc[-1] - acc[0])
    assert steps[3]["lost"] == 4 and steps[3]["won"] == 1
    c = rep["causes"]
    assert c["lost:small_or_lowconf"]["all"]["rows"] == 1
    assert c["lost:dilution"]["all"]["rows"] == 1
    assert c["lost:all_crops_wrong_context"]["all"]["rows"] == 1
    assert c["lost:all_crops_wrong_lowres"]["all"]["rows"] == 1
    assert c["won:crops_fix"]["all"]["rows"] == 1
    assert c["gate:image_quality"]["all"]["rows"] == 1
    assert c["lost:dilution"][ND]["rate"][0] == pytest.approx(0.25)
    assert rep["consistency"]["vote_vs_served_class_mismatch"] == 0
    assert rep["instrument"]["n_families"] == 7
    assert rep["detector"][H]["no_box_rate"][0] == pytest.approx(0.5)
    md = crop_gap.render_markdown(rep)
    assert "HYPOTHESES" in md and "lost:dilution" in md


def test_frame_only_rule_recovers_the_vote_losses():
    rep = crop_gap.build_report(_payload(_rows()), n_boot=200)
    sims = rep["simulated_rules"]
    cur = sims["current (equal mean, frame weight 1)"]
    assert cur["delta_accuracy"][0] == 0.0 and cur["changed_rows"] == 0
    frame = sims["frame only (batched member)"]
    # Frame-only wins rows 0-3 back and loses row 4: +3 of 8.
    assert frame["delta_accuracy"][0] == pytest.approx(3 / 8)
    small = sims["crops area>=0.02 + frame"]
    assert small["changed_rows"] >= 1


def test_macro_f1_matches_the_hand_count():
    y = np.array([0, 0, 3, 3, 1])
    p = np.array([0, 3, 3, 3, -1])
    b = crop_gap.Boot(np.array(["a", "b", "c", "d", "e"], dtype=object), 50)
    # gray_mold: tp1 fn1 fp0 -> 2/3; leaf_spot: tp2 fp1 -> 4/5. Mean 0.7333.
    assert b.macro_f1(y, p, NAMES)[0] == pytest.approx((2 / 3 + 4 / 5) / 2)


def test_bootstrap_resamples_families_not_rows():
    groups = np.array(["a", "a", "b", "c"], dtype=object)
    b = crop_gap.Boot(groups, 300, seed=1)
    assert b.n_families == 3
    assert np.array_equal(b.W[:, 0], b.W[:, 1])
    assert np.allclose(b.W.sum(axis=1) - b.W[:, 1], 3)   # 3 family draws per replicate


def test_calibrate_matches_the_server_temperature():
    from pipeline import _apply_temperature

    d = _probs("leaf_spot", 0.6)
    ours = crop_gap.calibrate(np.array([[d[n] for n in NAMES]]), 1.7)[0]
    theirs = _apply_temperature(d, 1.7)
    assert ours == pytest.approx([theirs[n] for n in NAMES])


def test_record_cli_keeps_unseen_rows_with_families_and_reports(tmp_path, monkeypatch):
    """The glue: manifest provenance filter + families -> rows.json -> report."""
    import csv
    import json

    import classifier
    import pipeline as pl
    from tools import paired_eval

    monkeypatch.setattr(pl, "_variance_of_laplacian", lambda _img, max_side=320: 999.0)
    tree = tmp_path / "supp"
    for cls, stem in ((ND, "n1"), (ND, "n2"), (H, "h1"), (H, "old")):
        (tree / cls).mkdir(parents=True, exist_ok=True)
        _save(tree / cls, (400, 300), name=f"{stem}.jpg")
    man = tmp_path / "manifest.csv"
    with open(man, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=["filename", "class", "provenance", "split_hint",
                                          "first_seen_model_version", "capture_family_id"])
        w.writeheader()
        w.writerow({"filename": f"{ND}/n1.jpg", "class": ND, "provenance": "p",
                    "split_hint": "eval_ok", "first_seen_model_version": "never",
                    "capture_family_id": "famA"})
        w.writerow({"filename": f"{ND}/n2.jpg", "class": ND, "provenance": "p",
                    "split_hint": "eval_ok", "first_seen_model_version": "never",
                    "capture_family_id": "famA"})
        w.writerow({"filename": f"{H}/h1.jpg", "class": H, "provenance": "p",
                    "split_hint": "eval_ok", "first_seen_model_version": "2.7.6",
                    "capture_family_id": "famB"})
        w.writerow({"filename": f"{H}/old.jpg", "class": H, "provenance": "p",
                    "split_hint": "eval_ok", "first_seen_model_version": "2.7.5",
                    "capture_family_id": "famC"})

    pipe = _pipe([_box(30, 30, 200, 150, 0.9)], {(400, 300): ND})
    monkeypatch.setattr(paired_eval, "_load_bundle_binding",
                        lambda _b, **_k: {"bound": True, "classifier_path": tmp_path / "c.onnx",
                                          "model_version": "2.7.5"})
    monkeypatch.setattr(classifier, "DiseaseClassifier", lambda *_a, **_k: StubClassifier({}))
    monkeypatch.setattr(crop_gap, "_worker_init",
                        lambda *_a: crop_gap._WORKER.__setitem__("pipe", pipe))
    out = tmp_path / "rows.json"
    crop_gap.main(["record", "--bundle", str(tmp_path), "--eval-dir", str(tree),
                   "--manifest", str(man), "--split-hint", "eval_ok",
                   "--eval-through-version", "2.7.5", "--out", str(out)])
    payload = json.loads(out.read_text())
    items = [r["item"] for r in payload["rows"]]
    assert items == [f"{H}/h1.jpg", f"{ND}/n1.jpg", f"{ND}/n2.jpg"]   # 2.7.5-seen row dropped
    assert [r["group"] for r in payload["rows"]] == ["famB", "famA", "famA"]
    assert payload["bundle"] == {"bound": True, "model_version": "2.7.5"}
    assert payload["temperature"] == 1.0 and payload["max_crops"] == 4
    rep = crop_gap.build_report(payload, n_boot=100)
    assert rep["instrument"]["n_rows"] == 3 and rep["instrument"]["n_families"] == 2
    assert rep["per_class_n"][ND] == {"rows": 2, "families": 1}


def test_derive_manifest_reads_the_runs_own_stamps():
    published = [
        {"filename": "a/1.jpg", "first_seen_model_version": "", "capture_family_id": ""},
        {"filename": "a/2.jpg", "first_seen_model_version": "", "capture_family_id": "f"},
        {"filename": "a/3.jpg", "first_seen_model_version": "", "capture_family_id": ""},
        {"filename": "a/4.jpg", "first_seen_model_version": "never", "capture_family_id": "g"},
    ]
    stamped = [{"filename": "a/1.jpg", "first_seen_model_version": "2.7.5"},
               {"filename": "a/2.jpg", "first_seen_model_version": ""}]
    out, tally = crop_gap.derive_manifest(published, stamped)
    assert [r["first_seen_model_version"] for r in out] == ["2.7.5", "never", "never", "never"]
    assert [r["first_seen_source"] for r in out] == [
        "run_stamp", "run_held_out", "absent_from_run", "published"]
    assert [r["capture_family_id"] for r in out] == ["solo:a/1.jpg", "f", "solo:a/3.jpg", "g"]
    assert published[0]["capture_family_id"] == ""          # input untouched
    assert tally == {"run_stamp": 1, "run_held_out": 1, "absent_from_run": 1, "published": 1}


def test_sweep_reuses_one_detection_rebatches_frame_and_matches_runtime(tmp_path):
    from PIL import Image

    boxes = [_box(80, 80, 100, 100, .9), _box(200, 80, 90, 90, .7)]
    pipe = _pipe(boxes, {}, temperature=0.83)
    img = Image.open(_save(tmp_path)).convert("RGB")
    batches = []

    def classify(images):
        batches.append([im.size for im in images])
        # Batch-sensitive frame. Every margin must see its own frame prediction.
        frame = H if images[0].width == 120 else LS
        return [{"all_probs": _probs(top)} for top in (ND, ND, frame)]

    pipe.classifier.classify_batch = classify
    grid = crop_gap.sweep_grid(pipe, [0, .15, .3, .5])
    scores = crop_gap.sweep_photo(pipe, img, grid)
    assert pipe.detector.calls == 1 and len(grid) == 12
    assert [b[0] for b in batches] == [(120, 120), (150, 150), (180, 180), (220, 220)]
    assert all(len(b) == 3 and b[-1] == img.size for b in batches)
    assert [NAMES[i] for i in np.argmax(scores, axis=1)] == [ND, H, H] + [ND, LS, LS] * 3
    for (margin, vote), score in zip(grid, scores, strict=True):
        pipe.context_margin, pipe.vote = margin, vote
        _, result = pipe._pick_primary(img, boxes)
        assert score == [result["all_probs"][k] for k in NAMES]
    assert crop_gap.sweep_grid(pipe, [0, .5])[0] == (pipe.context_margin, pipe.vote)


def test_no_detection_sweep_and_per_image_resume(tmp_path, monkeypatch):
    pipe = _pipe([], {})
    monkeypatch.setitem(crop_gap._WORKER, "pipe", pipe)
    image = _save(tmp_path)
    job = (image, 1024, crop_gap.sweep_grid(pipe, [0, .3]), tmp_path)
    scores, hit = crop_gap._worker_sweep(job)
    assert not hit and scores == [_vec(H)] * 6
    assert crop_gap._worker_sweep(job) == (scores, True)
    assert pipe.detector.calls == pipe.classifier.single_calls == 1
    assert pipe.classifier.batch_calls == 0
    _save(tmp_path, size=(280, 280))  # same path, different content
    assert not crop_gap._worker_sweep(job)[1]
    assert pipe.detector.calls == 2


def test_sweep_reports_paired_metrics_and_reselects_without_the_test_family():
    # The only improvement comes from f0. Training on all other families ties,
    # so f0 must always be scored using the incumbent.
    rows = crop_gap.Rows(_payload(_rows()))
    perfect = np.eye(len(NAMES))[rows.y]
    base = perfect.copy()
    base[0] = _vec(H)
    base[6] = _vec(LS)
    better = base.copy()
    better[0] = _vec(ND)
    report = crop_gap.sweep_report(rows, {"zero": base, "larger": better},
                                   crop_gap.Boot(rows.groups, 100, seed=3))
    scores = report["metrics"]
    assert report["n_families"] == 7 and len(report["fold_picks"]) == 25
    assert scores["accuracy"]["larger"]["delta"][0] == 1 / 8
    assert scores["accuracy"]["CV selected"]["delta"] == [0, 0, 0]
    assert scores["R healthy"]["zero"]["estimate"][0] == .5
    assert scores["P healthy"]["zero"]["estimate"][0] == .5
    assert scores["fire"]["zero"]["estimate"][0] == .5
    assert scores["to healthy " + ND]["zero"]["estimate"][0] == .25
    assert scores["to healthy leaf_scorch_underwatering"]["zero"]["estimate"] is None
    assert scores["macro_f1"]["zero"]["estimate"][0] == pytest.approx((6/7 + 4/5 + .5)/3)
