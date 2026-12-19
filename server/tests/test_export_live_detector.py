"""Pure contract checks for the offline live-detector exporter."""

from __future__ import annotations

import hashlib
import json

import numpy as np
import pytest

from tools import export_live_detector as exporter

DIGEST_320 = "a" * 64
DIGEST_640 = "b" * 64


def test_bundle_digest_matches_server_contract():
    model = hashlib.sha256(b"model").hexdigest()
    classes = hashlib.sha256(b"classes").hexdigest()
    expected = hashlib.sha256(
        b"plantvision-live-detector-v1\0" + bytes.fromhex(model) + bytes.fromhex(classes)
    ).hexdigest()
    assert exporter.bundle_sha256(model, classes) == expected


def test_canonical_output_accepts_both_yolo_axes():
    rows = np.array([[0.1, 0.2, 0.8, 0.9, 0.7], [0.2, 0.3, 0.7, 0.8, 0.4]], dtype=np.float32)
    assert np.array_equal(exporter._canonical_output(rows, name="rows"), rows)
    assert np.array_equal(exporter._canonical_output(rows[None], name="batched"), rows)
    assert np.array_equal(exporter._canonical_output(rows.T[None], name="channels"), rows)


@pytest.mark.parametrize(
    "value",
    [np.zeros((2, 4), dtype=np.float32), np.zeros((1, 4, 6), dtype=np.float32)],
)
def test_canonical_output_rejects_non_single_class_shape(value):
    with pytest.raises(exporter.ExportError, match="width 5"):
        exporter._canonical_output(value, name="bad")


def test_canonical_output_rejects_more_rows_than_android_contract():
    with pytest.raises(exporter.ExportError, match="16384"):
        exporter._canonical_output(
            np.zeros((exporter.MAX_OUTPUT_ROWS + 1, 5), dtype=np.float32),
            name="too_many",
        )


def test_build_classes_is_complete_and_uses_graph_hashes():
    classes = exporter.build_classes("7.0.0", {"320": DIGEST_320, "640": DIGEST_640})
    assert classes["model_family"] == "live_detector"
    assert classes["class_names"] == ["plant_leaf"]
    assert classes["training"]["img_size"] == 640
    assert classes["inference"]["layout"] == "NHWC"
    assert classes["inference"]["output_semantics"] == "boxes_cxcywh_score_pixels"
    assert classes["graph_sha256"] == {"320": DIGEST_320, "640": DIGEST_640}


def test_build_classes_normalizes_digest_case():
    classes = exporter.build_classes("7.0.0", {"320": DIGEST_320.upper(), "640": DIGEST_640})
    assert classes["graph_sha256"]["320"] == DIGEST_320


@pytest.mark.parametrize(
    "names",
    [[], [" leaf"], ["leaf", "leaf"]],
)
def test_build_classes_rejects_unsafe_names(names):
    with pytest.raises(exporter.ExportError, match="class names"):
        exporter.build_classes("7.0.0", {"320": DIGEST_320, "640": DIGEST_640}, class_names=names)


def test_manifest_binds_each_graph_to_size_specific_sidecar(tmp_path):
    classes = exporter.build_classes(
        "7.0.0",
        {"320": hashlib.sha256(b"320").hexdigest(), "640": hashlib.sha256(b"640").hexdigest()},
    )
    (tmp_path / "detector_320.tflite").write_bytes(b"320")
    (tmp_path / "detector_640.tflite").write_bytes(b"640")
    manifest = exporter.build_manifest(tmp_path, classes)
    assert manifest["available"] is True
    assert manifest["models"]["320"]["classes"]["training"]["img_size"] == 320
    assert manifest["models"]["640"]["classes"]["training"]["img_size"] == 640
    assert manifest["classes"] == manifest["models"]["320"]["classes"]
    assert manifest["classes_sha256"] == manifest["models"]["320"]["classes_sha256"]
    assert manifest["bundle_sha256"] == manifest["models"]["320"]["bundle_sha256"]
    json.dumps(manifest, allow_nan=False)


def test_manifest_refuses_graph_hash_mismatch(tmp_path):
    classes = exporter.build_classes("7.0.0", {"320": DIGEST_320, "640": DIGEST_640})
    (tmp_path / "detector_320.tflite").write_bytes(b"wrong")
    (tmp_path / "detector_640.tflite").write_bytes(b"640")
    with pytest.raises(exporter.ExportError, match="graph_sha256 mismatch"):
        exporter.build_manifest(tmp_path, classes)


def test_dynamic_signature_rejected_even_when_tensor_allocated_at_fixed_size():
    with pytest.raises(exporter.ExportError, match="static"):
        exporter._output_shape_from_details({"shape": [1, 320, 320, 3], "shape_signature": [-1, 320, 320, 3]})


@pytest.mark.parametrize("score,error", [(0.351, None), (0.349, "threshold crossings"), (0.1, "divergence")])
def test_probe_compares_original_channels_first_graph_to_android_rows(tmp_path, monkeypatch, score, error):
    import sys
    from types import SimpleNamespace

    source = tmp_path / "source.onnx"
    spec = exporter.GraphSpec(320, source, "NCHW", "channels_first", (1, 5, 1))
    row = np.array([160, 160, 200, 200, 0.351], dtype=np.float32)
    rows = row.copy()
    rows[-1] = score
    calls = []

    class Session:
        def __init__(self, path, providers):
            assert path == str(source)

        def get_inputs(self):
            return [SimpleNamespace(name="image", shape=[1, 3, 320, 320])]

        def get_outputs(self):
            return [object()]

        def run(self, names, feed):
            calls.append(feed["image"])
            return [row.reshape(1, 5, 1)]

    class Interpreter:
        def get_input_details(self):
            return [dict(index=1, dtype=np.float32, shape=[1, 320, 320, 3])]

        def get_output_details(self):
            return [dict(index=2, dtype=np.float32, shape=[1, 1, 5])]

        def set_tensor(self, index, image):
            assert index == 1
            np.testing.assert_array_equal(image.transpose(0, 3, 1, 2), calls[-1])

        def invoke(self):
            pass

        def get_tensor(self, index):
            assert index == 2
            return rows.reshape(1, 1, 5)

    monkeypatch.setitem(sys.modules, "onnxruntime", SimpleNamespace(InferenceSession=Session))
    monkeypatch.setattr(exporter, "_load_tflite_interpreter", lambda path: Interpreter())
    if error is not None:
        with pytest.raises(exporter.ExportError, match=error):
            exporter.verify_tflite_parity(tmp_path / "graph.tflite", spec)
    else:
        metrics = exporter.verify_tflite_parity(tmp_path / "graph.tflite", spec)
        assert len(calls) == metrics["probes"] == 3
        assert metrics["max_abs"] == 0
