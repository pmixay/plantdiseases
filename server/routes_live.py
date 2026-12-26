"""Live scan: the phone detector's download, and the confirmation routes.

``deps.live_access`` decides who may use them (``LIVE_SCAN_ACCESS``). The
detector is an optional, immutable bundle. Until both detector sizes and both
valid sidecars are provisioned, the manifest answers ``available:false``.
"""

from __future__ import annotations

import asyncio
import logging
import threading
from collections.abc import Iterable
from pathlib import Path
from typing import Literal
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse, Response, StreamingResponse
from starlette.background import BackgroundTask

try:
    from . import bundle, live_reports
    from . import live_confirm as confirmation
except ImportError:
    import bundle
    import live_confirm as confirmation
    import live_reports

logger = logging.getLogger("plantdiseases")


def _unavailable() -> JSONResponse:
    return JSONResponse({"available": False}, headers={"Cache-Control": "no-store"})


_PROFILE_FILES = (*bundle.LIVE_MODEL_FILES.values(), "classes.json", "live_manifest.json")
_profile_lock = threading.Lock()
# The last verification: what the files looked like, the bundle they were
# checked against, and the manifest.
_profile: tuple[tuple, dict | None, dict] | None = None

_COREML_FILES = tuple(f"{kind}{suffix}" for kind in bundle.COREML_MEMBERS for suffix in (".json", ".pack"))
_BAD_PACK = (bundle.BundleLoadError, ValueError, TypeError, LookupError, AttributeError,
             OverflowError, RecursionError)
_coreml_lock = threading.Lock()
# The same for the iPhone's two packs, and whether both passed.
_coreml: tuple[tuple, dict, bool] | None = None


def _stamp(paths: Iterable[Path]) -> tuple:
    """What the files look like now. A verification holds until this changes."""
    return tuple(
        (str(path), stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns)
        for path in paths
        for stat in (path.stat(),)
    )


def live_manifest_payload(static_dir: Path, *, bound: dict | None = None) -> dict:
    """Return a client-verifiable live detector manifest, or unavailable.

    Both graphs are hashed once and again only when a file changes: the phones
    ask on every start, through ``/api/capabilities`` too. Do not modify the
    returned object.
    """
    global _profile
    try:
        files = _stamp(static_dir / name for name in _PROFILE_FILES)
        with _profile_lock:
            if _profile is None or _profile[0] != files or _profile[1] is not bound:
                _profile = (files, bound, _verify(static_dir, bound))
            return _profile[2]
    except OSError:
        return {"available": False}


def _verify(static_dir: Path, bound: dict | None) -> dict:
    try:
        return bundle.verify_live_profile(static_dir, bound=bound)
    except (bundle.BundleLoadError, ValueError, TypeError, OverflowError, RecursionError):
        return {"available": False}


def _manifest(m, directory: Path) -> dict:
    verified = getattr(m.pipeline, "verified_bundle", None)
    return live_manifest_payload(directory, bound=verified.manifest if verified else None)


def _coreml_ready(m) -> bool:
    """Whether an iPhone can download both packs it scans with, detector and Aqua.

    Like the TFLite graphs, they are hashed again only when a file changes.
    """
    global _coreml
    verified = getattr(m.pipeline, "verified_bundle", None)
    if not m.LIVE_COREML_DIR or not verified:
        return False
    directory, bound = Path(m.LIVE_COREML_DIR), verified.manifest
    static = {"aqua": m.AQUA_STATIC_DIR, "detector": m.LIVE_STATIC_DIR}
    try:
        files = _stamp((
            *(directory / name for name in _COREML_FILES),
            *(m.LIVE_STATIC_DIR / name for name in _PROFILE_FILES),
            m.AQUA_STATIC_DIR / "classes.json",
        ))
        with _coreml_lock:
            if _coreml is None or _coreml[0] != files or _coreml[1] is not bound:
                _coreml = (files, bound, _verify_packs(directory, bound, static))
            return _coreml[2]
    except OSError:
        return False


def _verify_packs(directory: Path, bound: dict, static: dict[str, Path]) -> bool:
    try:
        for kind, static_dir in static.items():
            bundle.verify_coreml_pack(directory, bound, kind, static_dir)
    except _BAD_PACK:
        return False
    return True


def availability(m) -> dict:
    """The ``live_scan`` entry of ``/api/capabilities``: ready, for whom, and on the iPhone too."""
    return {
        "available": confirmation._ready(m, lambda directory: _manifest(m, directory)),
        "access": m.LIVE_SCAN_ACCESS,
        "coreml": _coreml_ready(m),
    }


def _pass_id(request: Request) -> str:
    """The pass a report belongs to. It names a file, so only a UUID will do."""
    try:
        return str(UUID(request.headers.get("X-Idempotency-Key", "").strip()))
    except ValueError as exc:
        raise HTTPException(422, "invalid_idempotency_key") from exc


async def _body(request: Request, limit: int) -> bytes:
    """The request body, given up as soon as it is longer than ``limit``."""
    body = bytearray()
    async for chunk in request.stream():
        body += chunk
        if len(body) > limit:
            raise HTTPException(413, "live_report_too_large")
    return bytes(body)


def coreml_response(m, kind: str, *, download: bool = False) -> Response:
    """A fixed route selects the pack. The public route can only select Aqua."""
    verified = getattr(m.pipeline, "verified_bundle", None)
    if not m.LIVE_COREML_DIR or not verified:
        return _unavailable()
    headers = {"Cache-Control": "no-store"}
    try:
        directory = Path(m.LIVE_COREML_DIR)
        static = m.AQUA_STATIC_DIR if kind == "aqua" else m.LIVE_STATIC_DIR
        if not download:
            payload = bundle.verify_coreml_pack(directory, verified.manifest, kind, static)
            return JSONResponse(payload, headers=headers)
        # Keep the verified descriptor across immutable directory swaps. Stream
        # bounded chunks, even when multiple phones install Aqua concurrently.
        path = directory / f"{kind}.pack"
        if path.is_symlink() or not path.is_file():
            return _unavailable()
        stream = path.open("rb")
        try:
            payload = bundle.verify_coreml_pack(directory, verified.manifest, kind, static, opened=stream)
            stream.seek(0)
            headers["Content-Length"] = str(payload["size_bytes"])
            return StreamingResponse(iter(lambda: stream.read(256 * 1024), b""),
                                     media_type="application/octet-stream", headers=headers,
                                     background=BackgroundTask(stream.close))
        except BaseException:
            stream.close()
            raise
    except (OSError, *_BAD_PACK):
        return _unavailable()


def register(router: APIRouter, m) -> None:
    guarded = [Depends(m.community_bearer), Depends(m.deps.live_access(m))]

    def current_manifest(directory: Path) -> dict:
        return _manifest(m, directory)

    @router.get("/live/manifest", dependencies=guarded)
    async def live_manifest():
        """Describe the immutable detector bundle, and how to read its verdicts.

        ``tuning.track_temperature`` is a server setting, not part of the bundle:
        phones raise a leaf's fused probabilities to ``1 / temperature`` and
        renormalise. ``tuning.views`` is how many photos of one leaf
        ``/live/confirm`` takes. A server without it takes one.
        """
        payload = await asyncio.to_thread(current_manifest, m.LIVE_STATIC_DIR)
        if payload.get("available"):
            payload = {**payload, "tuning": {
                "track_temperature": m.LIVE_TRACK_TEMPERATURE, "views": confirmation.MAX_VIEWS,
            }}
        return JSONResponse(payload, headers={"Cache-Control": "no-store"})

    @router.get(
        "/live/model",
        dependencies=guarded,
        responses={
            200: {
                "description": "Detector graph or JSON with available=false.",
                "content": {"application/octet-stream": {"schema": {"type": "string", "format": "binary"}}},
            },
        },
    )
    async def live_model(size: int = 320):
        """Serve the requested detector graph after validating the bundle."""
        if size not in bundle.LIVE_MODEL_FILES:
            return _unavailable()
        payload = await asyncio.to_thread(current_manifest, m.LIVE_STATIC_DIR)
        if not payload.get("available"):
            return _unavailable()
        path = m.LIVE_STATIC_DIR / bundle.LIVE_MODEL_FILES[size]
        return FileResponse(
            path,
            media_type="application/octet-stream",
            filename=path.name,
            headers={"Cache-Control": "no-cache"},
        )

    @router.get("/live/coreml/manifest", dependencies=guarded)
    async def live_coreml_manifest():
        """Describe the release-bound iPhone pack, or return available=false."""
        return await asyncio.to_thread(coreml_response, m, "detector")

    @router.get(
        "/live/coreml/pack", dependencies=guarded,
        responses={200: {
            "description": "Ordered Core ML members or JSON with available=false.",
            "content": {"application/octet-stream": {"schema": {"type": "string", "format": "binary"}}},
        }},
    )
    async def live_coreml_pack():
        """Download the verified iPhone pack for this live detector release."""
        return await asyncio.to_thread(coreml_response, m, "detector", download=True)

    @router.post(
        "/live/report",
        # Always for admins, also when everybody may scan.
        dependencies=[Depends(m.community_bearer), Depends(m.deps.admin_required(m))],
        openapi_extra={
            "requestBody": {
                "required": True,
                "content": {"application/json": {"schema": {"type": "object"}}},
            },
            "parameters": [{
                "name": "X-Idempotency-Key", "in": "header", "required": True,
                "schema": {"type": "string", "format": "uuid"},
                "description": "The pass id. A second report of a pass replaces the first.",
            }],
        },
    )
    async def live_report(request: Request, platform: Literal["android", "ios"] = "android"):
        """Keep the image-free session report of an admin's finished scan.

        The apps send it by themselves. It is stored without the account.
        ``stored`` is false when the server has no place for it.
        """
        pass_id = _pass_id(request)
        try:
            report = live_reports.parse(await _body(request, live_reports.MAX_BYTES))
        except live_reports.InvalidReport as exc:
            raise HTTPException(400, "invalid_live_report") from exc
        try:
            await asyncio.to_thread(live_reports.store, m.LIVE_REPORT_DIR, pass_id, platform, report)
        except OSError:
            logger.exception("Live report not stored")
            return JSONResponse({"stored": False}, headers={"Cache-Control": "no-store"})
        return JSONResponse({"stored": True}, headers={"Cache-Control": "no-store"})

    confirmation.register(router, m, current_manifest)
