"""Contract checks for metadata, postprocessing and synthetic ONNX graphs."""

from __future__ import annotations

import json

import numpy as np
import onnx
import pytest
from onnx import helper, numpy_helper
from PIL import Image

import detector


@pytest.fixture(autouse=True)
def _single_thread(monkeypatch):
    monkeypatch.setattr(detector, "onnx_intra_op_threads", lambda: 1)


def test_detector_settings_default_to_the_shipped_graph_contract():
    assert detector._resolve_detector_settings({}) == (640, 0.15, 0.45, 10, "plant_leaf")


def test_detector_settings_are_bundle_driven_and_strict():
    settings = detector._resolve_detector_settings({
        "detector_classes": ["leaf"],
        "detector": {
            "img_size": 320,
            "min_confidence": 0.2,
            "nms_iou": 0.5,
            "max_detections": 7,
        },
    })
    assert settings == (320, 0.2, 0.5, 7, "leaf")
    for bad in ("0.2", float("nan"), True, -0.1, 0.0, 1.1):
        with pytest.raises(detector.DetectorLoadError, match="min_confidence"):
            detector._resolve_detector_settings({"detector": {"min_confidence": bad}})
    with pytest.raises(detector.DetectorLoadError, match="exactly one"):
        detector._resolve_detector_settings({"detector_classes": ["leaf", "stem"]})


def test_yolo_output_accepts_only_the_two_single_class_layouts():
    channel_first = np.arange(50, dtype=np.float32).reshape(1, 5, 10)
    np.testing.assert_array_equal(
        detector._normalise_yolo_output(channel_first), channel_first[0],
    )
    anchor_first = channel_first.transpose(0, 2, 1)
    np.testing.assert_array_equal(
        detector._normalise_yolo_output(anchor_first), channel_first[0],
    )
    for bad in (np.zeros((2, 5, 10)), np.zeros((1, 6, 10)), np.zeros((5, 0))):
        with pytest.raises(RuntimeError):
            detector._normalise_yolo_output(bad)


def test_nms_drops_nonfinite_and_degenerate_boxes_and_preserves_indices():
    boxes = np.array([
        [0, 0, 10, 10],
        [1, 1, 9, 9],       # suppressed by box 0
        [20, 20, 20, 30],   # zero width
        [30, 30, 40, 40],
        [0, 0, np.nan, 1],
    ], dtype=np.float32)
    scores = np.array([0.9, 0.8, 0.99, 0.7, 0.6], dtype=np.float32)
    assert detector.nms(boxes, scores, 0.5) == [0, 3]


def test_nms_rejects_misaligned_inputs():
    with pytest.raises(ValueError, match="NMS expects"):
        detector.nms(np.zeros((2, 4)), np.zeros(1), 0.5)


def _graph(root, outputs, layout="detr_cxcywh_v1"):
    nodes, spec = [], []
    for name, value in outputs.items():
        tensor = numpy_helper.from_array(np.asarray(value))
        nodes.append(helper.make_node("Constant", [], [name], value=tensor))
        spec.append(helper.make_tensor_value_info(name, tensor.data_type, tensor.dims))
    inp = helper.make_tensor_value_info("images", onnx.TensorProto.FLOAT, [1, 3, 640, 640])
    model = helper.make_model(helper.make_graph(nodes, "synthetic", [inp], spec),
                              opset_imports=[helper.make_opsetid("", 17)], ir_version=9)
    onnx.checker.check_model(model)
    path = root / "detector.onnx"
    path.write_bytes(model.SerializeToString())
    meta = {} if layout is None else {"detector": {"output_layout": layout}}
    (root / "classes.json").write_text(json.dumps(meta))
    loaded = detector.LeafDetector(path)
    options = loaded.model.get_session_options()
    assert options.enable_cpu_mem_arena
    assert options.enable_mem_pattern
    return loaded


def test_detr_graph_matches_legacy_yolo_and_preserves_gate_score(tmp_path):
    # Reverse graph output order. Two overlapping boxes, a higher score wholly
    # in the padding, and a box just below the detection floor.
    boxes = np.array([[[.5, .5, .5, .25], [.51, .5, .5, .25],
                       [.5, .1, .2, .1], [.2, .45, .2, .1]]], dtype=np.float32)
    scores = np.array([[[.39999], [.3], [.9], [.14999]]], dtype=np.float32)
    img = Image.new("L", (320, 160))
    actual = _graph(tmp_path, {"scores": scores, "boxes": boxes}).detect(img)
    box = {"class": "plant_leaf", "x": 80, "y": 40, "width": 160, "height": 80,
           "confidence": float(scores[0, 0, 0])}
    assert actual == {"primary_box": box, "detections": [box], "confidence": box["confidence"]}
    assert actual["confidence"] < 0.4
    raw = np.concatenate((boxes * 640, scores), axis=-1)
    for yolo in (raw, raw.transpose(0, 2, 1)):
        assert _graph(tmp_path, {"output0": yolo}, layout=None).detect(img) == actual
    scores.fill(.14999)
    assert _graph(tmp_path, {"boxes": boxes, "scores": scores}).detect(img) == {
        "detections": [], "primary_box": None, "confidence": 0.0,
    }


@pytest.mark.parametrize("case", ["names", "count", "dtype", "classes", "queries", "nan",
                                   "logit", "pixels", "legacy", "unknown"])
def test_detr_graph_fails_closed_on_contract_errors(tmp_path, case):
    boxes = np.full((1, 2, 4), .5, dtype=np.float32)
    scores = np.full((1, 2, 1), .8, dtype=np.float32)
    outputs = {"boxes": boxes, "scores": scores}
    layout: str | None = "detr_cxcywh_v1"
    if case == "names":
        outputs["logits"] = outputs.pop("scores")
    elif case == "count":
        outputs.pop("scores")
    elif case == "dtype":
        outputs["scores"] = scores.astype(np.float64)
    elif case == "classes":
        outputs["scores"] = scores.repeat(2, axis=2)
    elif case == "queries":
        outputs["boxes"] = boxes[:, :1]
    elif case == "nan":
        boxes.fill(np.nan)
    elif case == "logit":
        scores.fill(-1)
    elif case == "pixels":
        boxes.fill(320)
    elif case == "legacy":
        layout = None
    elif case == "unknown":
        layout = "guess"
    with pytest.raises(detector.DetectorLoadError):
        _graph(tmp_path, outputs, layout)
