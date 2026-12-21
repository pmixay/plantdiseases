"""Versioned account HTTP routes with strict, secret-safe request models."""

from __future__ import annotations

import logging
import secrets
import uuid
from typing import Annotated, Literal
from urllib.parse import urlparse

from fastapi import APIRouter, BackgroundTasks, Depends, Request, Response, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, SecretStr

from app.api.errors import AccountAPIError
from app.api.schemas import (
    AuthenticatedResponse,
    DeletionResponse,
    EmailCodeSentResponse,
    EmailVerificationResponse,
    EntitlementsResponse,
    ErrorResponse,
    InternalEntitlementDecision,
    InternalNotificationReplayResponse,
    InternalPlantNetBudgetDecision,
    JwksResponse,
    LinkResponse,
    MeResponse,
    NicknameResponse,
    PasswordResetRequestedResponse,
    PendingSignupResponse,
    PushRegistrationResponse,
    ReauthResponse,
    SessionListResponse,
    SignupCompletionResponse,
    WebAuthenticatedResponse,
)
from app.billing.yookassa import PaidPlan, PaymentStatus, Period
from app.providers.base import ProviderName
from app.services.accounts import REFRESH_IDLE_TTL, AccountService, CurrentAccount
from app.services.community_roles import CommunityRoleError, CommunityRoleService
from app.services.entitlements import EntitlementService
from app.services.ops_summary import OpsSummaryService, OpsSummaryUnavailable
from app.services.plan_grants import MAX_GRANT_DAYS, NOTE_MAX, PlanGrantError, PlanGrantService
from app.services.push_delivery import (
    KIND_FORUM_ACTIVITY,
    MAX_ACTORS_PER_REQUEST,
    PushDeliveryService,
)
from app.services.vendor_budgets import VendorBudgetService, VendorBudgetUnavailable
from app.services.yookassa_checkout import YooKassaCheckout

router = APIRouter(
    responses={
        400: {"model": ErrorResponse, "description": "Stable request/domain error"},
        401: {"model": ErrorResponse, "description": "Authentication required or expired"},
        404: {"model": ErrorResponse, "description": "Caller-owned resource unavailable"},
        409: {"model": ErrorResponse, "description": "State or uniqueness conflict"},
        422: {"model": ErrorResponse, "description": "Non-reflective request validation error"},
        429: {"model": ErrorResponse, "description": "In-memory beta rate limit"},
        500: {"model": ErrorResponse, "description": "Redacted response-contract failure"},
        503: {"model": ErrorResponse, "description": "Provider or service unavailable"},
    }
)
bearer = HTTPBearer(auto_error=False)
logger = logging.getLogger("plantdiseases.account")


class StrictRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")


class ExchangeRequest(StrictRequest):
    provider_access_token: SecretStr = Field(min_length=1, max_length=8192)
    installation_id: uuid.UUID


class EmailCredentialRequest(StrictRequest):
    email: SecretStr = Field(min_length=3, max_length=254)
    password: SecretStr = Field(
        min_length=1,
        max_length=128,
        description="Password. New passwords must be 8 to 128 characters and not a common password.",
    )
    installation_id: uuid.UUID


class EmailVerifyRequest(StrictRequest):
    pending_signup_token: SecretStr = Field(min_length=1, max_length=256)
    code: SecretStr = Field(min_length=6, max_length=6)
    installation_id: uuid.UUID


class PasswordResetRequest(StrictRequest):
    email: SecretStr = Field(min_length=3, max_length=254)
    with_token: bool = Field(
        default=False,
        description=(
            "The build sends the returned reset_token back with the code. The code then "
            "belongs to that token: nobody else's guesses or requests can retire it."
        ),
    )


class PasswordResetConfirmRequest(StrictRequest):
    email: SecretStr = Field(min_length=3, max_length=254)
    code: SecretStr = Field(min_length=6, max_length=6)
    reset_token: SecretStr | None = Field(
        default=None,
        min_length=1,
        max_length=256,
        description="The reset_token of the request that mailed the code, when it asked for one.",
    )
    new_password: SecretStr = Field(
        min_length=1,
        max_length=128,
        description="New password: 8 to 128 characters, not a common password.",
    )


class EmailAddRequest(StrictRequest):
    email: SecretStr = Field(min_length=3, max_length=254)
    password: SecretStr = Field(
        min_length=1,
        max_length=128,
        description="New password: 8 to 128 characters, not a common password.",
    )
    reauth_token: SecretStr = Field(min_length=1, max_length=256)


class EmailAddConfirmRequest(StrictRequest):
    code: SecretStr = Field(min_length=6, max_length=6)


class CompleteSignupRequest(StrictRequest):
    pending_signup_token: SecretStr = Field(min_length=1, max_length=256)
    completion_id: uuid.UUID
    nickname: str = Field(min_length=1, max_length=64)
    installation_id: uuid.UUID


class CancelSignupRequest(StrictRequest):
    pending_signup_token: SecretStr = Field(min_length=1, max_length=256)
    completion_id: uuid.UUID
    installation_id: uuid.UUID


class ConfirmSignupRequest(StrictRequest):
    pending_signup_token: SecretStr = Field(min_length=1, max_length=256)
    completion_id: uuid.UUID
    installation_id: uuid.UUID


class RefreshRequest(StrictRequest):
    refresh_token: SecretStr = Field(min_length=1, max_length=256)
    rotation_id: uuid.UUID


class LogoutRequest(StrictRequest):
    refresh_token: SecretStr = Field(min_length=1, max_length=256)


class WebRefreshRequest(StrictRequest):
    """A browser session's rotation: the refresh token itself is the cookie."""

    rotation_id: uuid.UUID


class ReauthRequest(StrictRequest):
    provider: Literal["yandex", "vk"]
    provider_access_token: SecretStr = Field(min_length=1, max_length=8192)
    scope: Literal["deletion", "link_yandex", "link_vk", "link_email"]


class EmailReauthRequest(StrictRequest):
    password: SecretStr = Field(min_length=1, max_length=128)
    scope: Literal["deletion", "link_yandex", "link_vk"]


class LinkRequest(StrictRequest):
    provider_access_token: SecretStr = Field(min_length=1, max_length=8192)
    reauth_token: SecretStr = Field(min_length=1, max_length=256)


class NicknameRequest(StrictRequest):
    nickname: str = Field(min_length=1, max_length=64)


class DeletionRequest(StrictRequest):
    reauth_token: SecretStr = Field(min_length=1, max_length=256)


class PushDeviceRequest(StrictRequest):
    fcm_token: SecretStr = Field(min_length=20, max_length=4096)
    platform: Literal["android"] = "android"
    # Sent by app builds that handle the contentless wake-up and whose bundled
    # privacy policy describes push. A build without it is not registered.
    wakeups: bool = False


class YooKassaPaymentRequest(StrictRequest):
    plan: PaidPlan
    period: Period
    request_id: uuid.UUID


class YooKassaPaymentResponse(BaseModel):
    order_id: uuid.UUID
    request_id: uuid.UUID
    plan: PaidPlan
    period: Period
    amount_minor: int = Field(gt=0)
    currency: Literal["RUB"]
    status: PaymentStatus
    confirmation_url: str | None = None


class YooKassaNotificationObject(BaseModel):
    id: uuid.UUID


class YooKassaNotification(StrictRequest):
    type: Literal["notification"]
    event: Literal["payment.waiting_for_capture", "payment.succeeded", "payment.canceled", "refund.succeeded"]
    object: YooKassaNotificationObject


class RuStoreVerificationRequest(StrictRequest):
    product_id: str = Field(min_length=1, max_length=128)
    purchase_id: uuid.UUID
    sandbox: bool = False


class RuStoreNotificationEnvelope(StrictRequest):
    id: str = Field(min_length=1, max_length=128)
    timestamp: str = Field(min_length=1, max_length=64)
    payload: SecretStr = Field(min_length=1, max_length=131_072)


class InternalEntitlementConsumeRequest(StrictRequest):
    actor_id: uuid.UUID
    feature: Literal[
        "gamma_analysis",
        "frontier_analysis",
        "plant_identification",
        "ai_doctor",
        "care_plan",
        "live_scan",
    ]
    request_id: uuid.UUID


class InternalPlantNetBudgetRequest(StrictRequest):
    request_id: uuid.UUID


class InternalNotificationReplayRequest(StrictRequest):
    limit: int = Field(default=10, ge=1, le=100)


class InternalCommunityActorRequest(StrictRequest):
    actor_id: uuid.UUID


class InternalPushRequest(StrictRequest):
    # Who has something new, and what kind of thing. Never what it says.
    kind: Literal["forum_activity"] = KIND_FORUM_ACTIVITY
    actor_ids: list[uuid.UUID] = Field(min_length=1, max_length=MAX_ACTORS_PER_REQUEST)


class InternalCommunityRoleChange(StrictRequest):
    actor_id: uuid.UUID
    role: Literal["expert", "moderator"]
    scope: str = Field(default="*", min_length=1, max_length=32)
    by_actor_id: uuid.UUID


class InternalCommunityRewardRequest(StrictRequest):
    actor_id: uuid.UUID
    achievement_count: int = Field(ge=0, le=1000)


class InternalCommunityListRequest(StrictRequest):
    pass


class InternalPlanGrantTarget(StrictRequest):
    """A member by community actor id or by nickname: exactly one of them."""

    actor_id: uuid.UUID | None = None
    nickname: str | None = Field(default=None, min_length=1, max_length=64)


class InternalPlanGrantChange(InternalPlanGrantTarget):
    plan: Literal["plus", "pro"]
    days: int | None = Field(default=None, ge=1, le=MAX_GRANT_DAYS)
    expires_at: AwareDatetime | None = None
    note: str = Field(min_length=1, max_length=NOTE_MAX)
    by_actor_id: uuid.UUID


class InternalPlanGrantRevoke(InternalPlanGrantTarget):
    note: str = Field(min_length=1, max_length=NOTE_MAX)
    by_actor_id: uuid.UUID


class CommunityRewardResponse(BaseModel):
    achievement_count: int
    discount_percent: int
    discount_cap_percent: int
    discount_per_achievement: int


def _service(request: Request) -> AccountService:
    service = getattr(request.app.state, "account_service", None)
    if service is None:
        raise AccountAPIError("service_unavailable", status_code=503)
    return service


def _entitlements(request: Request) -> EntitlementService:
    service = getattr(request.app.state, "entitlement_service", None)
    if service is None:
        raise AccountAPIError("service_unavailable", status_code=503)
    return service


def _yookassa_checkout(request: Request) -> YooKassaCheckout:
    service = getattr(request.app.state, "yookassa_checkout", None)
    if service is None:
        raise AccountAPIError("yookassa_unavailable", status_code=503)
    return service


def _vendor_budgets(request: Request) -> VendorBudgetService:
    service = getattr(request.app.state, "vendor_budget_service", None)
    if service is None:
        raise AccountAPIError("service_unavailable", status_code=503)
    return service


def _ops_summary(request: Request) -> OpsSummaryService:
    service = getattr(request.app.state, "ops_summary_service", None)
    if service is None:
        raise AccountAPIError("service_unavailable", status_code=503)
    return service


def _community_roles(request: Request) -> CommunityRoleService:
    service = getattr(request.app.state, "community_role_service", None)
    if service is None:
        raise AccountAPIError("service_unavailable", status_code=503)
    return service


def _plan_grants(request: Request) -> PlanGrantService:
    service = getattr(request.app.state, "plan_grant_service", None)
    if service is None:
        raise AccountAPIError("service_unavailable", status_code=503)
    return service


def _grant_call(operation):
    try:
        return operation()
    except PlanGrantError as exc:
        raise AccountAPIError(exc.code, status_code=exc.status_code) from None


def _role_call(operation):
    try:
        return operation()
    except CommunityRoleError as exc:
        raise AccountAPIError(exc.code, status_code=exc.status_code) from None


def _current_account(
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
    service: Annotated[AccountService, Depends(_service)],
) -> CurrentAccount:
    if (
        credentials is None
        or credentials.scheme.lower() != "bearer"
        or len(credentials.credentials) > 8192
    ):
        raise AccountAPIError(
            "auth_required",
            status_code=401,
            headers={"WWW-Authenticate": "Bearer"},
        )
    return service.authenticate(credentials.credentials)


def _limit_ip(request: Request, service: AccountService, operation: str) -> None:
    service.limit_ip(operation, _client_address(request))


def _require_email_password_auth(request: Request) -> None:
    if not _email_password_auth_enabled(request):
        raise AccountAPIError("email_auth_unavailable", status_code=503)


def _email_password_auth_enabled(request: Request) -> bool:
    """The operator switch is on and there is a way to mail codes."""

    settings = getattr(request.app.state, "settings", None)
    service = getattr(request.app.state, "account_service", None)
    return bool(
        settings is not None
        and settings.email_password_auth_enabled
        and getattr(service, "mail_available", False)
    )


def _client_address(request: Request) -> str:
    return request.client.host if request.client is not None else "unknown"


def _require_internal_service(request: Request) -> None:
    expected = getattr(request.app.state, "internal_service_token", None)
    supplied = request.headers.get("x-internal-service-token", "")
    # ``compare_digest`` refuses non-ASCII *str* operands with TypeError.
    # Starlette decodes header bytes as latin-1, so a single high byte in this
    # header used to leave the comparison unhandled: an unauthenticated caller
    # got a bare 500 with a server traceback instead of the stable 401 this
    # route promises. The credential is ASCII by construction (both loaders
    # read it with ``encoding="ascii"``), so anything else is simply wrong.
    if (
        not isinstance(expected, str)
        or not expected.isascii()
        or not supplied
        or len(supplied) > 512
        or not supplied.isascii()
        or not secrets.compare_digest(supplied, expected)
    ):
        raise AccountAPIError("auth_required", status_code=401)


async def _exchange(
    provider: ProviderName,
    body: ExchangeRequest,
    request: Request,
    service: AccountService,
) -> dict:
    _limit_ip(request, service, f"exchange-{provider}")
    return await service.exchange(
        provider=provider,
        provider_access_token=body.provider_access_token.get_secret_value(),
        installation_id=body.installation_id,
    )


@router.post(
    "/v1/auth/yandex/exchange",
    response_model=AuthenticatedResponse | PendingSignupResponse,
    tags=["authentication"],
)
async def exchange_yandex(
    body: ExchangeRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    return await _exchange("yandex", body, request, service)


@router.post(
    "/v1/auth/vk/exchange",
    response_model=AuthenticatedResponse | PendingSignupResponse,
    tags=["authentication"],
)
async def exchange_vk(
    body: ExchangeRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    return await _exchange("vk", body, request, service)


@router.post(
    "/v1/auth/email/register",
    response_model=EmailVerificationResponse,
    tags=["authentication"],
)
def register_email(
    body: EmailCredentialRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-register")
    return service.register_with_email(
        email=body.email.get_secret_value(),
        password=body.password.get_secret_value(),
        installation_id=body.installation_id,
        client_address=_client_address(request),
    )


@router.post(
    "/v1/auth/email/verify",
    response_model=PendingSignupResponse,
    tags=["authentication"],
)
def verify_email(
    body: EmailVerifyRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-verify")
    return service.verify_email_signup(
        pending_token=body.pending_signup_token.get_secret_value(),
        code=body.code.get_secret_value(),
        installation_id=body.installation_id,
        client_address=_client_address(request),
    )


@router.post(
    "/v1/auth/email/password-reset/request",
    status_code=status.HTTP_202_ACCEPTED,
    response_model=PasswordResetRequestedResponse,
    # Builds that ask for no token get the answer they always got.
    response_model_exclude_none=True,
    tags=["authentication"],
)
def request_password_reset(
    body: PasswordResetRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-reset-request")
    return service.request_password_reset(
        email=body.email.get_secret_value(),
        client_address=_client_address(request),
        with_token=body.with_token,
    )


@router.post(
    "/v1/auth/email/password-reset/confirm",
    status_code=status.HTTP_204_NO_CONTENT,
    tags=["authentication"],
)
def confirm_password_reset(
    body: PasswordResetConfirmRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> Response:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-reset-confirm")
    service.confirm_password_reset(
        email=body.email.get_secret_value(),
        code=body.code.get_secret_value(),
        new_password=body.new_password.get_secret_value(),
        client_address=_client_address(request),
        reset_token=(
            body.reset_token.get_secret_value() if body.reset_token is not None else None
        ),
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/v1/auth/email/add",
    status_code=status.HTTP_202_ACCEPTED,
    response_model=EmailCodeSentResponse,
    tags=["authentication"],
)
def add_email(
    body: EmailAddRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-add")
    return service.request_email_link(
        current,
        email=body.email.get_secret_value(),
        password=body.password.get_secret_value(),
        reauth_token=body.reauth_token.get_secret_value(),
        client_address=_client_address(request),
    )


@router.post(
    "/v1/auth/email/add/confirm",
    response_model=LinkResponse,
    tags=["authentication"],
)
def confirm_add_email(
    body: EmailAddConfirmRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-add-confirm")
    return service.confirm_email_link(
        current,
        code=body.code.get_secret_value(),
        client_address=_client_address(request),
    )


@router.post(
    "/v1/auth/email/login",
    response_model=AuthenticatedResponse | PendingSignupResponse,
    tags=["authentication"],
)
def login_email(
    body: EmailCredentialRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-login")
    return service.login_with_email(
        email=body.email.get_secret_value(),
        password=body.password.get_secret_value(),
        installation_id=body.installation_id,
    )


@router.post(
    "/v1/auth/signup/complete",
    status_code=status.HTTP_201_CREATED,
    response_model=SignupCompletionResponse,
    tags=["authentication"],
)
def complete_signup(
    body: CompleteSignupRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _limit_ip(request, service, "signup-complete")
    return service.complete_signup(
        pending_token=body.pending_signup_token.get_secret_value(),
        completion_id=body.completion_id,
        nickname=body.nickname,
        installation_id=body.installation_id,
        email_password_auth_enabled=_email_password_auth_enabled(request),
    )


@router.post(
    "/v1/auth/signup/confirm",
    status_code=status.HTTP_204_NO_CONTENT,
    tags=["authentication"],
)
def confirm_signup(
    body: ConfirmSignupRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> Response:
    _limit_ip(request, service, "signup-confirm")
    service.confirm_signup(
        pending_token=body.pending_signup_token.get_secret_value(),
        completion_id=body.completion_id,
        installation_id=body.installation_id,
        email_password_auth_enabled=_email_password_auth_enabled(request),
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/v1/auth/signup/cancel",
    status_code=status.HTTP_204_NO_CONTENT,
    tags=["authentication"],
)
def cancel_signup(
    body: CancelSignupRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> Response:
    _limit_ip(request, service, "signup-cancel")
    service.cancel_signup(
        pending_token=body.pending_signup_token.get_secret_value(),
        completion_id=body.completion_id,
        installation_id=body.installation_id,
    )
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/v1/auth/refresh",
    response_model=AuthenticatedResponse,
    tags=["authentication"],
)
def refresh(
    body: RefreshRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _limit_ip(request, service, "refresh")
    return service.refresh(
        refresh_token=body.refresh_token.get_secret_value(),
        rotation_id=body.rotation_id,
    )


@router.post(
    "/v1/auth/logout",
    status_code=status.HTTP_204_NO_CONTENT,
    tags=["authentication"],
)
def logout(
    body: LogoutRequest,
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> Response:
    _limit_ip(request, service, "logout")
    service.logout_with_refresh(refresh_token=body.refresh_token.get_secret_value())
    return Response(status_code=status.HTTP_204_NO_CONTENT)


# ── Browser sessions (the staff panel) ────────────────────────────────
# A page cannot keep a refresh token anywhere script cannot read it, and one
# kept only in the tab is gone when the tab closes. These routes do what
# exchange / refresh / logout above do, with the refresh token in an HttpOnly,
# Secure, SameSite=Strict cookie scoped to this path: the page never sees it,
# no other route receives it, and no response body carries it. The short-lived
# access token is still returned in the body and still travels as a Bearer
# header, so every other route stays cookie-free.
WEB_REFRESH_COOKIE = "__Secure-pd-refresh"
_WEB_AUTH_PATH = "/v1/auth/web"


def _web_cookie_path(request: Request) -> str:
    """The path of these routes as the browser sees it: the issuer's own path
    (the proxy prefix, ``/id`` in production) plus ``/v1/auth/web``."""
    settings = getattr(request.app.state, "settings", None)
    prefix = urlparse(settings.issuer).path.rstrip("/") if settings is not None else ""
    return f"{prefix}{_WEB_AUTH_PATH}"


def _require_own_origin(request: Request) -> None:
    """Refuse a cookie-backed call made by another site's page.

    SameSite=Strict already keeps the cookie off cross-site requests; this is
    the second lock. A request without ``Origin`` is not a cross-site fetch.
    """
    origin = request.headers.get("origin")
    settings = getattr(request.app.state, "settings", None)
    if origin is None or settings is None:
        return
    issuer = urlparse(settings.issuer)
    allowed = {f"{issuer.scheme}://{issuer.netloc}", *settings.cors_origins}
    if origin.rstrip("/") not in allowed:
        raise AccountAPIError("origin_not_allowed", status_code=403)


def _set_web_refresh_cookie(request: Request, response: Response, refresh_token: str) -> None:
    response.set_cookie(
        WEB_REFRESH_COOKIE,
        refresh_token,
        max_age=int(REFRESH_IDLE_TTL.total_seconds()),
        path=_web_cookie_path(request),
        secure=True,
        httponly=True,
        samesite="strict",
    )


def _clear_web_refresh_cookie(request: Request) -> str:
    """A ``Set-Cookie`` value that removes the refresh cookie."""
    return (
        f"{WEB_REFRESH_COOKIE}=; Path={_web_cookie_path(request)}; Max-Age=0;"
        " HttpOnly; Secure; SameSite=Strict"
    )


def _web_session_body(request: Request, response: Response, result: dict) -> dict:
    """Move the refresh token of an authenticated result into the cookie."""
    response.headers["Cache-Control"] = "no-store"
    if result.get("status") != "authenticated":
        return result  # no account for this identity yet: nothing to remember
    _set_web_refresh_cookie(request, response, result["refresh_token"])
    return {key: value for key, value in result.items() if key != "refresh_token"}


@router.post(
    "/v1/auth/web/yandex/exchange",
    response_model=WebAuthenticatedResponse | PendingSignupResponse,
    tags=["authentication"],
)
async def web_exchange_yandex(
    body: ExchangeRequest,
    request: Request,
    response: Response,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    """Yandex sign-in for a browser: like ``/v1/auth/yandex/exchange``, but the
    refresh token is set as the session cookie instead of being returned."""
    _require_own_origin(request)
    return _web_session_body(
        request, response, await _exchange("yandex", body, request, service)
    )


@router.post(
    "/v1/auth/web/refresh",
    response_model=WebAuthenticatedResponse,
    tags=["authentication"],
)
def web_refresh(
    body: WebRefreshRequest,
    request: Request,
    response: Response,
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    """Rotate the cookie's refresh token and return a fresh access token. The
    same ``rotation_id`` replays a rotation whose response was lost."""
    _require_own_origin(request)
    _limit_ip(request, service, "refresh")
    refresh_token = request.cookies.get(WEB_REFRESH_COOKIE, "")
    if not refresh_token or len(refresh_token) > 256:
        raise AccountAPIError("refresh_expired", status_code=401)
    try:
        result = service.refresh(refresh_token=refresh_token, rotation_id=body.rotation_id)
    except AccountAPIError as error:
        if error.status_code == 401:
            # The session is over: drop the dead cookie with the refusal.
            error.headers["Set-Cookie"] = _clear_web_refresh_cookie(request)
        raise
    return _web_session_body(request, response, result)


@router.post(
    "/v1/auth/web/logout",
    status_code=status.HTTP_204_NO_CONTENT,
    tags=["authentication"],
)
def web_logout(
    request: Request,
    service: Annotated[AccountService, Depends(_service)],
) -> Response:
    """End the cookie's session and remove the cookie. Idempotent."""
    _require_own_origin(request)
    _limit_ip(request, service, "logout")
    refresh_token = request.cookies.get(WEB_REFRESH_COOKIE, "")
    if refresh_token and len(refresh_token) <= 256:
        service.logout_with_refresh(refresh_token=refresh_token)
    return Response(
        status_code=status.HTTP_204_NO_CONTENT,
        headers={"Set-Cookie": _clear_web_refresh_cookie(request)},
    )


@router.get(
    "/v1/auth/sessions",
    response_model=SessionListResponse,
    tags=["authentication"],
)
def list_sessions(
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    return service.list_sessions(current)


@router.delete(
    "/v1/auth/sessions/{session_id}",
    status_code=status.HTTP_204_NO_CONTENT,
    tags=["authentication"],
)
def revoke_session(
    session_id: uuid.UUID,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> Response:
    service.revoke_owned_session(current, session_id=session_id)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post(
    "/v1/auth/reauth",
    response_model=ReauthResponse,
    tags=["authentication"],
)
async def reauth(
    body: ReauthRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    if body.scope == "link_email":
        _require_email_password_auth(request)
    _limit_ip(request, service, "reauth")
    return await service.create_reauth_challenge(
        current,
        provider=body.provider,
        provider_access_token=body.provider_access_token.get_secret_value(),
        scope=body.scope,
    )


@router.post(
    "/v1/auth/email/reauth",
    response_model=ReauthResponse,
    tags=["authentication"],
)
def reauth_email(
    body: EmailReauthRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _require_email_password_auth(request)
    _limit_ip(request, service, "email-reauth")
    return service.create_email_reauth_challenge(
        current,
        password=body.password.get_secret_value(),
        scope=body.scope,
    )


async def _link(
    provider: ProviderName,
    body: LinkRequest,
    request: Request,
    current: CurrentAccount,
    service: AccountService,
) -> dict:
    _limit_ip(request, service, f"link-{provider}")
    return await service.link_identity(
        current,
        target_provider=provider,
        provider_access_token=body.provider_access_token.get_secret_value(),
        reauth_token=body.reauth_token.get_secret_value(),
    )


@router.post(
    "/v1/auth/yandex/link",
    response_model=LinkResponse,
    tags=["authentication"],
)
async def link_yandex(
    body: LinkRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    return await _link("yandex", body, request, current, service)


@router.post(
    "/v1/auth/vk/link",
    response_model=LinkResponse,
    tags=["authentication"],
)
async def link_vk(
    body: LinkRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    return await _link("vk", body, request, current, service)


@router.get("/v1/me", response_model=MeResponse, tags=["profile"])
def me(
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    return service.get_me(current)


@router.get(
    "/v1/me/community-reward",
    response_model=CommunityRewardResponse,
    tags=["profile"],
)
def community_reward(
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[CommunityRoleService, Depends(_community_roles)],
) -> dict:
    """The PRO discount earned with community achievements (2 % each, up to 40 %)."""
    return service.reward_for_account(current.account_id)


@router.get(
    "/v1/entitlements",
    response_model=EntitlementsResponse,
    tags=["billing"],
)
def entitlements(
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[EntitlementService, Depends(_entitlements)],
) -> dict:
    return service.get_entitlements(current)


@router.post(
    "/v1/billing/rustore/verify",
    response_model=EntitlementsResponse,
    tags=["billing"],
)
def verify_rustore_purchase(
    body: RuStoreVerificationRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    account_service: Annotated[AccountService, Depends(_service)],
    service: Annotated[EntitlementService, Depends(_entitlements)],
) -> dict:
    _limit_ip(request, account_service, "billing-verify")
    return service.verify_purchase(
        current,
        product_id=body.product_id,
        purchase_id=body.purchase_id,
        sandbox=body.sandbox,
    )


@router.post("/v1/billing/yookassa/payments", response_model=YooKassaPaymentResponse, tags=["billing"])
def start_yookassa_payment(
    body: YooKassaPaymentRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    account_service: Annotated[AccountService, Depends(_service)],
    checkout: Annotated[YooKassaCheckout, Depends(_yookassa_checkout)],
) -> dict:
    _limit_ip(request, account_service, "yookassa-create")
    return checkout.start(current.account_id, plan=body.plan, period=body.period, request_id=body.request_id)


@router.get(
    "/v1/billing/yookassa/payments/current", response_model=YooKassaPaymentResponse | None, tags=["billing"]
)
def current_yookassa_payment(
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    account_service: Annotated[AccountService, Depends(_service)],
    checkout: Annotated[YooKassaCheckout, Depends(_yookassa_checkout)],
) -> dict | None:
    _limit_ip(request, account_service, "yookassa-status")
    return checkout.current(current.account_id)


@router.get(
    "/v1/billing/yookassa/payments/{order_id}", response_model=YooKassaPaymentResponse, tags=["billing"]
)
def yookassa_payment_status(
    order_id: uuid.UUID,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    account_service: Annotated[AccountService, Depends(_service)],
    checkout: Annotated[YooKassaCheckout, Depends(_yookassa_checkout)],
) -> dict:
    _limit_ip(request, account_service, "yookassa-status")
    return checkout.status(current.account_id, order_id)


@router.post("/v1/billing/yookassa/notifications", tags=["billing"])
def yookassa_notification(
    body: YooKassaNotification,
    request: Request,
    account_service: Annotated[AccountService, Depends(_service)],
    checkout: Annotated[YooKassaCheckout, Depends(_yookassa_checkout)],
) -> Response:
    _limit_ip(request, account_service, "yookassa-notification")
    checkout.notify(body.event, body.object.id)
    return Response(status_code=200)


@router.post(
    "/v1/billing/rustore/notifications",
    status_code=status.HTTP_200_OK,
    tags=["billing"],
)
def rustore_notification(
    body: RuStoreNotificationEnvelope,
    request: Request,
    account_service: Annotated[AccountService, Depends(_service)],
    service: Annotated[EntitlementService, Depends(_entitlements)],
) -> Response:
    # Reject callback floods before AES-GCM work or a canonical Public API
    # fetch.  RuStore retries non-2xx responses, so a brief limit is recoverable.
    _limit_ip(request, account_service, "billing-notification")
    service.accept_notification(
        {
            "id": body.id,
            "timestamp": body.timestamp,
            "payload": body.payload.get_secret_value(),
        }
    )
    # RuStore retries unless it receives a literal 200 within three seconds.
    # The authenticated event is committed to the durable inbox above; the
    # canonical Public API fetch is deliberately outside this request path.
    return Response(status_code=status.HTTP_200_OK)


@router.patch(
    "/v1/me/nickname",
    response_model=NicknameResponse,
    tags=["profile"],
)
def change_nickname(
    body: NicknameRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _limit_ip(request, service, "nickname")
    return service.change_nickname(current, nickname=body.nickname)


@router.delete(
    "/v1/me",
    status_code=status.HTTP_202_ACCEPTED,
    response_model=DeletionResponse,
    tags=["profile"],
)
def delete_me(
    body: DeletionRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _limit_ip(request, service, "deletion")
    return service.request_deletion(
        current, reauth_token=body.reauth_token.get_secret_value()
    )


@router.put(
    "/v1/push/device",
    response_model=PushRegistrationResponse,
    tags=["push"],
)
def register_push(
    body: PushDeviceRequest,
    request: Request,
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> dict:
    _limit_ip(request, service, "push-register")
    if not body.wakeups:
        # An older build would ignore the wake-up and its own privacy policy
        # says nothing about a stored push token: it gets the same answer it
        # got before push existed and keeps checking for answers itself.
        raise AccountAPIError("push_unavailable", status_code=503)
    return service.register_push(
        current,
        fcm_token=body.fcm_token.get_secret_value(),
        platform=body.platform,
    )


@router.delete(
    "/v1/push/device",
    status_code=status.HTTP_204_NO_CONTENT,
    tags=["push"],
)
def disable_push(
    current: Annotated[CurrentAccount, Depends(_current_account)],
    service: Annotated[AccountService, Depends(_service)],
) -> Response:
    service.disable_current_push(current)
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.get(
    "/.well-known/jwks.json",
    response_model=JwksResponse,
    tags=["authentication"],
)
def jwks(service: Annotated[AccountService, Depends(_service)]) -> dict:
    return service.token_service.jwks()


@router.post("/v1/internal/auth/verify", include_in_schema=False)
def verify_internal_access(request: Request) -> dict:
    """Confirm live session/account state after the app API verifies the JWT.

    This route is intentionally absent from the public OpenAPI document and
    requires a separate file-backed service credential before it performs any
    account lookup.
    """
    _require_internal_service(request)
    authorization = request.headers.get("authorization", "")
    scheme, separator, token = authorization.partition(" ")
    if separator != " " or scheme.lower() != "bearer" or not token or len(token) > 8192:
        raise AccountAPIError("auth_required", status_code=401)
    current = _service(request).authenticate(token)
    entitlements = getattr(request.app.state, "entitlement_service", None)
    return {
        "session_id": str(current.session_id),
        "actor_id": str(current.community_actor_id),
        "nickname": current.nickname,
        "authorization_version": current.authorization_version,
        # Lets the app API rank Plus and Pro questions higher in Community.
        "plan": entitlements.plan_for(current.account_id) if entitlements else "free",
    }


@router.post(
    "/v1/internal/entitlements/consume",
    response_model=InternalEntitlementDecision,
    include_in_schema=False,
)
def consume_internal_entitlement(
    body: InternalEntitlementConsumeRequest,
    request: Request,
    service: Annotated[EntitlementService, Depends(_entitlements)],
) -> dict:
    _require_internal_service(request)
    return service.consume(
        actor_id=body.actor_id,
        feature=body.feature,
        request_id=body.request_id,
    )


@router.post(
    "/v1/internal/entitlements/release",
    response_model=InternalEntitlementDecision,
    include_in_schema=False,
)
def release_internal_entitlement(
    body: InternalEntitlementConsumeRequest,
    request: Request,
    service: Annotated[EntitlementService, Depends(_entitlements)],
) -> dict:
    _require_internal_service(request)
    return service.release(
        actor_id=body.actor_id,
        feature=body.feature,
        request_id=body.request_id,
    )


@router.post(
    "/v1/internal/billing/rustore/notifications/replay-dead-letters",
    response_model=InternalNotificationReplayResponse,
    include_in_schema=False,
)
def replay_internal_rustore_dead_letters(
    body: InternalNotificationReplayRequest,
    request: Request,
    service: Annotated[EntitlementService, Depends(_entitlements)],
) -> dict:
    _require_internal_service(request)
    replayed = service.replay_dead_letters(limit=body.limit)
    # Only aggregate queue gauges leave the service. Notification IDs,
    # purchase IDs, fingerprints, payload fields, and error details do not.
    return {"replayed": replayed, **service.notification_metrics()}


@router.post(
    "/v1/internal/vendor-budgets/plantnet/reserve",
    response_model=InternalPlantNetBudgetDecision,
    include_in_schema=False,
)
def reserve_internal_plantnet_budget(
    body: InternalPlantNetBudgetRequest,
    request: Request,
    service: Annotated[VendorBudgetService, Depends(_vendor_budgets)],
) -> dict:
    _require_internal_service(request)
    try:
        return service.reserve_plantnet_attempt(request_id=body.request_id)
    except VendorBudgetUnavailable:
        raise AccountAPIError("vendor_budget_unavailable", status_code=503) from None


def _deliver_queued_pushes(service: PushDeliveryService) -> None:
    try:
        service.process()
    except Exception as exc:  # noqa: BLE001 - the job is queued; the worker retries it
        logger.warning("Push delivery after a request failed: %s", type(exc).__name__)


@router.post(
    "/v1/internal/push/notify",
    include_in_schema=False,
    status_code=status.HTTP_202_ACCEPTED,
)
def request_internal_push(
    body: InternalPushRequest,
    request: Request,
    background: BackgroundTasks,
) -> dict:
    """Queue a wake-up for the named community actors' devices.

    The app API calls this when an actor has new community activity. The
    answer says only how many accounts got a queued job; sending happens after
    the response, and the maintenance loop retries what fails.
    """
    _require_internal_service(request)
    service = getattr(request.app.state, "push_delivery_service", None)
    if service is None:
        raise AccountAPIError("push_unavailable", status_code=503)
    queued = service.request(community_actor_ids=body.actor_ids, kind=body.kind)
    if queued:
        background.add_task(_deliver_queued_pushes, service)
    return {"status": "accepted", "queued": queued}


@router.get("/v1/internal/ops/summary", include_in_schema=False)
def internal_ops_summary(request: Request) -> dict:
    """Aggregate counts and configured limits for the staff admin panel.

    Read-only: it reserves, consumes and writes nothing. Only counts, plan and
    state names, feature names, days and limits leave the service (active
    accounts, signups and deletions are counts too); no account, actor,
    session, purchase, order or request identifier.
    """
    _require_internal_service(request)
    service = _ops_summary(request)
    try:
        return service.summary()
    except OpsSummaryUnavailable:
        raise AccountAPIError("service_unavailable", status_code=503) from None


@router.post("/v1/internal/community/roles/lookup", include_in_schema=False)
def lookup_internal_community_roles(
    body: InternalCommunityActorRequest,
    request: Request,
    service: Annotated[CommunityRoleService, Depends(_community_roles)],
) -> dict:
    _require_internal_service(request)
    return {"roles": service.roles_for_actor(body.actor_id)}


@router.post("/v1/internal/community/roles/list", include_in_schema=False)
def list_internal_community_roles(
    body: InternalCommunityListRequest,
    request: Request,
    service: Annotated[CommunityRoleService, Depends(_community_roles)],
) -> dict:
    _require_internal_service(request)
    return {"items": service.holders()}


@router.post("/v1/internal/community/roles/grant", include_in_schema=False)
def grant_internal_community_role(
    body: InternalCommunityRoleChange,
    request: Request,
    service: Annotated[CommunityRoleService, Depends(_community_roles)],
) -> dict:
    _require_internal_service(request)
    return _role_call(
        lambda: service.grant(
            actor_id=body.actor_id,
            role=body.role,
            scope=body.scope,
            granted_by_actor_id=body.by_actor_id,
        )
    )


@router.post("/v1/internal/community/roles/revoke", include_in_schema=False)
def revoke_internal_community_role(
    body: InternalCommunityRoleChange,
    request: Request,
    service: Annotated[CommunityRoleService, Depends(_community_roles)],
) -> dict:
    _require_internal_service(request)
    revoked = _role_call(
        lambda: service.revoke(
            actor_id=body.actor_id,
            role=body.role,
            scope=body.scope,
            revoked_by_actor_id=body.by_actor_id,
        )
    )
    return {"revoked": bool(revoked)}


@router.post("/v1/internal/community/rewards", include_in_schema=False)
def set_internal_community_reward(
    body: InternalCommunityRewardRequest,
    request: Request,
    service: Annotated[CommunityRoleService, Depends(_community_roles)],
) -> dict:
    _require_internal_service(request)
    return _role_call(
        lambda: service.set_reward(
            actor_id=body.actor_id, achievement_count=body.achievement_count
        )
    )


# ── staff plan grants (admin panel) ─────────────────────────────────────
# Plus or Pro given by an admin for a set time, apart from RuStore purchases.
# The app API forwards the admin's actor id; the service checks the role.


@router.post("/v1/internal/plan-grants/lookup", include_in_schema=False)
def lookup_internal_plan_grant(
    body: InternalPlanGrantTarget,
    request: Request,
    service: Annotated[PlanGrantService, Depends(_plan_grants)],
) -> dict:
    _require_internal_service(request)
    return _grant_call(lambda: service.lookup(actor_id=body.actor_id, nickname=body.nickname))


@router.post("/v1/internal/plan-grants/list", include_in_schema=False)
def list_internal_plan_grants(
    body: InternalCommunityListRequest,
    request: Request,
    service: Annotated[PlanGrantService, Depends(_plan_grants)],
) -> dict:
    _require_internal_service(request)
    return {"items": service.active_grants()}


@router.post("/v1/internal/plan-grants/grant", include_in_schema=False)
def grant_internal_plan(
    body: InternalPlanGrantChange,
    request: Request,
    service: Annotated[PlanGrantService, Depends(_plan_grants)],
) -> dict:
    _require_internal_service(request)
    return _grant_call(
        lambda: service.grant(
            actor_id=body.actor_id,
            nickname=body.nickname,
            plan=body.plan,
            days=body.days,
            expires_at=body.expires_at,
            note=body.note,
            granted_by_actor_id=body.by_actor_id,
        )
    )


@router.post("/v1/internal/plan-grants/revoke", include_in_schema=False)
def revoke_internal_plan(
    body: InternalPlanGrantRevoke,
    request: Request,
    service: Annotated[PlanGrantService, Depends(_plan_grants)],
) -> dict:
    _require_internal_service(request)
    return _grant_call(
        lambda: service.revoke(
            actor_id=body.actor_id,
            nickname=body.nickname,
            note=body.note,
            revoked_by_actor_id=body.by_actor_id,
        )
    )
