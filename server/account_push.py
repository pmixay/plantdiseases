"""Tell the account service that a community member has something new.

The account service holds the device tokens and sends the push; this module
only names who to wake. It sends the random community actor ids of the people
an event concerns (the post's author for a new answer, the answer's author for
a reply or an accepted answer) and nothing else: no post, answer, nickname or
text. The app answers the wake-up by fetching ``/api/community/activity`` with
its own session, the same call its periodic check makes.

Best effort by design. A forum write never waits for this and never fails
because of it: the request runs on a background thread, a full queue drops the
event, and an account service that is down or has push switched off is left
alone for a while. The app's periodic check still finds whatever was missed.
"""

from __future__ import annotations

import json
import logging
import os
import threading
import time
import urllib.error
import urllib.request
import uuid
from collections.abc import Callable, Iterable
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlparse

try:
    from . import community_forum
    from .account_auth import _open_no_redirect
    from .account_entitlements import _ENVIRONMENTS, _private_endpoint_base
    from .account_internal import _load_internal_token
except ImportError:  # flat Docker/module import
    import community_forum
    from account_auth import _open_no_redirect
    from account_entitlements import _ENVIRONMENTS, _private_endpoint_base
    from account_internal import _load_internal_token

logger = logging.getLogger("plantdiseases.push")

NOTIFY_PATH = "/v1/internal/push/notify"
KIND_FORUM_ACTIVITY = "forum_activity"
TIMEOUT_SECONDS = 2.0
MAX_ACTORS_PER_REQUEST = 16
# After the account service says push is off, or cannot be reached, it is not
# asked again for this long.
OFF_SECONDS = 300.0
UNREACHABLE_SECONDS = 30.0
MAX_PENDING = 256
_MAX_RESPONSE_BYTES = 4096


class PushNotifyClient:
    def __init__(
        self,
        *,
        base_url: str,
        service_token: str,
        timeout: float = TIMEOUT_SECONDS,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.base_url = base_url.rstrip("/")
        self.service_token = service_token
        self.timeout = max(0.1, min(float(timeout), 10.0))
        self._clock = clock
        self._lock = threading.Lock()
        self._quiet_until = 0.0

    @classmethod
    def from_env(cls) -> PushNotifyClient | None:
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

    def _quiet_for(self, seconds: float) -> None:
        with self._lock:
            self._quiet_until = self._clock() + seconds

    def notify(self, actor_ids: Iterable[str], *, kind: str = KIND_FORUM_ACTIVITY) -> bool:
        """Ask for a wake-up for these actors. Blocking; ``False`` on any failure."""
        actors: list[str] = []
        for value in actor_ids:
            try:
                actor = str(uuid.UUID(str(value)))
            except (ValueError, AttributeError, TypeError):
                continue
            if actor not in actors:
                actors.append(actor)
        actors = actors[:MAX_ACTORS_PER_REQUEST]
        if not actors:
            return False
        with self._lock:
            if self._clock() < self._quiet_until:
                return False
        request = urllib.request.Request(  # noqa: S310 - validated private origin
            f"{self.base_url}{NOTIFY_PATH}",
            data=json.dumps(
                {"kind": kind, "actor_ids": actors}, separators=(",", ":")
            ).encode("utf-8"),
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
                response.read(_MAX_RESPONSE_BYTES + 1)
                return response.status == 202
        except urllib.error.HTTPError as exc:
            with exc:
                # 503 is the account service saying push is not set up there.
                self._quiet_for(OFF_SECONDS if exc.code == 503 else UNREACHABLE_SECONDS)
            return False
        except (OSError, urllib.error.URLError):
            self._quiet_for(UNREACHABLE_SECONDS)
            return False


push_client = PushNotifyClient.from_env()


def recipients(event: str, payload: dict) -> list[str]:
    """Who a forum event is news for: never the person who caused it."""
    actor = payload.get("actor_id")
    if event == "answer_created":
        candidates = [payload.get("post_author_id"), payload.get("parent_author_id")]
    elif event == "answer_accepted":
        candidates = [payload.get("author_id")]
    else:
        return []
    found: list[str] = []
    for candidate in candidates:
        if candidate and candidate != actor and candidate not in found:
            found.append(str(candidate))
    return found


_executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="push-notify")
_pending = threading.BoundedSemaphore(MAX_PENDING)


def _run_in_background(task: Callable[[], object]) -> None:
    """Run ``task`` off the request thread; drop it when the queue is full."""
    if not _pending.acquire(blocking=False):
        logger.warning("Push notify queue is full, event dropped")
        return

    def run() -> None:
        try:
            task()
        except Exception as exc:  # noqa: BLE001 - never surface into a forum write
            logger.warning("Push notify failed: %s", type(exc).__name__)
        finally:
            _pending.release()

    try:
        _executor.submit(run)
    except RuntimeError:  # interpreter shutting down
        _pending.release()


def _on_event(event: str, payload: dict) -> None:
    client = push_client
    if client is None:
        return
    targets = recipients(event, payload)
    if targets:
        _run_in_background(lambda: client.notify(targets))


def install_hooks() -> None:
    """Listen for forum events. Idempotent."""
    if _on_event not in community_forum.event_listeners:
        community_forum.event_listeners.append(_on_event)


__all__ = [
    "KIND_FORUM_ACTIVITY",
    "NOTIFY_PATH",
    "PushNotifyClient",
    "install_hooks",
    "push_client",
    "recipients",
]
