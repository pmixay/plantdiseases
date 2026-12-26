"""Staff plan grants for the admin panel: give a member Plus or Pro by hand.

Admin only (``deps.admin_required``: 401 without an account, 403
``admin_required`` without the admin role, 503 ``roles_unavailable`` when the
roles cannot be read), every answer ``Cache-Control: no-store``. The grants
live in the account service (``account_plans``), which checks the admin role
again and counts a grant in quotas like a purchase; the RuStore paths never
touch it. The aggregate counts stay at ``GET /admin/subscriptions``
(``routes_admin_insights``).

A member is named by the author token the panel already shows, or by
nickname. Internal actor ids never leave: the answers carry author tokens.
Every grant, change and revocation needs a note and is written to the
moderation audit log (``grant_plan`` / ``revoke_plan``).

Not configured (no account service): the reads answer ``available: false``
and the writes ``available: false, ok: false``; configured but unreachable,
the reads say ``available: false`` and the writes fail closed with 503
``account_service_unavailable``.
"""

from __future__ import annotations

import asyncio
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query
from fastapi.responses import JSONResponse
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field

# Collaborators owned by their own modules (tests patch them there).
try:
    from . import account_plans, community_moderation
except ImportError:
    import account_plans
    import community_moderation

_NO_STORE = {"Cache-Control": "no-store"}
MAX_GRANT_DAYS = 730
NOTE_MAX = 500
_UNCONFIGURED = "account_service_unconfigured"
_UNAVAILABLE = "account_service_unavailable"


class PlanTarget(BaseModel):
    """A member: their author token or their nickname, exactly one."""

    model_config = ConfigDict(extra="forbid")

    author_token: str | None = Field(None, min_length=32, max_length=32)
    nickname: str | None = Field(None, min_length=1, max_length=64)


class PlanGrantRequest(PlanTarget):
    plan: Literal["plus", "pro"]
    days: int | None = Field(None, ge=1, le=MAX_GRANT_DAYS)
    expires_at: AwareDatetime | None = None
    note: str = Field(..., min_length=1, max_length=NOTE_MAX)


class PlanRevokeRequest(PlanTarget):
    note: str = Field(..., min_length=1, max_length=NOTE_MAX)


def _author(actor_id: str | None, nickname: str | None) -> dict | None:
    if actor_id is None:
        return None
    return {"author_token": community_moderation.author_token_for(actor_id), "nickname": nickname}


def _grant_view(grant: dict) -> dict:
    return {
        "plan": grant["plan"],
        "granted_at": grant["granted_at"],
        "expires_at": grant["expires_at"],
        "note": grant["note"],
        "granted_by": _author(grant["granted_by_actor_id"], grant["granted_by_nickname"]),
        "revoked_at": grant["revoked_at"],
        "revoked_by": _author(grant["revoked_by_actor_id"], grant["revoked_by_nickname"]),
        "revoke_note": grant["revoke_note"],
        "active": grant["active"],
    }


def _plan_word(plan: str | None) -> str:
    return {"plus": "Plus", "pro": "Pro"}.get(plan or "", "No active grant")


def register(router: APIRouter, m) -> None:
    guarded = [Depends(m.community_bearer), Depends(m.deps.admin_required(m))]
    admin_principal = m.deps.admin_required(m)

    async def call(fn, /, **kwargs):
        """One account-service call off the event loop; refusals keep their code."""
        try:
            return await asyncio.get_running_loop().run_in_executor(
                m._get_net_executor(), lambda: fn(**kwargs)
            )
        except account_plans.PlanChangeRefused as exc:
            raise HTTPException(status_code=exc.status, detail=exc.code) from None

    async def target(author_token: str | None, nickname: str | None) -> dict:
        token = (author_token or "").strip()
        name = (nickname or "").strip()
        if bool(token) == bool(name):
            raise HTTPException(status_code=422, detail="invalid_target")
        if not token:
            return {"nickname": name}
        try:
            actor = await asyncio.get_running_loop().run_in_executor(
                None, community_moderation.actor_for_token, token
            )
        except m.community_forum.ForumError as exc:
            raise HTTPException(status_code=exc.status, detail=exc.code) from None
        return {"actor_id": actor}

    async def audit(*, admin: str, actor_id: str, summary: str, granted: bool) -> None:
        await asyncio.get_running_loop().run_in_executor(
            None,
            lambda: community_moderation.record_plan_change(
                admin_actor_id=admin, actor_id=actor_id, summary=summary, granted=granted
            ),
        )

    @router.get("/admin/subscriptions/grants", dependencies=guarded)
    async def admin_plan_grants():
        """Admin only. Every staff grant that counts now, soonest end first."""
        client = account_plans.plan_grants_client
        if client is None:
            content = {"available": False, "reason": _UNCONFIGURED, "items": []}
            return JSONResponse(content=content, headers=_NO_STORE)
        try:
            items = await call(client.active)
        except account_plans.PlansUnavailable:
            content = {"available": False, "reason": _UNAVAILABLE, "items": []}
            return JSONResponse(content=content, headers=_NO_STORE)
        content = {
            "available": True,
            "reason": None,
            "items": [
                {
                    **(_author(item["actor_id"], item["nickname"]) or {}),
                    "plan": item["plan"],
                    "granted_at": item["granted_at"],
                    "expires_at": item["expires_at"],
                    "note": item["note"],
                    "granted_by": _author(item["granted_by_actor_id"], item["granted_by_nickname"]),
                }
                for item in items
            ],
        }
        return JSONResponse(content=content, headers=_NO_STORE)

    @router.get("/admin/subscriptions/member", dependencies=guarded)
    async def admin_plan_member(
        author_token: str | None = Query(None, min_length=32, max_length=32),
        nickname: str | None = Query(None, min_length=1, max_length=64),
    ):
        """Admin only. One member's plan now, where it comes from, recent grants."""
        named = await target(author_token, nickname)
        client = account_plans.plan_grants_client
        if client is None:
            content = {"available": False, "reason": _UNCONFIGURED}
            return JSONResponse(content=content, headers=_NO_STORE)
        try:
            found = await call(client.lookup, **named)
        except account_plans.PlansUnavailable:
            content = {"available": False, "reason": _UNAVAILABLE}
            return JSONResponse(content=content, headers=_NO_STORE)
        content = {
            "available": True,
            "reason": None,
            "member": _author(found["actor_id"], found["nickname"]),
            "plan": found["plan"],
            "source": found["source"],
            "valid_until": found["valid_until"],
            "purchase": found["purchase"],
            "grant": _grant_view(found["grant"]) if found["grant"] is not None else None,
            "history": [_grant_view(item) for item in found["history"]],
        }
        return JSONResponse(content=content, headers=_NO_STORE)

    @router.post("/admin/subscriptions/grant", dependencies=[Depends(m.community_bearer)])
    async def admin_plan_grant(payload: PlanGrantRequest, principal=Depends(admin_principal)):
        """Admin only. Give a member Plus or Pro for N days or until a time.

        A member with an open grant gets it replaced: this is also how a grant
        is changed or extended.
        """
        if (payload.days is None) == (payload.expires_at is None):
            raise HTTPException(status_code=422, detail="invalid_expiry")
        named = await target(payload.author_token, payload.nickname)
        client = account_plans.plan_grants_client
        if client is None:
            content = {"available": False, "ok": False, "reason": _UNCONFIGURED}
            return JSONResponse(content=content, headers=_NO_STORE)
        try:
            result = await call(
                client.grant,
                **named,
                plan=payload.plan,
                days=payload.days,
                expires_at=payload.expires_at.isoformat() if payload.expires_at else None,
                note=payload.note,
                by_actor_id=principal.actor_id,
            )
        except account_plans.PlansUnavailable:
            raise HTTPException(status_code=503, detail=_UNAVAILABLE) from None
        await audit(
            admin=principal.actor_id,
            actor_id=result["actor_id"],
            summary=f"{_plan_word(result['plan'])} until {result['expires_at'][:10]}: {result['note']}",
            granted=True,
        )
        content = {
            "available": True,
            "ok": True,
            "member": _author(result["actor_id"], result["nickname"]),
            "replaced": result["replaced"],
            "grant": _grant_view(result),
        }
        return JSONResponse(content=content, headers=_NO_STORE)

    @router.post("/admin/subscriptions/revoke", dependencies=[Depends(m.community_bearer)])
    async def admin_plan_revoke(payload: PlanRevokeRequest, principal=Depends(admin_principal)):
        """Admin only. End a member's staff grant now. Purchases are not touched."""
        named = await target(payload.author_token, payload.nickname)
        client = account_plans.plan_grants_client
        if client is None:
            content = {"available": False, "ok": False, "reason": _UNCONFIGURED}
            return JSONResponse(content=content, headers=_NO_STORE)
        try:
            result = await call(
                client.revoke, **named, note=payload.note, by_actor_id=principal.actor_id
            )
        except account_plans.PlansUnavailable:
            raise HTTPException(status_code=503, detail=_UNAVAILABLE) from None
        if result["revoked"]:
            await audit(
                admin=principal.actor_id,
                actor_id=result["actor_id"],
                summary=f"{_plan_word(result['plan'])}: {payload.note.strip()}",
                granted=False,
            )
        content = {
            "available": True,
            "ok": True,
            "member": _author(result["actor_id"], result["nickname"]),
            "revoked": result["revoked"],
            "plan": result["plan"],
        }
        return JSONResponse(content=content, headers=_NO_STORE)
