"""tools/dataset_round.py: one supplement collection round.

Screening drops only objective defects.

The harness ships standalone in the collection task archive, so it carries
copies of the server's gates; these tests are what keeps the copies honest.
Its colour buckets only order the review queue, so the tests pin their
direction on drawn leaves, not exact values.
"""

from __future__ import annotations

import csv
import json

import numpy as np
import pytest
from PIL import Image, ImageDraw, ImageFilter

import pipeline
from tools import dataset_round as sc
from tools import filter_supplement as fs

GREEN = (46, 125, 50)
BROWN = (120, 72, 30)


def _leaf(size=(640, 480), *, rim=0, spots=0, brown_body=False, seed=0) -> Image.Image:
    """A textured green ellipse on grey: a brown margin ``rim`` px wide, ``spots``
    interior lesions, or a mostly brown blade. Texture keeps it above the blur floor."""
    rng = np.random.default_rng(seed)
    img = Image.new("RGB", size, (200, 200, 200))
    d = ImageDraw.Draw(img)
    # Seed-dependent size and position: differently seeded leaves must be
    # different photos to pHash in every rotation and mirror the gate checks.
    bw, bh = int(size[0] * rng.uniform(0.45, 0.8)), int(size[1] * rng.uniform(0.45, 0.8))
    x0, y0 = int(rng.integers(10, size[0] - bw - 10)), int(rng.integers(10, size[1] - bh - 10))
    box = (x0, y0, x0 + bw, y0 + bh)
    d.ellipse(box, fill=BROWN if brown_body else GREEN)
    if rim:
        d.ellipse(box, outline=BROWN, width=rim)
    for _ in range(spots):
        x = int(rng.integers(x0 + bw // 4, x0 + 3 * bw // 4))
        y = int(rng.integers(y0 + bh // 4, y0 + 3 * bh // 4))
        d.ellipse((x - 9, y - 9, x + 9, y + 9), fill=BROWN)
    noise = rng.integers(-18, 18, size=(size[1], size[0], 3))
    return Image.fromarray(np.clip(np.asarray(img, dtype=np.int16) + noise, 0, 255).astype(np.uint8))


def _save(root, cls, name, img, boxes=None):
    path = root / cls / name
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path, quality=92)
    if boxes is not None:
        path.with_suffix(".txt").write_text(
            "".join(f"0 {cx} {cy} {w} {h}\n" for cx, cy, w, h in boxes), encoding="utf-8")
    return path


def test_shared_gates_match_the_server():
    assert sc.COLLECTION_MIN_SIDE == fs.COLLECTION_MIN_SIDE
    assert sc.BLUR_LAPLACIAN_FLOOR == pipeline.BLUR_LAPLACIAN_FLOOR
    assert sc.BLUR_DOWNSCALE == pipeline.BLUR_DOWNSCALE
    assert sc.PHASH_MAX_HAMMING == fs.PHASH_MAX_HAMMING


def test_head_classes_match_the_classifier():
    import classifier

    assert sc.HEAD_CLASSES == tuple(classifier.DEFAULT_CLASS_NAMES)


@pytest.mark.parametrize("seed", range(4))
def test_blur_metric_is_the_servers(seed):
    img = _leaf(seed=seed).filter(ImageFilter.GaussianBlur(seed))
    assert sc.variance_of_laplacian(img) == pytest.approx(pipeline._variance_of_laplacian(img), rel=1e-6)


def test_parse_yolo_reads_boxes_polygons_and_flags_bad_rows():
    boxes, ok = sc.parse_yolo("0 0.5 0.5 0.4 0.2\n0 0.1 0.1 0.3 0.1 0.3 0.4 0.1 0.4\n")
    assert ok and len(boxes) == 2
    assert boxes[1] == pytest.approx((0.2, 0.25, 0.2, 0.3))
    _, ok = sc.parse_yolo("0 0.9 0.9 0.5 0.5\n")
    assert not ok  # runs off the frame


def test_buckets_point_the_right_way():
    def bucket(cls, img):
        return sc.bucket_for(cls, sc.colour_measures(img, []))

    assert bucket("leaf_scorch_underwatering", _leaf(rim=6)) == "early_fast"
    assert bucket("leaf_scorch_underwatering", _leaf(brown_body=True, rim=4)) in {"late", "no_leaf_found"}
    assert bucket("leaf_scorch_underwatering", _leaf()) == "no_visible_damage"
    assert bucket("leaf_spot", _leaf(spots=8)) == "spots_fast"
    assert bucket("healthy", _leaf()) == "clean"
    assert bucket("healthy", _leaf(rim=6)) == "scorch_candidate"


def test_drops_only_objective_defects(tmp_path):
    root = tmp_path / "batch"
    _save(root, "leaf_scorch_underwatering", "a_early.jpg", _leaf(rim=6), [(0.5, 0.5, 0.8, 0.8)])
    _save(root, "leaf_scorch_underwatering", "b_copy.jpg", _leaf(rim=6), [(0.5, 0.5, 0.8, 0.8)])
    _save(root, "leaf_scorch_underwatering", "c_small.jpg", _leaf(size=(300, 240), rim=4, seed=1))
    _save(root, "leaf_spot", "d_blurry.jpg", _leaf(spots=8, seed=2).filter(ImageFilter.GaussianBlur(8)))
    _save(root, "healthy", "e_plain.jpg", _leaf(seed=3))
    _save(root, "leaf_spot", "f_spots.jpg", _leaf(spots=8, seed=4), [(0.5, 0.5, 0.8, 0.8)])
    (root / "leaf_spot" / "g_corrupt.jpg").write_bytes(b"not a jpeg")
    rows = {r["filename"]: r for r in sc.screen(root, workers=2)}
    assert rows["leaf_scorch_underwatering/a_early.jpg"]["verdict"] == "keep"
    assert rows["leaf_scorch_underwatering/b_copy.jpg"]["verdict"] == "drop:dup_in_batch"
    assert rows["leaf_scorch_underwatering/b_copy.jpg"]["dup_of"] == "leaf_scorch_underwatering/a_early.jpg"
    assert rows["leaf_scorch_underwatering/c_small.jpg"]["verdict"] == "drop:too_small"
    assert rows["leaf_spot/d_blurry.jpg"]["verdict"] == "drop:blurry"
    assert rows["leaf_spot/g_corrupt.jpg"]["verdict"] == "drop:corrupt"
    # Normal photos are never dropped, whatever their bucket.
    assert rows["healthy/e_plain.jpg"]["verdict"] == "keep"
    assert rows["leaf_spot/f_spots.jpg"]["verdict"] == "keep"
    # A stratum that needs boxes and has none is flagged, not dropped.
    assert "needs_boxes" in rows["leaf_scorch_underwatering/c_small.jpg"]["flags"]
    assert rows["leaf_spot/f_spots.jpg"]["flags"] == ""


def test_copy_under_another_class_is_a_label_contradiction(tmp_path):
    root = tmp_path / "batch"
    _save(root, "healthy", "same_photo.jpg", _leaf(rim=6, seed=5))
    _save(root, "leaf_scorch_underwatering", "same_photo.jpg", _leaf(rim=6, seed=5))
    rows = {r["filename"]: r for r in sc.screen(root, workers=1)}
    assert rows["leaf_scorch_underwatering/same_photo.jpg"]["verdict"] == "drop:dup_other_class"
    assert rows["healthy/same_photo.jpg"]["verdict"] == "keep"
    assert "dup_in_other_class" in rows["healthy/same_photo.jpg"]["flags"]


def test_rotated_copy_of_a_reference_is_dropped(tmp_path):
    ref = tmp_path / "v8"
    _save(ref, "leaf_scorch_underwatering", "ls_0001.jpg", _leaf(rim=6, seed=7))
    root = tmp_path / "batch"
    _save(root, "leaf_scorch_underwatering", "rotated.jpg", _leaf(rim=6, seed=7).rotate(90, expand=True))
    _save(root, "leaf_scorch_underwatering", "other.jpg", _leaf(spots=5, rim=3, seed=8))
    rows = {r["filename"]: r for r in sc.screen(root, against=[ref], workers=2)}
    assert rows["leaf_scorch_underwatering/rotated.jpg"]["verdict"] == "drop:dup_of_reference"
    assert rows["leaf_scorch_underwatering/other.jpg"]["verdict"] == "keep"


def _busy(seed: int) -> Image.Image:
    """A leaf scene with photo-like clutter: SIFT needs corners, drawn ellipses have few."""
    rng = np.random.default_rng(seed)
    img = _leaf(rim=6, spots=4, seed=seed)
    d = ImageDraw.Draw(img)
    for _ in range(400):
        x, y = int(rng.integers(0, 630)), int(rng.integers(0, 470))
        s = int(rng.integers(3, 12))
        colour = tuple(int(c) for c in rng.integers(0, 255, 3))
        if rng.random() < 0.5:
            d.rectangle((x, y, x + s, y + s), fill=colour)
        else:
            d.line((x, y, x + s, y + s // 2), fill=colour, width=2)
    return img


def test_sift_drops_a_crop_and_keeps_an_unrelated_photo(tmp_path):
    ref = tmp_path / "v8"
    original = _busy(60)
    _save(ref, "leaf_scorch_underwatering", "ls_0002.jpg", original)
    root = tmp_path / "batch"
    # A crop survives pHash (it shifts the low frequencies) but not SIFT + RANSAC.
    _save(root, "leaf_scorch_underwatering", "crop.jpg", original.crop((60, 50, 600, 460)).resize((640, 486)))
    _save(root, "leaf_scorch_underwatering", "other.jpg", _busy(61))
    rows = {r["filename"]: r for r in sc.screen(root, against=[ref], sift=True, workers=1)}
    assert rows["leaf_scorch_underwatering/crop.jpg"]["verdict"] == "drop:dup_of_reference"
    assert "sift" in rows["leaf_scorch_underwatering/crop.jpg"]["dup_of"]
    assert rows["leaf_scorch_underwatering/other.jpg"]["verdict"] == "keep"
    assert "possible_copy_of_reference" not in rows["leaf_scorch_underwatering/other.jpg"]["flags"]


def test_benchmark_leak_and_synthetic_cap_stop_the_run(tmp_path):
    bench = tmp_path / "bench"
    _save(bench, "leaf_scorch_underwatering", "b1.jpg", _leaf(rim=6, seed=9))
    root = tmp_path / "batch"
    _save(root, "leaf_scorch_underwatering", "leak.jpg", _leaf(rim=6, seed=9))
    out = tmp_path / "report" / "r"
    assert sc.main(["screen", "--root", str(root), "--out", str(out), "--bench", str(bench), "--workers", "1"]) == 2
    assert json.loads(out.with_suffix(".json").read_text())["verdicts"] == {"drop:bench_leak": 1}

    root2 = tmp_path / "batch2"
    for i in range(3):
        _save(root2, "leaf_spot", f"real_{i}.jpg", _leaf(spots=6, seed=20 + i))
    _save(root2, "leaf_spot", "syn_0.jpg", _leaf(spots=6, seed=30))
    out2 = tmp_path / "report" / "r2"
    assert sc.main(["screen", "--root", str(root2), "--out", str(out2), "--workers", "1"]) == 3  # 1 of 4 > 5 %
    with out2.with_suffix(".csv").open(encoding="utf-8") as fh:
        rows = {r["filename"]: r for r in csv.DictReader(fh)}
    assert rows["leaf_spot/syn_0.jpg"]["split_hint"] == "train_only"  # synthetic never grades
    assert rows["leaf_spot/real_0.jpg"]["split_hint"] == "eval_ok"
    assert not out2.with_suffix(".csv").read_bytes().startswith(b"\xef\xbb\xbf")  # no BOM


def test_meta_adds_columns_and_filters_only_with_where(tmp_path):
    root = tmp_path / "supp"
    _save(root, "healthy", "hl_1.jpg", _leaf(rim=6, seed=40))
    _save(root, "healthy", "hl_2.jpg", _leaf(seed=41))
    meta = tmp_path / "manifest.csv"
    meta.write_text("﻿filename,hn_kind,capture_family_id\nhealthy/hl_1.jpg,boundary,fam_a\n",
                    encoding="utf-8")
    all_rows = sc.screen(root, meta=sc._read_meta(meta, []), workers=1)
    assert len(all_rows) == 2  # an unlisted photo is still screened
    only = sc.screen(root, meta=sc._read_meta(meta, ["hn_kind=boundary"]), meta_filters=True, workers=1)
    assert [r["filename"] for r in only] == ["healthy/hl_1.jpg"]
    assert only[0]["capture_family_id"] == "fam_a" and only[0]["meta_hn_kind"] == "boundary"


# ── harvest helpers ─────────────────────────────────────────────────────


def test_page_key_folds_a_post_to_one_family():
    assert sc.page_key("https://www.reddit.com/r/plantclinic/comments/abc12/why/?utm=1") == "reddit:abc12"
    assert sc.page_key("https://old.reddit.com/r/houseplants/comments/abc12/") == "reddit:abc12"
    assert sc.page_key("https://gardening.stackexchange.com/questions/55047/brown-tips") == "stackexchange:gardening:55047"
    assert sc.page_key("https://gardening.stackexchange.com/q/55047") == "stackexchange:gardening:55047"
    assert sc.page_key("https://www.example.com/blog/tips/#top") == "example.com/blog/tips"
    assert sc.page_key("") == ""


def test_used_pages_reads_manifests_and_meta(tmp_path):
    man = tmp_path / "manifest.csv"
    man.write_text("filename,source_url\na/x.jpg,https://gardening.stackexchange.com/questions/7\n", encoding="utf-8")
    meta = tmp_path / "meta.jsonl"
    meta.write_text(json.dumps({"filename": "a/y.jpg", "page_url": "https://reddit.com/r/p/comments/zz9/t"}) + "\n")
    assert sc.used_pages([man, meta]) == {"stackexchange:gardening:7", "reddit:zz9"}


def test_se_body_images_keeps_order_dedups_and_caps():
    body = ('<p><img src="https://i.sstatic.net/aB1.jpg"></p><img alt="x" src="https://i.stack.imgur.com/cD2.png">'
            '<img src="https://i.sstatic.net/aB1.jpg"><img src="https://example.com/e.jpg">'
            '<img src="https://i.sstatic.net/eF3.jpeg"><img src="https://i.sstatic.net/gH4.webp">')
    assert sc.se_body_images(body) == ["https://i.sstatic.net/aB1.jpg", "https://i.stack.imgur.com/cD2.png",
                                       "https://i.sstatic.net/eF3.jpeg"]


def test_save_image_keeps_real_images_only(tmp_path):
    import io

    buf = io.BytesIO()
    _leaf(seed=3).save(buf, format="PNG")
    out = sc._save_image(buf.getvalue(), tmp_path / "c" / "one")
    assert out is not None and out.suffix == ".png" and out.exists()
    assert sc._save_image(b"<html>" + b" " * 9000, tmp_path / "c" / "two") is None
    assert sc._save_image(buf.getvalue()[:100], tmp_path / "c" / "three") is None


# ── sheets, briefs, boxes ───────────────────────────────────────────────


def _photo_tree(tmp_path, n=5):
    root = tmp_path / "raw"
    (root / "leaf_scorch_underwatering").mkdir(parents=True)
    for i in range(n):
        _leaf(seed=i).save(root / "leaf_scorch_underwatering" / f"p{i}.jpg", quality=92)
    return root


def test_sheets_number_every_photo(tmp_path):
    root = _photo_tree(tmp_path)
    assert sc.main(["sheets", "--root", str(root), "--out", str(tmp_path / "sh"), "--per-sheet", "4",
                    "--prefix", "R"]) == 0
    rows = list(sc._read_csv(tmp_path / "sh" / "index.csv"))
    assert [r["id"] for r in rows] == ["R001", "R002", "R003", "R004", "R005"]
    assert {r["sheet"] for r in rows} == {"sheet_001.jpg", "sheet_002.jpg"}
    assert (tmp_path / "sh" / "sheet_002.jpg").exists()


def test_briefs_fill_their_paths(capsys):
    for name in sc.BRIEFS:
        assert sc.main(["brief", name, "--dir", "/work/x"]) == 0
        text = capsys.readouterr().out
        assert "/work/x" in text and "{dir}" not in text and "{tool}" not in text


def _work(tmp_path, root, rel, boxes):
    work = tmp_path / "boxes"
    (work / "work").mkdir(parents=True, exist_ok=True)
    sc._work_save(work, {"pid": "p_001", "filename": rel, "path": str(root / rel), "w": 640, "h": 480,
                         "hints": "", "boxes": boxes, "start_boxes": boxes, "status": None, "note": ""})
    return work


def test_box_editor_round_trip_and_export(tmp_path):
    root = _photo_tree(tmp_path, 1)
    rel = "leaf_scorch_underwatering/p0.jpg"
    work = _work(tmp_path, root, rel, [[10, 10, 40, 40], [5, 5, 6, 6.5]])
    sc.boxes_command(work, "del", "p_001", ["2"])
    sc.boxes_command(work, "add", "p_001", ["60", "70", "50", "20"])  # corners in any order
    sc.boxes_command(work, "edit", "p_001", ["1", "12", "10", "40", "42"])
    with pytest.raises(SystemExit):
        sc.boxes_command(work, "add", "p_001", ["1", "1", "1.5", "1.5"])  # under 1 % of the photo
    assert "p_001_full.jpg" in sc.boxes_command(work, "show", "p_001", [])
    assert "zoom_" in sc.boxes_command(work, "zoom", "p_001", ["0", "0", "50", "50"])
    sc.boxes_command(work, "done", "p_001", ["complete", "two", "leaves"])
    d = sc._work_load(work, "p_001")
    assert d["boxes"] == [[12.0, 10.0, 40.0, 42.0], [50.0, 20.0, 60.0, 70.0]] and d["status"] == "complete"
    summary = sc.boxes_export(work, tmp_path / "labels")
    boxes, ok = sc.parse_yolo((tmp_path / "labels" / rel).with_suffix(".txt").read_text())
    assert ok and summary["status"] == {"complete": 1}
    assert boxes[0] == pytest.approx((0.26, 0.26, 0.28, 0.32))


def test_unboxable_photo_goes_to_the_delete_list(tmp_path):
    root = _photo_tree(tmp_path, 1)
    rel = "leaf_scorch_underwatering/p0.jpg"
    work = _work(tmp_path, root, rel, [[10, 10, 40, 40]])
    with pytest.raises(SystemExit):
        sc.boxes_command(work, "done", "p_001", ["maybe"])
    sc.boxes_command(work, "done", "p_001", ["unboxable", "tangled"])
    sc.boxes_export(work, tmp_path / "labels")
    assert not (tmp_path / "labels" / rel).with_suffix(".txt").exists()
    assert (tmp_path / "labels" / "delete_labels.txt").read_text().split() == ["leaf_scorch_underwatering/p0.txt"]


def test_draft_boxes_merge_full_frame_mirror_and_tiles():
    class FakeDetector:
        def detect(self, im):  # one leaf box in whatever frame it is shown
            w, h = im.size
            return {"detections": [{"x": int(w * 0.3), "y": int(h * 0.3), "width": int(w * 0.2),
                                    "height": int(h * 0.2), "confidence": 0.9}]}

    from detector import nms

    boxes = sc.draft_boxes(Image.new("RGB", (1000, 800)), FakeDetector(), nms)
    assert boxes and all(b[4] == 0.9 for b in boxes)
    assert any(abs(b[0] - 300) <= 2 and abs(b[2] - 500) <= 2 for b in boxes)  # the full-frame leaf survives NMS


# ── merge and build ─────────────────────────────────────────────────────


def test_merge_applies_the_review_rules(tmp_path):
    root = _photo_tree(tmp_path, 4)
    files = [f"leaf_scorch_underwatering/p{i}.jpg" for i in range(4)]
    page_a = "https://gardening.stackexchange.com/questions/1"
    meta = [{"filename": files[0], "page_url": page_a}, {"filename": files[1], "page_url": page_a + "/slug"},
            {"filename": files[2], "page_url": "https://example.com/x"},
            {"filename": files[3], "page_url": "https://example.com/y"}]
    verdicts = [
        {"filename": files[0], "decision": "agreed", "stratum": "scorch, early/dull", "confidence": 0.9, "note": "a"},
        {"filename": files[1], "decision": "disputed", "stratum": "", "suggested_class": "healthy",
         "confidence": 0.95, "note": "b"},  # same question as files[0]: its train-only sibling leaves
        {"filename": files[2], "decision": "disputed", "stratum": "", "confidence": 0.9, "note": "c"},
        {"filename": files[3], "decision": "reject", "stratum": "", "confidence": 0.9, "note": "d"},
    ]
    summary = sc.merge_round(root, verdicts, meta, labels=None, batch="t", out=tmp_path / "m")
    rows = {r["filename"]: r for r in sc._read_csv(tmp_path / "m" / "manifest.csv")}
    assert set(rows) == {files[0], files[2]}
    assert rows[files[0]]["split_hint"] == "eval_ok" and rows[files[0]]["stratum"] == "scorch, early/dull"
    assert rows[files[2]]["split_hint"] == "train_only" and rows[files[2]]["confidence"] == "0.79"
    assert summary["dropped_train_only_siblings_of_eval_families"] == [files[1]]
    assert summary["stratum_families"] == {"scorch, early/dull": 1} and summary["rejected"] == 1


def test_build_relabels_adds_batches_and_refuses_clashes(tmp_path):
    prev = tmp_path / "v8"
    for cls in ("healthy", "leaf_scorch_underwatering"):
        (prev / cls).mkdir(parents=True)
    _leaf(seed=1).save(prev / "healthy" / "hl_1.jpg")
    _leaf(seed=2).save(prev / "healthy" / "hl_2.jpg")
    (prev / "manifest.csv").write_text("filename,class,role,hn_kind,split_hint,notes\n"
                                       "healthy/hl_1.jpg,healthy,hard_negative,boundary,train_only,\n"
                                       "healthy/hl_2.jpg,healthy,hard_negative,boundary,train_only,\n")
    patch = tmp_path / "patch.csv"
    patch.write_text("old_filename,new_filename,class,role,hn_kind,split_hint,relabeled_from,note\n"
                     "healthy/hl_1.jpg,leaf_scorch_underwatering/hl_1.jpg,leaf_scorch_underwatering,positive,,"
                     "train_only,healthy,early tip burn\n")
    root = _photo_tree(tmp_path, 1)
    labels = tmp_path / "labels" / "leaf_scorch_underwatering"
    labels.mkdir(parents=True)
    (labels / "p0.txt").write_text("0 0.5 0.5 0.2 0.2\n")
    batch = tmp_path / "b" / "manifest.csv"
    batch.parent.mkdir()
    batch.write_text("filename,class,split_hint\nleaf_scorch_underwatering/p0.jpg,leaf_scorch_underwatering,eval_ok\n")
    info = sc.build_revision(prev, [(batch, root, tmp_path / "labels")], tmp_path / "v9", relabel=patch, version="v9")
    rows = {r["filename"]: r for r in sc._read_csv(tmp_path / "v9" / "manifest.csv")}
    assert rows["leaf_scorch_underwatering/hl_1.jpg"]["relabeled_from"] == "healthy"
    assert rows["leaf_scorch_underwatering/hl_1.jpg"]["role"] == "positive"
    assert rows["leaf_scorch_underwatering/p0.jpg"]["provenance"] == "new_v9"
    assert (tmp_path / "v9" / "leaf_scorch_underwatering" / "hl_1.jpg").exists()
    assert (tmp_path / "v9" / "leaf_scorch_underwatering" / "p0.txt").exists()
    assert info["rows"] == 3 and info["relabeled"] == 1 and info["boundary_rows"] == 1
    with pytest.raises(SystemExit):  # an output folder that is not empty is never overwritten
        sc.build_revision(prev, [], tmp_path / "v9")
    with pytest.raises(SystemExit):  # a batch row that clashes with an existing file
        sc.build_revision(prev, [(batch, root, None), (batch, root, None)], tmp_path / "v9b")
