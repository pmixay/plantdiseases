"""FastAPI ``Depends`` dependencies shared by the ``routes_*.py`` modules.

A dependency runs before FastAPI validates the request's body, query and form
fields, so a check that raises (401/503 for the account, say) would then come
before a 422 instead of after it. Only a route with nothing to validate beyond
string path parameters can therefore take one without changing which status an
invalid, unauthenticated request gets. The other handlers keep their
preambles in the body, where the order of checks is part of the contract
(quota after admission, token checks before the upload is read, and so on).

Like the route modules, these factories receive the ``main`` module and reach
``main``'s names at call time, so a test that patches one is seen here.
"""

import asyncio
from collections.abc import Awaitable, Callable

from fastapi import HTTPException, Request


def account_required(m) -> Callable[[Request], Awaitable[object]]:
    """Dependency that resolves the signed-in account or raises 401/503.

    Same errors and headers as calling ``m._require_account(request)`` first
    thing in the handler; the result is the ``AccountPrincipal``.
    """

    async def require_account(request: Request):
        return await m._require_account(request)

    return require_account


async def community_roles_of(m, actor_id: str) -> list:
    """The actor's community roles from the account service, or 503.

    ``m.community_roles`` is ``None`` when the account service is not
    configured, and the lookup fails closed when it cannot be asked: both are
    503 ``roles_unavailable``, never an empty role list.
    """
    client = m.community_roles
    if client is None:
        raise HTTPException(status_code=503, detail="roles_unavailable")
    try:
        return await asyncio.get_running_loop().run_in_executor(
            m._get_net_executor(), client.roles_for, actor_id
        )
    except m.account_roles.RolesUnavailable:
        raise HTTPException(status_code=503, detail="roles_unavailable") from None


async def require_admin(m, request: Request):
    """The signed-in principal when it holds the ``admin`` community role.

    401/503 from the account check, 503 ``roles_unavailable`` when the roles
    cannot be read, 403 ``admin_required`` for any other role (or none).
    """
    principal = await m._require_account(request)
    roles = await community_roles_of(m, principal.actor_id)
    if not any(role.role == "admin" for role in roles):
        raise HTTPException(status_code=403, detail="admin_required")
    return principal


def admin_required(m) -> Callable[[Request], Awaitable[object]]:
    """Dependency form of :func:`require_admin` for admin-only routes.

    As a dependency it runs before query validation, so an unauthenticated
    or non-admin request gets its 401/403/503 before any 422.
    """

    async def require_admin_role(request: Request):
        return await require_admin(m, request)

    return require_admin_role


def live_access(m) -> Callable[[Request], Awaitable[object]]:
    """Who may use the live scan routes, as ``m.LIVE_SCAN_ACCESS`` says.

    ``admin``: :func:`require_admin`. ``all``: everyone, and the result is the
    signed-in principal or ``None`` for a guest. A broken or expired session is
    401 there too, so a member is never quietly metered as a guest.
    """

    async def require_live_access(request: Request):
        if m.LIVE_SCAN_ACCESS == "all":
            return await m._optional_account(request)
        return await require_admin(m, request)

    return require_live_access
