"""Admin-only Android live scan hosting and confirmation routes.

The detector is an optional, immutable bundle. Until both detector sizes and a
valid sidecar are provisioned, the manifest answers ``available:false`` and the
client keeps the camera in its neutral phase-0 mode.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import math
from pathlib import Path

from fastapi import APIRouter, Depends
from fastapi.responses import FileResponse, JSONResponse

try:
    from . import live_confirm as confirmation
except ImportError:
    import live_confirm as confirmation


MODEL_FILES = {320: "detector_320.tflite", 640: "detector_640.tflite"}
MAX_MODEL_BYTES = 64 * 1024 * 1024


def _unavailable() -> JSONResponse:
    return JSONResponse({"available": False}, headers={"Cache-Control": "no-store"})


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(64 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _classes_sha256(meta: dict) -> str:
    canonical = json.dumps(
        meta,
        sort_keys=True,
        separators=(",", ":"),
        ensure_ascii=False,
        allow_nan=False,
    ).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


def _bundle_sha256(model_sha: str, classes_sha: str) -> str:
    digest = hashlib.sha256()
    digest.update(b"plantvision-live-detector-v1\0")
    digest.update(bytes.fromhex(model_sha))
    digest.update(bytes.fromhex(classes_sha))
    return digest.hexdigest()


def _valid_sidecar(meta: object) -> bool:
    if not isinstance(meta, dict):
        return False
    # These are written by Android after verifying the immutable bundle.
    if {"_model_sha256", "_classes_sha256", "_bundle_sha256", "_model_version"} & meta.keys():
        return False
    names = meta.get("class_names")
    if not isinstance(names, list) or not names or any(
        not isinstance(name, str) or not name.strip() or name != name.strip() for name in names
    ) or len(set(names)) != len(names):
        return False
    if meta.get("model_family") != "live_detector":
        return False
    version = meta.get("model_version")
    if not isinstance(version, str) or not version.strip():
        return False
    graph_digests = meta.get("graph_sha256")
    if (
        not isinstance(graph_digests, dict)
        or set(graph_digests) != {str(size) for size in MODEL_FILES}
        or any(
            not isinstance(value, str)
            or len(value) != 64
            or any(character not in "0123456789abcdefABCDEF" for character in value)
            for value in graph_digests.values()
        )
    ):
        return False
    inference = meta.get("inference")
    if not isinstance(inference, dict) or inference.get("layout") != "NHWC":
        return False
    if inference.get("output_semantics") != "boxes_cxcywh_score_pixels":
        return False
    training = meta.get("training")
    if not isinstance(training, dict):
        return False
    size = training.get("img_size")
    if isinstance(size, bool) or not isinstance(size, int) or size not in MODEL_FILES:
        return False
    for key, positive in (("normalize_mean", False), ("normalize_std", True)):
        values = inference.get(key)
        if not isinstance(values, list) or len(values) != 3:
            return False
        if any(
            isinstance(value, bool)
            or not isinstance(value, (int, float))
            or not math.isfinite(float(value))
            or (positive and float(value) <= 0)
            for value in values
        ):
            return False
    return True


def live_manifest_payload(static_dir: Path) -> dict:
    """Return a client-verifiable live detector manifest, or unavailable."""
    sidecar = static_dir / "classes.json"
    try:
        meta = json.loads(sidecar.read_text(encoding="utf-8"))
        if not _valid_sidecar(meta):
            return {"available": False}
        return _manifest(static_dir, meta)
    except (OSError, ValueError, TypeError, OverflowError, RecursionError):
        # Also covers a graph removed during a rollout and non-JSON numbers
        # (NaN, Infinity) outside the fields inspected by _valid_sidecar.
        return {"available": False}


def _manifest(static_dir: Path, meta: dict) -> dict:
    files: dict[str, dict] = {}
    for size, name in MODEL_FILES.items():
        path = static_dir / name
        stat = path.stat()
        if not path.is_file() or stat.st_size <= 0 or stat.st_size > MAX_MODEL_BYTES:
            return {"available": False}
        # The two fixed-size exports share one source sidecar. Android checks
        # this field against the graph's actual input tensor before inference.
        classes = {**meta, "training": {**meta["training"], "img_size": size}}
        classes_sha = _classes_sha256(classes)
        digest = _sha256(path)
        declared_graphs = meta.get("graph_sha256")
        if declared_graphs is not None:
            if (
                not isinstance(declared_graphs, dict)
                or str(declared_graphs.get(str(size), "")).lower() != digest
            ):
                return {"available": False}
        files[str(size)] = {
            "sha256": digest,
            "size_bytes": stat.st_size,
            "filename": name,
            "classes": classes,
            "classes_sha256": classes_sha,
            "bundle_sha256": _bundle_sha256(digest, classes_sha),
        }
    # Keep top-level aliases for clients which retrieve only the default graph.
    default = files["320"]
    return {
        "available": True,
        "version": meta["model_version"],
        "classes_sha256": default["classes_sha256"],
        "bundle_sha256": default["bundle_sha256"],
        "bundle_schema_version": 1,
        "classes": default["classes"],
        "models": files,
        "default_input_size": 320,
    }


def register(router: APIRouter, m) -> None:
    guarded = [Depends(m.community_bearer), Depends(m.deps.admin_required(m))]

    @router.get("/live/manifest", dependencies=guarded)
    async def live_manifest():
        """Describe the immutable detector bundle available to an admin."""
        payload = await asyncio.to_thread(live_manifest_payload, m.LIVE_STATIC_DIR)
        return JSONResponse(payload, headers={"Cache-Control": "no-store"})

    @router.get("/live/model", dependencies=guarded)
    async def live_model(size: int = 320):
        """Serve the requested detector graph after validating the bundle."""
        if size not in MODEL_FILES:
            return _unavailable()
        payload = await asyncio.to_thread(live_manifest_payload, m.LIVE_STATIC_DIR)
        if not payload.get("available"):
            return _unavailable()
        path = m.LIVE_STATIC_DIR / MODEL_FILES[size]
        return FileResponse(
            path,
            media_type="application/octet-stream",
            filename=path.name,
            headers={"Cache-Control": "no-cache"},
        )

    confirmation.register(router, m, live_manifest_payload)
