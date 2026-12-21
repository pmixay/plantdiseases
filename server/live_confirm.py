"""The server side of one admin-only live pass.

``/live/confirm`` runs Gamma on the pass's frames and Frontier on the few it
was least sure of; ``/live/identify`` names the plant from the pass's wide
frame. Both are metered as one ``live_scan`` unit, keyed on the pass id.
"""

from __future__ import annotations

import asyncio
import io
from collections.abc import AsyncGenerator, Callable
from contextlib import aclosing
from pathlib import Path

from fastapi import APIRouter, Depends, File, HTTPException, Request
from fastapi import UploadFile as FormFile
from fastapi.responses import JSONResponse
from PIL import Image
from python_multipart.exceptions import MultipartParseError
from python_multipart.multipart import parse_options_header
from starlette.datastructures import UploadFile
from starlette.formparsers import MultiPartException, MultiPartParser

try:
    from . import analysis, analysis_payload
except ImportError:
    import analysis
    import analysis_payload


MAX_FRAMES = 8
MAX_FRAME_BYTES = 1024 * 1024
MAX_DIMENSION = 1024
# Frames per pass that may get a second opinion from the larger model.
MAX_FRONTIER_FRAMES = 2
# A Gamma answer with any of these is not one the phone can confirm: the
# calibrated top-1 is under the pipeline's own confidence floors.
_UNCERTAIN_WARNINGS = frozenset({"low_confidence", "very_low_confidence", "uncertain_healthy"})
_NO_STORE = {"Cache-Control": "no-store"}

# Parse the form inside the handler so authentication, availability and
# admission control all run before multipart spooling, even for empty POSTs.
_REQUEST_BODY = {
    "required": True,
    "content": {
        "multipart/form-data": {
            "schema": {
                "type": "object",
                "additionalProperties": False,
                "required": ["frames"],
                "properties": {
                    "frames": {
                        "description": "JPEG frames, each at most 1 MiB and 1024 px on its longest side.",
                        "type": "array",
                        "minItems": 1,
                        "maxItems": MAX_FRAMES,
                        "items": {"type": "string", "format": "binary"},
                    },
                },
            },
        },
    },
}


def _ready(m, manifest: Callable[[Path], dict]) -> bool:
    if m.pipeline is None or m.ACCOUNT_BETA_SYNTHETIC_PIPELINE:
        return False
    if getattr(m.pipeline.classifier, "model_family", None) != "gamma":
        return False
    try:
        return manifest(m.LIVE_STATIC_DIR).get("available") is True
    except (OSError, ValueError):
        # A bundle becoming unreadable between the stat and hash is unavailable.
        return False


def _decode(m, data: bytes) -> Image.Image:
    m._validate_image_bytes(data)
    try:
        # Reject huge dimensions before Pillow allocates a decoded bitmap.
        with Image.open(io.BytesIO(data), formats=["JPEG"]) as jpeg:
            if min(jpeg.size) < m.MIN_IMAGE_DIMENSION:
                raise HTTPException(400, "live_frame_too_small")
            if max(jpeg.size) > MAX_DIMENSION:
                raise HTTPException(400, "live_frame_too_large")
    except (OSError, ValueError, Image.DecompressionBombError) as exc:
        raise HTTPException(400, "invalid_live_jpeg") from exc
    return m._open_image(data)


class _FrameParser(MultiPartParser):
    """Reject an incomplete final part before Starlette returns a partial form."""

    def __init__(self, request: Request):
        self.complete = False
        super().__init__(request.headers, self._stream(request), max_files=MAX_FRAMES, max_fields=0)

    def on_end(self) -> None:
        self.complete = True

    async def _stream(self, request: Request) -> AsyncGenerator[bytes, None]:
        async with aclosing(request.stream()) as stream:
            async for chunk in stream:
                yield chunk
        # python-multipart.finalize() accepts EOF without a closing boundary.
        # Raise inside parse() so Starlette closes even unfinished uploads.
        if not self.complete:
            raise MultiPartException("Missing final multipart boundary")


async def _frames(m, request: Request) -> list[Image.Image]:
    frames = []
    media_type, _ = parse_options_header(request.headers.get("content-type"))
    if media_type != b"multipart/form-data":
        raise HTTPException(400, "invalid_live_form")
    parser = _FrameParser(request)
    try:
        async with aclosing(parser.stream):
            form = await parser.parse()
    except (MultiPartException, MultipartParseError) as exc:
        raise HTTPException(400, "invalid_live_form") from exc
    try:
        parts = form.multi_items()
        if not 1 <= len(parts) <= MAX_FRAMES:
            raise HTTPException(400, "invalid_live_frame_count")
        for key, part in parts:
            if key != "frames" or not isinstance(part, UploadFile) or part.content_type != "image/jpeg":
                raise HTTPException(400, "expected_live_jpeg")
            data = await part.read(MAX_FRAME_BYTES + 1)
            if len(data) > MAX_FRAME_BYTES:
                raise HTTPException(400, "live_frame_too_large")
            frames.append(await asyncio.to_thread(_decode, m, data))
    finally:
        await form.close()
    return frames


def hardness(result: dict) -> tuple[int, float] | None:
    """How unsure Gamma was about one frame, or ``None`` when it was sure.

    A frame is hard when Gamma looked at a plant and could not settle: its
    conformal set holds more than one class, its calibrated top-1 fell under
    the pipeline's confidence floors (the ``low_confidence`` family of
    warnings), or it abstained without a rejection reason. A blurred frame, a
    ``not_a_plant`` answer and the out-of-distribution gate are rejections,
    not doubt: a second model cannot fix the photo, so they are never hard.
    Larger sets rank first, then lower confidence.
    """
    reason = result.get("abstention_reason")
    if result.get("abstained"):
        return (1, 0.0) if reason == "unknown" else None
    classes = (result.get("prediction_set") or {}).get("classes") or []
    warnings = {str(item) for item in result.get("warnings") or []}
    if len(classes) <= 1 and not warnings & _UNCERTAIN_WARNINGS:
        return None
    return max(len(classes), 1), -float(result.get("confidence") or 0.0)


def hardest(results: list[dict], limit: int = MAX_FRONTIER_FRAMES) -> list[int]:
    """Indices of the hardest frames, hardest first, at most ``limit``."""
    ranked = [(score, index) for index, r in enumerate(results) if (score := hardness(r))]
    ranked.sort(key=lambda item: (-item[0][0], -item[0][1], item[1]))
    return [index for _, index in ranked[:limit]]


def _payload(raw: dict, family: str) -> dict:
    payload = analysis_payload.build_analyze_payload(
        raw, scan_id=None, species_payload=None, species_override=None,
        served_family=family, requested_family=family, family_fallback_reason=None,
    )
    # Confirmation is leaf-only: the plant is named by ``/live/identify``
    # from the wide frame and must never be implied by a leaf frame.
    payload.pop("species", None)
    return payload


async def _analyze(m, frames: list[Image.Image]) -> list[dict]:
    # Use the serving pipeline's actual detector, classifier, uncertainty
    # gates and wire payload. No cache, interaction tokens, vendor lookup,
    # scan recording, or training capture belongs to the closed test.
    results = []
    loop = asyncio.get_running_loop()
    try:
        async with asyncio.timeout(m.INFERENCE_TIMEOUT):
            for frame in frames:
                raw = await loop.run_in_executor(m._get_inference_executor(), m.pipeline.analyze, frame)
                results.append(_payload(raw, "gamma"))
    except TimeoutError as exc:
        raise HTTPException(504, "live_analysis_timeout") from exc
    except Exception as exc:
        raise HTTPException(500, "live_analysis_failed") from exc
    return results


async def _escalate(m, frames: list[Image.Image], results: list[dict]) -> dict:
    """Re-run the hardest frames on Frontier; its answer replaces Gamma's.

    Never fails the pass: with no Frontier pipeline, or when it errors or
    times out, the Gamma answers stand and the status says why.
    """
    chosen = hardest(results)
    report: dict = {"status": "not_needed", "requested": len(chosen), "frames": []}
    if not chosen:
        return report
    pipeline = m.pipeline_frontier
    if pipeline is None or not m._family_available("frontier"):
        return {**report, "status": "unavailable"}
    loop = asyncio.get_running_loop()
    try:
        async with asyncio.timeout(m.INFERENCE_TIMEOUT):
            for index in chosen:
                raw = await loop.run_in_executor(
                    m._get_inference_executor(), pipeline.analyze, frames[index],
                )
                gamma = results[index]
                results[index] = _payload(raw, "frontier")
                report["frames"].append({
                    "index": index,
                    "gamma_class": gamma.get("class_name"),
                    "gamma_confidence": gamma.get("confidence"),
                    "gamma_verdict_status": gamma.get("verdict_status"),
                })
    except Exception:  # noqa: BLE001 - a second opinion never fails the pass
        return {**report, "status": "partial" if report["frames"] else "failed"}
    return {**report, "status": "ran"}


def register(router: APIRouter, m, manifest: Callable[[Path], dict]) -> None:
    @router.post(
        "/live/confirm",
        dependencies=[Depends(m.community_bearer), Depends(m.deps.admin_required(m))],
        openapi_extra={
            "requestBody": _REQUEST_BODY,
            "parameters": [{
                "name": "X-Idempotency-Key",
                "in": "header",
                "required": False,
                "schema": {"type": "string", "format": "uuid"},
                "description": "The pass id: one UUID per live pass, reused across a 401 token refresh.",
            }],
            "responses": {"409": {"description": "This pass was already confirmed."}},
        },
    )
    async def live_confirm(request: Request):
        """Confirm 1–8 ordered JPEG frames of one live pass.

        Gamma analyses every frame. The frames it was least sure of, at most
        two, are analysed again by Frontier and its answer replaces Gamma's
        in ``results``; ``frontier`` reports which and why. The pass costs
        one ``live_scan`` unit, shared with ``/live/identify`` through the
        pass id in ``X-Idempotency-Key``. A second batch for a pass is 409.
        """
        if not await asyncio.to_thread(_ready, m, manifest):
            return JSONResponse({"available": False}, headers=_NO_STORE)
        async with m._inference_slot(request):
            m._require_daily_quota(m._live_quota, request)
            frames = await _frames(m, request)
            await m._authorize_live_pass(request, part="confirm")
            results = await _analyze(m, frames)
            frontier = await _escalate(m, frames, results)
        return JSONResponse(
            {"available": True, "results": results, "frontier": frontier},
            headers=_NO_STORE,
        )

    @router.post(
        "/live/identify",
        dependencies=[Depends(m.community_bearer), Depends(m.deps.admin_required(m))],
        openapi_extra={
            "parameters": [{
                "name": "X-Idempotency-Key",
                "in": "header",
                "required": False,
                "schema": {"type": "string", "format": "uuid"},
                "description": "The pass id, the same one sent to /live/confirm.",
            }],
            "responses": {"409": {"description": "This pass was already identified."}},
        },
    )
    async def live_identify(
        request: Request,
        image: FormFile = File(...),
        organ: str = "auto",
        locale: str = "en",
    ):
        """Name the plant of one live pass from its wide frame.

        The PlantNet path of ``/api/identify`` (not-a-plant gate, cache,
        per-IP PlantNet allowance), charged to the pass's ``live_scan`` unit
        instead of ``plant_identification``. A cache hit claims nothing; one
        PlantNet lookup per pass id, 409 for a second.
        """
        if not await asyncio.to_thread(_ready, m, manifest):
            return JSONResponse({"available": False}, headers=_NO_STORE)
        async with m._inference_slot(request) as slot:
            m._require_daily_quota(m._live_quota, request)
            response = await analysis.identify_admitted(
                m, request, image, slot,
                client_ip=m._client_key(m._client_ip(request)), organ=organ, locale=locale,
                authorize=lambda: m._authorize_live_pass(request, part="identify"),
                release=lambda attempted: m._release_live_pass_if_no_upstream_attempt(
                    request, upstream_attempted=attempted,
                ),
            )
        response.headers["Cache-Control"] = "no-store"
        return response
