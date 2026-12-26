"""Firebase Cloud Messaging sender (HTTP v1) for the account service.

The account service is the only place that holds device tokens, so it is the
only place that talks to FCM. A message is a wake-up signal, never content: its
``data`` is built by the delivery worker and carries no post, answer or
nickname.

Configured by ``FCM_SERVICE_ACCOUNT_FILE``, the service-account key Firebase
issues for the project (owner-only file, never in the repository). The key
signs a short-lived OAuth grant; the access token is cached until shortly
before it expires. There is no SDK: the whole exchange is two HTTPS requests.

Every outcome is one of a fixed vocabulary (:class:`PushOutcome` plus an
``error_code`` from this module). Provider response text never leaves here, so
nothing a caller logs or stores can contain a token.
"""

from __future__ import annotations

import enum
import json
import logging
import re
import stat
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol

import jwt
from cryptography.hazmat.primitives.asymmetric.rsa import RSAPrivateKey
from cryptography.hazmat.primitives.serialization import load_pem_private_key

from app.config import Settings

logger = logging.getLogger("plantdiseases.account.push")

FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
TOKEN_URL = "https://oauth2.googleapis.com/token"  # noqa: S105 - endpoint, not a secret
SEND_URL = "https://fcm.googleapis.com/v1/projects/{project_id}/messages:send"
_GRANT_TYPE = "urn:ietf:params:oauth:grant-type:jwt-bearer"
_GRANT_LIFETIME_SECONDS = 3600
# Refresh this long before the access token expires, so a send never starts
# with a token that dies in flight.
_TOKEN_REFRESH_MARGIN_SECONDS = 300
_MAX_KEY_FILE_BYTES = 16 * 1024
_MAX_RESPONSE_BYTES = 16 * 1024
_MAX_RETRY_AFTER_SECONDS = 3600
_PROJECT_ID = re.compile(r"[a-z][a-z0-9-]{4,28}[a-z0-9]\Z")
_CLIENT_EMAIL = re.compile(r"[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,190}\Z")
_DATA_KEY = re.compile(r"[a-z][a-z0-9_]{0,31}\Z")
# Keys FCM reserves in a data payload.
_RESERVED_DATA_KEYS = frozenset({"from", "message_type", "collapse_key"})


class PushOutcome(enum.StrEnum):
    SENT = "sent"
    # The token is dead: stop using it.
    UNREGISTERED = "unregistered"
    # FCM refused this message for good; a retry would be refused again.
    REJECTED = "rejected"
    # Nothing was delivered and a later attempt may work.
    RETRY = "retry"


@dataclass(frozen=True, slots=True)
class PushResult:
    outcome: PushOutcome
    error_code: str | None = None
    retry_after_seconds: int | None = None


class PushSender(Protocol):
    def send(
        self,
        token: str,
        data: Mapping[str, str],
        *,
        collapse_key: str,
        ttl_seconds: int,
    ) -> PushResult: ...


class PushCredentialError(ValueError):
    """The service-account key file is missing, unsafe or not a usable key."""


@dataclass(frozen=True, slots=True)
class ServiceAccountKey:
    project_id: str
    client_email: str
    private_key: RSAPrivateKey
    private_key_id: str | None


def load_service_account_key(path: Path, *, require_private_file: bool) -> ServiceAccountKey:
    """Read and validate the key Firebase issued. Never echoes file content."""
    if not path.is_absolute():
        raise PushCredentialError("the key path must be absolute")
    try:
        info = path.stat()
    except OSError as exc:
        raise PushCredentialError("the key file cannot be read") from exc
    if not stat.S_ISREG(info.st_mode) or info.st_size > _MAX_KEY_FILE_BYTES:
        raise PushCredentialError("the key path is not a small regular file")
    if require_private_file and stat.S_IMODE(info.st_mode) & 0o077:
        raise PushCredentialError("the key file must not be group/world accessible")
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise PushCredentialError("the key file is not valid JSON") from exc
    if not isinstance(document, dict) or document.get("type") != "service_account":
        raise PushCredentialError("the key file is not a service-account key")
    project_id = document.get("project_id")
    client_email = document.get("client_email")
    private_key_pem = document.get("private_key")
    private_key_id = document.get("private_key_id")
    if not isinstance(project_id, str) or _PROJECT_ID.fullmatch(project_id) is None:
        raise PushCredentialError("the key file has no valid project_id")
    if not isinstance(client_email, str) or _CLIENT_EMAIL.fullmatch(client_email) is None:
        raise PushCredentialError("the key file has no valid client_email")
    # The grant is always sent to Google's token endpoint. A key file naming
    # another one is refused rather than followed.
    if document.get("token_uri", TOKEN_URL) != TOKEN_URL:
        raise PushCredentialError("the key file names an unexpected token endpoint")
    if not isinstance(private_key_pem, str):
        raise PushCredentialError("the key file has no private key")
    try:
        private_key = load_pem_private_key(private_key_pem.encode("ascii"), password=None)
    except (ValueError, TypeError, UnicodeEncodeError) as exc:
        raise PushCredentialError("the private key cannot be loaded") from exc
    if not isinstance(private_key, RSAPrivateKey) or private_key.key_size < 2048:
        raise PushCredentialError("the private key is not an RSA key of 2048 bits or more")
    if private_key_id is not None and (
        not isinstance(private_key_id, str) or not 1 <= len(private_key_id) <= 128
    ):
        private_key_id = None
    return ServiceAccountKey(
        project_id=project_id,
        client_email=client_email,
        private_key=private_key,
        private_key_id=private_key_id,
    )


class _NoRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: ANN001
        return None


@dataclass(frozen=True, slots=True)
class HttpReply:
    status: int
    body: bytes
    retry_after: str | None = None


def _post(url: str, body: bytes, headers: Mapping[str, str], timeout: float) -> HttpReply:
    """One bounded POST. Returns the reply for any HTTP status; raises OSError
    when no reply arrived."""
    request = urllib.request.Request(url, data=body, headers=dict(headers), method="POST")  # noqa: S310 - fixed https endpoints
    opener = urllib.request.build_opener(_NoRedirectHandler())
    try:
        with opener.open(request, timeout=timeout) as response:
            return HttpReply(
                status=int(response.status),
                body=response.read(_MAX_RESPONSE_BYTES + 1)[:_MAX_RESPONSE_BYTES],
                retry_after=response.headers.get("Retry-After"),
            )
    except urllib.error.HTTPError as exc:
        with exc:
            return HttpReply(
                status=int(exc.code),
                body=exc.read(_MAX_RESPONSE_BYTES + 1)[:_MAX_RESPONSE_BYTES],
                retry_after=exc.headers.get("Retry-After") if exc.headers else None,
            )
    except urllib.error.URLError as exc:
        raise OSError("push endpoint unreachable") from exc


def _retry_after_seconds(value: str | None) -> int | None:
    """``Retry-After`` in its delta-seconds form, bounded; anything else is ignored."""
    if value is None:
        return None
    text = value.strip()
    if not text.isdecimal():
        return None
    return max(1, min(int(text), _MAX_RETRY_AFTER_SECONDS))


def _fcm_error(body: bytes) -> tuple[str | None, str | None]:
    """``(status, errorCode)`` of an FCM error reply; either may be missing."""
    try:
        document = json.loads(body)
    except ValueError:
        return None, None
    error = document.get("error") if isinstance(document, dict) else None
    if not isinstance(error, dict):
        return None, None
    status = error.get("status") if isinstance(error.get("status"), str) else None
    code: str | None = None
    details = error.get("details")
    if isinstance(details, list):
        for detail in details:
            if isinstance(detail, dict) and isinstance(detail.get("errorCode"), str):
                code = detail["errorCode"]
                break
    return status, code


def classify_send_reply(reply: HttpReply) -> PushResult:
    """Map one FCM ``messages:send`` reply to a fixed outcome.

    Only FCM's explicit ``UNREGISTERED`` marks a token dead. FCM also answers
    400 for a malformed token, but the same status covers a malformed message,
    and a bare 404 or a sender mismatch points at the configured project or
    key: one mistake on this side must not wipe every registered device.
    """
    if 200 <= reply.status < 300:
        return PushResult(PushOutcome.SENT)
    status, code = _fcm_error(reply.body)
    retry_after = _retry_after_seconds(reply.retry_after)
    if code == "UNREGISTERED":
        return PushResult(PushOutcome.UNREGISTERED, "fcm_unregistered")
    if code == "SENDER_ID_MISMATCH":
        return PushResult(PushOutcome.REJECTED, "fcm_sender_mismatch")
    if reply.status == 400 or code == "INVALID_ARGUMENT":
        return PushResult(PushOutcome.REJECTED, "fcm_invalid_argument")
    if reply.status == 404:
        return PushResult(PushOutcome.REJECTED, "fcm_not_found")
    if reply.status == 401 or status == "UNAUTHENTICATED":
        return PushResult(PushOutcome.RETRY, "fcm_unauthenticated", retry_after)
    if reply.status == 403:
        return PushResult(PushOutcome.RETRY, "fcm_permission_denied", retry_after)
    if reply.status == 429 or code == "QUOTA_EXCEEDED":
        # FCM asks for a first delay of at least a minute on a rate limit.
        return PushResult(PushOutcome.RETRY, "fcm_quota_exceeded", max(retry_after or 0, 60))
    if reply.status >= 500:
        return PushResult(PushOutcome.RETRY, "fcm_unavailable", retry_after)
    return PushResult(PushOutcome.REJECTED, "fcm_refused")


class FcmSender:
    """Sends data messages through FCM HTTP v1 with a cached OAuth token."""

    def __init__(
        self,
        key: ServiceAccountKey,
        *,
        timeout: float = 5.0,
        post: Callable[[str, bytes, Mapping[str, str], float], HttpReply] = _post,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._key = key
        self._timeout = max(1.0, min(float(timeout), 30.0))
        self._post = post
        self._clock = clock
        self._send_url = SEND_URL.format(project_id=key.project_id)
        self._lock = threading.Lock()
        self._access_token: str | None = None
        self._access_token_expires_at = 0.0

    @property
    def project_id(self) -> str:
        return self._key.project_id

    def _grant_assertion(self, now: float) -> str:
        issued = int(now)
        headers = {"kid": self._key.private_key_id} if self._key.private_key_id else None
        return jwt.encode(
            {
                "iss": self._key.client_email,
                "scope": FCM_SCOPE,
                "aud": TOKEN_URL,
                "iat": issued,
                "exp": issued + _GRANT_LIFETIME_SECONDS,
            },
            self._key.private_key,
            algorithm="RS256",
            headers=headers,
        )

    def _token(self) -> str | None:
        """A live access token, or ``None`` when Google would not issue one."""
        with self._lock:
            now = self._clock()
            if (
                self._access_token is not None
                and now < self._access_token_expires_at - _TOKEN_REFRESH_MARGIN_SECONDS
            ):
                return self._access_token
            body = urllib.parse.urlencode(
                {"grant_type": _GRANT_TYPE, "assertion": self._grant_assertion(now)}
            ).encode("ascii")
            try:
                reply = self._post(
                    TOKEN_URL,
                    body,
                    {
                        "Content-Type": "application/x-www-form-urlencoded",
                        "Accept": "application/json",
                        "User-Agent": "plantdiseases-account-api",
                    },
                    self._timeout,
                )
            except OSError:
                return None
            if reply.status != 200:
                return None
            try:
                document: Any = json.loads(reply.body)
                token = document["access_token"]
                lifetime = int(document.get("expires_in", 0))
            except (ValueError, KeyError, TypeError):
                return None
            if not isinstance(token, str) or not token or lifetime <= 0:
                return None
            self._access_token = token
            self._access_token_expires_at = now + min(lifetime, _GRANT_LIFETIME_SECONDS)
            return token

    def _forget_token(self, token: str) -> None:
        with self._lock:
            if self._access_token == token:
                self._access_token = None
                self._access_token_expires_at = 0.0

    def send(
        self,
        token: str,
        data: Mapping[str, str],
        *,
        collapse_key: str,
        ttl_seconds: int,
    ) -> PushResult:
        for key, value in data.items():
            if (
                _DATA_KEY.fullmatch(key) is None
                or key in _RESERVED_DATA_KEYS
                or not isinstance(value, str)
            ):
                raise ValueError("push data must be short lowercase keys with string values")
        access_token = self._token()
        if access_token is None:
            return PushResult(PushOutcome.RETRY, "fcm_auth_failed")
        message = {
            "message": {
                "token": token,
                "data": dict(data),
                "android": {
                    "priority": "HIGH",
                    "ttl": f"{max(0, int(ttl_seconds))}s",
                    "collapse_key": collapse_key,
                },
            }
        }
        try:
            reply = self._post(
                self._send_url,
                json.dumps(message, separators=(",", ":")).encode("utf-8"),
                {
                    "Authorization": f"Bearer {access_token}",
                    "Content-Type": "application/json; charset=UTF-8",
                    "Accept": "application/json",
                    "User-Agent": "plantdiseases-account-api",
                },
                self._timeout,
            )
        except OSError:
            return PushResult(PushOutcome.RETRY, "fcm_unreachable")
        result = classify_send_reply(reply)
        if result.error_code == "fcm_unauthenticated":
            # The cached token was refused: the next send asks for a new one.
            self._forget_token(access_token)
        return result


def build_push_sender(settings: Settings) -> FcmSender | None:
    """The FCM sender, or ``None`` when push is off or its key was rejected.

    A bad key turns push off and logs why; it never stops the account service,
    which signs people in whether or not notifications can be sent.
    """
    raw_path = settings.fcm_service_account_file
    if not raw_path:
        return None
    try:
        key = load_service_account_key(
            Path(raw_path), require_private_file=settings.environment != "test"
        )
    except PushCredentialError as exc:
        logger.warning("Push delivery is off: FCM_SERVICE_ACCOUNT_FILE rejected (%s)", exc)
        return None
    return FcmSender(key, timeout=float(settings.provider_http_timeout_seconds))


def push_delivery_state(settings: Settings, sender: object | None) -> str:
    """``configured`` / ``disabled`` / ``unavailable`` for the readiness report."""
    if sender is not None:
        return "configured"
    return "unavailable" if settings.fcm_service_account_file else "disabled"


__all__ = [
    "FCM_SCOPE",
    "SEND_URL",
    "TOKEN_URL",
    "FcmSender",
    "HttpReply",
    "PushCredentialError",
    "PushOutcome",
    "PushResult",
    "PushSender",
    "ServiceAccountKey",
    "build_push_sender",
    "classify_send_reply",
    "load_service_account_key",
    "push_delivery_state",
]
