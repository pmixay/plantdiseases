"""FastAPI entry point for the independent PlantDiseases account service."""

from __future__ import annotations

import asyncio
import logging
import uuid
from collections.abc import Mapping
from contextlib import asynccontextmanager
from datetime import timedelta

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError, ResponseValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse

from app.api.errors import AccountAPIError
from app.api.routes import router as account_router
from app.billing.notifications import build_notification_decoder
from app.billing.rustore import build_rustore_client
from app.billing.yookassa import YooKassaProvider
from app.config import Settings
from app.db.database import Database, DatabaseHandle
from app.db.repository import AccountRepository
from app.mail import MailQueue, build_mailer
from app.providers.base import ProviderAdapter, ProviderName
from app.providers.registry import build_provider_registry
from app.push_sender import build_push_sender, push_delivery_state
from app.security.internal import load_internal_service_token
from app.service_factory import build_account_service
from app.services.accounts import AccountService
from app.services.community_roles import CommunityRoleService
from app.services.entitlements import EntitlementService, QuotaPolicy
from app.services.ops_summary import OpsSummaryService
from app.services.plan_grants import PlanGrantService
from app.services.push_delivery import PushDeliveryService
from app.services.vendor_budgets import PlantNetBudgetPolicy, VendorBudgetService
from app.services.yookassa_checkout import YooKassaCheckout

logger = logging.getLogger("plantdiseases.account")
_MAINTENANCE_INTERVAL_SECONDS = 60
_PRIVATE_PRUNE_EVERY_TICKS = 60


def create_app(
    settings: Settings | None = None,
    providers: Mapping[ProviderName, ProviderAdapter] | None = None,
    database: DatabaseHandle | None = None,
    account_service: AccountService | None = None,
    entitlement_service: EntitlementService | None = None,
    vendor_budget_service: VendorBudgetService | None = None,
    community_role_service: CommunityRoleService | None = None,
    ops_summary_service: OpsSummaryService | None = None,
    plan_grant_service: PlanGrantService | None = None,
    yookassa_sandbox_provider: YooKassaProvider | None = None,
    push_delivery_service: PushDeliveryService | None = None,
) -> FastAPI:
    config = settings or Settings.from_env()
    internal_service_token = load_internal_service_token(config)
    provider_registry = dict(providers) if providers is not None else build_provider_registry(config)
    if not provider_registry or not set(provider_registry).issubset({"yandex", "vk"}):
        raise ValueError("At least one supported provider adapter is required")
    database_handle = database or Database(config.database_url)
    mail_queue: MailQueue | None = None
    domain_service = account_service
    domain_entitlement_service = entitlement_service
    domain_vendor_budget_service = vendor_budget_service
    domain_yookassa_checkout = None
    if (
        config.environment == "test"
        and config.yookassa_sandbox_enabled
        and not config.rustore_checkout_enabled
        and yookassa_sandbox_provider is not None
        and hasattr(database_handle, "session_factory")
    ):
        domain_yookassa_checkout = YooKassaCheckout(
            AccountRepository(database_handle.session_factory), yookassa_sandbox_provider
        )
    if domain_service is None and hasattr(database_handle, "session_factory"):
        if config.email_password_auth_enabled:
            # None when mail is not usable: the email routes then answer 503.
            mailer = build_mailer(config)
            mail_queue = MailQueue(mailer) if mailer is not None else None
        domain_service = build_account_service(
            config,
            database_handle=database_handle,
            providers=provider_registry,
            internal_service_token=internal_service_token,
            mail_sender=mail_queue.send if mail_queue is not None else None,
            push_sender=build_push_sender(config),
        )
    # Sends the queued push wake-ups. It exists only when a sender does, so an
    # unconfigured service queues nothing and reports push as off.
    domain_push_delivery = push_delivery_service
    push_sender = getattr(domain_service, "notification_sink", None)
    if (
        domain_push_delivery is None
        and domain_service is not None
        and push_sender is not None
        and hasattr(database_handle, "session_factory")
    ):
        domain_push_delivery = PushDeliveryService(
            repository=AccountRepository(database_handle.session_factory),
            protector=domain_service.push_protector,
            sender=push_sender,
            clock=domain_service.clock,
        )
    if domain_entitlement_service is None and hasattr(
        database_handle, "session_factory"
    ):
        domain_entitlement_service = EntitlementService(
            repository=AccountRepository(database_handle.session_factory),
            rustore_client=build_rustore_client(config),
            notification_decoder=build_notification_decoder(config),
            allowed_products=config.rustore_products + config.rustore_plus_products,
            plus_products=config.rustore_plus_products,
            allow_sandbox=config.rustore_allow_sandbox,
            allow_yookassa_sandbox=domain_yookassa_checkout is not None,
            checkout_enabled=config.rustore_checkout_enabled,
            quota_policy=QuotaPolicy.from_settings(config),
            notification_max_attempts=config.rustore_notification_max_attempts,
            notification_max_age=timedelta(
                hours=config.rustore_notification_max_age_hours
            ),
        )
    if domain_vendor_budget_service is None and hasattr(
        database_handle, "session_factory"
    ):
        domain_vendor_budget_service = VendorBudgetService.from_settings(
            repository=AccountRepository(database_handle.session_factory),
            settings=config,
        )

    domain_community_role_service = community_role_service
    if domain_community_role_service is None and hasattr(
        database_handle, "session_factory"
    ):
        domain_community_role_service = CommunityRoleService(
            repository=AccountRepository(database_handle.session_factory),
        )

    # Plans an admin grants by hand; quotas read them through the entitlements.
    domain_plan_grant_service = plan_grant_service
    if domain_plan_grant_service is None and hasattr(
        database_handle, "session_factory"
    ):
        domain_plan_grant_service = PlanGrantService(
            repository=AccountRepository(database_handle.session_factory),
            entitlements=domain_entitlement_service,
        )

    # Read-only aggregates for the staff panel, behind the service token.
    domain_ops_summary_service = ops_summary_service
    if domain_ops_summary_service is None and hasattr(
        database_handle, "session_factory"
    ):
        domain_ops_summary_service = OpsSummaryService(
            repository=AccountRepository(database_handle.session_factory),
            quota_policy=(
                domain_entitlement_service.quota_policy
                if domain_entitlement_service is not None
                else QuotaPolicy.from_settings(config)
            ),
            plantnet_policy=(
                domain_vendor_budget_service.policy
                if domain_vendor_budget_service is not None
                else PlantNetBudgetPolicy.from_settings(config)
            ),
            billing_enabled=bool(
                domain_entitlement_service is not None
                and domain_entitlement_service.billing_available
            ),
            push_state=push_delivery_state(config, domain_push_delivery),
        )

    @asynccontextmanager
    async def lifespan(_application: FastAPI):
        maintenance_task: asyncio.Task | None = None
        maintenance_stop = asyncio.Event()
        if domain_service is not None:
            async def maintenance_loop() -> None:
                tick = 0
                while not maintenance_stop.is_set():
                    try:
                        await asyncio.wait_for(
                            maintenance_stop.wait(),
                            timeout=_MAINTENANCE_INTERVAL_SECONDS,
                        )
                    except TimeoutError:
                        operations = [
                            domain_service.process_nickname_jobs,
                            domain_service.process_deletion_jobs,
                        ]
                        if domain_push_delivery is not None:
                            # Retries and anything a request-time send missed.
                            operations.append(domain_push_delivery.process)
                        if domain_entitlement_service is not None:
                            operations.extend(
                                (
                                    domain_entitlement_service.process_notification_jobs,
                                    domain_entitlement_service.reconcile_due_subscriptions,
                                )
                            )
                        if tick % _PRIVATE_PRUNE_EVERY_TICKS == 0:
                            operations.append(domain_service.prune_expired_private_state)
                            if domain_entitlement_service is not None:
                                operations.append(
                                    domain_entitlement_service.prune_expired_usage
                                )
                            if domain_vendor_budget_service is not None:
                                operations.append(
                                    domain_vendor_budget_service.prune_expired_state
                                )
                        for operation in operations:
                            try:
                                await asyncio.to_thread(
                                    operation
                                )
                            except Exception:  # noqa: BLE001 - isolate independent jobs
                                logger.warning("Account private-state maintenance failed")
                        tick += 1

            maintenance_task = asyncio.create_task(maintenance_loop())
        try:
            yield
        finally:
            if maintenance_task is not None:
                maintenance_stop.set()
                await maintenance_task
            if mail_queue is not None:
                await asyncio.to_thread(mail_queue.close)
            database_handle.close()

    application = FastAPI(
        title="PlantDiseases Account API",
        version="0.1.0-beta",
        root_path=config.root_path,
        docs_url=None if config.is_production else "/docs",
        redoc_url=None,
        lifespan=lifespan,
    )
    application.state.settings = config
    application.state.providers = provider_registry
    application.state.database = database_handle
    application.state.account_service = domain_service
    application.state.entitlement_service = domain_entitlement_service
    application.state.yookassa_checkout = domain_yookassa_checkout
    application.state.vendor_budget_service = domain_vendor_budget_service
    application.state.community_role_service = domain_community_role_service
    application.state.ops_summary_service = domain_ops_summary_service
    application.state.plan_grant_service = domain_plan_grant_service
    application.state.push_delivery_service = domain_push_delivery
    application.state.internal_service_token = internal_service_token

    if config.cors_origins:
        application.add_middleware(
            CORSMiddleware,
            allow_origins=list(config.cors_origins),
            allow_credentials=False,
            allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
            allow_headers=["Authorization", "Content-Type", "X-Request-ID"],
        )

    @application.middleware("http")
    async def request_safety_headers(request: Request, call_next):
        # Never accept a stable/caller-chosen trace identifier as identity.
        # Every hop gets a fresh short-lived correlation value.
        request_id = uuid.uuid4().hex
        request.state.request_id = request_id
        try:
            response = await call_next(request)
        except Exception as exc:  # noqa: BLE001 - see below
            # Expected failures are already converted by the handlers below,
            # so reaching here means a genuine defect. Starlette would answer
            # it with a bare plain-text 500 that also skips every header set
            # here, breaking the stable envelope the app client parses. Log
            # the exception *type* only: its message and repr can carry the
            # provider, refresh, pending-signup, or FCM values this service
            # deliberately never records.
            logger.error("Unhandled account API error: %s", type(exc).__name__)
            response = JSONResponse(
                status_code=500,
                content={"error": {"code": "service_unavailable"}},
            )
        response.headers["X-Request-ID"] = request_id
        if request.url.path.endswith("/.well-known/jwks.json"):
            response.headers["Cache-Control"] = "public, max-age=300, must-revalidate"
        else:
            response.headers["Cache-Control"] = "no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["Referrer-Policy"] = "no-referrer"
        return response

    @application.exception_handler(AccountAPIError)
    async def account_api_error(_request: Request, exc: AccountAPIError):
        return JSONResponse(
            status_code=exc.status_code,
            content={"error": {"code": exc.code}},
            headers=exc.headers,
        )

    @application.exception_handler(RequestValidationError)
    async def validation_error(_request: Request, _exc: RequestValidationError):
        # FastAPI's default validation body reflects the rejected input. Keep
        # provider, refresh, reauth, pending, and FCM values out of responses.
        return JSONResponse(
            status_code=422,
            content={"error": {"code": "invalid_request"}},
        )

    @application.exception_handler(ResponseValidationError)
    async def response_validation_error(_request: Request, _exc: ResponseValidationError):
        # The exception's repr can contain the full response, including newly
        # issued tokens. Handle it without reflecting or logging that payload.
        return JSONResponse(
            status_code=500,
            content={"error": {"code": "service_unavailable"}},
        )

    @application.get("/health", include_in_schema=False)
    async def health() -> dict[str, str]:
        return {
            "status": "ok",
            "service": "account-api",
            "environment": config.environment,
            "provider_mode": config.auth_provider_mode,
        }

    @application.get("/ready", include_in_schema=False)
    def ready():
        try:
            database_handle.ping()
        except Exception:  # noqa: BLE001 - readiness must redact driver/URL details
            return JSONResponse(status_code=503, content={"status": "unavailable"})
        return {
            "status": "ready",
            "providers": sorted(provider_registry),
            "database": "ok",
            # Configuration only, like mail below: "unavailable" means a key
            # file is named but was rejected at startup. Whether messages are
            # getting through is in the staff summary (queued, retrying).
            "push_delivery": push_delivery_state(
                config, domain_push_delivery
            ),
            # Configuration only: no SMTP connection is made here. "unavailable"
            # means email sign-in is switched on but the mail settings were
            # rejected at startup (``build_mailer`` returned nothing).
            "mail_delivery": _mail_delivery_state(config, domain_service),
        }

    application.include_router(account_router)

    return application


def _mail_delivery_state(config: Settings, service: AccountService | None) -> str:
    if not config.email_password_auth_enabled:
        return "disabled"
    if service is not None and getattr(service, "mail_available", False):
        return "configured"
    return "unavailable"


def __getattr__(name: str):
    """Build the ASGI ``app`` on first access (``uvicorn app.main:app``).

    Importing this module must not require the service environment, so the test
    suite can share a process with the app server's tests.
    """
    if name == "app":
        global app  # noqa: PLW0603
        app = create_app()
        return app
    raise AttributeError(name)
