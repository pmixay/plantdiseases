"""Admin-only Android live scan hosting and confirmation routes.

The detector is an optional, immutable bundle. Until both detector sizes and both
valid sidecars are provisioned, the manifest answers ``available:false`` and the
client keeps the camera in its neutral phase-0 mode.
"""

from __future__ import annotations

import asyncio
from pathlib import Path

from fastapi import APIRouter, Depends
from fastapi.responses import FileResponse, JSONResponse

try:
    from . import bundle
    from . import live_confirm as confirmation
except ImportError:
    import bundle
    import live_confirm as confirmation


def _unavailable() -> JSONResponse:
    return JSONResponse({"available": False}, headers={"Cache-Control": "no-store"})


def live_manifest_payload(static_dir: Path, *, bound: dict | None = None) -> dict:
    """Return a client-verifiable live detector manifest, or unavailable."""
    try:
        return bundle.verify_live_profile(static_dir, bound=bound)
    except (bundle.BundleLoadError, OSError, ValueError, TypeError, OverflowError, RecursionError):
        return {"available": False}


def register(router: APIRouter, m) -> None:
    guarded = [Depends(m.community_bearer), Depends(m.deps.admin_required(m))]

    def current_manifest(directory: Path) -> dict:
        verified = getattr(m.pipeline, "verified_bundle", None)
        return live_manifest_payload(directory, bound=verified.manifest if verified else None)

    @router.get("/live/manifest", dependencies=guarded)
    async def live_manifest():
        """Describe the immutable detector bundle available to an admin."""
        payload = await asyncio.to_thread(current_manifest, m.LIVE_STATIC_DIR)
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

    confirmation.register(router, m, current_manifest)
