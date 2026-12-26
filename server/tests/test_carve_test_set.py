"""The T_v1 queue is derived from real-format exports, never from a label guess."""

import csv
import hashlib
import io
import json

import imagehash
import pytest
from PIL import Image, ImageDraw

from tests.test_export_training_bundle import (
    NOW,
    _community,
    _insert,
    _manifest,
    _members,
    _post,
    _textured,
    _training,
    ach,  # noqa: F401
    forum,  # noqa: F401
    labels,  # noqa: F401
    source_store,  # noqa: F401
)
from tools import carve_test_set as carve
from tools import export_training_bundle as exporter


def _scan(store, picture, *, correct=True, correction=None, out_of_head=None):
    receipt = store.issue_feedback_receipt(capture_pending=True)
    sid, created = store.store_sample(
        store.sanitize_training_image(picture), source="consented_scan",
        model_family="gamma", model_version="2.7.5", predicted_class="healthy",
        predicted_confidence=0.93, top_k=[], conformal_set=["healthy"], warnings=[],
        blur_bucket="sharp", detector_region_count=1, bbox_area_buckets=["large"],
        severity="unknown", review_status="auto_yes", consent_version="consent-v1",
        receipt=receipt,
    )
    assert created
    if correct is not None:
        assert store.apply_feedback(receipt, correct=correct, corrected_class=correction,
                                    out_of_head=out_of_head).updated
    return sid


def _supp(tmp_path, field="sha256", value="a" * 64):
    path = tmp_path / f"{field}.csv"
    path.write_text(f"filename,class,{field},first_seen_model_version\n"
                    f"healthy/old.jpg,healthy,{value},never\n")
    return path


def _rows(path):
    with path.open(newline="") as stream:
        return list(csv.DictReader(stream))


def test_review_only_explicit_in_head_feedback_from_both_paths(
        source_store, forum, labels, tmp_path, capsys):  # noqa: F811
    store = source_store
    confirmed = _scan(store, _textured(1))
    corrected = _scan(store, _textured(2), correct=False, correction="pests", out_of_head=False)
    _insert(store, _textured(3), "healthy")  # model-only auto_yes
    _scan(store, _textured(4), correct=False, correction="is_a_plant", out_of_head=True)
    _scan(store, _textured(5), correct=False, correction="other", out_of_head=False)
    _scan(store, _textured(6), correct=False)
    _scan(store, _textured(7), correct=False, correction="healthy", out_of_head=True)
    _post(forum, labels, "owner", consent=True, seed=12)
    receipt = store.issue_feedback_receipt(capture_pending=False)
    assert store.store_feedback_upload(
        receipt, store.sanitize_training_image(_textured(8)), correct=False,
        corrected_class="leaf_spot", correction_reason="wrong_class", out_of_head=False,
        consent_version="consent-v1",
    ).stored_image
    bundle = exporter.export_bundle(tmp_path, training=_training(store),
                                    community=_community(forum), now=NOW)
    before = bundle.read_bytes()
    out = tmp_path / "T_v1.csv"
    args = ["--bundle", str(bundle), "--supplement-manifest", str(_supp(tmp_path)),
            "--locked-permille", "1000", "--out", str(out)]
    assert carve.main(args) == 0
    assert json.loads(capsys.readouterr().out)["candidate_families"] == 3
    rows = _rows(out)
    assert len(rows) == 3
    assert {r["sample_id"] for r in rows if r["source"] == "consented_scan"} == {
        confirmed, corrected}
    upload = next(r for r in rows if r["source"] == "feedback_upload")
    assert upload["recorded_under_model_version"] == "unknown"
    for r in rows:
        assert r["adjudication_status"] == "pending"
        assert not r["class"] and not r["verified_by"] and not r["first_seen_model_version"]
        assert r["immutable_source_id"] == "scan:" + r["sha256"]
        assert r["consent_version"] == "consent-v1"
        assert r["image"] == f'images/{r["sample_id"]}.jpg'
        if r["source"] == "consented_scan":
            assert r["recorded_under_model_version"] == "2.7.5"
    for forbidden in ("wrong_class", "healthy", "pests", "leaf_spot", "SENTINEL", "receipt"):
        assert forbidden not in out.read_text()
    again = tmp_path / "repeat.csv"
    carve.main([*args[:-1], str(again)])
    assert again.read_bytes() == out.read_bytes()
    for target in (bundle, out):
        with pytest.raises(SystemExit):
            carve.main([*args[:-1], str(target)])
    assert bundle.read_bytes() == before


@pytest.fixture
def family_bundle(source_store, tmp_path):  # noqa: F811
    # Three distinct JPEGs, one capture family. One sibling has no feedback.
    picture = _textured(36)
    for i in range(3):
        variant = picture.copy()
        ImageDraw.Draw(variant).rectangle((1, 1, 4, 4), fill=(i * 110, 0, 0))
        _scan(source_store, variant, correct=True if i else None)
    bundle = exporter.export_bundle(tmp_path, training=_training(source_store),
                                    community=None, now=NOW)
    samples = _manifest(_members(bundle))
    assert len({r["capture_family"] for r in samples}) == 1
    return bundle, samples


def test_family_bucket_is_stable_and_strictly_below_cutoff(family_bundle, tmp_path):
    bundle, samples = family_bundle
    family = samples[0]["capture_family"]
    bucket = int(hashlib.sha1(f"locked|{family}".encode()).hexdigest()[:8], 16) % 1000
    supp = _supp(tmp_path)
    for name, threshold in (("below", bucket), ("above", bucket + 1), ("default", None)):
        out = tmp_path / name
        if threshold is None:
            carve.carve(bundle, [supp], out)
            threshold = 500
        else:
            carve.carve(bundle, [supp], out, threshold)
        rows = _rows(out)
        assert len(rows) == (2 if bucket < threshold else 0)
        assert [r["sample_id"] for r in rows] == sorted(r["sample_id"] for r in rows)
        for row in rows:
            assert row["capture_family_id"] == family and row["family_size"] == "3"
            assert int(row["bucket"]) == bucket and int(row["locked_permille"]) == threshold


@pytest.mark.parametrize("column", ["immutable_source_id", "sha256", "sample_id",
                                     "capture_family_id", "phash", "jpeg_phash"])
def test_supplement_hit_on_ineligible_sibling_excludes_whole_family(
        family_bundle, tmp_path, column):
    bundle, samples = family_bundle
    other = tmp_path / "another"
    other.mkdir()
    sibling = next(s for s in samples if s["hints"]["user_feedback"] is None)
    if column == "immutable_source_id":
        value = "scan:" + sibling["sha256"]
    elif column == "capture_family_id":
        value = sibling["capture_family"]
    elif column == "phash":
        value = f'{int(sibling["perceptual_hash"], 16) ^ 63:016x}'  # Hamming 6
    elif column == "jpeg_phash":
        with Image.open(io.BytesIO(_members(bundle)[sibling["image"]])) as image:
            value = str(imagehash.phash(image))
        column = "phash"
    else:
        value = sibling[column]
    out = tmp_path / "T.csv"
    counts = carve.carve(bundle, [_supp(tmp_path), _supp(other, column, value)], out, 1000)
    assert counts["supplement_excluded_families"] == 1
    assert _rows(out) == []


def test_bad_inputs_refused_before_writing(family_bundle, tmp_path):
    bundle, _ = family_bundle
    out = tmp_path / "T.csv"
    with pytest.raises(ValueError, match="identity"):
        carve.carve(bundle, [_supp(tmp_path, "class_name", "healthy")], out)
    with pytest.raises(ValueError, match="invalid phash"):
        carve.carve(bundle, [_supp(tmp_path, "phash", "oops")], out)
    with pytest.raises(ValueError, match="permille"):
        carve.carve(bundle, [_supp(tmp_path)], out, 1001)
    members = _members(bundle)
    bad = tmp_path / "damaged.tar.gz"
    del members["checksums.sha256"]
    members[next(name for name in members if name.startswith("images/"))] += b" "
    exporter._write_archive(bad, members, 1)  # checksums pass but manifest SHA fails
    with pytest.raises(ValueError, match="checksum"):
        carve.carve(bad, [_supp(tmp_path)], out)
    assert not out.exists()
