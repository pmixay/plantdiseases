"""Single place that wires an AccountService from validated settings.

Used by the API entry point and by operator tools so both construct the
service identically.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping

from app.community_deletion import (
    build_community_deletion_dispatcher,
    build_community_nickname_dispatcher,
)
from app.config import Settings
from app.db.repository import AccountRepository
from app.mail import MailMessage
from app.providers.base import ProviderAdapter, ProviderName
from app.push_sender import PushSender
from app.rate_limit import InMemoryRateLimiter
from app.security.push_crypto import PushTokenProtector
from app.security.tokens import TokenService
from app.services.accounts import AccountService
from app.services.email_codes import EmailAbuseLimits, EmailSendLimits


def build_account_service(
    config: Settings,
    *,
    database_handle,
    providers: Mapping[ProviderName, ProviderAdapter],
    internal_service_token: str | None,
    mail_sender: Callable[[MailMessage], None] | None = None,
    push_sender: PushSender | None = None,
) -> AccountService:
    repository = AccountRepository(database_handle.session_factory)
    push_protector = PushTokenProtector.from_settings(config)
    return AccountService(
        mail_sender=mail_sender,
        notification_sink=push_sender,
        repository=repository,
        providers=providers,
        token_service=TokenService.from_settings(config),
        push_protector=push_protector,
        limiter=InMemoryRateLimiter(
            requests=config.rate_limit_requests,
            window_seconds=config.rate_limit_window_seconds,
        ),
        blocked_nicknames=config.blocked_nicknames,
        deletion_dispatcher=build_community_deletion_dispatcher(
            config, service_token=internal_service_token
        ),
        nickname_dispatcher=build_community_nickname_dispatcher(
            config, service_token=internal_service_token
        ),
        email_limits=EmailAbuseLimits(
            repository=repository,
            protector=push_protector,
            limits=EmailSendLimits.from_settings(config),
        ),
    )
