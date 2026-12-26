"""The served-gate calibration in notebook §6 must see what the server sees.

§6 fits ``classes.json -> ood.served_gate`` by re-running Stage 1 and the crop
rules inside the notebook (it cannot import ``server/``: only the notebook goes
to the training machine). If that mirror drifts from ``detector.py`` / ``pipeline.py``, the
fitted thresholds describe a statistic the server never computes and the gate
is silently miscalibrated. This test executes the notebook's own helper code
and the server's on the same randomised detector outputs and requires
identical detections, best confidence and crop members, byte for byte.
"""

from __future__ import annotations

import subprocess
import sys
import types
from pathlib import Path

import numpy as np
import pytest
from PIL import Image, ImageOps

import classifier as classifier_module
import detector as detector_module
import pipeline as pipeline_module
from bundle import Vote

ROOT = Path(__file__).resolve().parents[2]
_BLOCK_START = "SERVED_GATE_CROP = {"
_BLOCK_END = "# End served mirror"


@pytest.fixture(scope="module")
def notebook_mirror() -> dict:
    tool = ROOT / ".claude/skills/houseplant-disease-ml/scripts/nbtool.py"
    src = subprocess.check_output([sys.executable, tool, "section", "6"], cwd=ROOT, encoding="utf-8")
    block = src[src.index(_BLOCK_START):src.index(_BLOCK_END)]
    ns: dict = {"np": np, "PILImage": Image, "DETECTOR_OUTPUT_LAYOUT": "yolo_cxcywh_v1"}
    exec(compile(block, "train_notebook.ipynb#served_gate", "exec"), ns)  # noqa: S102
    return ns


class _FakeSession:
    def __init__(self, out: np.ndarray):
        self._out = out

    def get_inputs(self):
        return [types.SimpleNamespace(name="images")]

    def run(self, _names, _feed):
        return [self._out]


def _server_detector(sess: _FakeSession) -> detector_module.LeafDetector:
    det = detector_module.LeafDetector.__new__(detector_module.LeafDetector)
    det.model, det.input_name = sess, "images"
    det.img_size = detector_module.DETECTOR_IMG_SIZE
    det.min_confidence = detector_module.MIN_CONFIDENCE
    det.nms_iou = 0.45
    det.max_detections = detector_module.MAX_DETECTIONS
    det.class_name = "plant_leaf"
    det.output_layout = "yolo_cxcywh_v1"
    return det


def _key(dets: list[dict]) -> list[tuple]:
    return [(d["x"], d["y"], d["width"], d["height"], round(d["confidence"], 6)) for d in dets]


def test_notebook_mirror_matches_server_detections_and_members(notebook_mirror):
    real = getattr(pipeline_module, "_RealPipelineForTests", pipeline_module.PlantDiseasePipeline)
    rng = np.random.default_rng(0)
    compared = 0
    no_detection_trials = 0
    # 40 trials, not hundreds: each one already draws up to 40 boxes, so the
    # NMS / size-filter / crop rules see ~800 randomised boxes. The first two
    # trials are forced empty so the no-detection branch is covered by
    # construction instead of by a 1-in-40 draw.
    for trial in range(40):
        w, h = int(rng.integers(200, 1600)), int(rng.integers(200, 1600))
        img = Image.fromarray(rng.integers(0, 255, (h, w, 3), dtype=np.uint8))
        n = 0 if trial < 2 else int(rng.integers(1, 40))
        out = np.zeros((1, 5, max(n, 1)), dtype=np.float32)
        if n:
            out[0, 0, :n] = rng.uniform(0, 640, n)
            out[0, 1, :n] = rng.uniform(0, 640, n)
            out[0, 2, :n] = rng.uniform(2, 400, n)
            out[0, 3, :n] = rng.uniform(2, 400, n)
            out[0, 4, :n] = rng.uniform(0, 1, n)
        if trial % 2:
            out = out.transpose(0, 2, 1).copy()  # both Ultralytics layouts
        sess = _FakeSession(out)

        served = _server_detector(sess).detect(img)
        mirror_dets, mirror_conf = notebook_mirror["_served_detect"](sess, img)
        assert _key(mirror_dets) == _key(served["detections"]), f"trial {trial}: detections"
        assert mirror_conf == pytest.approx(served["confidence"], abs=1e-6)

        if served["detections"]:
            sized = real._size_filter(served["detections"], img.size)
            ranked = sorted(sized, key=lambda d: -d["confidence"])[: real._MAX_RECLASSIFY]
            server_members = [real._extract_crop(img, box) for box in ranked]
            if pipeline_module.FOLD_WHOLE_FRAME_VOTE:
                server_members.append(img)
        else:
            server_members = [img]  # _analyze_no_detection classifies the frame alone
            no_detection_trials += 1
        mirror_members = notebook_mirror["_served_members"](img, mirror_dets)
        assert len(mirror_members) == len(server_members), f"trial {trial}: member count"
        for a, b in zip(mirror_members, server_members, strict=True):
            assert a.size == b.size and np.array_equal(np.asarray(a), np.asarray(b)), (
                f"trial {trial}: crop member differs"
            )
        compared += len(mirror_members)
    assert compared > 100
    assert no_detection_trials >= 2


# ── The streamed served pass (2.7.5): classifier batching, gate rule, upload
# size, ordering. Each is a statistic the Stage-1 audit, the end-to-end eval
# and the served-gate calibration all read, so each is pinned to the server.


class _RecordingClassifierSession:
    """A batch-composition-SENSITIVE fake: every logit depends on the batch mean,
    the way per-tensor dynamic INT8 activation scales do. A mirror that splits
    the original and mirrored halves into two runs, or batches photos together,
    produces different numbers and fails the comparison."""

    def __init__(self, n_classes: int = 6, dim: int = 8, embeddings: bool = True):
        rng = np.random.default_rng(1)
        self._w = rng.normal(size=(3 * 4, n_classes)).astype(np.float32)
        self._e = rng.normal(size=(3 * 4, dim)).astype(np.float32)
        self._embeddings = embeddings
        self.batch_sizes: list[int] = []

    def get_inputs(self):
        return [types.SimpleNamespace(name="pixel_values")]

    def get_outputs(self):
        names = ["logits", "embeddings"] if self._embeddings else ["logits"]
        return [types.SimpleNamespace(name=n) for n in names]

    def run(self, _names, feed):
        x = feed["pixel_values"]
        self.batch_sizes.append(int(x.shape[0]))
        n, c, h, w = x.shape
        pooled = x.reshape(n, c, 2, h // 2, 2, w // 2).mean(axis=(3, 5)).reshape(n, -1)
        pooled = pooled - 0.5 * pooled.mean(axis=0, keepdims=True)   # batch coupling
        outs = [pooled @ self._w]
        if self._embeddings:
            outs.append(pooled @ self._e)
        return outs


def _server_classifier(sess, tta: str):
    clf = classifier_module.DiseaseClassifier.__new__(classifier_module.DiseaseClassifier)
    clf._onnx_session, clf._onnx_input_name = sess, "pixel_values"
    clf._has_embedding = len(sess.get_outputs()) == 2
    clf.tta = tta
    return clf


@pytest.mark.parametrize("tta", ["hflip", "none"])
@pytest.mark.parametrize("embeddings", [True, False])
def test_notebook_classify_matches_server_onnx_forward(notebook_mirror, tta, embeddings):
    rng = np.random.default_rng(3)
    members = [Image.fromarray(rng.integers(0, 255, (16, 16, 3), dtype=np.uint8))
               for _ in range(int(rng.integers(1, 6)))]

    def tx(im):  # stand-in for the eval transform; both sides get the same tensors
        arr = np.asarray(im, dtype=np.float32).transpose(2, 0, 1) / 255.0
        return types.SimpleNamespace(numpy=lambda arr=arr: arr)

    x = np.stack([tx(m).numpy() for m in members]).astype(np.float32)
    server_sess = _RecordingClassifierSession(embeddings=embeddings)
    want_logits, want_emb = _server_classifier(server_sess, tta)._onnx_forward(x)

    mirror_sess = _RecordingClassifierSession(embeddings=embeddings)
    got_logits, got_emb = notebook_mirror["_served_classify"](mirror_sess, members, tx, tta=tta)
    assert mirror_sess.batch_sizes == server_sess.batch_sizes, "different batch composition"
    np.testing.assert_allclose(got_logits, want_logits, rtol=0, atol=1e-6)
    if embeddings:
        np.testing.assert_allclose(got_emb, want_emb, rtol=0, atol=1e-6)
    else:
        assert got_emb is None and want_emb is None


def test_notebook_gate_rule_matches_decide_nap_route(notebook_mirror):
    names = ["healthy", "leaf_spot", "not_a_plant"]
    rng = np.random.default_rng(5)
    for trial in range(400):
        n = 64
        det = rng.uniform(0, 1, n)
        d_min = rng.uniform(0, 1, n)
        d_min[rng.uniform(0, 1, n) < 0.2] = np.nan        # no embedding for this photo
        ml = rng.uniform(-2, 12, n)
        p_nap = rng.uniform(0, 0.2, n)
        emb_thr = [None, 0.3, 0.6][trial % 3]
        ml_floor = [None, 0.0, -1.0, 4.0][trial % 4]
        hm = [0.0, 0.05][trial % 2]
        got = notebook_mirror["_served_gate_fires"](
            det, d_min, ml, p_nap, emb_thr=emb_thr, ml_floor=ml_floor,
            head_mass_floor=hm, det_floor=pipeline_module.NAP_DETECTOR_CONF_FLOOR)
        for k in range(n):
            want, _ = pipeline_module._decide_nap_route(
                class_name="healthy", class_names=names, det_conf=float(det[k]),
                ood_score=None if np.isnan(d_min[k]) else float(d_min[k]),
                ood_threshold=emb_thr, ml_floor=ml_floor or 0.0, max_logit=float(ml[k]),
                head_nap=float(p_nap[k]), head_mass_floor=hm)
            assert bool(got[k]) == want, f"trial {trial} photo {k}"


@pytest.mark.parametrize("size,fmt", [((4000, 3000), "JPEG"), ((3001, 1999), "JPEG"),
                                      ((1999, 3001), "PNG"), ((1000, 700), "JPEG"),
                                      ((1024, 1024), "JPEG")])
def test_served_load_matches_the_app_upload_size(notebook_mirror, tmp_path, size, fmt):
    """Android DefaultUploadImageSanitizer: long edge <= 1024, each side
    floor(side * 1024 / long_edge); smaller photos pass through untouched."""
    p = tmp_path / ("photo.jpg" if fmt == "JPEG" else "photo.png")
    Image.new("RGB", size, (90, 140, 60)).save(p, format=fmt)
    got = notebook_mirror["_served_load"](p)
    w, h = size
    r = min(1.0, 1024 / max(w, h))
    assert got.mode == "RGB"
    assert got.size == ((w, h) if r == 1.0 else (int(w * r), int(h * r)))
    assert notebook_mirror["SERVED_UPLOAD_MAX_SIDE"] == 1024


def test_served_pass_streams_every_photo_in_order(notebook_mirror, tmp_path):
    rng = np.random.default_rng(9)
    samples = []
    for i in range(23):
        p = tmp_path / f"{i}.jpg"
        Image.fromarray(rng.integers(0, 255, (int(rng.integers(64, 900)),
                                              int(rng.integers(64, 900)), 3),
                                     dtype=np.uint8)).save(p)
        samples.append((p, i % 5))
    det_out = np.zeros((1, 5, 3), dtype=np.float32)
    det_out[0, :, 0] = [320, 320, 300, 300, 0.9]
    det_out[0, :, 1] = [100, 100, 80, 80, 0.3]
    cls_sess = _RecordingClassifierSession(n_classes=5, embeddings=True)

    def tx(im):
        arr = np.asarray(im.resize((16, 16)), dtype=np.float32).transpose(2, 0, 1) / 255.0
        return types.SimpleNamespace(numpy=lambda arr=arr: arr)

    notebook_mirror["TTA_MODE"] = "hflip"   # the helpers read it from their own globals
    try:
        rows = list(notebook_mirror["_served_pass"](
            samples, _FakeSession(det_out), cls_sess, tx, 1.3, prefetch=4))
    finally:
        notebook_mirror.pop("TTA_MODE", None)
    assert [r["y"] for r in rows] == [y for _, y in samples]
    for r in rows:
        assert r["has_det"] and r["n"] >= 2               # >= 1 crop + the whole frame
        assert r["logits"].shape == (r["n"], 5) and r["emb"].shape[0] == r["n"]
        assert r["vote"].sum() == pytest.approx(1.0, abs=1e-5)
        assert 0.0 < r["det_conf"] <= 1.0
    # One classifier run per photo, members and mirrors together.
    assert len(cls_sess.batch_sizes) == len(samples)
    assert all(b == 2 * r["n"] for b, r in zip(cls_sess.batch_sizes, rows, strict=True))


def test_notebook_detr_query_adapter_matches_server(notebook_mirror, monkeypatch):
    cfg = notebook_mirror["SERVED_GATE_DETECTOR"]
    monkeypatch.setitem(cfg, "output_layout", "detr_cxcywh_v1")
    rng = np.random.default_rng(42)
    img = Image.new("RGB", (850, 483))
    for n in (1, 5, 300, 1002):
        boxes = rng.random((1, n, 4), dtype=np.float32)
        scores = rng.uniform(0.15, 1, (1, n, 1)).astype(np.float32)
        if n == 1:
            scores.fill(0.12)

        class Session(_FakeSession):
            def run(self, names, feed, queries=(boxes, scores)):
                assert names == ["boxes", "scores"]
                return queries

        session = Session(boxes)
        server = _server_detector(session)
        server.output_layout = cfg["output_layout"]
        expected = server.detect(img)
        dets, confidence = notebook_mirror["_served_detect"](session, img)
        assert _key(dets) == _key(expected["detections"])
        assert confidence == expected["confidence"]


def test_optional_context_in_notebook_matches_clipped_runtime_pixels(notebook_mirror, monkeypatch):
    real = pipeline_module._RealPipelineForTests
    img = Image.fromarray(np.random.default_rng(89).integers(256, size=(311, 221, 3), dtype=np.uint8))
    boxes = [dict(x=9, y=131, width=172, height=59, confidence=.99),
             dict(x=121, y=1, width=100, height=296, confidence=.4)]
    assert notebook_mirror["SERVED_CONTEXT_MARGIN"] == 0
    assert "context_margin" not in notebook_mirror["SERVED_GATE_CROP"]
    for margin in (0.15, 0.3, 0.5):
        monkeypatch.setitem(notebook_mirror["SERVED_GATE_CROP"], "context_margin", margin)
        members = notebook_mirror["_served_members"](img, boxes)
        expected = [real._extract_crop(img, box, margin) for box in boxes] + [img]
        assert [x.tobytes() for x in members] == [x.tobytes() for x in expected]


@pytest.mark.parametrize("vote", [
    {"rule": "area_weighted_mean", "frame_weight": 1.0},
    {"rule": "frame_weighted_mean", "frame_weight": 3.5},
    {"rule": "equal_mean_probabilities"},
])
@pytest.mark.parametrize("temperature", [1., 1.7])
def test_served_vote_matches_pipeline(notebook_mirror, tmp_path, monkeypatch, vote, temperature):
    ns = notebook_mirror
    sess = _RecordingClassifierSession()
    clf = _server_classifier(sess, "hflip")
    clf.img_size, clf.eval_resize_ratio = 16, 1.05
    clf.norm_mean = np.array([0.485, 0.456, 0.406], np.float32)
    clf.norm_std = np.array([0.229, 0.224, 0.225], np.float32)
    for k, v in dict(IMG=16, EVAL_RESIZE_RATIO=1.05, TTA_MODE="hflip",
                     NORM_MEAN=clf.norm_mean.tolist(), NORM_STD=clf.norm_std.tolist()).items():
        monkeypatch.setitem(ns, k, v)
    img = Image.fromarray(np.random.default_rng(42).integers(256, size=(279, 513, 3), dtype=np.uint8))
    path = tmp_path / "frame.png"
    img.save(path)
    names = list("abcdef")
    real = pipeline_module._RealPipelineForTests
    for boxes in ([], [(320, 320, 6, 9)], [(300, 330, 200, 190), (120, 310, 54, 60)]):
        out = np.zeros((1, 5, max(1, len(boxes))), np.float32)
        for i, box in enumerate(boxes):
            out[0, :, i] = [*box, 0.5 + 0.2 * i]
        detector = _FakeSession(out)
        row, = ns["_served_pass"]([(path, 3)], detector, sess, None, temperature, vote=vote)
        dets = _server_detector(detector).detect(img)["detections"]
        ranked = sorted(real._size_filter(dets, img.size), key=lambda d: -d["confidence"]) if dets else []
        images = [real._extract_crop(img, d) for d in ranked] + [img]
        x = clf._preprocess_batch(images)
        logits, _ = clf._onnx_forward(x)
        np.testing.assert_array_equal(row["logits"], logits)
        probs = []
        for z in logits:
            p = np.exp(z - z.max())
            probs.append(pipeline_module._apply_temperature(dict(zip(names, p / p.sum())), temperature))
        expected = (pipeline_module._weighted_vote(probs, names, ranked, img.size, Vote.parse(vote))
                    if ranked else probs[0])
        np.testing.assert_allclose(row["vote"], list(expected.values()), rtol=1e-12)


def test_served_load_preserves_untagged_jpeg_pixels(notebook_mirror, tmp_path):
    path = tmp_path / "landscape.jpg"
    pixels = np.random.default_rng(16).integers(256, size=(997, 2501, 3), dtype=np.uint8)
    Image.fromarray(pixels).save(path)
    # Original §6 order and target, including rounding from the full-size header.
    target = (1024, int(997 * (1024 / 2501)))
    with Image.open(path) as raw:
        raw.draft("RGB", target)
        expected = raw.convert("RGB").resize(target, Image.Resampling.BILINEAR)
    got = notebook_mirror["_served_load"](path)
    assert got.size == target and got.tobytes() == expected.tobytes()


@pytest.mark.parametrize("size", [(813, 517), (3001, 1999)])
def test_served_load_exif_before_rgb_and_resize(notebook_mirror, tmp_path, monkeypatch, size):
    import main

    path = tmp_path / "portrait.jpg"
    exif = Image.Exif()
    exif[274] = 6  # 90 degrees clockwise
    pixels = np.random.default_rng(16).integers(256, size=size[::-1], dtype=np.uint8)
    Image.fromarray(pixels).save(path, exif=exif)
    upload = main._open_image(path.read_bytes())
    assert upload.mode == "RGB" and upload.size == size[::-1]
    transpose = ImageOps.exif_transpose

    def check_mode(im):
        assert im.mode == "L", "transpose the decoded grayscale JPEG before RGB conversion"
        return transpose(im)

    monkeypatch.setattr(ImageOps, "exif_transpose", check_mode)
    load = notebook_mirror["_served_load"]
    got = load(path)
    if size[0] <= 1024:
        expected = upload
    else:
        # Keep the existing raw-header target and libjpeg draft reduction.
        # Rotate the sampled pixels before the final bilinear resize.
        with Image.open(path) as raw:
            raw.draft("RGB", (1024, 682))
            assert raw.size == (1501, 1000)
            upright = raw.transpose(Image.Transpose.ROTATE_270).convert("RGB")
            expected = upright.resize((682, 1024), Image.Resampling.BILINEAR)
    assert got.mode == "RGB" and got.size == expected.size
    assert got.tobytes() == expected.tobytes()
    assert load(path, max_side=None).tobytes() == upload.tobytes()


def test_yolo_pre_nms_cutoff_ties(notebook_mirror):
    # Only one of the six tied, spatially distinct candidates can survive.
    # Compare against this NumPy build's partition order, never assume a stable sort.
    boxes = [(320, 320, 100, 100, .9)] * 999 + [(50 + i * 100, 160, 60, 60, .4) for i in range(6)]
    sess = _FakeSession(np.asarray([boxes], np.float32))
    img = Image.new("RGB", (640, 640))
    expected = _server_detector(sess).detect(img)["detections"]
    assert len(expected) == 2
    dets, _ = notebook_mirror["_served_detect"](sess, img)
    assert _key(dets) == _key(expected)


@pytest.fixture(scope="module")
def upload_jpeg(tmp_path_factory):
    path = tmp_path_factory.mktemp("served") / "frame.jpg"
    pixels = np.random.default_rng(7).integers(256, size=(768, 1024, 3), dtype=np.uint8)
    Image.fromarray(pixels).save(path, quality=90)
    return path


def _yolo_session(case):
    # Coordinates on the 640-square letterbox. The 1024x768 frame starts at y=80.
    if case == "overflow":
        boxes = [(320, 320, 100, 100, c) for c in np.linspace(.5, .9, 1000)]
        boxes.extend([(100, 180, 200, 200, .40), (320, 180, 200, 200, .39),
                      (540, 180, 200, 200, .38), (100, 460, 200, 200, .37),
                      (540, 460, 200, 200, .36)])
    else:
        boxes = {
            "none": [(320, 320, 100, 100, .14)],
            "tiny": [(320, 320, 10, 10, .90), (200, 200, 15, 12, .40)],
            "truncate": [(30, 120, 120, 120, .95), (200, 135, 80, 80, .88),
                         (420, 130, 120, 80, .81), (610, 145, 80, 110, .74),
                         (240, 380, 350, 350, .67), (530, 400, 90, 90, .60)],
            "frame": [(100, 220, 40, 40, .80), (450, 320, 40, 40, .60)],
            "tie": [(320, 320, 160, 120, .90)],
        }[case]
    return _FakeSession(np.asarray(boxes, np.float32).T[None])


class _VoteSession(_RecordingClassifierSession):
    def __init__(self, case):
        super().__init__(n_classes=9, dim=8)
        self.case = case

    def run(self, names, feed):
        self.batch = feed["pixel_values"]
        logits, embeddings = super().run(names, feed)
        if self.case == "frame":
            # Two healthy crops and a leaf-spot frame in each hflip half.
            logits.fill(0)
            logits[:, 1] = 6
            logits[2::3, 1] = 0
            logits[2::3, 3] = 2.5
        elif self.case == "tie":
            logits.fill(-40)
            logits[:, 1:3] = 2
        return [logits, embeddings]


def _record_vote_weights(monkeypatch, vote):
    # Probe the actual reducer with one-hot member distributions. Each output
    # then gives one normalized weight, even for two identical frame inputs.
    weights = []
    name = "_weighted_vote" if vote.rule == "area_weighted_mean" else "_fold_votes"
    reduce_vote = getattr(pipeline_module, name)

    def record(probs, names, *args):
        basis = [{names[i]: 1.0} for i in range(len(probs))]
        probe = reduce_vote(basis, names, *args)
        weights.extend(probe[k] for k in names[:len(probs)])
        return reduce_vote(probs, names, *args)

    monkeypatch.setattr(pipeline_module, name, record)
    return weights


@pytest.mark.parametrize("vote", [
    {"rule": "area_weighted_mean", "frame_weight": 1.0},
    {"rule": "equal_mean_probabilities"},
], ids=["area", "equal"])
@pytest.mark.parametrize("temperature", [0.6088401741754514, 1., 1.7])
@pytest.mark.parametrize("case,regions,areas", [
    ("none", 0, []),
    ("tiny", 2, [24 * 19]),
    ("truncate", 6, [144 * 160, 128 * 128, 192 * 128, 112 * 176]),
    ("frame", 2, [64 * 64, 64 * 64]),
    ("tie", 1, [256 * 192]),
    ("overflow", 1, [160 * 160]),
])
def test_served_pass_pipeline_parity(notebook_mirror, upload_jpeg, monkeypatch,
                                     case, regions, areas, temperature, vote):
    import main

    ns = notebook_mirror
    names = classifier_module.DEFAULT_CLASS_NAMES
    server_session, notebook_session = _VoteSession(case), _VoteSession(case)
    clf = _server_classifier(server_session, "hflip")
    clf.CLASS_NAMES, clf.NUM_CLASSES = names, len(names)
    clf._plant_logit_idx = [i for i, name in enumerate(names) if name != "not_a_plant"]
    clf._embedding_dim = 8
    clf.img_size, clf.eval_resize_ratio = 224, 1.05
    clf.norm_mean, clf.norm_std = classifier_module.NORM_MEAN, classifier_module.NORM_STD
    for key, value in dict(IMG=224, EVAL_RESIZE_RATIO=1.05, TTA_MODE="hflip",
                           NORM_MEAN=clf.norm_mean.tolist(), NORM_STD=clf.norm_std.tolist()).items():
        monkeypatch.setitem(ns, key, value)

    real = pipeline_module._RealPipelineForTests
    pipe = real.__new__(real)
    detector = _yolo_session(case)
    pipe.detector, pipe.classifier = _server_detector(detector), clf
    pipe.vote, pipe.temperature = Vote.parse(vote), temperature
    pipe.embedding_ood = pipe.conformal = None
    pipe._secondary_ood_gate_enabled = False
    weights = _record_vote_weights(monkeypatch, pipe.vote)

    # Observe the actual ordered PIL members before resize on both paths.
    server_images, mirror_images, mirror_boxes = [], [], []
    to_chw, members = clf._to_chw, ns["_served_members"]

    def capture_image(im):
        server_images.append(im)
        return to_chw(im)

    def capture_members(im, boxes, ranked):
        mirror_boxes.extend(boxes)
        batch = members(im, boxes, ranked)
        mirror_images.extend(batch)
        return batch

    def forbidden_tx(_):
        pytest.fail("explicit votes must use _vote_chw")

    monkeypatch.setattr(clf, "_to_chw", capture_image)
    monkeypatch.setitem(ns, "_served_members", capture_members)
    result = pipe.analyze(main._open_image(upload_jpeg.read_bytes()))
    row, = ns["_served_pass"]([(upload_jpeg, 3)], detector, notebook_session, forbidden_tx,
                              temperature, vote=vote)

    detection = result["detection"]
    assert len(detection["regions"]) == regions
    assert mirror_boxes == [{k: v for k, v in box.items() if k != "class"}
                            for box in detection["regions"]]
    assert row["det_conf"] == detection["detector_confidence"]
    n = len(areas) + 1
    assert row["n"] == len(server_images) == len(mirror_images) == n
    for a, b in zip(server_images, mirror_images, strict=True):
        assert a.size == b.size and a.tobytes() == b.tobytes()
    assert server_session.batch_sizes == notebook_session.batch_sizes == [2 * n]
    np.testing.assert_array_equal(server_session.batch, notebook_session.batch)

    area_vote = vote["rule"] == "area_weighted_mean"
    expected = [a / (1024 * 768) if area_vote else 1.0 for a in areas] + [1.0]
    np.testing.assert_array_equal(row["weights"], expected)
    if not regions:  # analyze classifies the frame alone without calling either reducer
        assert weights == []
        weights = [1.0]
    np.testing.assert_allclose(row["weights"] / row["weights"].sum(), weights, rtol=1e-15, atol=0)
    probabilities = [result["all_probs"][name] for name in names]
    np.testing.assert_allclose(row["vote"], probabilities, rtol=1e-12, atol=1e-15)
    assert result["class_name"] == names[row["vote"].argmax()]
    if case == "frame":
        assert result["class_name"] == ("leaf_spot" if area_vote else "healthy")
    if case == "tie":
        assert row["raw"].max(axis=0)[0] < 1e-12
        assert probabilities[1] == probabilities[2] and result["class_name"] == "healthy"
