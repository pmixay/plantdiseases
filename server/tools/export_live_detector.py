#!/usr/bin/env python3
"""Convert the reviewed leaf-detector ONNX graphs into the Android live bundle.

This is an offline release tool. It never trains, downloads weights, edits the
server bundle, or substitutes a graph when conversion or parity fails. Supply
the two ONNX files produced by the notebook or a reviewed GPU run explicitly::

    python tools/export_live_detector.py \\
        --onnx-320 /scratch/run/detector_320.onnx \\
        --onnx-640 /scratch/run/detector_640.onnx \\
        --output-dir /scratch/live-export \\
        --version 2.7.7 \\
        --converter-python /scratch/live-export-env/bin/python

The converter Python must already contain the pinned ``onnx2tf`` and a TFLite
interpreter. This command does not install packages. The output directory is
created atomically only after both graphs pass the contract and ORT/TFLite
parity checks. Only the complete notebook run binds all four live files
into the deployable bundle.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import shutil
import subprocess
import sys
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

SUPPORTED_SIZES = (320, 640)
MAX_MODEL_BYTES = 64 * 1024 * 1024
MODEL_FAMILY = "live_detector"
BUNDLE_SCHEMA_VERSION = 1
BUNDLE_PREFIX = b"plantvision-live-detector-v1\0"
DEFAULT_CLASS_NAMES = ["plant_leaf"]
DEFAULT_MEAN = [0.0, 0.0, 0.0]
DEFAULT_STD = [1.0, 1.0, 1.0]
DEFAULT_SCORE_THRESHOLD = 0.35
DEFAULT_NMS_IOU = 0.5
DEFAULT_MAX_DETECTIONS = 32
MAX_OUTPUT_ROWS = 16_384
# Ultralytics YOLO exports the single-class head as
# ``cx, cy, width, height, score`` in input-pixel coordinates. Keep that
# fact explicit in the sidecar so a client cannot silently treat the first
# four values as normalized xyxy corners.
OUTPUT_SEMANTICS = "boxes_cxcywh_score_pixels"


class ExportError(RuntimeError):
    """The candidate cannot satisfy the Android live detector contract."""


@dataclass(frozen=True)
class GraphSpec:
    """One fixed-size source graph and its input layout."""

    size: int
    path: Path
    input_layout: str
    output_layout: str
    output_shape: tuple[int, ...]


def _require_size(size: int) -> int:
    if size not in SUPPORTED_SIZES:
        raise ExportError(f"live detector size must be one of {SUPPORTED_SIZES}, got {size}")
    return size


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _canonical_json(value: Any) -> str:
    return json.dumps(
        value,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
        allow_nan=False,
    )


def classes_sha256(classes: dict[str, Any]) -> str:
    """Hash sidecar meaning independently of formatting or key order."""
    return hashlib.sha256(_canonical_json(classes).encode("utf-8")).hexdigest()


def bundle_sha256(model_sha: str, classes_sha: str) -> str:
    """Bind model bytes and the semantic sidecar into one install identity."""
    try:
        model_bytes = bytes.fromhex(model_sha)
        classes_bytes = bytes.fromhex(classes_sha)
    except ValueError as exc:
        raise ExportError("model and classes digests must be hexadecimal SHA-256 values") from exc
    if len(model_bytes) != 32 or len(classes_bytes) != 32:
        raise ExportError("model and classes digests must be SHA-256 values")
    digest = hashlib.sha256()
    digest.update(BUNDLE_PREFIX)
    digest.update(model_bytes)
    digest.update(classes_bytes)
    return digest.hexdigest()


def _dim_value(dim: Any) -> int | None:
    value = getattr(dim, "dim_value", 0)
    return int(value) if value else None


def _shape_from_value_info(value_info: Any) -> tuple[int, ...]:
    shape = getattr(getattr(value_info, "type", None), "tensor_type", None)
    shape = getattr(shape, "shape", None)
    dims = getattr(shape, "dim", None)
    if dims is None:
        raise ExportError("ONNX tensor has no static shape")
    values = tuple(_dim_value(dim) for dim in dims)
    if any(value is None or value <= 0 for value in values):
        raise ExportError(f"ONNX tensor shape must be static and positive, got {values}")
    return tuple(int(value) for value in values)


def _inspect_onnx(path: Path, size: int) -> tuple[Any, GraphSpec]:
    """Load and validate one source graph without converting it."""
    _require_size(size)
    if not path.is_file():
        raise ExportError(f"missing ONNX graph for {size}: {path}")
    if path.stat().st_size <= 0:
        raise ExportError(f"ONNX graph is empty: {path}")
    try:
        import onnx
    except ImportError as exc:  # pragma: no cover - release env supplies it
        raise ExportError("onnx is required in the export environment") from exc
    try:
        model = onnx.load(str(path), load_external_data=False)
        onnx.checker.check_model(model)
    except Exception as exc:
        raise ExportError(f"invalid ONNX graph {path}: {exc}") from exc
    if model.functions or any(op.domain not in ("", "ai.onnx") for op in model.opset_import):
        raise ExportError(f"{path}: custom ONNX domains/functions are not allowed")
    if any(node.op_type == "NonMaxSuppression" for node in model.graph.node):
        raise ExportError(f"{path}: graph-side NMS is not allowed")
    if any(initializer.external_data for initializer in model.graph.initializer):
        raise ExportError(f"{path}: external ONNX weights are not allowed")
    if len(model.graph.input) != 1 or len(model.graph.output) != 1:
        raise ExportError(f"{path}: expected one input and one output tensor")
    input_type = model.graph.input[0].type.tensor_type.elem_type
    output_type = model.graph.output[0].type.tensor_type.elem_type
    if input_type != onnx.TensorProto.FLOAT or output_type != onnx.TensorProto.FLOAT:
        raise ExportError(
            f"{path}: input and output tensors must be FLOAT32, got {input_type} and {output_type}"
        )

    input_shape = _shape_from_value_info(model.graph.input[0])
    if input_shape == (1, 3, size, size):
        input_layout = "NCHW"
    elif input_shape == (1, size, size, 3):
        input_layout = "NHWC"
    else:
        raise ExportError(
            f"{path}: input must be [1,3,{size},{size}] or [1,{size},{size},3], got {input_shape}"
        )
    output_shape = _shape_from_value_info(model.graph.output[0])
    if len(output_shape) == 3 and output_shape[0] == 1 and output_shape[2] == 5:
        output_layout = "rows_last"
    elif len(output_shape) == 3 and output_shape[0] == 1 and output_shape[1] == 5:
        output_layout = "channels_first"
    elif len(output_shape) == 2 and output_shape[1] == 5:
        output_layout = "rows_last"
    else:
        raise ExportError(
            f"{path}: output must be [1,N,5], [1,5,N], or [N,5], got {output_shape}"
        )
    output_rows = (
        output_shape[1] if len(output_shape) == 3 and output_layout == "rows_last"
        else output_shape[2] if len(output_shape) == 3
        else output_shape[0]
    )
    if output_rows > MAX_OUTPUT_ROWS:
        raise ExportError(
            f"{path}: output row count {output_rows} exceeds Android limit {MAX_OUTPUT_ROWS}"
        )
    return model, GraphSpec(size, path, input_layout, output_layout, output_shape)


def _canonicalize_output(model: Any, spec: GraphSpec, destination: Path) -> Path:
    """Write a temporary graph with output rows in the Android [N,5] order."""
    if spec.output_layout != "channels_first":
        shutil.copyfile(spec.path, destination)
        return destination
    try:
        import onnx
        from onnx import helper
    except ImportError as exc:  # pragma: no cover - checked by _inspect_onnx
        raise ExportError("onnx is required to canonicalize detector outputs") from exc
    output = model.graph.output[0]
    n = spec.output_shape[2]
    original_name = output.name
    canonical_name = f"{original_name}_plantvision_rows_last"
    transpose = helper.make_node(
        "Transpose",
        inputs=[original_name],
        outputs=[canonical_name],
        perm=[0, 2, 1],
        name="plantvision_live_output_transpose",
    )
    model.graph.node.append(transpose)
    output.CopyFrom(helper.make_tensor_value_info(canonical_name, onnx.TensorProto.FLOAT, [1, n, 5]))
    try:
        onnx.checker.check_model(model)
        onnx.save(model, str(destination))
    except Exception as exc:
        raise ExportError(f"failed to canonicalize ONNX output {spec.path}: {exc}") from exc
    return destination


def _converter_code() -> str:
    # Keep this code self-contained so the converter process never imports this
    # repository's modules or inherits a stale PYTHONPATH.
    return (
        "import sys, onnx2tf\n"
        "onnx2tf.convert(input_onnx_file_path=sys.argv[1], "
        "output_folder_path=sys.argv[2], output_dynamic_range_quantized_tflite=False, "
        "copy_onnx_input_output_names_to_tflite=True, non_verbose=True)\n"
    )


# onnx2tf validates each converted op on sample images when every input is a
# static 4-D image batch (our fixed batch-1 detectors). It reads them from this
# file in its working directory and otherwise downloads it from a GitHub release
# that now answers 404 (9 bytes, "Not Found"), which np.load then rejects. A
# seeded local file keeps the conversion offline and reproducible; the images
# only feed onnx2tf's per-op ONNX/TF comparison, never the exported weights.
ONNX2TF_SAMPLE_NAME = "calibration_image_sample_data_20x128x128x3_float32.npy"
ONNX2TF_SAMPLE_SHAPE = (20, 128, 128, 3)


def write_onnx2tf_sample(directory: Path) -> Path:
    """Write onnx2tf's sample-image file: seeded uniform [0, 1) float32 NHWC."""
    import numpy as np

    path = directory / ONNX2TF_SAMPLE_NAME
    data = np.random.default_rng(0).random(ONNX2TF_SAMPLE_SHAPE, dtype=np.float32)
    np.save(path, data, allow_pickle=False)
    return path


def convert_onnx_to_tflite(source: Path, output_dir: Path, converter_python: Path) -> Path:
    """Run pinned onnx2tf in a clean subprocess and select one FLOAT32 graph."""
    if not converter_python.is_file():
        raise ExportError(f"converter Python does not exist: {converter_python}")
    output_dir.mkdir(parents=True, exist_ok=False)
    workdir = output_dir.parent / f"{output_dir.name}.onnx2tf-cwd"
    workdir.mkdir(exist_ok=False)
    write_onnx2tf_sample(workdir)
    env = {
        key: value
        for key, value in os.environ.items()
        if key not in {"PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP"}
    }
    env.update(
        PATH=f"{converter_python.parent}{os.pathsep}{os.environ.get('PATH', '')}",
        PYTHONNOUSERSITE="1",
        CUDA_VISIBLE_DEVICES="",
        TF_CPP_MIN_LOG_LEVEL="2",
    )
    try:
        process = subprocess.run(
            [str(converter_python), "-c", _converter_code(), str(source), str(output_dir)],
            env=env,
            cwd=workdir,
            capture_output=True,
            text=True,
            timeout=1800,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ExportError(f"onnx2tf could not run for {source}: {exc}") from exc
    finally:
        shutil.rmtree(workdir, ignore_errors=True)
    if process.returncode:
        tail = "\n".join((process.stdout + process.stderr).strip().splitlines()[-30:])
        raise ExportError(f"onnx2tf failed for {source} (exit {process.returncode}):\n{tail}")
    # A model stem can itself contain "float32", even on a FLOAT16 sibling.
    float32 = [path for path in output_dir.glob("*_float32.tflite") if path.is_file()]
    if len(float32) != 1:
        names = [path.name for path in sorted(output_dir.iterdir())]
        raise ExportError(
            f"onnx2tf must emit exactly one FLOAT32 TFLite for {source}, "
            f"found {len(float32)} (contents: {names})"
        )
    return float32[0]


def _load_tflite_interpreter(path: Path) -> Any:
    # The notebook's converter venv pins ai-edge-litert (onnx2tf loads it too).
    # No TensorFlow fallback: server/ never imports a training framework.
    try:
        from ai_edge_litert.interpreter import Interpreter
    except Exception as exc:  # pragma: no cover - release env supplies it
        raise ExportError("ai-edge-litert is required in the converter environment") from exc
    try:
        interpreter = Interpreter(model_path=str(path))
        interpreter.allocate_tensors()
        return interpreter
    except Exception as exc:
        raise ExportError(f"TFLite graph cannot be loaded: {path}: {exc}") from exc


def _output_shape_from_details(details: dict[str, Any]) -> tuple[int, ...]:
    raw = details.get("shape")
    if raw is None:
        raise ExportError("TFLite tensor has no shape")
    shape = tuple(int(value) for value in raw)
    signature = tuple(int(value) for value in details.get("shape_signature", shape))
    if signature != shape or any(value <= 0 for value in shape):
        raise ExportError(f"TFLite tensor shape must be static and positive, got {shape} and {signature}")
    return shape


def _canonical_output(array: Any, *, name: str) -> Any:
    """Return detector output as float32 [N,5] for parity comparisons."""
    import numpy as np

    value = np.asarray(array, dtype=np.float32)
    if value.ndim == 3 and value.shape[0] == 1:
        value = value[0]
    if value.ndim != 2:
        raise ExportError(f"{name} output must be rank 2/3, got {value.shape}")
    if value.shape[1] == 5:
        rows = value
    elif value.shape[0] == 5:
        rows = value.T
    else:
        raise ExportError(f"{name} output must have one axis of width 5, got {value.shape}")
    if rows.shape[0] <= 0 or not np.isfinite(rows).all():
        raise ExportError(f"{name} output has no finite prediction rows")
    if rows.shape[0] > MAX_OUTPUT_ROWS:
        raise ExportError(
            f"{name} output row count {rows.shape[0]} exceeds Android limit {MAX_OUTPUT_ROWS}"
        )
    return np.ascontiguousarray(rows)


def verify_tflite_parity(
    tflite: Path,
    spec: GraphSpec,
    *,
    probes: int = 3,
    seed: int = 0,
    atol: float = 1e-2,
    rtol: float = 1e-2,
) -> dict[str, float | int]:
    """Require Android tensor shapes and compare deterministic ORT/TFLite probes."""
    if probes < 1:
        raise ExportError("parity probe count must be positive")
    try:
        import numpy as np
        import onnxruntime as ort
    except ImportError as exc:  # pragma: no cover - release env supplies both
        raise ExportError("numpy and onnxruntime are required for parity") from exc
    interpreter = _load_tflite_interpreter(tflite)
    input_details = interpreter.get_input_details()
    output_details = interpreter.get_output_details()
    if len(input_details) != 1 or len(output_details) != 1:
        raise ExportError("Android detector contract requires one TFLite input and one output")
    input_detail, output_detail = input_details[0], output_details[0]
    if np.dtype(input_detail.get("dtype")) != np.dtype(np.float32):
        raise ExportError(f"TFLite input must be FLOAT32, got {input_detail.get('dtype')}")
    if np.dtype(output_detail.get("dtype")) != np.dtype(np.float32):
        raise ExportError(f"TFLite output must be FLOAT32, got {output_detail.get('dtype')}")
    input_shape = _output_shape_from_details(input_detail)
    if input_shape != (1, spec.size, spec.size, 3):
        raise ExportError(
            f"Android detector input must be [1,{spec.size},{spec.size},3], got {input_shape}"
        )
    output_shape = _output_shape_from_details(output_detail)
    if not (
        (len(output_shape) == 3 and output_shape[0] == 1 and output_shape[2] == 5)
        or (len(output_shape) == 2 and output_shape[1] == 5)
    ):
        raise ExportError(f"Android detector output must be [1,N,5] or [N,5], got {output_shape}")
    output_rows = output_shape[1] if len(output_shape) == 3 else output_shape[0]
    if output_rows > MAX_OUTPUT_ROWS:
        raise ExportError(
            f"Android detector output row count {output_rows} exceeds {MAX_OUTPUT_ROWS}"
        )

    # Include the layout rewrite itself in parity by comparing the unmodified source.
    session = ort.InferenceSession(str(spec.path), providers=["CPUExecutionProvider"])
    if len(session.get_inputs()) != 1 or len(session.get_outputs()) != 1:
        raise ExportError("source ONNX graph must have one input and one output")
    onnx_input = session.get_inputs()[0]
    onnx_shape = tuple(int(value) if isinstance(value, int) else -1 for value in onnx_input.shape)
    expected_onnx_shape = (1, 3, spec.size, spec.size) if spec.input_layout == "NCHW" else (1, spec.size, spec.size, 3)
    if onnx_shape != expected_onnx_shape:
        raise ExportError(f"source ONNX input shape changed unexpectedly: {onnx_shape}")
    rng = np.random.default_rng(seed)
    max_abs = 0.0
    max_rel = 0.0
    score_crossings = 0
    # LeafDetector reads the sidecar as Float and includes the lower bound.
    threshold = np.float32(DEFAULT_SCORE_THRESHOLD)
    for _ in range(probes):
        nhwc = rng.random((1, spec.size, spec.size, 3), dtype=np.float32)
        ort_input = np.transpose(nhwc, (0, 3, 1, 2)) if spec.input_layout == "NCHW" else nhwc
        expected = _canonical_output(session.run(None, {onnx_input.name: ort_input})[0], name="ONNX")
        interpreter.set_tensor(int(input_detail["index"]), nhwc)
        interpreter.invoke()
        actual = _canonical_output(interpreter.get_tensor(int(output_detail["index"])), name="TFLite")
        if actual.shape != expected.shape:
            raise ExportError(f"ORT/TFLite output shape mismatch: {expected.shape} vs {actual.shape}")
        delta = np.abs(actual - expected)
        denominator = np.maximum(np.abs(expected), 1e-6)
        max_abs = max(max_abs, float(delta.max()))
        max_rel = max(max_rel, float((delta / denominator).max()))
        if not np.allclose(actual, expected, atol=atol, rtol=rtol):
            raise ExportError(f"ORT/TFLite output divergence (max absolute error {max_abs:.6g})")
        for name, scores in (("ONNX", expected[:, 4]), ("TFLite", actual[:, 4])):
            if np.any((scores < 0) | (scores > 1)):
                raise ExportError(f"{name} graph emitted scores outside [0, 1]")
        expected_scores = expected[:, 4] >= threshold
        actual_scores = actual[:, 4] >= threshold
        score_crossings += int(np.count_nonzero(expected_scores != actual_scores))
    if score_crossings:
        raise ExportError(f"ORT/TFLite score threshold crossings: {score_crossings}")
    print(
        f"Live parity {spec.size}px: ONNX {onnx_input.name} {onnx_shape} -> {spec.output_shape}, "
        f"LiteRT {input_shape} -> {output_shape}, {probes} probes, "
        f"max_abs={max_abs:.6g}, max_relative={max_rel:.6g}, crossings=0",
        file=sys.stderr,
    )
    return {"probes": probes, "max_abs": max_abs, "max_relative": max_rel}


def build_classes(
    version: str,
    graph_digests: dict[str, str],
    *,
    class_names: Iterable[str] = DEFAULT_CLASS_NAMES,
    score_threshold: float = DEFAULT_SCORE_THRESHOLD,
    nms_iou: float = DEFAULT_NMS_IOU,
    max_detections: int = DEFAULT_MAX_DETECTIONS,
    checkpoint: str = "stage1",
) -> dict[str, Any]:
    """Build the sidecar consumed by Android and ``routes_live.py``."""
    normalized_graph_digests = {
        str(key): str(value).lower() for key, value in graph_digests.items()
    }
    raw_names = list(class_names)
    names = [str(name).strip() for name in raw_names]
    if not version.strip():
        raise ExportError("model version must not be blank")
    if checkpoint not in {"stage1", "dense"}:
        raise ExportError("unknown live checkpoint")
    if names != raw_names or not names or len(set(names)) != len(names):
        raise ExportError("class names must be non-empty, trimmed and unique")
    if not (math.isfinite(score_threshold) and 0.0 <= score_threshold <= 1.0):
        raise ExportError("score threshold must be finite and in [0,1]")
    if not (math.isfinite(nms_iou) and 0.0 <= nms_iou <= 1.0):
        raise ExportError("NMS IoU threshold must be finite and in [0,1]")
    if not 1 <= max_detections <= 256:
        raise ExportError("max detections must be in [1,256]")
    if set(normalized_graph_digests) != {str(size) for size in SUPPORTED_SIZES}:
        raise ExportError("graph digests must contain exactly 320 and 640")
    if any(
        len(value) != 64
        or any(character not in "0123456789abcdefABCDEF" for character in value)
        for value in normalized_graph_digests.values()
    ):
        raise ExportError("graph digests must be SHA-256 values")
    return {
        "model_family": MODEL_FAMILY,
        "model_version": version.strip(),
        "class_names": names,
        "detector_classes": ["plant_leaf"],
        "training": {"img_size": 640, "input_sizes": list(SUPPORTED_SIZES), "checkpoint": checkpoint},
        "inference": {
            "layout": "NHWC",
            "output_semantics": OUTPUT_SEMANTICS,
            "normalize_mean": DEFAULT_MEAN,
            "normalize_std": DEFAULT_STD,
            "letterbox": {"padding": 114, "resize": "aspect_preserving_center"},
        },
        "detector": {
            "score_threshold": score_threshold,
            "nms_iou_threshold": nms_iou,
            "max_detections": max_detections,
        },
        "graph_sha256": {
            str(size): normalized_graph_digests[str(size)] for size in SUPPORTED_SIZES
        },
    }


def build_manifest(static_dir: Path, classes: dict[str, Any]) -> dict[str, Any]:
    """Build the same per-size payload served by ``routes_live``."""
    version = classes.get("model_version")
    if not isinstance(version, str) or not version.strip():
        raise ExportError("classes.json model_version is required")
    models: dict[str, Any] = {}
    for size in SUPPORTED_SIZES:
        path = static_dir / f"detector_{size}.tflite"
        if not path.is_file() or path.stat().st_size <= 0 or path.stat().st_size > MAX_MODEL_BYTES:
            raise ExportError(f"invalid detector artifact: {path}")
        digest = _sha256(path)
        declared = (classes.get("graph_sha256") or {}).get(str(size))
        if digest != declared:
            raise ExportError(f"graph_sha256 mismatch for {size}: {declared} != {digest}")
        size_classes = {**classes, "training": {**classes["training"], "img_size": size}}
        size_classes_hash = classes_sha256(size_classes)
        models[str(size)] = {
            "sha256": digest,
            "size_bytes": path.stat().st_size,
            "filename": path.name,
            "classes": size_classes,
            "classes_sha256": size_classes_hash,
            "bundle_sha256": bundle_sha256(digest, size_classes_hash),
        }
    default = models["320"]
    return {
        "available": True,
        "version": version,
        "classes_sha256": default["classes_sha256"],
        "bundle_sha256": default["bundle_sha256"],
        "bundle_schema_version": BUNDLE_SCHEMA_VERSION,
        "classes": default["classes"],
        "models": models,
        "default_input_size": 320,
    }


def export_bundle(
    onnx_320: Path,
    onnx_640: Path,
    output_dir: Path,
    *,
    version: str,
    converter_python: Path | None = None,
    probes: int = 3,
    seed: int = 0,
    class_names: Iterable[str] = DEFAULT_CLASS_NAMES,
    checkpoint: str = "stage1",
) -> dict[str, Any]:
    """Convert and verify both graphs, publishing one atomic static directory."""
    if output_dir.exists():
        raise ExportError(f"refusing to overwrite existing output directory: {output_dir}")
    # Keep the venv launcher symlink intact. Resolving it to the base Python
    # strips the converter environment's site-packages and makes onnx2tf/LiteRT
    # appear missing on standard uv/venv installations.
    converter = (converter_python or Path(sys.executable)).absolute()
    source_paths = {320: Path(onnx_320).resolve(), 640: Path(onnx_640).resolve()}
    parent = output_dir.resolve().parent
    parent.mkdir(parents=True, exist_ok=True)
    temporary = parent / f".{output_dir.name}.tmp-{uuid.uuid4().hex}"
    graph_digests: dict[str, str] = {}
    try:
        temporary.mkdir()
        for size in SUPPORTED_SIZES:
            source = source_paths[size]
            model, spec = _inspect_onnx(source, size)
            canonical = temporary / f"detector_{size}.canonical.onnx"
            _canonicalize_output(model, spec, canonical)
            converted = temporary / f"converted_{size}"
            tflite = convert_onnx_to_tflite(canonical, converted, converter)
            opsets = [op.version for op in model.opset_import if op.domain in ("", "ai.onnx")]
            print(f"Live parity {size}px: ONNX opsets {opsets}, selected {tflite.name}", file=sys.stderr)
            final = temporary / f"detector_{size}.tflite"
            shutil.copyfile(tflite, final)
            verify_tflite_parity(final, spec, probes=probes, seed=seed + size)
            graph_digests[str(size)] = _sha256(final)
        classes = build_classes(version, graph_digests, class_names=class_names, checkpoint=checkpoint)
        (temporary / "classes.json").write_text(
            json.dumps(classes, ensure_ascii=False, sort_keys=True, indent=2) + "\n",
            encoding="utf-8",
        )
        manifest = build_manifest(temporary, classes)
        (temporary / "live_manifest.json").write_text(
            json.dumps(manifest, ensure_ascii=False, sort_keys=True, indent=2) + "\n",
            encoding="utf-8",
        )
        # ONNX intermediates and converter logs are intentionally not shipped.
        for path in list(temporary.iterdir()):
            if path.name not in {"detector_320.tflite", "detector_640.tflite", "classes.json", "live_manifest.json"}:
                if path.is_dir():
                    shutil.rmtree(path)
                else:
                    path.unlink()
        temporary.rename(output_dir)
    except Exception:
        shutil.rmtree(temporary, ignore_errors=True)
        raise
    return manifest


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--onnx-320", type=Path, required=True)
    parser.add_argument("--onnx-640", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--checkpoint", choices=("stage1", "dense"), default="stage1")
    parser.add_argument("--converter-python", type=Path)
    parser.add_argument("--probes", type=int, default=3)
    parser.add_argument("--seed", type=int, default=0)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    try:
        manifest = export_bundle(
            args.onnx_320,
            args.onnx_640,
            args.output_dir,
            version=args.version,
            checkpoint=args.checkpoint,
            converter_python=args.converter_python,
            probes=args.probes,
            seed=args.seed,
        )
    except ExportError as exc:
        print(f"export refused: {exc}", file=sys.stderr)
        return 2
    print(json.dumps(manifest, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
