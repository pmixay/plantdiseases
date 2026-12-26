"""Staff operations: service status and client error reports, for admins only.

Every route here needs the account access token of a member holding the
``admin`` community role (``deps.admin_required``), and answers with
``Cache-Control: no-store``. Nothing is public: there is no metrics endpoint.

``/api/admin/status`` reads in-process state only, plus two cheap probes that
are cached: the account service's unauthenticated ``GET /ready`` (20 s), a
read-only ``PRAGMA quick_check`` per SQLite store (10 minutes) and codex-lb's
``GET /v1/usage`` for the chat key (30 s, ``ai_services.gateway_status``). The
"Prompt cache" component reads the daily ``llm_cache`` usage totals that every
completion adds, so checking the cache costs no request either. It
never calls PlantNet, the entitlement service, a completion or anything else
that costs money or changes state, and it reports flags, counts and versions, never a secret,
key, URL, address, account id, path or file content.

The ``/api/admin/errors/*`` reports read the de-identified telemetry store
(``telemetry.py``) through read-only connections.

``register(router, m)`` receives the ``main`` module; handlers reach its state
and collaborators through ``m.`` at call time, so a test's patch is seen.
"""

from __future__ import annotations

import asyncio
import datetime
import json
import math
import os
import shutil
import sqlite3
import threading
import time
import urllib.error
import urllib.request
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import JSONResponse

# A collaborator module (never a name patched on ``main``) is imported here;
# flat (``uvicorn main:app`` from ``server/``) or as ``server.*``.
try:
    from . import account_ops, sqlite_store
except ImportError:
    import account_ops
    import sqlite_store

_NO_STORE = {"Cache-Control": "no-store"}
_STATE_RANK = {"up": 0, "degraded": 1, "down": 2}

ACCOUNT_READY_TTL_SECONDS = 20.0
ACCOUNT_READY_TIMEOUT_SECONDS = 2.0
_MAX_READY_BYTES = 16 * 1024
SQLITE_CHECK_TTL_SECONDS = 600.0
DISK_DEGRADED_FREE_PERCENT = 15.0
DISK_DEGRADED_FREE_BYTES = 2 * 1024**3
DISK_DOWN_FREE_PERCENT = 5.0

# base URL -> (monotonic time, probe result)
_account_ready_cache: dict[str, tuple[float, dict]] = {}
_account_ready_lock = threading.Lock()
# resolved DB path -> (monotonic time, result, epoch checked_at)
_sqlite_check_cache: dict[str, tuple[float, str, int]] = {}
_sqlite_check_lock = threading.Lock()

def _scalar(value: object) -> str | int | float | bool | None:
    """A flat JSON-safe detail value; anything else becomes ``None``."""
    if value is None or isinstance(value, bool | int):
        return value
    if isinstance(value, float):
        return round(value, 3) if math.isfinite(value) else None
    if isinstance(value, str):
        return value[:80]
    return None


def _component(
    key: str,
    group: str,
    name: str,
    state: str,
    summary: str,
    details: Mapping[str, object] | None = None,
) -> dict:
    return {
        "key": key,
        "group": group,
        "name": name,
        "state": state,
        "summary": summary,
        "details": {k: _scalar(v) for k, v in (details or {}).items()},
    }


def _worst(states: list[str]) -> str:
    counted = [state for state in states if state in _STATE_RANK]
    if not counted:
        return "up"
    return max(counted, key=lambda state: _STATE_RANK[state])


# ── account service /ready ──────────────────────────────────────────────


def _account_base_url(m) -> str | None:
    """The private account-service origin the existing clients already hold."""
    base = getattr(m.community_roles, "base_url", None)
    if isinstance(base, str) and base:
        return base.rstrip("/")
    consume = getattr(
        m.account_entitlements.account_entitlement_client, "consume_url", None
    )
    suffix = "/v1/internal/entitlements/consume"
    if isinstance(consume, str) and consume.endswith(suffix):
        return consume[: -len(suffix)]
    return None


def _fetch_account_ready(m, base_url: str) -> dict:
    """One unauthenticated ``GET <base>/ready``; never raises."""
    request = urllib.request.Request(
        f"{base_url}/ready",
        headers={"Accept": "application/json", "User-Agent": "plantdiseases-app-api"},
        method="GET",
    )
    started = time.monotonic()
    raw = b""
    try:
        with m.account_auth._open_no_redirect(
            request, timeout=ACCOUNT_READY_TIMEOUT_SECONDS
        ) as response:
            status = int(response.status)
            raw = response.read(_MAX_READY_BYTES + 1)
    except urllib.error.HTTPError as exc:
        status = int(exc.code)
        exc.close()
    except (OSError, ValueError):
        return {
            "reachable": False,
            "http_status": None,
            "document": None,
            "latency_ms": round((time.monotonic() - started) * 1000, 1),
            "checked_at": int(time.time()),
        }
    document = None
    if status == 200 and len(raw) <= _MAX_READY_BYTES:
        try:
            parsed = json.loads(raw)
        except ValueError:
            parsed = None
        document = parsed if isinstance(parsed, dict) else None
    return {
        "reachable": True,
        "http_status": status,
        "document": document,
        "latency_ms": round((time.monotonic() - started) * 1000, 1),
        "checked_at": int(time.time()),
    }


def account_ready(m, base_url: str) -> dict:
    """``_fetch_account_ready`` cached for ``ACCOUNT_READY_TTL_SECONDS``.

    Runs in a worker thread; the lock makes concurrent status requests share
    one probe instead of each starting their own.
    """
    with _account_ready_lock:
        cached = _account_ready_cache.get(base_url)
        if cached is not None and time.monotonic() - cached[0] < ACCOUNT_READY_TTL_SECONDS:
            return cached[1]
        result = _fetch_account_ready(m, base_url)
        _account_ready_cache.clear()
        _account_ready_cache[base_url] = (time.monotonic(), result)
        return result


_DELIVERY_STATES = {
    "configured": ("up", "Configured in the account service."),
    "disabled": ("disabled", "Turned off in the account service."),
    "unavailable": ("degraded", "Configured but currently unavailable."),
}


def push_figures() -> dict | None:
    """Push delivery counts from the account service's staff summary.

    ``None`` when that summary cannot be asked or predates push: the status row
    then shows only what the readiness report says. Blocking (cached 30 s).
    """
    client = account_ops.ops_summary_client
    if client is None:
        return None
    try:
        return client.summary().get("push")
    except account_ops.OpsSummaryUnavailable:
        return None


def _push_details(figures: dict) -> dict:
    return {
        "devices": figures["devices"],
        "queued": figures["queued"],
        "retrying": figures["retrying"],
        "oldest_queued_seconds": figures["oldest_queued_seconds"],
        "waiting_on": ", ".join(
            f"{item['code']}: {item['n']}" for item in figures["errors"]
        ) or None,
    }


def _account_components(
    base_url: str | None, ready: dict | None, push: dict | None = None
) -> list[dict]:
    group = "accounts"
    if base_url is None:
        off = "The account service is not configured."
        return [
            _component("account_service", group, "Account service", "disabled", off),
            _component("push_delivery", group, "Push delivery", "disabled", off),
            _component("mail_delivery", group, "Mail delivery", "disabled", off),
        ]
    ready = ready or {"reachable": False, "http_status": None, "document": None}
    document = ready.get("document") or {}
    providers = document.get("providers")
    provider_names = (
        [str(p)[:24] for p in providers if isinstance(p, str)]
        if isinstance(providers, list)
        else []
    )
    details = {
        "reachable": bool(ready.get("reachable")),
        "http_status": ready.get("http_status"),
        "database": document.get("database") if isinstance(document.get("database"), str) else None,
        "providers": ", ".join(provider_names) or None,
        "providers_count": len(provider_names),
        "latency_ms": ready.get("latency_ms"),
        "checked_at": ready.get("checked_at"),
    }
    if not ready.get("reachable"):
        service = _component(
            "account_service", group, "Account service", "down",
            "The account service did not answer its readiness check.", details,
        )
        unknown = "Unknown, the account service is unreachable."
    elif ready.get("http_status") != 200 or document.get("status") != "ready":
        service = _component(
            "account_service", group, "Account service", "down",
            "The account service reports it is not ready.", details,
        )
        unknown = "Unknown, the account service is not ready."
    else:
        service = _component(
            "account_service", group, "Account service", "up",
            "Ready, its database answers.", details,
        )
        unknown = ""

    def delivery(key: str, name: str, label: str) -> dict:
        if unknown:
            return _component(key, group, name, "down", unknown)
        value = document.get(key)
        if value is None:
            return _component(
                key, group, name, "down",
                f"The account service did not report {label}.",
            )
        state, summary = _DELIVERY_STATES.get(
            str(value), ("degraded", f"The account service reported an unknown {label} state.")
        )
        details: dict[str, object] = {"reported": str(value)[:24]}
        if key == "push_delivery" and push is not None and state == "up":
            details.update(_push_details(push))
            if push["retrying"]:
                # Configured, yet sends are failing: the queue keeps them and
                # retries, but nobody is being woken in the meantime.
                state = "degraded"
                summary = (
                    f"Configured, but {push['retrying']} queued wake-ups are waiting "
                    "after a failed send."
                )
            else:
                summary = f"Configured, {push['devices']} registered devices."
        return _component(key, group, name, state, summary, details)

    return [
        service,
        delivery("push_delivery", "Push delivery", "push delivery"),
        delivery("mail_delivery", "Mail delivery", "mail delivery"),
    ]


# ── SQLite stores and disk ──────────────────────────────────────────────


def _quick_check(path: Path) -> tuple[str, int]:
    """``ok`` / ``failed`` / ``unavailable`` from a cached read-only quick_check."""
    key = str(path.resolve())
    with _sqlite_check_lock:
        cached = _sqlite_check_cache.get(key)
        if cached is not None and time.monotonic() - cached[0] < SQLITE_CHECK_TTL_SECONDS:
            return cached[1], cached[2]
        try:
            with sqlite_store.connect(path, read_only=True, query_only=True) as connection:
                rows = connection.execute("PRAGMA quick_check").fetchall()
            result = "ok" if [tuple(row) for row in rows] == [("ok",)] else "failed"
        except sqlite3.Error:
            result = "unavailable"
        checked_at = int(time.time())
        _sqlite_check_cache[key] = (time.monotonic(), result, checked_at)
        return result, checked_at


def _sqlite_component(key: str, name: str, path: Path) -> dict:
    """State of one store file. Never creates it: a missing file is down."""
    group = "storage"
    if not path.is_file():
        return _component(
            key, group, name, "down", "The database file is missing.", {"exists": False}
        )
    wal = path.with_name(path.name + "-wal")
    size = path.stat().st_size + (wal.stat().st_size if wal.is_file() else 0)
    writable = os.access(path, os.W_OK) and os.access(path.parent, os.W_OK)
    check, checked_at = _quick_check(path)
    details = {
        "exists": True,
        "size_bytes": size,
        "writable": writable,
        "quick_check": check,
        "checked_at": checked_at,
    }
    if check == "failed":
        return _component(key, group, name, "down", "The integrity check failed.", details)
    if not writable:
        return _component(key, group, name, "down", "The database is not writable.", details)
    if check == "unavailable":
        return _component(
            key, group, name, "degraded", "The integrity check could not run.", details
        )
    return _component(key, group, name, "up", "Present, writable and consistent.", details)


def _existing_ancestor(path: Path) -> Path | None:
    current = path.resolve()
    while not current.exists():
        if current.parent == current:
            return None
        current = current.parent
    return current


def _disk_component(paths: list[Path]) -> dict:
    volumes: dict[int, Any] = {}
    for path in paths:
        anchor = _existing_ancestor(path)
        if anchor is None:
            continue
        try:
            device = anchor.stat().st_dev
            if device not in volumes:
                volumes[device] = shutil.disk_usage(anchor)
        except OSError:
            continue
    if not volumes:
        return _component(
            "disk", "storage", "Disk space", "degraded", "No data directory could be measured."
        )
    worst = min(volumes.values(), key=lambda usage: usage.free / max(usage.total, 1))
    free_percent = 100.0 * worst.free / max(worst.total, 1)
    least_free = min(usage.free for usage in volumes.values())
    details = {
        "volumes": len(volumes),
        "min_free_percent": round(free_percent, 1),
        "min_free_gb": round(least_free / 1024**3, 2),
        "total_gb": round(worst.total / 1024**3, 2),
    }
    if free_percent < DISK_DOWN_FREE_PERCENT:
        state, summary = "down", "A data volume is almost full."
    elif free_percent < DISK_DEGRADED_FREE_PERCENT or least_free < DISK_DEGRADED_FREE_BYTES:
        state, summary = "degraded", "A data volume is running low on space."
    else:
        state, summary = "up", "Every data volume has room to spare."
    return _component("disk", "storage", "Disk space", state, summary, details)


def _data_dirs(m) -> list[Path]:
    return [
        Path(m.community.COMMUNITY_DB_PATH).parent,
        Path(m.community.COMMUNITY_THUMB_DIR),
        Path(m.training_store.TRAINING_DB_PATH).parent,
        Path(m.training_store.TRAINING_IMAGE_DIR),
        Path(m.telemetry.TELEMETRY_DB_PATH).parent,
        Path(m.usage_metrics.USAGE_METRICS_DB_PATH).parent,
        Path(m.ai_services._AI_CACHE_DIR),
        Path(m.LOG_DIR),
        Path(m.AQUA_STATIC_DIR),
        Path(m.MODELS_DIR),
    ]


# ── models ──────────────────────────────────────────────────────────────


def _classifier_meta(pipeline) -> dict:
    meta = getattr(getattr(pipeline, "classifier", None), "meta", None)
    return meta if isinstance(meta, dict) else {}


def _pipeline_details(m, pipeline) -> dict[str, object]:
    classifier = pipeline.classifier
    meta = _classifier_meta(pipeline)
    bundle = getattr(pipeline, "verified_bundle", None)
    manifest = getattr(bundle, "manifest", None)
    manifest = manifest if isinstance(manifest, dict) else {}
    return {
        "model_version": meta.get("model_version") or manifest.get("model_version"),
        "run_id": meta.get("run_id") or manifest.get("run_id"),
        "family": getattr(classifier, "model_family", None),
        "num_classes": getattr(classifier, "NUM_CLASSES", None),
        "backend": getattr(classifier, "backend", None),
        "architecture": getattr(classifier, "architecture", None),
        "bundle_verified": bundle is not None,
    }


def _model_components(m, aqua: dict | None) -> list[dict]:
    group = "models"
    pipeline = m.pipeline
    synthetic = pipeline is not None and isinstance(
        pipeline, m.synthetic_pipeline.SyntheticPipeline
    )
    out = []
    if pipeline is None:
        out.append(_component(
            "gamma_pipeline", group, "Gamma pipeline", "down", "The pipeline is not loaded."
        ))
    elif synthetic:
        out.append(_component(
            "gamma_pipeline", group, "Gamma pipeline", "degraded",
            "A synthetic pipeline is serving, for staging only.",
            _pipeline_details(m, pipeline),
        ))
    else:
        out.append(_component(
            "gamma_pipeline", group, "Gamma pipeline", "up",
            "The default model is loaded and serving.", _pipeline_details(m, pipeline),
        ))

    detector = getattr(pipeline, "detector", None)
    detector_details = {
        "loaded": getattr(detector, "model", None) is not None,
        "img_size": getattr(detector, "img_size", None),
        "min_confidence": getattr(detector, "min_confidence", None),
    }
    if synthetic:
        out.append(_component(
            "detector", group, "Leaf detector", "degraded",
            "The synthetic pipeline has no detector.", detector_details,
        ))
    elif detector_details["loaded"]:
        out.append(_component(
            "detector", group, "Leaf detector", "up", "The detector model is loaded.",
            detector_details,
        ))
    else:
        out.append(_component(
            "detector", group, "Leaf detector", "down", "The detector model is not loaded.",
            detector_details,
        ))

    if pipeline is None:
        out.append(_component(
            "safety_overlay", group, "Safety overlay", "degraded", "The pipeline is not loaded."
        ))
    else:
        conformal = getattr(pipeline, "conformal", None)
        embedding = getattr(pipeline, "embedding_ood", None)
        ood = _classifier_meta(pipeline).get("ood")
        served_gate = isinstance(ood, dict) and isinstance(ood.get("served_gate"), dict)
        missing = [
            label
            for label, present in (
                ("conformal sets", conformal is not None),
                ("embedding OOD bank", embedding is not None),
                ("served gate", served_gate),
            )
            if not present
        ]
        details = {
            "conformal": conformal is not None,
            "conformal_method": getattr(conformal, "method", None),
            "conformal_alpha": getattr(conformal, "alpha", None),
            "embedding_ood": embedding is not None,
            "served_gate": served_gate,
            "served_gate_active": getattr(pipeline, "_secondary_ood_gate_enabled", None),
            "nap_head_mass_floor": getattr(pipeline, "nap_head_mass_floor", None),
            "temperature": getattr(pipeline, "temperature", None),
        }
        if missing:
            out.append(_component(
                "safety_overlay", group, "Safety overlay", "degraded",
                "Missing: " + ", ".join(missing) + ".", details,
            ))
        else:
            out.append(_component(
                "safety_overlay", group, "Safety overlay", "up",
                "Conformal sets, embedding OOD and the served gate are loaded.", details,
            ))

    frontier = m.pipeline_frontier
    if not m.FRONTIER_ENABLED:
        out.append(_component(
            "frontier_pipeline", group, "Frontier pipeline", "disabled",
            "Frontier is switched off.", {"enabled": False},
        ))
    elif frontier is None:
        out.append(_component(
            "frontier_pipeline", group, "Frontier pipeline", "down",
            "Frontier is enabled but its bundle did not load.", {"enabled": True},
        ))
    else:
        out.append(_component(
            "frontier_pipeline", group, "Frontier pipeline", "up",
            "The frontier model is loaded.",
            {"enabled": True, **_pipeline_details(m, frontier)},
        ))

    if aqua and aqua.get("available"):
        classes = aqua.get("classes")
        names = classes.get("class_names") if isinstance(classes, dict) else None
        out.append(_component(
            "aqua_model", group, "Aqua model", "up", "The on-device model is hosted.",
            {
                "version": aqua.get("version"),
                "size_bytes": aqua.get("size_bytes"),
                "num_classes": len(names) if isinstance(names, list) else None,
            },
        ))
    else:
        out.append(_component(
            "aqua_model", group, "Aqua model", "down",
            "The on-device model is not provisioned or its sidecar is invalid.",
        ))
    return out


# ── integrations and accounts (in-process) ──────────────────────────────


def _integration_components(m, prompt_cache: dict) -> list[dict]:
    group = "integrations"
    key_set = bool(m.plantnet.PLANTNET_API_KEY)
    budget = m.plantnet.plantnet_budget_client is not None
    plantnet_details = {"key_configured": key_set, "budget_service": budget}
    if m.plantnet.plantnet_configured():
        plantnet = _component(
            "plantnet", group, "PlantNet", "up", "Species identification is configured.",
            plantnet_details,
        )
    elif key_set:
        plantnet = _component(
            "plantnet", group, "PlantNet", "degraded",
            "A key is set but the shared budget service is not.", plantnet_details,
        )
    else:
        plantnet = _component(
            "plantnet", group, "PlantNet", "disabled", "Species identification is off.",
            plantnet_details,
        )
    gateway = m.ai_services.gateway_status()
    llm_details = {"mode": gateway["mode"]}
    if m.ai_services.llm_configured():
        replies = m.ai_services.upstream_limits_snapshot()
        llm_details.update(
            model=m.ai_services.LLM_MODEL,
            lowest_remaining_percent=gateway.get("lowest_remaining_percent"),
            last_error_code=replies.get("last_error_code"),
            last_ok_at=int(replies["last_ok_at"]) if replies.get("last_ok_at") else None,
        )
    llm = _component(
        "llm", group, "LLM backend", gateway["state"], gateway["summary"], llm_details
    )
    return [plantnet, llm, _moderation_ai_component(m), prompt_cache, _geoip_component(m)]


# A week of real traffic, so a quiet day neither hides nor fakes a miss.
PROMPT_CACHE_WINDOW_DAYS = 7
# Cacheable completions (prompt at or above the backend's minimum) with no hit
# at all before the check calls the cache broken.
PROMPT_CACHE_MIN_EVIDENCE = 5


def _percent(part: int, whole: int) -> float | None:
    return round(100.0 * part / whole, 1) if whole > 0 else None


def _prompt_cache_component(m) -> dict:
    """Whether the LLM backend serves repeated prompt prefixes from its cache.

    Passive: it reads the daily ``llm_cache`` totals every completion adds
    (``ai_services.record_prompt_cache``), so it costs no request. Blocking
    (reads the usage store); run it off the event loop.
    """
    key, group, name = "prompt_cache", "integrations", "Prompt cache"
    if not m.ai_services.llm_configured():
        return _component(key, group, name, "disabled", "The LLM backend is off.")
    metric = m.ai_services.PROMPT_CACHE_METRIC
    fields = m.ai_services.PROMPT_CACHE_FIELDS
    last_day = m.usage_metrics.today()
    first_day = (
        datetime.date.fromisoformat(last_day)
        - datetime.timedelta(days=PROMPT_CACHE_WINDOW_DAYS - 1)
    ).isoformat()
    week = dict.fromkeys(fields, 0)
    today = dict.fromkeys(fields, 0)
    by_feature: dict[str, dict[str, int]] = {}
    for day, _metric, feature, field, _k3, n in m.usage_metrics.rows(
        [metric], first_day, last_day
    ):
        if field not in week:
            continue
        week[field] += n
        if day == last_day:
            today[field] += n
        by_feature.setdefault(feature, dict.fromkeys(fields, 0))[field] += n
    details: dict[str, Any] = {
        "window_days": PROMPT_CACHE_WINDOW_DAYS,
        "requests": week["requests"],
        "cacheable_requests": week["eligible"],
        "requests_with_cache_hit": week["hits"],
        "prompt_tokens": week["input_tokens"],
        "cached_prompt_tokens": week["cached_tokens"],
        "cached_token_percent": _percent(week["cached_tokens"], week["input_tokens"]),
        "requests_today": today["requests"],
        "cached_token_percent_today": _percent(today["cached_tokens"], today["input_tokens"]),
    }
    for feature in m.ai_services.PROMPT_CACHE_FEATURES:
        counts = by_feature.get(feature)
        if counts and counts["requests"]:
            share = _percent(counts["cached_tokens"], counts["input_tokens"])
            details[f"{feature}_cached"] = (
                f"{counts['hits']} of {counts['requests']} requests, "
                f"{'-' if share is None else f'{share:g}%'} of prompt tokens"
            )
    window = f"the last {PROMPT_CACHE_WINDOW_DAYS} days"
    if week["hits"] > 0:
        return _component(
            key, group, name, "up",
            f"{details['cached_token_percent']:g}% of prompt tokens came from the cache "
            f"in {window}.",
            details,
        )
    if week["eligible"] >= PROMPT_CACHE_MIN_EVIDENCE:
        return _component(
            key, group, name, "degraded",
            f"No cache hit in {week['eligible']} cacheable requests over {window}: "
            "check prompt_cache_key and the backend's caching.",
            details,
        )
    if week["requests"] == 0:
        summary = f"No LLM request in {window} yet."
    else:
        summary = (
            f"Too few cacheable requests to judge ({week['eligible']} in {window}, "
            f"{PROMPT_CACHE_MIN_EVIDENCE} needed)."
        )
    return _component(key, group, name, "up", summary, details)


def _moderation_ai_component(m) -> dict:
    """AI pre-moderation of community reports (moderation_ai.py)."""
    state, summary, details = m.moderation_ai.status(_task_state(m._moderation_ai_task))
    return _component(
        "moderation_ai", "integrations", "AI report pre-moderation", state, summary, details
    )


def _geoip_component(m) -> dict:
    """The offline GeoLite2 database behind the anonymous usage geo totals."""
    group = "integrations"
    details = m.geoip.status()
    state = details.pop("state", "degraded")
    if state == "disabled":
        return _component(
            "geoip", group, "GeoIP database", "disabled",
            "No GeoIP database is set, usage geo totals count as unknown.", details,
        )
    if state == "up":
        return _component(
            "geoip", group, "GeoIP database", "up",
            "The offline GeoLite2 database is loaded.", details,
        )
    return _component(
        "geoip", group, "GeoIP database", "degraded",
        "The GeoIP database is missing or unreadable, geo counts as unknown.", details,
    )


def _account_auth_component(m) -> dict:
    group = "accounts"
    authenticator = m.account_authenticator
    if not getattr(authenticator, "configured", False):
        if m.ACCOUNT_FEATURE_EXPECTED:
            return _component(
                "account_auth", group, "Account sign-in", "down",
                "Accounts are expected but sign-in is not configured.",
            )
        return _component(
            "account_auth", group, "Account sign-in", "disabled",
            "Account sign-in is not configured.",
        )
    status_fn: Callable[[], dict] | None = getattr(authenticator, "cache_status", None)
    status = status_fn() if callable(status_fn) else {}
    details = {
        "jwks_key_count": status.get("key_count"),
        "jwks_age_seconds": status.get("age_seconds"),
        "jwks_ttl_seconds": status.get("ttl_seconds"),
        "refresh_backoff": status.get("refresh_backoff"),
    }
    if status.get("refresh_backoff"):
        return _component(
            "account_auth", group, "Account sign-in", "degraded",
            "The signing keys could not be refreshed, retrying shortly.", details,
        )
    if not status.get("key_count"):
        return _component(
            "account_auth", group, "Account sign-in", "up",
            "Configured, signing keys load on the first sign-in.", details,
        )
    return _component(
        "account_auth", group, "Account sign-in", "up",
        "Configured with cached signing keys.", details,
    )


# ── runtime ─────────────────────────────────────────────────────────────


def _rate_limiter(m):
    node = getattr(m.app, "middleware_stack", None)
    while node is not None:
        if isinstance(node, m.RateLimitMiddleware):
            return node
        node = getattr(node, "app", None)
    return None


def _runtime_components(m, telemetry_db: dict, training_db: dict) -> list[dict]:
    group = "runtime"
    out = []

    with m._admission_lock:
        inflight = m._inference_inflight
        clients = len(m._inference_inflight_by_ip)
    limit = m.INFER_MAX_INFLIGHT
    admission_details = {
        "inflight": inflight,
        "limit": limit,
        "per_client_limit": m.INFER_MAX_INFLIGHT_PER_IP,
        "clients": clients,
        "workers": m.INFER_WORKERS,
    }
    if limit <= 0:
        out.append(_component(
            "inference_admission", group, "Inference admission", "up",
            "The global inference cap is off.", admission_details,
        ))
    elif inflight >= limit:
        out.append(_component(
            "inference_admission", group, "Inference admission", "down",
            "Every inference slot is taken, new scans get busy answers.", admission_details,
        ))
    elif inflight >= 0.75 * limit:
        out.append(_component(
            "inference_admission", group, "Inference admission", "degraded",
            "Most inference slots are taken.", admission_details,
        ))
    else:
        out.append(_component(
            "inference_admission", group, "Inference admission", "up",
            "Inference slots are available.", admission_details,
        ))

    now = time.time()
    with m._abuse_lock:
        bans = sum(1 for until in m._in_memory_bans.values() if until > now)
        violations = len(m._in_memory_violations)
    quota_keys = 0
    quota_full = False
    for quota in m._DAILY_QUOTAS:
        with quota._lock:
            quota_keys += len(quota._counts)
            quota_full = quota_full or len(quota._counts) >= quota.max_keys
    limiter = _rate_limiter(m)
    buckets = None
    if limiter is not None:
        with limiter._lock:
            buckets = len(limiter._buckets)
    limiter_details = {
        "active_bans": bans,
        "tracked_violations": violations,
        "quota_keys": quota_keys,
        "buckets": buckets,
        "rate_rps": getattr(limiter, "rate", None),
        "burst": getattr(limiter, "capacity", None),
    }
    if quota_full:
        out.append(_component(
            "rate_limiter", group, "Rate limiter", "degraded",
            "A daily quota is tracking its maximum number of clients.", limiter_details,
        ))
    else:
        out.append(_component(
            "rate_limiter", group, "Rate limiter", "up",
            f"{bans} active ban(s), {quota_keys} quota key(s) tracked.", limiter_details,
        ))

    telemetry_details = {
        "enabled": bool(m.TELEMETRY_ENABLED),
        "consent_version": m.TELEMETRY_CONSENT_VERSION,
        "retention_days": m.TELEMETRY_RETENTION_DAYS,
        "daily_cap_per_client": m.TELEMETRY_DAILY_CAP_PER_IP,
        "store": telemetry_db["state"],
    }
    if not m.TELEMETRY_ENABLED:
        out.append(_component(
            "telemetry_ingest", group, "Telemetry ingest", "disabled",
            "Error telemetry is switched off.", telemetry_details,
        ))
    else:
        state = telemetry_db["state"]
        out.append(_component(
            "telemetry_ingest", group, "Telemetry ingest", state,
            "Accepting consented error reports."
            if state == "up"
            else "The telemetry store needs attention.",
            telemetry_details,
        ))

    image_dir = Path(m.training_store.TRAINING_IMAGE_DIR)
    training_details = {
        "enabled": bool(m.TRAINING_CAPTURE_ENABLED),
        "consent_version": m.TRAINING_CONSENT_VERSION,
        "retention_days": m.TRAINING_RETENTION_DAYS,
        "max_images": m.TRAINING_MAX_IMAGES,
        "image_dir_exists": image_dir.is_dir(),
        "store": training_db["state"],
    }
    if not m.TRAINING_CAPTURE_ENABLED:
        out.append(_component(
            "training_capture", group, "Training capture", "disabled",
            "Training capture is switched off.", training_details,
        ))
    else:
        state = training_db["state"]
        out.append(_component(
            "training_capture", group, "Training capture", state,
            "Capturing consented leaf crops."
            if state == "up"
            else "The training store needs attention.",
            training_details,
        ))

    out.append(_background_component(m))
    return out


def _task_state(task) -> str:
    if task is None:
        return "off"
    if not task.done():
        return "running"
    if task.cancelled():
        return "cancelled"
    return "failed" if task.exception() is not None else "finished"


def _background_component(m) -> dict:
    last = dict(m._prune_last)
    prune = _task_state(m._prune_task)
    warm = _task_state(m._warm_task)
    started, finished, failed = last["started_at"], last["finished_at"], last["failed_at"]
    details = {
        "prune": prune,
        "warm": warm,
        "prune_started_at": int(started) if started else None,
        "prune_finished_at": int(finished) if finished else None,
        "prune_failed_at": int(failed) if failed else None,
        "prune_interval_seconds": m.PRUNE_INTERVAL_SECONDS,
    }
    name = "Background jobs"
    if prune != "running":
        return _component(
            "background_jobs", "runtime", name, "down",
            "The prune loop is not running." if prune == "off" else "The prune loop has stopped.",
            details,
        )
    if failed and (not finished or failed > finished):
        return _component(
            "background_jobs", "runtime", name, "degraded",
            "The last prune pass failed, it will retry.", details,
        )
    if finished and time.time() - finished > 2 * m.PRUNE_INTERVAL_SECONDS + 3600:
        return _component(
            "background_jobs", "runtime", name, "degraded",
            "No prune pass has finished for too long.", details,
        )
    if warm == "failed":
        return _component(
            "background_jobs", "runtime", name, "degraded",
            "The photo warm-up stopped with an error.", details,
        )
    if not finished:
        return _component(
            "background_jobs", "runtime", name, "up",
            "The prune loop is running its first pass.", details,
        )
    return _component(
        "background_jobs", "runtime", name, "up",
        "The prune loop is running on schedule.", details,
    )


# ── status assembly ─────────────────────────────────────────────────────


async def _in_thread(executor, fn: Callable[..., Any], *args, fallback=None):
    """Run ``fn`` off the event loop; a failing probe yields ``fallback``."""
    try:
        return await asyncio.get_running_loop().run_in_executor(executor, fn, *args)
    except Exception:  # noqa: BLE001 - one broken probe must not hide the rest
        return fallback


async def build_status(m) -> dict:
    base_url = _account_base_url(m)

    def store(key: str, name: str, path: Path):
        return _in_thread(
            None, _sqlite_component, key, name, Path(path),
            fallback=_component(
                key, "storage", name, "degraded", "The store could not be inspected."
            ),
        )

    # Any: the probes return different shapes, and an unset account URL yields None.
    probes: list[Any] = await asyncio.gather(
        _in_thread(None, m.routes_content.aqua_manifest_payload, Path(m.AQUA_STATIC_DIR)),
        store("db_community", "Community database", m.community.COMMUNITY_DB_PATH),
        store("db_training", "Training database", m.training_store.TRAINING_DB_PATH),
        store("db_telemetry", "Telemetry database", m.telemetry.TELEMETRY_DB_PATH),
        store("db_usage", "Usage totals database", m.usage_metrics.USAGE_METRICS_DB_PATH),
        _in_thread(
            None, _disk_component, _data_dirs(m),
            fallback=_component(
                "disk", "storage", "Disk space", "degraded", "Disk usage could not be read."
            ),
        ),
        _in_thread(m._get_net_executor(), account_ready, m, base_url)
        if base_url is not None
        else asyncio.sleep(0, result=None),
        # codex-lb's GET /v1/usage (cached 30 s), read by the llm component.
        _in_thread(m._get_net_executor(), m.ai_services.refresh_gateway_usage, fallback={}),
        _in_thread(
            None, _prompt_cache_component, m,
            fallback=_component(
                "prompt_cache", "integrations", "Prompt cache", "degraded",
                "The prompt-cache totals could not be read.",
            ),
        ),
        _in_thread(m._get_net_executor(), push_figures)
        if base_url is not None
        else asyncio.sleep(0, result=None),
    )
    (
        aqua, community_db, training_db, telemetry_db, usage_db, disk, ready, _gateway,
        prompt_cache, push,
    ) = probes
    accounts = _account_components(base_url, ready, push)
    entitlements = (
        _component(
            "entitlements", "accounts", "Entitlements", "up",
            "The quota client is configured.",
        )
        if m.account_entitlements.account_entitlement_client is not None
        else _component(
            "entitlements", "accounts", "Entitlements", "disabled",
            "The quota client is not configured.",
        )
    )
    roles = (
        _component(
            "community_roles", "accounts", "Community roles", "up",
            "The roles client is configured.",
        )
        if m.community_roles is not None
        else _component(
            "community_roles", "accounts", "Community roles", "disabled",
            "The roles client is not configured.",
        )
    )
    components = [
        *_model_components(m, aqua),
        *_integration_components(m, prompt_cache),
        accounts[0],
        _account_auth_component(m),
        entitlements,
        roles,
        accounts[1],
        accounts[2],
        community_db,
        training_db,
        telemetry_db,
        usage_db,
        disk,
        *_runtime_components(m, telemetry_db, training_db),
    ]
    uptime = time.time() - m.SERVER_START_TIME if m.SERVER_START_TIME else 0.0
    return {
        "generated_at": int(time.time()),
        "server": {
            "version": m.app_version.APP_VERSION,
            "environment": m.ENVIRONMENT or "unset",
            "uptime_seconds": round(float(uptime), 1),
        },
        "overall": _worst([component["state"] for component in components]),
        "components": components,
    }


# ── routes ──────────────────────────────────────────────────────────────


def register(router: APIRouter, m) -> None:
    guards = [Depends(m.community_bearer), Depends(m.deps.admin_required(m))]

    def filters(
        days: int,
        stage: str | None,
        kind: str | None,
        family: str | None,
        app_version: str | None,
        android_api_bucket: str | None,
        fatal: bool | None,
    ):
        try:
            return m.telemetry.report_filter(
                days=days,
                stage=stage,
                kind=kind,
                family=family,
                app_version=app_version,
                android_api_bucket=android_api_bucket,
                fatal=fatal,
            )
        except m.telemetry.TelemetryFilterError as exc:
            raise HTTPException(status_code=422, detail=f"invalid_{exc.field}") from None

    async def read(fn, /, *args, **kwargs):
        return await asyncio.get_running_loop().run_in_executor(
            None, lambda: fn(*args, **kwargs)
        )

    @router.get("/admin/status", dependencies=guards)
    async def admin_ops_status():
        """Service health for staff: models, integrations, accounts, storage, runtime."""
        return JSONResponse(content=await build_status(m), headers=_NO_STORE)

    @router.get("/admin/errors/summary", dependencies=guards)
    async def admin_ops_errors_summary(
        days: int = Query(7, ge=1, le=30),
        stage: str | None = Query(None, max_length=32),
        kind: str | None = Query(None, max_length=32),
        family: str | None = Query(None, max_length=16),
        app_version: str | None = Query(None, max_length=32),
        android_api_bucket: str | None = Query(None, max_length=16),
        fatal: bool | None = None,
    ):
        """Error report totals, a zero-filled daily series and breakdowns."""
        chosen = filters(days, stage, kind, family, app_version, android_api_bucket, fatal)
        result = await read(m.telemetry.error_summary, chosen)
        return JSONResponse(content=result, headers=_NO_STORE)

    @router.get("/admin/errors/groups", dependencies=guards)
    async def admin_ops_errors_groups(
        days: int = Query(7, ge=1, le=30),
        stage: str | None = Query(None, max_length=32),
        kind: str | None = Query(None, max_length=32),
        family: str | None = Query(None, max_length=16),
        app_version: str | None = Query(None, max_length=32),
        android_api_bucket: str | None = Query(None, max_length=16),
        fatal: bool | None = None,
    ):
        """Identical error reports grouped, largest first (at most 200)."""
        chosen = filters(days, stage, kind, family, app_version, android_api_bucket, fatal)
        items = await read(m.telemetry.error_groups, chosen)
        return JSONResponse(content={"items": items}, headers=_NO_STORE)

    @router.get("/admin/errors/reports", dependencies=guards)
    async def admin_ops_errors_reports(
        days: int = Query(7, ge=1, le=30),
        stage: str | None = Query(None, max_length=32),
        kind: str | None = Query(None, max_length=32),
        family: str | None = Query(None, max_length=16),
        app_version: str | None = Query(None, max_length=32),
        android_api_bucket: str | None = Query(None, max_length=16),
        fatal: bool | None = None,
        limit: int = Query(50, ge=1, le=200),
        before_id: int | None = Query(None, ge=1),
    ):
        """Single error reports, newest first, paged with ``before_id``."""
        chosen = filters(days, stage, kind, family, app_version, android_api_bucket, fatal)
        result = await read(
            m.telemetry.error_reports, chosen, limit=limit, before_id=before_id
        )
        return JSONResponse(content=result, headers=_NO_STORE)

    @router.get("/admin/errors/filters", dependencies=guards)
    async def admin_ops_errors_filters(days: int = Query(7, ge=1, le=30)):
        """Values the report filters accept; app versions are those seen in range."""
        versions = await read(m.telemetry.seen_app_versions, days=days)
        return JSONResponse(
            content={
                "stages": sorted(m.telemetry.ALLOWED_STAGES),
                "kinds": sorted(m.telemetry.ALLOWED_KINDS),
                "families": sorted(m.telemetry.ALLOWED_FAMILIES),
                "app_versions": versions,
                "android_api_buckets": list(m.telemetry.ANDROID_API_BUCKETS),
            },
            headers=_NO_STORE,
        )
