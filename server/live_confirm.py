"""One admin-only Gamma operation for a bounded set of live-scan frames."""

from __future__ import annotations

import asyncio
import io
from collections.abc import AsyncGenerator, Callable
from contextlib import aclosing
from pathlib import Path

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import JSONResponse
from PIL import Image
from python_multipart.exceptions import MultipartParseError
from python_multipart.multipart import parse_options_header
from starlette.datastructures import UploadFile
from starlette.formparsers import MultiPartException, MultiPartParser

try:
    from . import analysis_payload
except ImportError:
    import analysis_payload


MAX_FRAMES = 8
MAX_FRAME_BYTES = 1024 * 1024
MAX_DIMENSION = 1024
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
                payload = analysis_payload.build_analyze_payload(
                    raw, scan_id=None, species_payload=None, species_override=None,
                    served_family="gamma", requested_family="gamma", family_fallback_reason=None,
                )
                # Live confirmation is leaf-only. Species identification is a
                # separate, explicit whole-plant request and must never be
                # implied by a confirmation response.
                payload.pop("species", None)
                results.append(payload)
    except TimeoutError as exc:
        raise HTTPException(504, "live_analysis_timeout") from exc
    except Exception as exc:
        raise HTTPException(500, "live_analysis_failed") from exc
    return results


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
                "description": "Use one UUID per batch and reuse it across a 401 token refresh.",
            }],
            "responses": {"409": {"description": "Operation already consumed."}},
        },
    )
    async def live_confirm(request: Request):
        """Confirm 1–8 ordered JPEG frames for a single Gamma analysis unit."""
        if not await asyncio.to_thread(_ready, m, manifest):
            return JSONResponse({"available": False}, headers=_NO_STORE)
        async with m._inference_slot(request):
            m._require_daily_quota(m._analyze_quota, request)
            frames = await _frames(m, request)
            await m._authorize_metered_feature(request, feature="gamma_analysis")
            results = await _analyze(m, frames)
        return JSONResponse({"available": True, "results": results}, headers=_NO_STORE)
