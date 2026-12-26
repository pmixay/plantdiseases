"""Fail-closed client for the account service's aggregate operations summary.

``GET /v1/internal/ops/summary`` behind the private service token (the same
credential and base URL the role and entitlement clients use). It is read for
the staff admin panel only: subscription counts, the PlantNet budget ledger,
the per-plan feature limits, today's aggregate feature usage, the counts
of active accounts, signups and deletions the usage snapshots store, and how
push delivery is doing (registered devices, queued and retrying wake-ups).

The answer is rebuilt field by field from the documented shape, so anything
else the account service might ever add (an identifier, say) is dropped here
rather than passed on. One good answer is reused for ``CACHE_SECONDS``;
failures are not cached and raise :class:`OpsSummaryUnavailable`.
"""

from __future__ import annotations

import copy
import json
import os
import re
import threading
import time
import urllib.error
import urllib.request
from typing import Any
from urllib.parse import urlparse

try:
    from .account_auth import _open_no_redirect
    from .account_entitlements import _ENVIRONMENTS, _private_endpoint_base
    from .account_internal import _load_internal_token
except ImportError:  # flat Docker/module import
    from account_auth import _open_no_redirect
    from account_entitlements import _ENVIRONMENTS, _private_endpoint_base
    from account_internal import _load_internal_token

CACHE_SECONDS = 30.0
TIMEOUT_SECONDS = 3.0
SUMMARY_PATH = "/v1/internal/ops/summary"
_MAX_RESPONSE_BYTES = 64 * 1024
_MAX_ITEMS = 400
_DAY = re.compile(r"\d{4}-\d{2}-\d{2}\Z")
_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,127}\Z")


class OpsSummaryUnavailable(Exception):
    """The account service could not be asked, or answered off-contract."""


def _required_int(value: Any) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError("expected an integer")
    return value


def _int(value: Any, *, nullable: bool = False) -> int | None:
    if value is None and nullable:
        return None
    return _required_int(value)


def _name(value: Any) -> str:
    if not isinstance(value, str) or _NAME.fullmatch(value) is None:
        raise ValueError("expected a short name")
    return value


def _day(value: Any) -> str:
    if not isinstance(value, str) or _DAY.fullmatch(value) is None:
        raise ValueError("expected a day")
    return value


def _items(value: Any) -> list:
    if not isinstance(value, list) or len(value) > _MAX_ITEMS:
        raise ValueError("expected a bounded list")
    return value


def _counted(value: Any, key: str) -> list[dict]:
    return [
        {key: _name(item[key]), "n": _required_int(item["n"])} for item in _items(value)
    ]


def _per_day(value: Any) -> list[dict] | None:
    if value is None:
        return None
    return [
        {"day": _day(item["day"]), "n": _required_int(item["n"])} for item in _items(value)
    ]


def _active_accounts(value: Any) -> dict | None:
    if value is None:
        return None
    if not isinstance(value, dict):
        raise ValueError("expected an object")
    return {key: _required_int(value[key]) for key in ("d1", "d7", "d30")}


def _push(value: Any) -> dict | None:
    """Push delivery figures: counts and fixed error names, nothing else."""
    if value is None:
        return None
    if not isinstance(value, dict):
        raise ValueError("expected an object")
    return {
        "state": _name(value["state"]),
        "devices": _required_int(value["devices"]),
        "queued": _required_int(value["queued"]),
        "retrying": _required_int(value["retrying"]),
        "oldest_queued_seconds": _int(value["oldest_queued_seconds"], nullable=True),
        "errors": _counted(value["errors"], "code"),
    }


def sanitize_summary(payload: Any) -> dict:
    """The summary with exactly the documented fields, or ``ValueError``."""
    if not isinstance(payload, dict):
        raise ValueError("expected an object")
    subs = payload["subscriptions"]
    budget = payload["plantnet_budget"]
    if not isinstance(subs, dict) or not isinstance(budget, dict):
        raise ValueError("expected objects")
    if not isinstance(subs["billing_enabled"], bool) or not isinstance(
        budget["configured"], bool
    ):
        raise ValueError("expected booleans")
    return {
        "generated_at": _required_int(payload["generated_at"]),
        "subscriptions": {
            "billing_enabled": subs["billing_enabled"],
            "total": _required_int(subs["total"]),
            "by_state": _counted(subs["by_state"], "state"),
            "by_plan": _counted(subs["by_plan"], "plan"),
            "new_by_day": [
                {"day": _day(item["day"]), "n": _required_int(item["n"])}
                for item in _items(subs["new_by_day"])
            ],
        },
        "plantnet_budget": {
            "usage_date": _day(budget["usage_date"]),
            "attempts_used": _required_int(budget["attempts_used"]),
            "attempt_limit": _int(budget["attempt_limit"], nullable=True),
            "cost_exposure_micros": _required_int(budget["cost_exposure_micros"]),
            "cost_limit_micros": _int(budget["cost_limit_micros"], nullable=True),
            "configured": budget["configured"],
            "history": [
                {
                    "day": _day(item["day"]),
                    "attempts_used": _required_int(item["attempts_used"]),
                    "cost_exposure_micros": _required_int(item["cost_exposure_micros"]),
                }
                for item in _items(budget["history"])
            ],
        },
        "feature_limits": [
            {
                "feature": _name(item["feature"]),
                "plan": _name(item["plan"]),
                "daily_limit": _int(item["daily_limit"], nullable=True),
            }
            for item in _items(payload["feature_limits"])
        ],
        "feature_usage_today": [
            {
                "feature": _name(item["feature"]),
                "used": _required_int(item["used"]),
                "accounts": _required_int(item["accounts"]),
                "denied": _required_int(item["denied"]),
            }
            for item in _items(payload["feature_usage_today"])
        ],
        # Counts for the usage snapshots. ``None`` when the account service
        # predates them, so an older service still serves the rest.
        "active_accounts": _active_accounts(payload.get("active_accounts")),
        "signups_by_day": _per_day(payload.get("signups_by_day")),
        "deletions_by_day": _per_day(payload.get("deletions_by_day")),
        "push": _push(payload.get("push")),
    }


class AccountOpsClient:
    def __init__(
        self,
        *,
        base_url: str,
        service_token: str,
        timeout: float = TIMEOUT_SECONDS,
        cache_seconds: float = CACHE_SECONDS,
    ) -> None:
        self.base_url = base_url.rstrip("/")
        self.service_token = service_token
        self.timeout = max(0.1, min(float(timeout), 10.0))
        self.cache_seconds = max(0.0, float(cache_seconds))
        self._lock = threading.Lock()
        self._cached: tuple[float, dict] | None = None

    @classmethod
    def from_env(cls) -> AccountOpsClient | None:
        environment = os.environ.get("ENVIRONMENT", "").strip().lower()
        issuer = os.environ.get("ACCOUNT_ISSUER", "").strip().rstrip("/")
        internal_base = os.environ.get("ACCOUNT_INTERNAL_BASE_URL", "").strip()
        token_path = os.environ.get("INTERNAL_SERVICE_TOKEN_FILE", "").strip()
        if environment not in _ENVIRONMENTS or not issuer or not token_path:
            return None
        try:
            issuer_parsed = urlparse(issuer)
            if (
                issuer_parsed.scheme not in {"http", "https"}
                or not issuer_parsed.hostname
                or (environment == "production" and issuer_parsed.scheme != "https")
            ):
                return None
            base = _private_endpoint_base(internal_base or issuer)
        except ValueError:
            return None
        token = _load_internal_token(token_path)
        if token is None:
            return None
        return cls(base_url=base, service_token=token)

    def _fetch(self) -> dict:
        request = urllib.request.Request(
            f"{self.base_url}{SUMMARY_PATH}",
            headers={
                "Accept": "application/json",
                "X-Internal-Service-Token": self.service_token,
                "User-Agent": "plantdiseases-app-api",
            },
            method="GET",
        )
        try:
            with _open_no_redirect(request, timeout=self.timeout) as response:
                raw = response.read(_MAX_RESPONSE_BYTES + 1)
                status = response.status
        except (OSError, urllib.error.URLError):
            raise OpsSummaryUnavailable from None
        if status != 200 or len(raw) > _MAX_RESPONSE_BYTES:
            raise OpsSummaryUnavailable
        try:
            return sanitize_summary(json.loads(raw))
        except (ValueError, KeyError, TypeError):
            raise OpsSummaryUnavailable from None

    def summary(self) -> dict:
        """The sanitized summary, at most ``cache_seconds`` old. Blocking."""
        now = time.monotonic()
        with self._lock:
            if self._cached is not None and self._cached[0] > now:
                return copy.deepcopy(self._cached[1])
        result = self._fetch()
        with self._lock:
            self._cached = (time.monotonic() + self.cache_seconds, result)
        return copy.deepcopy(result)

    def clear(self) -> None:
        with self._lock:
            self._cached = None


ops_summary_client = AccountOpsClient.from_env()

__all__ = [
    "AccountOpsClient",
    "OpsSummaryUnavailable",
    "ops_summary_client",
    "sanitize_summary",
]
