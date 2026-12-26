"""Fail-closed client for staff plan grants in the account service.

An admin in the staff panel gives a member Plus or Pro for a set time, changes
it or takes it back. The grants live in the account service
(``/v1/internal/plan-grants/...`` behind the private service token, the same
credential and base URL the role client uses); the account service checks
again that the acting actor holds ``admin``. Quotas there count a grant like a
purchase, and the RuStore paths never touch it.

Every answer is rebuilt field by field, so anything else the account service
might add is dropped here. Nothing is cached: the panel shows what is true now.
"""

from __future__ import annotations

import json
import re
import urllib.error
import urllib.request
import uuid
from datetime import datetime
from typing import Any

try:
    from .account_auth import _open_no_redirect
    from .account_roles import CommunityRolesClient
except ImportError:  # flat Docker/module import
    from account_auth import _open_no_redirect
    from account_roles import CommunityRolesClient

TIMEOUT_SECONDS = 3.0
_MAX_RESPONSE_BYTES = 128 * 1024
_MAX_ITEMS = 1_000
_HISTORY_MAX = 10
PLANS = frozenset({"plus", "pro"})
_ALL_PLANS = frozenset({"free", "plus", "pro"})
_SOURCES = frozenset({"free", "rustore", "staff_grant", "yookassa"})
_STATUS = re.compile(r"[a-z_]{1,16}\Z")
_REFUSALS = {403, 404, 409, 422}


class PlansUnavailable(Exception):
    """The account service could not be asked, or answered off-contract."""


class PlanChangeRefused(Exception):
    """The account service refused the request with a stable error code."""

    def __init__(self, code: str, status: int) -> None:
        super().__init__(code)
        self.code = code
        self.status = status


def _actor(value: Any) -> str:
    return str(uuid.UUID(str(value)))


def _optional_actor(value: Any) -> str | None:
    return None if value is None else _actor(value)


def _time(value: Any) -> str:
    if not isinstance(value, str) or len(value) > 40:
        raise ValueError("expected a timestamp")
    datetime.fromisoformat(value)
    return value


def _optional_time(value: Any) -> str | None:
    return None if value is None else _time(value)


def _text(value: Any, limit: int) -> str:
    if not isinstance(value, str):
        raise ValueError("expected text")
    return value[:limit]


def _optional_text(value: Any, limit: int) -> str | None:
    return None if value is None else _text(value, limit)


def _plan(value: Any, allowed: frozenset[str] = PLANS) -> str:
    if value not in allowed:
        raise ValueError("unexpected plan")
    return str(value)


def _grant(item: Any) -> dict:
    if not isinstance(item, dict) or not isinstance(item["active"], bool):
        raise ValueError("expected a grant")
    return {
        "plan": _plan(item["plan"]),
        "granted_at": _time(item["granted_at"]),
        "expires_at": _time(item["expires_at"]),
        "note": _text(item["note"], 500),
        "granted_by_actor_id": _optional_actor(item["granted_by_actor_id"]),
        "granted_by_nickname": _optional_text(item["granted_by_nickname"], 48),
        "revoked_at": _optional_time(item["revoked_at"]),
        "revoked_by_actor_id": _optional_actor(item["revoked_by_actor_id"]),
        "revoked_by_nickname": _optional_text(item["revoked_by_nickname"], 48),
        "revoke_note": _optional_text(item["revoke_note"], 500),
        "active": item["active"],
    }


def _member(payload: dict) -> dict:
    return {"actor_id": _actor(payload["actor_id"]), "nickname": _text(payload["nickname"], 48)}


def sanitize_lookup(payload: Any) -> dict:
    if not isinstance(payload, dict):
        raise ValueError("expected an object")
    purchase = payload["purchase"]
    history = payload["history"]
    if (
        not isinstance(purchase, dict)
        or not isinstance(history, list)
        or len(history) > _HISTORY_MAX
        or payload["source"] not in _SOURCES
        or not isinstance(purchase["status"], str)
        or _STATUS.fullmatch(purchase["status"]) is None
    ):
        raise ValueError("unexpected lookup")
    return {
        **_member(payload),
        "plan": _plan(payload["plan"], _ALL_PLANS),
        "source": str(payload["source"]),
        "valid_until": _optional_time(payload["valid_until"]),
        "purchase": {
            "plan": _plan(purchase["plan"], _ALL_PLANS),
            "status": purchase["status"],
            "valid_until": _optional_time(purchase["valid_until"]),
        },
        "grant": None if payload["grant"] is None else _grant(payload["grant"]),
        "history": [_grant(item) for item in history],
    }


def sanitize_list(payload: Any) -> list[dict]:
    if not isinstance(payload, dict):
        raise ValueError("expected an object")
    items = payload["items"]
    if not isinstance(items, list) or len(items) > _MAX_ITEMS:
        raise ValueError("expected a bounded list")
    return [
        {
            **_member(item),
            "plan": _plan(item["plan"]),
            "granted_at": _time(item["granted_at"]),
            "expires_at": _time(item["expires_at"]),
            "note": _text(item["note"], 500),
            "granted_by_actor_id": _optional_actor(item["granted_by_actor_id"]),
            "granted_by_nickname": _optional_text(item["granted_by_nickname"], 48),
        }
        for item in items
    ]


def sanitize_grant(payload: Any) -> dict:
    if not isinstance(payload, dict) or not isinstance(payload["replaced"], bool):
        raise ValueError("expected a grant")
    return {**_member(payload), "replaced": payload["replaced"], **_grant(payload)}


def sanitize_revoke(payload: Any) -> dict:
    if not isinstance(payload, dict) or not isinstance(payload["revoked"], bool):
        raise ValueError("expected a revocation")
    plan = payload["plan"]
    return {
        **_member(payload),
        "revoked": payload["revoked"],
        "plan": None if plan is None else _plan(plan),
    }


class PlanGrantsClient:
    def __init__(self, *, base_url: str, service_token: str, timeout: float = TIMEOUT_SECONDS) -> None:
        self.base_url = base_url.rstrip("/")
        self.service_token = service_token
        self.timeout = max(0.1, min(float(timeout), 10.0))

    @classmethod
    def from_env(cls) -> PlanGrantsClient | None:
        """Configured exactly when the role client is: same base URL and token."""
        roles = CommunityRolesClient.from_env()
        if roles is None:
            return None
        return cls(base_url=roles.base_url, service_token=roles.service_token)

    def _post(self, path: str, document: dict) -> Any:
        request = urllib.request.Request(
            f"{self.base_url}{path}",
            data=json.dumps(document, separators=(",", ":")).encode("utf-8"),
            headers={
                "Accept": "application/json",
                "Content-Type": "application/json",
                "X-Internal-Service-Token": self.service_token,
                "User-Agent": "plantdiseases-app-api",
            },
            method="POST",
        )
        try:
            with _open_no_redirect(request, timeout=self.timeout) as response:
                raw = response.read(_MAX_RESPONSE_BYTES + 1)
                status = response.status
        except urllib.error.HTTPError as exc:
            try:
                code = str(json.loads(exc.read(_MAX_RESPONSE_BYTES))["error"]["code"])[:64]
            except (ValueError, KeyError, TypeError, OSError):
                raise PlansUnavailable from None
            if exc.code in _REFUSALS:
                raise PlanChangeRefused(code, exc.code) from None
            raise PlansUnavailable from None
        except (OSError, urllib.error.URLError):
            raise PlansUnavailable from None
        if status != 200 or len(raw) > _MAX_RESPONSE_BYTES:
            raise PlansUnavailable
        try:
            return json.loads(raw)
        except ValueError:
            raise PlansUnavailable from None

    def _call(self, path: str, document: dict, sanitize) -> Any:
        payload = self._post(path, document)
        try:
            return sanitize(payload)
        except (ValueError, KeyError, TypeError):
            raise PlansUnavailable from None

    @staticmethod
    def _target(actor_id: str | None, nickname: str | None) -> dict:
        if actor_id is not None:
            return {"actor_id": _actor(actor_id)}
        return {"nickname": nickname}

    def lookup(self, *, actor_id: str | None = None, nickname: str | None = None) -> dict:
        return self._call(
            "/v1/internal/plan-grants/lookup", self._target(actor_id, nickname), sanitize_lookup
        )

    def active(self) -> list[dict]:
        return self._call("/v1/internal/plan-grants/list", {}, sanitize_list)

    def grant(
        self,
        *,
        plan: str,
        note: str,
        by_actor_id: str,
        actor_id: str | None = None,
        nickname: str | None = None,
        days: int | None = None,
        expires_at: str | None = None,
    ) -> dict:
        document: dict[str, Any] = {
            **self._target(actor_id, nickname),
            "plan": plan,
            "note": note,
            "by_actor_id": _actor(by_actor_id),
        }
        if days is not None:
            document["days"] = int(days)
        if expires_at is not None:
            document["expires_at"] = expires_at
        return self._call("/v1/internal/plan-grants/grant", document, sanitize_grant)

    def revoke(
        self,
        *,
        note: str,
        by_actor_id: str,
        actor_id: str | None = None,
        nickname: str | None = None,
    ) -> dict:
        document = {
            **self._target(actor_id, nickname),
            "note": note,
            "by_actor_id": _actor(by_actor_id),
        }
        return self._call("/v1/internal/plan-grants/revoke", document, sanitize_revoke)


plan_grants_client = PlanGrantsClient.from_env()

__all__ = [
    "PLANS",
    "PlanChangeRefused",
    "PlanGrantsClient",
    "PlansUnavailable",
    "plan_grants_client",
    "sanitize_grant",
    "sanitize_list",
    "sanitize_lookup",
    "sanitize_revoke",
]
