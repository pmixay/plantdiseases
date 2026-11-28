"""Service metadata: health, capabilities, client telemetry.

Moved out of ``main.py``. ``register(router, m)`` adds the routes to the
``/api`` router and receives the ``main`` module; every handler reaches shared
state, helpers and collaborators through ``m.`` at call time — never by
importing them here — so a test that patches a name on ``main`` (or reloads
it) is seen by the routes exactly as before.
"""

import asyncio
import json
import time

from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field, field_validator

# Imports work flat (``uvicorn main:app`` from ``server/``) or as ``server.*``.
try:
    from . import telemetry
except ImportError:
    import telemetry
try:
    from . import diseases_data
except ImportError:
    import diseases_data


class TelemetryErrorRequest(BaseModel):
    """One consented report containing only allowlisted technical enums."""

    model_config = ConfigDict(extra="forbid")

    telemetry_consent: bool = False
    telemetry_consent_version: str | None = Field(default=None, max_length=32)
    stage: str = Field(..., min_length=1, max_length=32)
    kind: str = Field(..., min_length=1, max_length=32)
    fatal: bool = False
    http_status: int | None = Field(default=None, ge=100, le=599)
    family: str | None = Field(default=None, max_length=16)
    app_version: str | None = Field(default=None, max_length=32)
    android_api: int | None = Field(default=None, ge=1, le=100)
    breadcrumbs: list[str] | None = Field(default=None, max_length=20)

    @field_validator("stage")
    @classmethod
    def _known_stage(cls, value: str) -> str:
        if value not in telemetry.ALLOWED_STAGES:
            raise ValueError("stage is not allowlisted")
        return value

    @field_validator("kind")
    @classmethod
    def _known_kind(cls, value: str) -> str:
        if value not in telemetry.ALLOWED_KINDS:
            raise ValueError("kind is not allowlisted")
        return value

    @field_validator("family")
    @classmethod
    def _known_family(cls, value: str | None) -> str | None:
        if value is not None and value not in telemetry.ALLOWED_FAMILIES:
            raise ValueError("family is not allowlisted")
        return value

    @field_validator("app_version")
    @classmethod
    def _safe_app_version(cls, value: str | None) -> str | None:
        if value is None:
            return None
        if not value or any(
            character not in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz._+-"
            for character in value
        ):
            raise ValueError("app_version is invalid")
        return value

    @field_validator("breadcrumbs")
    @classmethod
    def _known_breadcrumbs(cls, values: list[str] | None) -> list[str] | None:
        if values is None:
            return None
        if any(value not in telemetry.ALLOWED_BREADCRUMBS for value in values):
            raise ValueError("breadcrumb is not allowlisted")
        return values


def register(router: APIRouter, m) -> None:
    @router.get("/health")
    async def health_check():
        """Health check — server status and uptime."""
        if m.pipeline is None:
            raise HTTPException(status_code=503, detail="Pipeline not ready")
        uptime = time.time() - m.SERVER_START_TIME if m.SERVER_START_TIME else 0
        return {
            "status": "ok",
            "version": m.app_version.APP_VERSION,
            "num_classes": len(m.pipeline.classifier.CLASS_NAMES),
            "uptime_seconds": round(uptime, 1),
            "account_feature_expected": m.ACCOUNT_FEATURE_EXPECTED,
            "account_auth_configured": bool(
                getattr(m.account_authenticator, "configured", False)
            ),
        }


    @router.get("/capabilities")
    async def capabilities():
        """Model-family availability for the scan-screen picker.

        The client calls this once when opening the picker to decide which
        tiers to offer. It greys out / blocks any family reported unavailable —
        notably ``frontier`` when ``FRONTIER_ENABLED`` is false or its bundle
        failed to load. ``aqua`` is always offered because it runs on-device
        (its real capability depends on the app shipping the tflite student).
        Tolerates a not-yet-ready pipeline so the app can call it during boot.
        """
        base_ready = m._family_available("gamma")
        families = [
            {
                "id": "aqua",
                "available": True,
                "location": "on_device",
                "model_family": "aqua",
            },
            {
                "id": "gamma",
                "available": base_ready,
                "location": "server",
                "model_family": m.pipeline.classifier.model_family if base_ready else "gamma",
            },
            {
                "id": "frontier",
                "available": m._family_available("frontier"),
                "location": "server",
                "model_family": (
                    m.pipeline_frontier.classifier.model_family
                    if m.pipeline_frontier is not None else "frontier"
                ),
            },
        ]
        # Consolidated model/version metadata (formerly /version and /classes).
        # The int8 ship flag tells operators whether classifier_int8.onnx is genuine
        # INT8 or the FP32 ONNX renamed; defaults to false when the card is missing
        # or malformed. A notebook bundle (§6b) keeps the card under analysis/; older
        # trees had it at the root.
        int8_shipped = False
        int8_artifact: str | None = None
        for _card in (m.MODELS_DIR / "model_card.json", m.MODELS_DIR / "analysis" / "model_card.json"):
            try:
                with open(_card, encoding="utf-8") as fh:
                    _int8 = (json.load(fh).get("int8") or {})
            except (OSError, ValueError, AttributeError):
                continue
            int8_shipped = bool(_int8.get("shipped", False))
            _artifact = _int8.get("shipped_artifact")
            if isinstance(_artifact, str):
                int8_artifact = _artifact
            break

        model: dict | None = None
        model_version: str | None = None
        classes_list: list[dict] = []
        if base_ready:
            clf = m.pipeline.classifier
            model_version = getattr(clf, "meta", {}).get("model_version")
            model = {
                "classifier_name": "plantvision",
                "model_family": clf.model_family,
                "detector_arch": "YOLOv8n (single-class plant_leaf)",
                "classifier_arch": (
                    f"PlantVision {clf.architecture} @ "
                    f"{clf.img_size} px / {clf.backend} backend"
                ),
                "stages": 2,
                "focus": "houseplants + outdoor/garden ornamentals",
                "int8_shipped": int8_shipped,
                "int8_artifact": int8_artifact,
            }
            for name in clf.CLASS_NAMES:
                info = diseases_data.DISEASES_DATABASE.get(name, {})
                classes_list.append({
                    "class": name,
                    "name_en": info.get("name_en", name.replace("_", " ").title()),
                    "name_ru": info.get("name_ru", name),
                    "is_healthy": bool(info.get("is_healthy", False)),
                })

        return {
            "default": m.DEFAULT_FAMILY,
            "families": families,
            "account": {
                "expected": m.ACCOUNT_FEATURE_EXPECTED,
                "available": bool(getattr(m.account_authenticator, "configured", False)),
            },
            "version": m.app_version.APP_VERSION,
            "server_version": m.app_version.APP_VERSION,
            "model_version": model_version,
            "model": model,
            "classes": classes_list,
        }


    @router.post("/telemetry/errors")
    async def telemetry_errors(payload: TelemetryErrorRequest, request: Request):
        """Record minimized error telemetry only under the current consent text."""
        if not m.TELEMETRY_ENABLED or not payload.telemetry_consent:
            return JSONResponse(content={"ok": True, "recorded": False})
        if (
            (payload.telemetry_consent_version or "").strip().lower()
            != m.TELEMETRY_CONSENT_VERSION.lower()
        ):
            raise HTTPException(status_code=422, detail="telemetry_consent_version_invalid")
        client_ip = m._client_ip(request)
        if not m._consume_daily_write(
            "telemetry", client_ip, m.TELEMETRY_DAILY_CAP_PER_IP
        ):
            raise HTTPException(status_code=429, detail="Daily telemetry quota reached.")
        loop = asyncio.get_running_loop()
        try:
            rid = await loop.run_in_executor(
                None,
                lambda: m.telemetry.record_error(
                    stage=payload.stage,
                    kind=payload.kind,
                    fatal=payload.fatal,
                    http_status_bucket=m.telemetry.http_status_bucket(
                        payload.http_status
                    ),
                    family=payload.family,
                    app_version=payload.app_version,
                    android_api_bucket=m.telemetry.android_api_bucket(
                        payload.android_api
                    ),
                    breadcrumbs=payload.breadcrumbs,
                ),
            )
        except Exception:  # noqa: BLE001 - telemetry never breaks the caller
            m.logger.warning("Minimized telemetry write failed")
            return JSONResponse(content={"ok": True, "recorded": False})
        return JSONResponse(content={"ok": True, "recorded": rid is not None})
