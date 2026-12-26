"""Fail-closed verification for immutable PlantVision serving bundles.

Training/export belongs exclusively to ``train_notebook.ipynb``.  This module
does no conversion, calibration, download, or repair: it verifies the notebook's
``bundle_manifest.json`` and returns the exact graph paths selected there.
"""

from __future__ import annotations

import hashlib
import json
import math
import re
import sys
from contextlib import nullcontext
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import BinaryIO, cast

_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
# Notebook modes that swap the backbone (§1 TRAIN_MODES with a ``loader``) and the
# one family each exports. Their preprocessing reaches the server through
# classes.json like every other bundle's, so serving needs no other change.
_BACKBONE_MODE_FAMILY = {"siglip2_gamma": "gamma", "siglip2_frontier": "frontier"}
_KNOWN_ARTIFACT_ROLES = {
    "aqua_classes",
    "aqua_classifier",
    "aqua_onnx",
    "classifier",
    "classes",
    "conformal",
    "data_manifest",
    "detector",
    "ood_embedding",
    "run_manifest",
    "temperature",
    # Optional Android live detector profile. All four records are required
    # together when present so a stale graph or sidecar cannot become the
    # admin-only runtime simply because it happens to sit under live/.
    "live_detector_320",
    "live_detector_640",
    "live_classes",
    "live_manifest",
}
_TOP_LEVEL_FIELDS = {
    "artifacts",
    "bundle_id",
    "bundle_id_algorithm",
    "classifier_selection",
    "data_manifest",
    "manifest_file",
    "model_family",
    "model_version",
    "run_id",
    "schema_version",
    "serving_contract",
    "train_mode",
}


class BundleLoadError(RuntimeError):
    """A serving bundle is missing, mixed, corrupt, or contract-incompatible."""


YOLO_LAYOUT = "yolo_cxcywh_v1"
DETR_LAYOUT = "detr_cxcywh_v1"


def detector_output_layout(section: object) -> str:
    """Missing layout is the original one-output YOLO contract, never auto-detect."""
    if section is None:
        return YOLO_LAYOUT
    if not isinstance(section, dict):
        raise BundleLoadError("detector must be an object")
    layout = section.get("output_layout", YOLO_LAYOUT)
    if layout not in (YOLO_LAYOUT, DETR_LAYOUT):
        raise BundleLoadError(f"Unsupported detector.output_layout: {layout!r}")
    return layout


def context_margin(metadata: object) -> float:
    """Extra fraction of each box dimension, per edge, beyond legacy padding."""
    if isinstance(metadata, dict):
        value = metadata.get("context_margin", 0.0)
        if type(value) in (float, int) and 0 <= value <= 1:
            return float(value)
    raise BundleLoadError("Invalid inference.context_margin (expected a number in [0, 1])")


@dataclass(frozen=True)
class Vote:
    """One calibrated probability vote. The legacy contract needs no extra metadata."""

    rule: str = "equal_mean_probabilities"
    frame_weight: float = 1.0

    @classmethod
    def parse(cls, raw: object) -> Vote:
        if isinstance(raw, dict):
            if raw == {"rule": "equal_mean_probabilities"}:
                return cls()
            if (set(raw) == {"rule", "frame_weight"}
                    and raw["rule"] in ("area_weighted_mean", "frame_weighted_mean")):
                weight = raw["frame_weight"]
                if type(weight) in (float, int) and 0 < weight <= sys.float_info.max:
                    return cls(raw["rule"], float(weight))
        raise BundleLoadError(f"Invalid inference.vote: {raw!r}")

    @classmethod
    def from_metadata(cls, metadata: dict) -> Vote:
        return cls.parse(metadata["vote"]) if "vote" in metadata else cls()

    def require_frame(self, enabled: bool) -> None:
        if self.rule != "equal_mean_probabilities" and not enabled:
            raise BundleLoadError("Weighted inference.vote requires fold_whole_frame_vote")


@dataclass(frozen=True)
class VerifiedBundle:
    root: Path
    manifest: dict
    classifier_path: Path
    detector_path: Path
    manifest_sha256: str
    serving_contract_sha256: str


def _canonical_json(value: object) -> bytes:
    return json.dumps(
        value,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
        allow_nan=False,
    ).encode("utf-8")


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _strict_json(path: Path) -> dict:
    def _reject_constant(value: str):
        raise ValueError(f"non-standard JSON constant {value}")

    try:
        parsed = json.loads(
            path.read_text(encoding="utf-8"),
            parse_constant=_reject_constant,
        )
    except (OSError, UnicodeError, ValueError, TypeError) as exc:
        raise BundleLoadError(f"Invalid JSON artifact {path}: {exc}") from exc
    if not isinstance(parsed, dict):
        raise BundleLoadError(f"JSON artifact {path} must contain an object")
    return parsed


def _safe_artifact_path(root: Path, raw: object, *, role: str) -> Path:
    if not isinstance(raw, str) or not raw or "\\" in raw:
        raise BundleLoadError(f"Manifest artifact {role!r} has an invalid path {raw!r}")
    posix = PurePosixPath(raw)
    if posix.is_absolute() or any(part in ("", ".", "..") for part in posix.parts):
        raise BundleLoadError(f"Manifest artifact {role!r} has an unsafe path {raw!r}")
    candidate = root.joinpath(*posix.parts)
    try:
        resolved = candidate.resolve(strict=True)
    except OSError as exc:
        raise BundleLoadError(
            f"Manifest artifact {role!r} is missing: {candidate}"
        ) from exc
    if resolved == root or root not in resolved.parents or not resolved.is_file():
        raise BundleLoadError(
            f"Manifest artifact {role!r} escapes the bundle or is not a file: {candidate}"
        )
    return resolved


def _verify_artifact(root: Path, role: str, record: object) -> Path | None:
    if record is None:
        return None
    if not isinstance(record, dict):
        raise BundleLoadError(f"Manifest artifact {role!r} must be an object or null")
    if set(record) != {"path", "sha256", "size_bytes"}:
        raise BundleLoadError(
            f"Manifest artifact {role!r} must contain only path/sha256/size_bytes"
        )
    digest = record.get("sha256")
    size = record.get("size_bytes")
    if not isinstance(digest, str) or not _SHA256_RE.fullmatch(digest):
        raise BundleLoadError(f"Manifest artifact {role!r} has an invalid SHA-256")
    if isinstance(size, bool) or not isinstance(size, int) or size <= 0:
        raise BundleLoadError(f"Manifest artifact {role!r} has an invalid byte size")
    path = _safe_artifact_path(root, record.get("path"), role=role)
    actual_size = path.stat().st_size
    if actual_size != size:
        raise BundleLoadError(
            f"Manifest artifact {role!r} size mismatch: {actual_size} != {size}"
        )
    actual_digest = _sha256_file(path)
    if actual_digest != digest:
        raise BundleLoadError(
            f"Manifest artifact {role!r} SHA-256 mismatch: {actual_digest} != {digest}"
        )
    return path


def _validate_classes_contract(classes: dict, *, version: str, family: str, run_id: str) -> None:
    """Reject metadata that would make the classifier use runtime defaults."""
    if classes.get("model_version") != version:
        raise BundleLoadError("Manifest model_version does not match classes.json")
    if classes.get("model_family") != family:
        raise BundleLoadError("Manifest model_family does not match classes.json")
    if classes.get("run_id") != run_id:
        raise BundleLoadError("Manifest run_id does not match classes.json")

    names = classes.get("class_names")
    if (
        not isinstance(names, list)
        or not names
        or any(
            not isinstance(name, str) or not name or name != name.strip()
            for name in names
        )
        or len(set(names)) != len(names)
    ):
        raise BundleLoadError("classes.json -> class_names must be unique trimmed strings")
    architecture = classes.get("architecture")
    if not isinstance(architecture, str) or not architecture.strip():
        raise BundleLoadError("classes.json -> architecture must be non-empty")
    if classes.get("detector_classes") != ["plant_leaf"]:
        raise BundleLoadError("classes.json -> detector_classes must equal ['plant_leaf']")

    training = classes.get("training")
    if not isinstance(training, dict):
        raise BundleLoadError("classes.json -> training must be an object")
    img_size = training.get("img_size")
    ratio = training.get("eval_resize_ratio")
    if isinstance(img_size, bool) or not isinstance(img_size, int) or not 1 <= img_size <= 4096:
        raise BundleLoadError("classes.json -> training.img_size is invalid")
    if (
        isinstance(ratio, bool)
        or not isinstance(ratio, (int, float))
        or not math.isfinite(float(ratio))
        or not 1.0 <= float(ratio) <= 4.0
    ):
        raise BundleLoadError("classes.json -> training.eval_resize_ratio is invalid")
    if training.get("architecture") != architecture:
        raise BundleLoadError("classes.json architecture fields disagree")

    inference = classes.get("inference")
    if not isinstance(inference, dict):
        raise BundleLoadError("classes.json -> inference must be an object")
    if inference.get("layout") != "NCHW":
        raise BundleLoadError("classes.json -> inference.layout must equal NCHW")
    if inference.get("tta") not in {"none", "hflip"}:
        raise BundleLoadError("classes.json -> inference.tta is unsupported")
    if inference.get("output_semantics") != "logits":
        raise BundleLoadError("classes.json -> inference.output_semantics must equal logits")
    for key, positive in (("normalize_mean", False), ("normalize_std", True)):
        values = inference.get(key)
        if (
            not isinstance(values, list)
            or len(values) != 3
            or any(
                isinstance(value, bool)
                or not isinstance(value, (int, float))
                or not math.isfinite(float(value))
                or (positive and float(value) <= 0)
                for value in values
            )
        ):
            raise BundleLoadError(f"classes.json -> inference.{key} is invalid")

    ood = classes.get("ood")
    if not isinstance(ood, dict):
        raise BundleLoadError("classes.json -> ood must be an object")
    required_ood = {
        "embedding", "max_logit_floor", "max_logit_scope", "nap_head_mass_floor",
    }
    if not required_ood.issubset(ood):
        raise BundleLoadError(
            f"classes.json -> ood is missing {sorted(required_ood - set(ood))}"
        )
    if ood.get("max_logit_scope") not in {"all_classes", "plant_only"}:
        raise BundleLoadError("classes.json -> ood.max_logit_scope is unsupported")
    for key, upper in (("max_logit_floor", None), ("nap_head_mass_floor", 1.0)):
        value = ood.get(key)
        if value is None:
            continue
        if (
            isinstance(value, bool)
            or not isinstance(value, (int, float))
            or not math.isfinite(float(value))
            or (upper is not None and not 0.0 <= float(value) <= upper)
        ):
            raise BundleLoadError(f"classes.json -> ood.{key} is invalid")
    _validate_served_gate(ood.get("served_gate"))


def _validate_served_gate(gate: object) -> None:
    """Check the served-statistic thresholds the notebook fits in §6.

    ``null`` means the overlay is off. A declared gate must carry at least one
    finite threshold: ``embedding_threshold`` (cosine k-NN distance, in
    ``[0, 2]``) or ``max_logit_floor`` (non-negative). A gate with neither is a
    sidecar that says "enabled" while nothing can fire, which the notebook is
    written never to emit — reject it rather than serve a silent no-op.
    """
    if gate is None:
        return
    if not isinstance(gate, dict):
        raise BundleLoadError("classes.json -> ood.served_gate must be an object or null")
    for key, upper in (("embedding_threshold", 2.0), ("max_logit_floor", None)):
        value = gate.get(key)
        if value is None:
            continue
        if (
            isinstance(value, bool)
            or not isinstance(value, (int, float))
            or not math.isfinite(float(value))
            or float(value) < 0.0
            or (upper is not None and float(value) > upper)
        ):
            raise BundleLoadError(f"classes.json -> ood.served_gate.{key} is invalid")
    if gate.get("embedding_threshold") is None and gate.get("max_logit_floor") is None:
        raise BundleLoadError(
            "classes.json -> ood.served_gate declares no threshold; write null to disable"
        )


_SERVING_CONTRACT_SECTIONS = {
    "detector": (
        "path", "class_names", "img_size", "min_confidence", "nms_iou", "max_detections",
    ),
    "crop": (
        "max_crops", "min_size_px", "min_area_fraction", "padding_ratio",
        "fold_whole_frame_vote", "member_selection", "vote_aggregation",
        "whole_frame_vote_weight",
    ),
    "classifier": (
        "path", "img_size", "eval_resize_ratio", "resize", "crop",
        "normalize_mean", "normalize_std", "tta", "tta_aggregation",
        "output_semantics",
    ),
    "blur": (
        "enabled", "policy", "variance_laplacian_floor", "downscale_max_side",
    ),
    "ood": (
        "policy", "detector_confidence_floor", "classifier_signal_priority",
        "embedding_aggregation", "max_logit_aggregation", "nap_head_veto",
        "served_gate_enabled", "served_gate", "config_source",
    ),
}


def _validate_serving_contract_schema(contract: object) -> dict:
    """Structural serving-contract check that does not load graphs.

    Live numeric levers (detector threshold, crop padding, TTA, ...) are
    bound later by the pipeline against the actual runtime. This still
    rejects a stub object that cannot possibly start the API.
    """
    if not isinstance(contract, dict) or contract.get("schema_version") != 1:
        raise BundleLoadError("bundle_manifest.json -> serving_contract.schema_version must equal 1")
    missing_sections = sorted(set(_SERVING_CONTRACT_SECTIONS) - set(contract))
    if missing_sections:
        raise BundleLoadError(
            f"serving_contract is missing sections {missing_sections}"
        )
    for section, keys in _SERVING_CONTRACT_SECTIONS.items():
        body = contract.get(section)
        if not isinstance(body, dict):
            raise BundleLoadError(f"serving_contract.{section} must be an object")
        missing = [key for key in keys if key not in body]
        if missing:
            raise BundleLoadError(
                f"serving_contract.{section} is missing {missing}"
            )
    detector = contract["detector"]
    if detector.get("path") != "detector.onnx":
        raise BundleLoadError("serving_contract.detector.path must equal detector.onnx")
    if detector.get("class_names") != ["plant_leaf"]:
        raise BundleLoadError("serving_contract.detector.class_names must equal ['plant_leaf']")
    crop = contract["crop"]
    if crop.get("member_selection") != "detector_confidence_descending":
        raise BundleLoadError("serving_contract.crop.member_selection is unsupported")
    if crop.get("vote_aggregation") not in (
        "equal_mean_probabilities", "area_weighted_mean", "frame_weighted_mean",
    ):
        raise BundleLoadError("serving_contract.crop.vote_aggregation is unsupported")
    classifier = contract["classifier"]
    if classifier.get("resize") != "shorter_side" or classifier.get("crop") != "center":
        raise BundleLoadError("serving_contract.classifier preprocess is unsupported")
    if classifier.get("output_semantics") != "logits":
        raise BundleLoadError("serving_contract.classifier.output_semantics must equal logits")
    if classifier.get("tta") not in {"none", "hflip"}:
        raise BundleLoadError("serving_contract.classifier.tta is unsupported")
    blur = contract["blur"]
    if blur.get("enabled") is not True or blur.get("policy") != "abstain":
        raise BundleLoadError("serving_contract.blur must abstain when enabled")
    ood = contract["ood"]
    if ood.get("policy") != "detector_and_classifier_signal_with_nap_head_veto":
        raise BundleLoadError("serving_contract.ood.policy is unsupported")
    if ood.get("classifier_signal_priority") != "embedding_knn_else_max_logit":
        raise BundleLoadError("serving_contract.ood.classifier_signal_priority is unsupported")
    if ood.get("config_source") != "classes.json#ood":
        raise BundleLoadError("serving_contract.ood.config_source is unsupported")
    if not isinstance(ood.get("served_gate_enabled"), bool):
        raise BundleLoadError("serving_contract.ood.served_gate_enabled must be a boolean")
    if ood.get("served_gate") is not None and not isinstance(ood.get("served_gate"), dict):
        raise BundleLoadError("serving_contract.ood.served_gate must be an object or null")
    return contract


LIVE_MODEL_FILES = {320: "detector_320.tflite", 640: "detector_640.tflite"}
_MAX_LIVE_MODEL_BYTES = 64 * 1024 * 1024


def _validate_live_classes(meta: dict) -> None:
    if {"_model_sha256", "_classes_sha256", "_bundle_sha256", "_model_version"} & meta.keys():
        raise BundleLoadError("live/classes.json contains reserved Android bindings")
    names = meta.get("class_names")
    if (
        not isinstance(names, list) or not names
        or any(not isinstance(n, str) or not n or n != n.strip() for n in names)
        or len(set(names)) != len(names)
    ):
        raise BundleLoadError("live/classes.json class_names must be unique trimmed strings")
    if meta.get("model_family") != "live_detector":
        raise BundleLoadError("live/classes.json model_family must equal live_detector")
    version = meta.get("model_version")
    if not isinstance(version, str) or not version.strip():
        raise BundleLoadError("live/classes.json model_version must be non-empty")
    training = meta.get("training")
    size = training.get("img_size") if isinstance(training, dict) else None
    if type(size) is not int or size not in LIVE_MODEL_FILES:
        raise BundleLoadError("live/classes.json training.img_size must be 320 or 640")
    inference = meta.get("inference")
    if not isinstance(inference, dict) or inference.get("layout") != "NHWC":
        raise BundleLoadError("live/classes.json inference.layout must equal NHWC")
    if inference.get("output_semantics") != "boxes_cxcywh_score_pixels":
        raise BundleLoadError("live/classes.json inference.output_semantics is invalid")
    for key in ("normalize_mean", "normalize_std"):
        values = inference.get(key)
        if not isinstance(values, list) or len(values) != 3 or any(
            type(value) not in (int, float) or not math.isfinite(value)
            or (key == "normalize_std" and value <= 0)
            for value in values
        ):
            raise BundleLoadError(f"live/classes.json inference.{key} is invalid")
    detector = meta.get("detector", {})
    if not isinstance(detector, dict):
        raise BundleLoadError("live/classes.json detector must be an object")
    for key in ("score_threshold", "nms_iou_threshold"):
        if key in detector and (type(detector[key]) not in (int, float) or not 0 <= detector[key] <= 1):
            raise BundleLoadError(f"live/classes.json detector.{key} is invalid")
    limit = detector.get("max_detections", 32)
    if type(limit) is not int or not 1 <= limit <= 256:
        raise BundleLoadError("live/classes.json detector.max_detections is invalid")


def verify_live_profile(directory: Path, *, bound: dict | None = None) -> dict:
    """Check the same four files at preflight and on each live request."""
    classes_path = directory / "classes.json"
    manifest_path = directory / "live_manifest.json"
    if bound is not None:
        # Keep the HTTP profile pinned to the bundle verified at startup, even
        # if a new, internally consistent directory appears during a rollout.
        for role, path in (("live_classes", classes_path), ("live_manifest", manifest_path)):
            record = bound["artifacts"].get(role)
            if not record or record["sha256"] != _sha256_file(path):
                raise BundleLoadError(f"Unbound or changed live artifact: {path.name}")
    meta = _strict_json(classes_path)
    manifest = _strict_json(manifest_path)
    _validate_live_classes(meta)
    if bound is not None and meta["model_version"] != bound["model_version"]:
        raise BundleLoadError("live/classes.json model_version does not match bundle")
    graphs = meta.get("graph_sha256")
    if not isinstance(graphs, dict) or set(graphs) != {"320", "640"}:
        raise BundleLoadError("live/classes.json graph_sha256 must bind both graphs")

    models = {}
    for size, name in LIVE_MODEL_FILES.items():
        path = directory / name
        length = path.stat().st_size
        if not path.is_file() or not 0 < length <= _MAX_LIVE_MODEL_BYTES:
            raise BundleLoadError(f"Invalid live detector file: {name}")
        digest = _sha256_file(path)
        declared = graphs[str(size)]
        if not isinstance(declared, str) or declared.lower() != digest:
            raise BundleLoadError(f"live/classes.json graph_sha256.{size} does not match artifact")
        # Android hashes the size-specific copy and checks it against its tensor.
        classes = {**meta, "training": {**meta["training"], "img_size": size}}
        classes_sha = hashlib.sha256(_canonical_json(classes)).digest()
        models[str(size)] = {
            "filename": name,
            "size_bytes": length,
            "sha256": digest,
            "classes": classes,
            "classes_sha256": classes_sha.hex(),
            "bundle_sha256": hashlib.sha256(
                b"plantvision-live-detector-v1\0" + bytes.fromhex(digest) + classes_sha
            ).hexdigest(),
        }
    expected = {
        "available": True,
        "version": meta["model_version"],
        "bundle_schema_version": 1,
        "default_input_size": 320,
        "models": models,
        **{key: models["320"][key] for key in ("classes", "classes_sha256", "bundle_sha256")},
    }
    # Compare canonical bytes because ordinary equality treats True and 1 as equal.
    for key, value in expected.items():
        if _canonical_json(manifest.get(key)) != _canonical_json(value):
            raise BundleLoadError(f"live/live_manifest.json {key} disagrees with the schema 1 profile")
    return expected


def verify_bundle(model_dir: Path) -> VerifiedBundle:
    """Verify one notebook-produced serving bundle and resolve exact graphs.

    Recognised sidecars and classifier siblings may not sit outside the
    manifest.  This prevents a stale file from a reused training/server directory
    from changing behavior merely because a filename happens to exist.
    """
    root = Path(model_dir).resolve(strict=True)
    if not root.is_dir():
        raise BundleLoadError(f"Model bundle root is not a directory: {root}")
    manifest_path = root / "bundle_manifest.json"
    if not manifest_path.is_file():
        raise BundleLoadError(
            f"Required bundle manifest is missing: {manifest_path}. Legacy unbound "
            "artifacts are diagnostic-only and cannot start the API."
        )
    manifest = _strict_json(manifest_path)
    if set(manifest) != _TOP_LEVEL_FIELDS:
        raise BundleLoadError(
            "bundle_manifest.json has missing/unknown top-level fields: "
            f"{sorted(set(manifest) ^ _TOP_LEVEL_FIELDS)}"
        )
    if manifest.get("schema_version") != 1:
        raise BundleLoadError("bundle_manifest.json -> schema_version must equal 1")
    if manifest.get("manifest_file") != "bundle_manifest.json":
        raise BundleLoadError("bundle_manifest.json -> manifest_file must name itself")
    if manifest.get("bundle_id_algorithm") != "sha256_canonical_json_without_bundle_id":
        raise BundleLoadError("Unsupported bundle_id_algorithm")
    bundle_id = manifest.get("bundle_id")
    if not isinstance(bundle_id, str) or not _SHA256_RE.fullmatch(bundle_id):
        raise BundleLoadError("bundle_manifest.json -> bundle_id must be a SHA-256")
    identity = dict(manifest)
    identity.pop("bundle_id")
    actual_bundle_id = hashlib.sha256(_canonical_json(identity)).hexdigest()
    if actual_bundle_id != bundle_id:
        raise BundleLoadError(
            f"bundle_manifest.json identity mismatch: {actual_bundle_id} != {bundle_id}"
        )
    version = manifest.get("model_version")
    if not isinstance(version, str) or not version.strip():
        raise BundleLoadError("bundle_manifest.json -> model_version must be non-empty")
    run_id = manifest.get("run_id")
    train_mode = manifest.get("train_mode")
    model_family = manifest.get("model_family")
    if not isinstance(run_id, str) or not run_id.strip():
        raise BundleLoadError("bundle_manifest.json -> run_id must be non-empty")
    if train_mode not in {"gamma", "frontier", "combined", *_BACKBONE_MODE_FAMILY}:
        raise BundleLoadError("bundle_manifest.json -> train_mode is unsupported")
    if model_family not in {"gamma", "frontier"}:
        raise BundleLoadError("Server bundle model_family must be gamma or frontier")
    if train_mode in _BACKBONE_MODE_FAMILY and model_family != _BACKBONE_MODE_FAMILY[train_mode]:
        raise BundleLoadError(
            f"bundle_manifest.json -> train_mode {train_mode} exports the "
            f"{_BACKBONE_MODE_FAMILY[train_mode]} family, not {model_family}"
        )

    selection = manifest.get("classifier_selection")
    if not isinstance(selection, dict):
        raise BundleLoadError("bundle_manifest.json -> classifier_selection must be an object")
    if selection.get("fallback_allowed") is not False:
        raise BundleLoadError("Serving manifests must declare fallback_allowed=false")
    selected_path = selection.get("path")
    fit_source = selection.get("calibration_source")
    if not isinstance(fit_source, str) or not fit_source:
        raise BundleLoadError("classifier_selection.calibration_source must be non-empty")

    artifacts = manifest.get("artifacts")
    if not isinstance(artifacts, dict):
        raise BundleLoadError("bundle_manifest.json -> artifacts must be an object")
    unknown = set(artifacts) - _KNOWN_ARTIFACT_ROLES
    if unknown:
        raise BundleLoadError(f"Unknown serving artifact roles: {sorted(unknown)}")
    for required in (
        "classifier",
        "detector",
        "classes",
        "temperature",
        "conformal",
        "data_manifest",
        "run_manifest",
    ):
        if required not in artifacts:
            raise BundleLoadError(f"Manifest does not explicitly declare artifact {required!r}")

    resolved = {
        role: _verify_artifact(root, role, record)
        for role, record in artifacts.items()
    }
    for required in (
        "classifier",
        "detector",
        "classes",
        "temperature",
        "conformal",
        "data_manifest",
        "run_manifest",
    ):
        if resolved.get(required) is None:
            raise BundleLoadError(f"Required serving artifact {required!r} is null")
    classifier = resolved["classifier"]
    detector = resolved["detector"]
    classes_path = resolved["classes"]
    assert classifier is not None and detector is not None and classes_path is not None
    if artifacts["classifier"].get("path") != selected_path:
        raise BundleLoadError("classifier_selection.path does not match artifacts.classifier.path")
    classifier_rel = artifacts["classifier"].get("path")
    detector_rel = artifacts["detector"].get("path")
    classes_rel = artifacts["classes"].get("path")
    if classifier_rel not in {"classifier.onnx", "classifier_int8.onnx"}:
        raise BundleLoadError("Selected classifier must be classifier.onnx or classifier_int8.onnx")
    if detector_rel != "detector.onnx" or classes_rel != "classes.json":
        raise BundleLoadError("Detector/classes artifacts must be detector.onnx/classes.json")
    for role, expected_name in (
        ("temperature", "temperature.json"),
        ("conformal", "conformal.json"),
    ):
        record = artifacts[role]
        if record is not None and record.get("path") != expected_name:
            raise BundleLoadError(f"Artifact {role!r} must be named {expected_name}")

    classes = _strict_json(classes_path)
    _validate_classes_contract(
        classes,
        version=version,
        family=model_family,
        run_id=run_id,
    )
    margin = context_margin(classes["inference"])
    vote = Vote.from_metadata(classes["inference"])
    for role, key in (("temperature", "source"), ("conformal", "fit_source")):
        path = resolved.get(role)
        if path is not None:
            sidecar = _strict_json(path)
            if sidecar.get(key) != fit_source:
                raise BundleLoadError(f"{role}.json was not fit for the selected classifier graph")
            if context_margin(sidecar) != margin:
                raise BundleLoadError(f"{role}.json context_margin differs from inference.context_margin")
            if Vote.from_metadata(sidecar) != vote:
                raise BundleLoadError(f"{role}.json vote differs from inference.vote")
    gate = classes["ood"].get("served_gate")
    if gate is not None and context_margin(gate.get("crop", {})) != margin:
        raise BundleLoadError("ood.served_gate.crop context_margin differs from inference.context_margin")
    if gate is not None and Vote.from_metadata(gate) != vote:
        raise BundleLoadError("ood.served_gate vote differs from inference.vote")

    emb = classes.get("ood", {}).get("embedding") if isinstance(classes.get("ood"), dict) else None
    if isinstance(emb, dict) and "bank_file" not in emb:
        # ood.py would default this to ``ood_embedding.npz`` at boot; a bound
        # bundle names its bank explicitly so preflight and boot judge the
        # same file (a bundle that verified here but failed at boot is the
        # worst outcome a preflight can have).
        raise BundleLoadError("classes.json ood.embedding must declare bank_file explicitly")
    declared_bank = emb.get("bank_file") if isinstance(emb, dict) else None
    ood_record = artifacts.get("ood_embedding")
    if declared_bank is None and ood_record is not None:
        raise BundleLoadError("Manifest lists an OOD bank that classes.json does not declare")
    if declared_bank is not None:
        if not isinstance(ood_record, dict) or ood_record.get("path") != declared_bank:
            raise BundleLoadError("classes.json OOD bank is not exactly bound by the manifest")

    lineage = manifest.get("data_manifest")
    if not isinstance(lineage, dict) or set(lineage) != {
        "path", "manifest_sha256", "dataset_sha256", "n_images",
    }:
        raise BundleLoadError("bundle_manifest.json -> data_manifest has an invalid schema")
    data_record = artifacts["data_manifest"]
    if (
        lineage.get("path") != "data_manifest.json"
        or not isinstance(data_record, dict)
        or data_record.get("path") != "data_manifest.json"
        or lineage.get("manifest_sha256") != data_record.get("sha256")
    ):
        raise BundleLoadError("Data-manifest identity is not bound to its artifact record")
    dataset_sha = lineage.get("dataset_sha256")
    n_images = lineage.get("n_images")
    if not isinstance(dataset_sha, str) or not _SHA256_RE.fullmatch(dataset_sha):
        raise BundleLoadError("data_manifest.dataset_sha256 must be a SHA-256")
    if isinstance(n_images, bool) or not isinstance(n_images, int) or n_images <= 0:
        raise BundleLoadError("data_manifest.n_images must be a positive integer")
    data_payload = _strict_json(cast(Path, resolved["data_manifest"]))
    if (
        data_payload.get("classification_sha256") != dataset_sha
        or data_payload.get("n_images") != n_images
    ):
        raise BundleLoadError("Bound data_manifest.json does not match lineage summary")
    if classes.get("data_manifest_sha256") != dataset_sha:
        raise BundleLoadError("classes.json data identity does not match bundle lineage")

    run_record = artifacts["run_manifest"]
    if not isinstance(run_record, dict) or run_record.get("path") != "run_manifest.json":
        raise BundleLoadError("run_manifest artifact must be named run_manifest.json")
    run_payload = _strict_json(cast(Path, resolved["run_manifest"]))
    for key, wanted in (
        ("run_id", run_id),
        ("model_version", version),
        ("train_mode", train_mode),
        ("model_family", model_family),
        ("data_identity", dataset_sha),
    ):
        if run_payload.get(key) != wanted:
            raise BundleLoadError(f"run_manifest.json -> {key} does not match bundle identity")

    aqua_roles = {"aqua_classifier", "aqua_classes", "aqua_onnx"}
    present_aqua = aqua_roles & set(artifacts)
    if present_aqua and present_aqua != aqua_roles:
        raise BundleLoadError("Aqua bundle profile must bind classifier, classes and ONNX together")
    if train_mode == "combined" and present_aqua != aqua_roles:
        raise BundleLoadError("Combined bundle is missing its current-run Aqua profile")
    for role, expected_path in (
        ("aqua_classifier", "aqua/aqua_classifier.tflite"),
        ("aqua_classes", "aqua/classes.json"),
        ("aqua_onnx", "aqua/aqua_student.onnx"),
    ):
        if role in artifacts:
            record = artifacts[role]
            if not isinstance(record, dict) or record.get("path") != expected_path:
                raise BundleLoadError(f"Manifest artifact {role!r} must be {expected_path}")

    live_roles = {
        "live_detector_320", "live_detector_640", "live_classes", "live_manifest",
    }
    present_live = live_roles & set(artifacts)
    if present_live and present_live != live_roles:
        raise BundleLoadError("Live detector profile must bind both graphs and both sidecars together")
    for role, expected_path in (
        ("live_detector_320", "live/detector_320.tflite"),
        ("live_detector_640", "live/detector_640.tflite"),
        ("live_classes", "live/classes.json"),
        ("live_manifest", "live/live_manifest.json"),
    ):
        if role in artifacts:
            record = artifacts[role]
            if not isinstance(record, dict) or record.get("path") != expected_path:
                raise BundleLoadError(f"Manifest artifact {role!r} must be {expected_path}")
    if present_live:
        try:
            verify_live_profile(root / "live", bound=manifest)
        except (ValueError, OverflowError, RecursionError) as exc:
            raise BundleLoadError("Invalid live detector metadata") from exc

    # A recognised optional file cannot influence the filename-based runtime
    # unless it is the exact file declared above.
    bound_paths = {path for path in resolved.values() if path is not None}
    for name in (
        "classifier.onnx",
        "classifier_int8.onnx",
        "temperature.json",
        "conformal.json",
        "ood_embedding.npz",
    ):
        candidate = root / name
        if candidate.is_file() and candidate.resolve() not in bound_paths:
            raise BundleLoadError(f"Recognised serving artifact is present but unbound: {candidate}")
    for name in (
        "detector_320.tflite", "detector_640.tflite", "classes.json", "live_manifest.json",
    ):
        candidate = root / "live" / name
        if candidate.is_file() and candidate.resolve() not in bound_paths:
            raise BundleLoadError(f"Recognised live artifact is present but unbound: {candidate}")

    contract = _validate_serving_contract_schema(manifest.get("serving_contract"))
    layout = detector_output_layout(classes.get("detector"))
    if detector_output_layout(contract["detector"]) != layout:
        raise BundleLoadError("serving_contract.detector.output_layout disagrees with classes.json")
    gate = classes["ood"].get("served_gate")
    if gate != contract["ood"]["served_gate"]:
        raise BundleLoadError("serving_contract.ood.served_gate disagrees with classes.json")
    if gate is not None and detector_output_layout(gate.get("detector")) != layout:
        raise BundleLoadError("Refit ood.served_gate for this detector.output_layout")

    crop = contract["crop"]
    if context_margin(crop) != margin:
        raise BundleLoadError("serving_contract.crop context_margin differs from inference.context_margin")
    vote.require_frame(crop["fold_whole_frame_vote"] is True)
    weight = crop["whole_frame_vote_weight"]
    if (crop["vote_aggregation"] != vote.rule or type(weight) not in (int, float)
            or weight != vote.frame_weight):
        raise BundleLoadError("serving_contract.crop vote differs from inference.vote")
    return VerifiedBundle(
        root=root,
        manifest=manifest,
        classifier_path=classifier,
        detector_path=detector,
        manifest_sha256=_sha256_file(manifest_path),
        serving_contract_sha256=hashlib.sha256(_canonical_json(contract)).hexdigest(),
    )


# A separate, optional iPhone distribution. No general archive reader: the blob
# is the concatenation of exactly these members, in this order, without padding.
COREML_MEMBERS = {
    kind: (
        "release.json", *(("aqua.json",) if kind == "aqua" else ()), f"{kind}.f32",
        *(f"{kind}.mlpackage/{path}"
          for path in ("Manifest.json", "Data/com.apple.CoreML/model.mlmodel",
                       "Data/com.apple.CoreML/weights/weight.bin")),
    ) for kind in ("aqua", "detector")
}
COREML_LIMIT = 32 * 1024 * 1024
COREML_PROBE = {
    "pattern": "xy-v1", "pixel_atol": 2, "rtol": 0.01,
    "score_atol": 0.01, "logit_atol": 0.05,
}


def coreml_release(bound: dict, kind: str, live_onnx: str | None = None) -> dict:
    roles: tuple[str, ...]
    if kind == "aqua":
        roles = ("aqua_onnx", "aqua_classes")
    elif kind == "detector":
        roles = ("detector", "live_detector_320", "live_detector_640", "live_classes")
    else:
        raise BundleLoadError("Unknown Core ML pack")
    sources = {key: bound["artifacts"][key]["sha256"] for key in roles}
    if kind == "detector":
        if not live_onnx or not _SHA256_RE.fullmatch(live_onnx):
            raise BundleLoadError("Invalid Core ML detector provenance")
        sources["live_onnx"] = live_onnx
    return {
        "available": True, "schema": 2, "model": kind, "version": bound["model_version"],
        "bundle_id": bound["bundle_id"], "sources": sources, "probe": COREML_PROBE,
    }


def _package_paths(raw: bytes) -> None:
    meta = json.loads(raw)
    items = meta["itemInfoEntries"]
    model = "com.apple.CoreML/model.mlmodel"
    if (len(items) != 2 or items[meta["rootModelIdentifier"]]["path"] != model
            or {item["path"] for item in items.values()} != {model, "com.apple.CoreML/weights"}):
        raise BundleLoadError("Unexpected Core ML package layout")


def verify_coreml_pack(directory: Path, bound: dict, kind: str, static_dir: Path,
                       *, opened: BinaryIO | None = None) -> dict:
    """Verify against the startup bundle and the Android files served right now."""
    paths = COREML_MEMBERS[kind]
    manifest = directory / f"{kind}.json"
    blob = directory / f"{kind}.pack"
    if (directory.is_symlink() or manifest.is_symlink() or blob.is_symlink()
            or not manifest.is_file() or not blob.is_file() or manifest.stat().st_size > 16384):
        raise BundleLoadError("Invalid Core ML directory")
    payload = _strict_json(manifest)
    header = coreml_release(bound, kind, payload["sources"]["live_onnx"] if kind == "detector" else None)
    entries = payload["members"]
    length = blob.stat().st_size
    if (not 0 < length <= COREML_LIMIT or not isinstance(entries, list)
            or len(entries) != len(paths)):
        raise BundleLoadError("Invalid Core ML pack size")
    if kind == "detector":
        profile = verify_live_profile(static_dir, bound=bound)
        training = profile["models"]["640"]["classes"]["training"]
        if (training.get("checkpoint", "stage1") == "stage1"
                and header["sources"]["live_onnx"] != header["sources"]["detector"]):
            raise BundleLoadError("Core ML source differs from the release detector")
        for size, slot in profile["models"].items():
            if slot["sha256"] != header["sources"][f"live_detector_{size}"]:
                raise BundleLoadError("Core ML detector release mismatch")
    else:
        classes = static_dir / "classes.json"
        if (classes.is_symlink() or not classes.is_file() or classes.stat().st_size > 65536
                or _sha256_file(classes) != header["sources"]["aqua_classes"]):
            raise BundleLoadError("Core ML Aqua sidecar mismatch")
    whole = hashlib.sha256()
    checked = []
    logits = 0
    with (nullcontext(opened) if opened is not None else blob.open("rb")) as stream:
        for path, entry in zip(paths, entries, strict=True):
            count = entry["size_bytes"]
            limit = 65536 if path.endswith(".json") else 16 * 1024 * 1024
            if type(count) is not int or not 0 < count <= limit:
                raise BundleLoadError("Invalid Core ML member size")
            part = hashlib.sha256()
            remaining = count
            while remaining:
                chunk = stream.read(min(remaining, 1 << 20))
                if not chunk:
                    raise BundleLoadError("Truncated Core ML member")
                remaining -= len(chunk)
                part.update(chunk)
                whole.update(chunk)
            checked.append({"path": path, "size_bytes": count, "sha256": part.hexdigest()})
            if path == "release.json" and chunk != _canonical_json(header):
                raise BundleLoadError("Stale Core ML release")
            if path == "aqua.json":
                aqua = json.loads(chunk)
                if (part.hexdigest() != header["sources"]["aqua_classes"]
                        or aqua["model_version"] != header["version"] or aqua["model_family"] != "aqua"
                        or aqua["training"]["img_size"] != 224 or not isinstance(aqua["class_names"], list)):
                    raise BundleLoadError("Core ML Aqua release mismatch")
                logits = len(aqua["class_names"])
            if path.endswith("Manifest.json"):
                _package_paths(chunk)
            if path.endswith(".f32") and count != 4 * (42000 if path == "detector.f32" else logits):
                raise BundleLoadError("Invalid Core ML probe dimensions")
        if stream.tell() != length or stream.read(1):
            raise BundleLoadError("Invalid Core ML data length")
    expected = {**header, "members": checked, "size_bytes": length, "sha256": whole.hexdigest()}
    if _canonical_json(expected) != _canonical_json(payload):
        raise BundleLoadError("Invalid Core ML manifest or bytes")
    return expected
