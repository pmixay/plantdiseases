"""The staff panel at ``/admin/``.

A static React bundle (``admin_panel/``, built from ``admin_web/`` and
committed) and one config answer. The panel is a client of the existing APIs
only: it signs in with Yandex ID in the browser, exchanges that token at the
account service's browser-session routes (``/id/v1/auth/web/...``, same origin
in production) and then calls the ``/api/community/admin/...`` and
``/api/admin/...`` routes with the account access token like the app does.
The account service keeps the refresh token in an HttpOnly, Secure,
SameSite=Strict cookie scoped to those routes, so staff stay signed in on that
browser; this server never sees the cookie. Every permission check stays in
the API routes; this module serves files and grants nothing.

``ADMIN_PANEL_YANDEX_CLIENT_ID`` is the Yandex OAuth app's client id, the
same app the Android client uses (the account service only accepts tokens
issued to it). That app needs a Web platform with the redirect URL
``https://<host>/admin/``. Unset, the panel loads and says it is not set up.
"""

from __future__ import annotations

import re
from pathlib import Path

from fastapi import FastAPI
from fastapi.responses import FileResponse, JSONResponse, RedirectResponse

try:
    from . import config
except ImportError:
    import config

PANEL_DIR = Path(__file__).resolve().parent / "admin_panel"

YANDEX_CLIENT_ID = config.get_str("ADMIN_PANEL_YANDEX_CLIENT_ID", "").strip()
ACCOUNT_BASE_PATH = config.get_str("ADMIN_PANEL_ACCOUNT_BASE_PATH", "/id").strip().rstrip("/")

# Scripts, styles, fonts, images and requests only from this origin. No inline
# script or style, no framing, no referrer: the Yandex token arrives in the
# URL fragment, and the panel wipes it from the address bar at once.
CONTENT_SECURITY_POLICY = (
    "default-src 'none'; script-src 'self'; style-src 'self'; font-src 'self'; "
    "img-src 'self' data:; connect-src 'self'; form-action 'none'; "
    "base-uri 'none'; frame-ancestors 'none'"
)
HEADERS = {
    "Content-Security-Policy": CONTENT_SECURITY_POLICY,
    "X-Frame-Options": "DENY",
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "no-referrer",
    "Cache-Control": "no-store",
}

# The two folders the build writes, with the file types each may serve and
# how long a browser may keep them: Vite names every asset after its content
# hash, the fonts keep their names.
_MEDIA_TYPES = {
    ".js": "text/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".woff2": "font/woff2",
    ".svg": "image/svg+xml",
    ".png": "image/png",
}
_FOLDERS = {
    "assets": ("public, max-age=31536000, immutable", {".js", ".css", ".svg", ".png", ".woff2"}),
    "fonts": ("public, max-age=86400", {".woff2"}),
}
_SAFE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")


def _not_found() -> JSONResponse:
    return JSONResponse(status_code=404, content={"detail": "Not Found"}, headers=HEADERS)


def _asset(folder: str, name: str) -> Path | None:
    """The built file ``folder/name``, or None when it is not one to serve."""
    if folder not in _FOLDERS or not _SAFE_NAME.fullmatch(name):
        return None
    base = (PANEL_DIR / folder).resolve()
    path = (base / name).resolve()
    if path.parent != base or path.suffix not in _FOLDERS[folder][1] or not path.is_file():
        return None
    return path


def register(app: FastAPI) -> None:
    @app.get("/admin", include_in_schema=False)
    async def admin_panel_redirect():
        return RedirectResponse("/admin/", status_code=308, headers=HEADERS)

    @app.get("/admin/", include_in_schema=False)
    async def admin_panel_page():
        return FileResponse(
            PANEL_DIR / "index.html", media_type="text/html; charset=utf-8", headers=HEADERS
        )

    @app.get("/admin/config.json", include_in_schema=False)
    async def admin_panel_config():
        return JSONResponse(
            content={
                "available": bool(YANDEX_CLIENT_ID),
                "yandex_client_id": YANDEX_CLIENT_ID or None,
                "account_base_path": ACCOUNT_BASE_PATH,
            },
            headers=HEADERS,
        )

    @app.get("/admin/{rest:path}", include_in_schema=False)
    async def admin_panel_asset(rest: str):
        folder, _, name = rest.partition("/")
        path = _asset(folder, name)
        if path is None:
            return _not_found()
        return FileResponse(
            path,
            media_type=_MEDIA_TYPES[path.suffix],
            headers={**HEADERS, "Cache-Control": _FOLDERS[folder][0]},
        )
