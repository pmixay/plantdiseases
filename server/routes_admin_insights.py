"""Read-only operations data for the staff admin panel: training, limits, subscriptions.

Every route here is admin-only (``deps.admin_required``: 401 without an
account, 403 ``admin_required`` without the admin role, 503
``roles_unavailable`` when roles cannot be read) and answers with
``Cache-Control: no-store``. Nothing here writes, reserves or consumes
anything, and nothing calls a paid upstream: the LLM figures are what the
backend's own replies already said (``ai_services.upstream_limits_snapshot``)
plus codex-lb's free ``GET /v1/usage`` read (``ai_services.gateway_status``).

Only aggregates leave: counts, configured limits and settings flags. No
account, actor, installation or request id, IP address, email, token or free
text, in line with the de-identified training store and telemetry.

``/admin/limits`` is built from ``LIMIT_SOURCES``: one function per source
of limits, each returning its items. A new service adds one function there.
"""

from __future__ import annotations

import asyncio
import time
from collections.abc import Callable
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from typing import Any

from fastapi import APIRouter, Depends, Query
from fastapi.responses import JSONResponse

# Collaborators owned by their own modules (tests patch them there).
try:
    from . import account_ops
except ImportError:
    import account_ops

_NO_STORE = {"Cache-Control": "no-store"}
_API = "PlantDiseases API"
_ACCOUNTS = "Account service"
_WARNING_RATIO = 0.8

Detail = str | int | float | bool | None


@dataclass(frozen=True, slots=True)
class LimitContext:
    """What every limit source may read: ``main``, the clock and the ops summary."""

    m: Any
    now: float
    summary: dict | None
    summary_problem: str | None  # None, "account_service_unconfigured" or "..._unavailable"


def _next_utc_midnight(now: float) -> int:
    today = datetime.fromtimestamp(now, tz=UTC).date()
    midnight = datetime.combine(today + timedelta(days=1), datetime.min.time(), tzinfo=UTC)
    return int(midnight.timestamp())


def _state(limit: float | None, used: float | None, disabled: bool) -> str:
    if disabled:
        return "disabled"
    if used is None:
        return "unknown"
    if limit is None:
        return "ok"
    if limit <= 0 or used >= limit:
        return "exhausted"
    if used >= limit * _WARNING_RATIO:
        return "warning"
    return "ok"


def limit_item(
    key: str,
    *,
    service: str,
    name: str,
    kind: str,
    window: str,
    limit: float | None,
    used: float | None,
    unit: str,
    source: str,
    resets_at: int | None = None,
    updated_at: int | None = None,
    details: dict[str, Detail] | None = None,
    disabled: bool = False,
    state: str | None = None,
) -> dict:
    remaining = None if limit is None or used is None else max(0, limit - used)
    return {
        "key": key,
        "service": service,
        "name": name,
        "kind": kind,
        "window": window,
        "limit": limit,
        "used": used,
        "remaining": remaining,
        "unit": unit,
        "resets_at": resets_at,
        "state": state or _state(limit, used, disabled),
        "source": source,
        "updated_at": updated_at,
        "details": dict(details or {}),
    }


# ── limit sources ──────────────────────────────────────────────────────


def _plantnet_budget(ctx: LimitContext) -> list[dict]:
    budget = (ctx.summary or {}).get("plantnet_budget")
    common: dict[str, Any] = {
        "service": "PlantNet",
        "kind": "budget",
        "window": "day",
        "source": "account_service",
        "resets_at": _next_utc_midnight(ctx.now),
    }
    if budget is None:
        details: dict[str, Detail] = {"reason": ctx.summary_problem}
        return [
            limit_item("plantnet_attempts", name="PlantNet attempts", limit=None, used=None,
                       unit="attempts", details=details, **common),
            limit_item("plantnet_cost", name="PlantNet cost exposure", limit=None, used=None,
                       unit="micros", details=details, **common),
        ]
    updated_at = ctx.summary["generated_at"] if ctx.summary else None
    disabled = not budget["configured"]
    details = {"configured": budget["configured"], "usage_date": budget["usage_date"]}
    return [
        limit_item("plantnet_attempts", name="PlantNet attempts",
                   limit=budget["attempt_limit"], used=budget["attempts_used"],
                   unit="attempts", updated_at=updated_at, details=details,
                   disabled=disabled, **common),
        limit_item("plantnet_cost", name="PlantNet cost exposure",
                   limit=budget["cost_limit_micros"], used=budget["cost_exposure_micros"],
                   unit="micros", updated_at=updated_at, details=details,
                   disabled=disabled, **common),
    ]


# Gateway mode -> limit state. "down" is a state of its own: no figure can say
# how much is left when the backend does not answer or refuses every call.
_MODE_STATE = {
    "off": "disabled",
    "serving": "ok",
    "low": "warning",
    "exhausted": "exhausted",
    "unreachable": "down",
    "rejecting": "down",
    "idle": "unknown",
}
_POOL_WINDOWS = (("primary", "5h", "5 h window"), ("secondary", "week", "weekly window"))


def _llm_upstream(ctx: LimitContext) -> list[dict]:
    """The chat backend (codex-lb): its live mode, then its account-pool windows."""
    ai = ctx.m.ai_services
    snapshot = ai.upstream_limits_snapshot()
    gateway = ai.gateway_status(ctx.now)
    usage = ai.gateway_usage_snapshot()
    headers = snapshot.get("headers") or {}
    details: dict[str, Detail] = {
        "mode": gateway["mode"],
        "summary": gateway["summary"],
        "configured": bool(ai.LLM_BASE_URL),
        "base_url_set": bool(ai.LLM_BASE_URL),
        "api_key_set": bool(ai.LLM_API_KEY),
        "model": ai.LLM_MODEL or None,
        "lowest_remaining_percent": gateway.get("lowest_remaining_percent"),
        "usage_endpoint": (
            None if not usage else "unreachable" if usage.get("reachable") is False
            else "read" if usage.get("supported") else f"not served (HTTP {usage.get('http_status')})"
        ),
        "last_status": snapshot.get("last_status"),
        "last_ok_at": _int_or_none(snapshot.get("last_ok_at")),
        "last_error_at": _int_or_none(snapshot.get("last_error_at")),
        "last_error_code": snapshot.get("last_error_code"),
        "last_429_at": _int_or_none(snapshot.get("last_429_at")),
        "count_429": int(snapshot.get("count_429", 0)),
        "total_timeout_seconds": float(ai.LLM_TOTAL_TIMEOUT),
        "token_limit_field": ai.LLM_TOKEN_LIMIT_FIELD,
    }
    limit = headers.get("limit_requests")
    remaining = headers.get("remaining_requests")
    used = None if limit is None or remaining is None else max(0, limit - remaining)
    resets_at = None
    headers_at = snapshot.get("headers_at")
    if headers_at is not None and headers.get("reset_requests") is not None:
        resets_at = int(headers_at + headers["reset_requests"])
    state = _MODE_STATE.get(gateway["mode"], "unknown")
    if used is not None and state in ("ok", "unknown"):
        # A backend that sends x-ratelimit-* headers: its request budget.
        state = _state(limit, used, False)
    if gateway["mode"] == "idle":
        details["note"] = "No reply from the LLM backend since this process started."
    updated = max(
        float(snapshot.get("last_response_at") or 0), float(usage.get("checked_at") or 0)
    )
    item = limit_item(
        "llm_upstream", service="codex-lb", name="LLM backend",
        kind="rate" if used is not None else "status",
        window="request" if used is not None else "now",
        limit=limit, used=used, unit="requests",
        source="upstream_headers" if used is not None else "gateway",
        resets_at=resets_at, updated_at=int(updated) if updated else None,
        details=details, state=state,
    )
    if remaining is not None:
        item["remaining"] = remaining
    items = [item]
    resets = {w["window"]: w.get("reset_at") for w in usage.get("windows") or []}
    for side, window, label in _POOL_WINDOWS:
        left = usage.get(f"pool_{side}_remaining_percent")
        if left is None:
            continue
        items.append(limit_item(
            f"llm_pool_{side}", service="codex-lb", name=f"Account pool, {label}",
            kind="quota", window=window, limit=100, used=round(100 - float(left), 1),
            unit="% of account limits", source="gateway",
            resets_at=resets.get("5h" if side == "primary" else "7d"),
            updated_at=_int_or_none(usage.get("checked_at")),
            details={"remaining_percent": float(left)},
        ))
    return items


def _moderation_ai_daily(ctx: LimitContext) -> list[dict]:
    ai = ctx.m.moderation_ai
    usage = ai.usage_today(ctx.now)
    return [limit_item(
        "moderation_ai_daily", service=_API, name="AI report pre-moderation per day",
        kind="cap", window="day", limit=int(ai.DAILY_CAP), used=int(usage["judgments"]),
        unit="judgments", source="live", resets_at=_next_utc_midnight(ctx.now),
        updated_at=int(ctx.now), disabled=not ai.active(),
        details={"model": ai.current_model(), "errors_today": int(usage["errors"]),
                 "auto_dismissed_today": int(usage["dismissed"])},
    )]


def _int_or_none(value: Any) -> int | None:
    return None if value is None else int(value)


def _daily_ip_quotas(ctx: LimitContext) -> list[dict]:
    m = ctx.m
    today = time.strftime("%Y-%m-%d", time.gmtime(ctx.now))
    items = []
    for quota in m._DAILY_QUOTAS:
        with quota._lock:
            counts = quota._counts if quota._day == today else {}
            tracked = len(counts)
            total = sum(counts.values())
        items.append(limit_item(
            f"ip_daily_{quota.name}", service=_API, name=f"Per-IP daily {quota.name}",
            kind="quota", window="day", limit=quota.limit if quota.limit > 0 else None,
            used=None, unit="requests", source="config",
            resets_at=_next_utc_midnight(ctx.now), updated_at=int(ctx.now),
            details={"per": "ip", "tracked_keys": tracked, "max_keys": quota.max_keys,
                     "requests_today": total},
            disabled=quota.limit <= 0,
        ))
    return items


def _rate_limiter(ctx: LimitContext) -> list[dict]:
    m = ctx.m
    with m._abuse_lock:
        active_bans = sum(1 for until in m._in_memory_bans.values() if until > ctx.now)
    return [
        limit_item(
            "rate_limit", service=_API, name="Global rate limiter (per IP)", kind="rate",
            window="second", limit=float(m.RATE_LIMIT_RPS), used=None, unit="requests/s",
            source="config", details={"burst": float(m.RATE_LIMIT_BURST), "per": "ip"},
            disabled=m.RATE_LIMIT_RPS <= 0,
        ),
        limit_item(
            "abuse_ban", service=_API, name="Abuse auto-ban", kind="cap", window="second",
            limit=int(m.VIOLATION_THRESHOLD), used=None, unit="violations",
            source="live", updated_at=int(ctx.now),
            details={
                "violation_window_seconds": float(m.VIOLATION_WINDOW),
                "ban_duration_seconds": float(m.BAN_DURATION),
                "active_bans": active_bans,
            },
        ),
    ]


def _inference_admission(ctx: LimitContext) -> list[dict]:
    m = ctx.m
    with m._admission_lock:
        inflight = int(m._inference_inflight)
        clients = sum(1 for n in m._inference_inflight_by_ip.values() if n > 0)
    limit = int(m.INFER_MAX_INFLIGHT)
    return [limit_item(
        "inference_admission", service=_API, name="Inference admission", kind="concurrency",
        window="concurrent", limit=limit if limit > 0 else None, used=inflight,
        unit="requests", source="live", updated_at=int(ctx.now),
        details={
            "per_ip_limit": int(m.INFER_MAX_INFLIGHT_PER_IP),
            "clients_inflight": clients,
            "workers": int(m.INFER_WORKERS),
            "busy_retry_after_seconds": int(m.INFER_BUSY_RETRY_AFTER_SECONDS),
        },
    )]


def _write_caps(ctx: LimitContext) -> list[dict]:
    m = ctx.m
    forum = m.routes_forum
    caps = (
        ("telemetry", "Telemetry reports", m.TELEMETRY_DAILY_CAP_PER_IP, "ip",
         not m.TELEMETRY_ENABLED),
        ("community_scan", "Community scan posts", m.routes_community.COMMUNITY_DAILY_QUOTA,
         "ip", False),
        ("feedback", "Diagnosis feedback", m.routes_diagnosis.FEEDBACK_DAILY_QUOTA, "ip", False),
        ("feedback_image", "Feedback photos", m.routes_diagnosis.FEEDBACK_DAILY_QUOTA, "ip",
         False),
        ("forum_post", "Forum posts", forum.FORUM_POST_DAILY_QUOTA, "account", False),
        ("forum_answer", "Forum answers", forum.FORUM_ANSWER_DAILY_QUOTA, "account", False),
        ("forum_media", "Forum photos", forum.FORUM_MEDIA_DAILY_QUOTA, "account", False),
        ("forum_avatar", "Avatar uploads", forum.FORUM_AVATAR_DAILY_QUOTA, "account", False),
        ("forum_reaction", "Forum reactions", forum.FORUM_REACTION_DAILY_QUOTA, "account",
         False),
    )
    day = int(ctx.now) // 86_400
    tracked: dict[str, int] = {}
    totals: dict[str, int] = {}
    with m._daily_write_lock:
        for (entry_day, operation, _who), count in m._daily_write_counts.items():
            if entry_day == day:
                tracked[operation] = tracked.get(operation, 0) + 1
                totals[operation] = totals.get(operation, 0) + int(count)
    return [
        limit_item(
            f"daily_write_{operation}", service=_API, name=f"{label} per day", kind="cap",
            window="day", limit=int(limit) if limit > 0 else None, used=None,
            unit="writes", source="config", resets_at=_next_utc_midnight(ctx.now),
            updated_at=int(ctx.now),
            details={"per": per, "tracked_keys": tracked.get(operation, 0),
                     "writes_today": totals.get(operation, 0)},
            disabled=disabled or limit <= 0,
        )
        for operation, label, limit, per, disabled in caps
    ]


def _guest_features(ctx: LimitContext) -> list[dict]:
    m = ctx.m
    day = int(ctx.now) // 86_400
    tracked: dict[str, int] = {}
    totals: dict[str, int] = {}
    with m._guest_feature_lock:
        for (entry_day, feature, _who), count in m._guest_feature_counts.items():
            if entry_day == day:
                tracked[feature] = tracked.get(feature, 0) + 1
                totals[feature] = totals.get(feature, 0) + int(count)
    return [
        limit_item(
            f"guest_{feature}", service=_API, name=f"Guest {feature}", kind="quota",
            window="day", limit=int(limit), used=None, unit="requests", source="config",
            resets_at=_next_utc_midnight(ctx.now), updated_at=int(ctx.now),
            details={"per": "ip", "tracked_keys": tracked.get(feature, 0),
                     "used_today": totals.get(feature, 0)},
            disabled=limit <= 0,
        )
        for feature, limit in m._GUEST_FEATURE_LIMITS.items()
    ]


def _chat_sessions(ctx: LimitContext) -> list[dict]:
    doctor = ctx.m.plant_doctor
    with doctor._chat_lock:
        active = len(doctor._chat_sessions)
    common: dict[str, Any] = {"service": _API, "source": "config"}
    return [
        limit_item("chat_session_turns", name="AI doctor turns per session", kind="cap",
                   window="session", limit=int(doctor.CHAT_SESSION_TURN_CAP), used=None,
                   unit="turns", **common),
        limit_item("chat_session_tokens", name="AI doctor tokens per session", kind="cap",
                   window="session", limit=int(doctor.CHAT_SESSION_TOKEN_CAP), used=None,
                   unit="tokens", **common),
        limit_item("chat_sessions", name="AI doctor sessions held", kind="cap",
                   window="concurrent", limit=int(doctor.CHAT_SESSION_MAX_SESSIONS),
                   used=active, unit="sessions", service=_API, source="live",
                   updated_at=int(ctx.now),
                   details={"session_ttl_seconds": int(doctor.CHAT_SESSION_TTL_SEC)}),
    ]


def _account_features(ctx: LimitContext) -> list[dict]:
    summary = ctx.summary
    if summary is None:
        return [limit_item(
            "account_features", service=_ACCOUNTS, name="Account feature quotas",
            kind="quota", window="day", limit=None, used=None, unit="units",
            source="account_service", details={"reason": ctx.summary_problem},
        )]
    plans: dict[str, dict[str, int | None]] = {}
    for entry in summary["feature_limits"]:
        plans.setdefault(entry["feature"], {})[entry["plan"]] = entry["daily_limit"]
    usage = {entry["feature"]: entry for entry in summary["feature_usage_today"]}
    items = []
    for feature in list(dict.fromkeys([*plans, *usage])):
        today = usage.get(feature, {"used": 0, "accounts": 0, "denied": 0})
        details: dict[str, Detail] = {
            f"{plan}_daily_limit": limit for plan, limit in sorted(plans.get(feature, {}).items())
        }
        details.update(accounts_today=today["accounts"], denied_today=today["denied"],
                       per="account")
        items.append(limit_item(
            f"account_{feature}", service=_ACCOUNTS, name=feature, kind="quota",
            window="day", limit=None, used=today["used"], unit="units",
            source="account_service", resets_at=_next_utc_midnight(ctx.now),
            updated_at=summary["generated_at"], details=details,
        ))
    return items


LimitSource = Callable[[LimitContext], list[dict]]
LIMIT_SOURCES: list[LimitSource] = [
    _plantnet_budget,
    _llm_upstream,
    _moderation_ai_daily,
    _daily_ip_quotas,
    _rate_limiter,
    _inference_admission,
    _write_caps,
    _guest_features,
    _chat_sessions,
    _account_features,
]


async def ops_summary(m) -> tuple[dict | None, str | None]:
    """The account service's summary, or ``None`` with the reason. Never raises."""
    client = account_ops.ops_summary_client
    if client is None:
        return None, "account_service_unconfigured"
    try:
        summary = await asyncio.get_running_loop().run_in_executor(
            m._get_net_executor(), client.summary
        )
    except account_ops.OpsSummaryUnavailable:
        return None, "account_service_unavailable"
    return summary, None


def register(router: APIRouter, m) -> None:
    guarded = [Depends(m.community_bearer), Depends(m.deps.admin_required(m))]

    @router.get("/admin/training", dependencies=guarded)
    async def admin_training(days: int = Query(30, ge=1, le=90)):
        """Admin only. Aggregate counts from the de-identified training store."""
        overview = await asyncio.get_running_loop().run_in_executor(
            None, lambda: m.training_store.admin_overview(days)
        )
        content = {
            "capture_enabled": bool(m.TRAINING_CAPTURE_ENABLED),
            "consent_version": str(m.TRAINING_CONSENT_VERSION),
            "retention_days": int(m.TRAINING_RETENTION_DAYS),
            "max_images": int(m.TRAINING_MAX_IMAGES),
            "healthy_keep_rate": float(m.TRAINING_HEALTHY_KEEP_RATE),
            "daily_cap_per_class": int(m.TRAINING_DAILY_CAP_PER_CLASS),
            **overview,
        }
        return JSONResponse(content=content, headers=_NO_STORE)

    @router.get("/admin/limits", dependencies=guarded)
    async def admin_limits():
        """Admin only. Every known limit, quota, budget and cap with its live use."""
        summary, problem = await ops_summary(m)
        await asyncio.get_running_loop().run_in_executor(
            m._get_net_executor(), m.ai_services.refresh_gateway_usage
        )
        ctx = LimitContext(m=m, now=time.time(), summary=summary, summary_problem=problem)
        items = [item for source in LIMIT_SOURCES for item in source(ctx)]
        return JSONResponse(
            content={"generated_at": int(ctx.now), "items": items}, headers=_NO_STORE
        )

    @router.get("/admin/subscriptions", dependencies=guarded)
    async def admin_subscriptions():
        """Admin only. Aggregate subscription counts from the account service."""
        summary, _problem = await ops_summary(m)
        if summary is None:
            content: dict = {
                "available": False, "billing_enabled": False, "total": 0,
                "by_state": [], "by_plan": [], "new_by_day": [],
            }
        else:
            content = {"available": True, **summary["subscriptions"]}
        return JSONResponse(content=content, headers=_NO_STORE)
